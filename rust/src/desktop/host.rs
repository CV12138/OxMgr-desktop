use super::{
    call,
    platform::{self, CONTROL, PANEL},
    updates, AppConfig, Operation, Run,
};
use anyhow::{ensure, Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    env,
    fs::OpenOptions,
    os::windows::process::CommandExt,
    process::{Command, Stdio},
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};
use tao::{
    dpi::LogicalSize,
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoopBuilder},
    window::WindowBuilder,
};
use tokio::runtime::Runtime;
use wry::{NewWindowResponse, WebContext, WebViewBuilder};

enum Message {
    Reply(Value),
    Focus,
    Ready,
    Close,
    #[cfg(feature = "verification")]
    Test(bool),
}

#[derive(Deserialize)]
struct Request {
    id: u64,
    method: String,
    payload: Value,
}

#[derive(Default)]
struct Session {
    owned: Vec<Run>,
    snapshot: Option<Vec<Run>>,
}

impl Session {
    fn owns(&self, run: &Run) -> bool {
        self.owned.iter().any(|owned| {
            run == owned
                || (run.activation.is_some()
                    && run.activation == owned.activation
                    && run.id == owned.id
                    && run.name == owned.name)
        })
    }

    fn track(&mut self, data: &Value) -> Result<()> {
        let previous: Option<Run> = serde_json::from_value(data["previous"].clone())?;
        let current: Option<Run> = serde_json::from_value(data["current"].clone())?;
        let ours = previous.as_ref().is_none_or(|p| self.owns(p));
        self.owned.retain(|r| {
            previous.as_ref().is_none_or(|p| p.name != r.name)
                && current.as_ref().is_none_or(|c| c.name != r.name)
        });
        if let Some(run) = current.filter(|_| ours) {
            self.owned.push(run);
        }
        Ok(())
    }

    async fn process(&mut self, cfg: &AppConfig, req: &Request) -> Result<Value> {
        match req.method.as_str() {
            "exitState" => {
                let runs: Vec<Run> =
                    serde_json::from_value(call(cfg, Operation::Inspect {}).await?)?;
                let owned = runs
                    .iter()
                    .filter(|r| self.owns(r))
                    .map(|r| r.name.clone())
                    .collect::<Vec<_>>();
                let names = runs.iter().map(|r| r.name.clone()).collect::<Vec<_>>();
                let force = runs
                    .iter()
                    .filter(|r| r.pid.is_some() && r.force == Some(true))
                    .map(|r| r.name.clone())
                    .collect::<Vec<_>>();
                let generic = runs.iter().any(|r| {
                    r.pid.is_some() && r.method == Some(super::lifecycle::Method::Generic)
                });
                self.snapshot = Some(runs);
                Ok(json!({"all":names,"owned":owned,"force":force,"generic":generic}))
            }
            "exit" => {
                let expected = self.snapshot.take().context("请重新确认退出")?;
                let stop = match req.payload["scope"].as_str() {
                    Some("all") => expected.clone(),
                    Some("owned") => expected.iter().filter(|r| self.owns(r)).cloned().collect(),
                    _ => anyhow::bail!("无效的退出选项"),
                };
                call(cfg, Operation::Exit { expected, stop }).await
            }
            "openLocation" => {
                let kind = req.payload["kind"].as_str().context("缺少目标")?;
                super::locations::open(kind, req.payload["name"].as_str())?;
                Ok(json!(true))
            }
            "exportLogs" => {
                let text = req.payload["text"].as_str().context("缺少日志内容")?;
                ensure!(text.len() <= 8_000_000, "日志过大，请筛选后导出");
                #[cfg(feature = "verification")]
                let destination = Some(env::current_dir()?.join("filtered.log"));
                #[cfg(not(feature = "verification"))]
                let destination = rfd::FileDialog::new()
                    .add_filter("日志文件", &["log", "txt"])
                    .set_file_name("OxMgr.log")
                    .save_file();
                let Some(path) = destination else {
                    return Ok(json!(false));
                };
                let extension = path
                    .extension()
                    .and_then(|s| s.to_str())
                    .unwrap_or_default()
                    .to_ascii_lowercase();
                ensure!(
                    matches!(extension.as_str(), "log" | "txt"),
                    "请保存为 .log 或 .txt 文件"
                );
                super::config::replace(&path, text.as_bytes()).context("导出日志失败")?;
                Ok(json!(true))
            }
            "program" | "directory" => {
                let dialog = rfd::FileDialog::new();
                let chosen = if req.method == "program" {
                    dialog.pick_file()
                } else {
                    dialog.pick_folder()
                };
                Ok(json!(chosen
                    .map(|p| p.to_string_lossy().replace('\\', "/"))
                    .unwrap_or_default()))
            }
            "save" | "load" | "action" | "remove" | "forget" | "clearLogs" => {
                let op =
                    serde_json::from_value(json!({"method":req.method,"payload":req.payload}))?;
                let data = call(cfg, op).await?;
                if req.method == "action" {
                    self.track(&data)?;
                    if let Some(message) = data["readinessError"].as_str() {
                        anyhow::bail!("{message}");
                    }
                }
                Ok(data)
            }
            _ => anyhow::bail!("不支持的桌面请求"),
        }
    }
}

fn connect(cfg: &AppConfig, rt: &Runtime) -> Result<(u32, bool)> {
    if platform::owner(CONTROL)?.is_some() || platform::owner(PANEL)?.is_some() {
        let pid = platform::verify_daemon()
            .with_context(|| format!("请检查端口 {CONTROL} 和 {PANEL} 是否被占用"))?;
        rt.block_on(call(cfg, Operation::Inspect {}))?;
        return Ok((pid, false));
    }
    let log = OpenOptions::new()
        .create(true)
        .append(true)
        .open(cfg.log_dir.join("desktop-daemon.log"))?;
    let mut child = Command::new(env::current_exe()?)
        .args(["daemon", "run"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(log)
        .creation_flags(0x08000000)
        .spawn()?;
    for _ in 0..150 {
        ensure!(
            child.try_wait()?.is_none(),
            "管理器启动失败，请检查端口、旧进程和 state/logs/desktop-daemon.log"
        );
        if platform::verify_daemon().ok() == Some(child.id()) {
            rt.block_on(call(cfg, Operation::Inspect {}))?;
            return Ok((child.id(), true));
        }
        thread::sleep(Duration::from_millis(80));
    }
    anyhow::bail!("等待管理器超时，请检查 state/logs/desktop-daemon.log")
}

fn reply(id: u64, result: Result<Value>) -> Message {
    Message::Reply(match result {
        Ok(data) => json!({"id":id,"ok":true,"data":data}),
        Err(err) => json!({"id":id,"ok":false,"error":format!("{err:#}")}),
    })
}

pub fn window(cfg: AppConfig, check: bool) -> Result<()> {
    let Some(event) = platform::window_event()? else {
        return Ok(());
    };
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    let (pid, created) = connect(&cfg, &rt)?;
    let guard = platform::Process::open(pid)?.context("管理器已退出")?;
    let origin = format!("http://127.0.0.1:{PANEL}/");
    let events = EventLoopBuilder::<Message>::with_user_event().build();
    let proxy = events.create_proxy();
    let focus = proxy.clone();
    thread::spawn(move || {
        while platform::wait_window(&event) {
            if focus.send_event(Message::Focus).is_err() {
                break;
            }
        }
    });
    let size = LogicalSize::new(1220., 790.);
    #[cfg(feature = "verification")]
    let size = if check && std::fs::read_to_string("verification.marker")?.trim() == "compact" {
        LogicalSize::new(840., 560.)
    } else {
        size
    };
    let window = WindowBuilder::new()
        .with_title(concat!(
            "OxMgr Desktop · Rust 候选 ",
            env!("CARGO_PKG_VERSION")
        ))
        .with_inner_size(size)
        .with_min_inner_size(LogicalSize::new(840., 560.))
        .with_visible(!check)
        .build(&events)?;
    let (tx, rx) = mpsc::channel::<Request>();
    let worker = proxy.clone();
    let mut context = WebContext::new(Some(env::current_dir()?.join("WebView2")));
    let url = origin.clone();
    let builder = WebViewBuilder::new_with_web_context(&mut context)
        .with_url(&origin)
        .with_devtools(false)
        .with_navigation_handler(move |to| to == url && platform::verify_daemon().ok() == Some(pid))
        .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
        .with_initialization_script(include_str!("bridge.js").replace("__ORIGIN__", &origin))
        .with_ipc_handler(move |req| {
            if req.uri().to_string() != origin || req.body().len() > 8 * 1024 * 1024 {
                return;
            }
            let Ok(msg) = serde_json::from_str::<Request>(req.body()) else {
                return;
            };
            if msg.method == "closeWindow" {
                let _ = proxy.send_event(Message::Close);
                return;
            }
            if guard.running().ok() != Some(true) || platform::verify_daemon().ok() != Some(pid) {
                let _ = proxy.send_event(reply(
                    msg.id,
                    Err(anyhow::anyhow!("管理器已断开，请重新打开窗口")),
                ));
                return;
            }
            match msg.method.as_str() {
                #[cfg(feature = "verification")]
                "observed" if check => {
                    eprintln!("step={}", msg.payload["step"]);
                    let _ = proxy.send_event(Message::Test(msg.payload["ok"] == true));
                }
                "windowReady" => {
                    let _ = proxy.send_event(Message::Ready);
                    let _ = proxy.send_event(reply(msg.id, Ok(json!(true))));
                }
                "checkUpdates" | "checkUpdatesNow" | "openRelease" => {
                    let sender = proxy.clone();
                    thread::spawn(move || {
                        let data = if msg.method == "openRelease" {
                            json!(updates::open())
                        } else {
                            updates::check(msg.method == "checkUpdatesNow")
                        };
                        let _ = sender.send_event(reply(msg.id, Ok(data)));
                    });
                }
                _ => {
                    let _ = tx.send(msg);
                }
            }
        });
    #[cfg(feature = "verification")]
    let builder = if check {
        let mode = std::fs::read_to_string("verification.marker")?;
        builder.with_initialization_script(
            include_str!("../../tests/panel.js").replace("__TEST_MODE__", mode.trim()),
        )
    } else {
        builder
    };
    let view = match builder.build(&window) {
        Ok(view) => view,
        Err(error) => {
            if created && platform::verify_daemon().ok() == Some(pid) {
                let _ = rt.block_on(call(
                    &cfg,
                    Operation::Exit {
                        expected: vec![],
                        stop: vec![],
                    },
                ));
            }
            return Err(error).context("窗口初始化失败，请检查 WebView2 运行库及程序目录写入权限");
        }
    };
    thread::spawn(move || {
        let mut session = Session::default();
        for req in rx {
            let result = rt.block_on(session.process(&cfg, &req));
            let done = req.method == "exit" && result.is_ok();
            let _ = worker.send_event(reply(req.id, result));
            if done {
                let _ = worker.send_event(Message::Close);
                break;
            }
        }
    });
    let deadline = Instant::now() + Duration::from_secs(65);
    let mut ready = false;
    events.run(move |event, _, flow| {
        let _keep = &context;
        *flow = if check {
            ControlFlow::WaitUntil(deadline)
        } else {
            ControlFlow::Wait
        };
        if check && Instant::now() >= deadline {
            eprintln!("面板测试超时");
            *flow = ControlFlow::ExitWithCode(2);
            return;
        }
        match event {
            Event::UserEvent(Message::Reply(data)) => {
                let _ = view.evaluate_script(&format!("window.oxDesktop.reply({data})"));
            }
            Event::UserEvent(Message::Ready) => ready = true,
            Event::UserEvent(Message::Focus) if !check => {
                window.set_minimized(false);
                window.set_focus();
            }
            Event::UserEvent(Message::Close) => *flow = ControlFlow::Exit,
            #[cfg(feature = "verification")]
            Event::UserEvent(Message::Test(ok)) => {
                println!("panel={ok}");
                *flow = ControlFlow::ExitWithCode(if ok { 0 } else { 3 });
            }
            Event::WindowEvent {
                event: WindowEvent::CloseRequested,
                ..
            } if !ready
                || view
                    .evaluate_script("window.dispatchEvent(new Event('ox-close'))")
                    .is_err() =>
            {
                *flow = ControlFlow::Exit;
            }
            _ => {}
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ownership_survives_timers_but_not_other_launches() -> Result<()> {
        let mut session = Session::default();
        let run = |pid: u32, token: &str| json!({"name":"demo","id":7,"pid":pid,"started":1,"activation":token});
        session.track(&json!({"current":run(1, "first")}))?;
        assert!(session.owns(&serde_json::from_value(run(2, "first"))?));
        assert!(!session.owns(&serde_json::from_value(run(3, "second"))?));
        Ok(())
    }

    #[test]
    fn session_tracks_only_its_own_runs() -> Result<()> {
        let mut session = Session::default();
        let run = |pid: u32| json!({"name":"test","pid":pid,"started":1,"id":1});
        session.track(&json!({"previous":run(1),"current":run(2)}))?;
        assert!(session.owned.is_empty());
        session.track(&json!({"current":run(3)}))?;
        session.track(&json!({"previous":run(3),"current":run(4)}))?;
        assert_eq!(session.owned[0].pid, Some(4));
        session.track(&json!({"previous":run(5),"current":run(6)}))?;
        assert!(session.owned.is_empty());
        Ok(())
    }
}
