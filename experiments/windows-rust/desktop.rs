use std::{
    env, fs,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

use anyhow::{ensure, Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use tao::{
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoopBuilder},
    window::WindowBuilder,
};
use wry::{NewWindowResponse, WebContext, WebViewBuilder};

use crate::{
    cli::Commands,
    commands,
    config::AppConfig,
    daemon,
    ipc::{send_request, IpcRequest},
    oxfile,
};

const FIXTURE: &str = include_str!("probe.toml");
const ORIGIN: &str = "http://127.0.0.1:49931/";

pub fn prepare() -> Result<()> {
    let root = env::current_exe()?
        .parent()
        .context("missing executable directory")?
        .to_owned();
    ensure!(
        !root.join("state").exists(),
        "refusing a normal desktop directory"
    );
    ensure!(
        env::var_os("OXMGR_DASHBOARD_USER").is_none()
            && env::var_os("OXMGR_DASHBOARD_PASS").is_none(),
        "use an isolated dashboard environment"
    );
    env::set_current_dir(&root)?;
    env::set_var("OXMGR_HOME", root.join("probe-state"));
    env::set_var("OXMGR_DAEMON_ADDR", "127.0.0.1:49930");
    env::set_var("OXMGR_API_ADDR", "127.0.0.1:49931");
    env::set_var("OXMGR_DASHBOARD", "1");
    env::set_var("OXMGR_DASHBOARD_LABEL", "Rust 实验");
    env::set_var("WEBVIEW2_USER_DATA_FOLDER", root.join("WebView2"));
    Ok(())
}

fn load(path: &Path) -> Result<Value> {
    let text = fs::read_to_string(path)?;
    let document = text.parse::<toml::Table>()?;
    let empty = document.get("apps").is_none()
        && document.get("version").and_then(toml::Value::as_integer) == Some(1)
        && document.len() == 1;
    let specs = if empty {
        vec![]
    } else {
        oxfile::load_with_profile(path, None)?
    };
    let mut apps = Vec::new();
    for spec in specs {
        let words = shell_words::split(&spec.command)?;
        let (program, args) = words.split_first().context("missing command")?;
        apps.push(json!({
            "name": spec.name.context("missing name")?,
            "program": program,
            "args": shell_words::join(args),
            "cwd": spec.cwd,
            "env": spec.env,
            "restart_policy": spec.restart_policy,
        }));
    }
    Ok(json!({
        "revision": crate::hash::sha256_hex(text.as_bytes()),
        "apps": apps,
        "message": "架构验证仅加载隔离测试配置。"
    }))
}

fn fixture() -> Result<PathBuf> {
    let path = env::current_dir()?.join("probe.toml");
    if !path.exists() {
        use std::io::Write;
        fs::File::create_new(&path)?.write_all(FIXTURE.as_bytes())?;
    }
    ensure!(
        fs::read_to_string(&path)? == FIXTURE,
        "unexpected test definitions"
    );
    fs::create_dir_all("中文 目录")?;
    Ok(path)
}

async fn probe_pid(config: &AppConfig) -> Result<u32> {
    let reply = send_request(config, &IpcRequest::List).await?;
    ensure!(
        reply.ok && reply.processes.len() == 1,
        "expected one registered probe"
    );
    let process = &reply.processes[0];
    ensure!(process.name == "probe" && process.command == "ping.exe");
    ensure!(process.env.is_empty(), "IPC must redact environment values");
    ensure!(process
        .cwd
        .as_deref()
        .is_some_and(|cwd| cwd.ends_with("中文 目录")));
    process.pid.context("probe is not running")
}

#[tokio::main(flavor = "current_thread")]
pub async fn verify() -> Result<()> {
    let config = AppConfig::load()?;
    let path = fixture()?;
    let data = load(&path)?;
    ensure!(data["apps"][0]["env"]["PROBE_MESSAGE"] == "中文值 $100");
    ensure!(data["apps"][1]["args"] == "redis.windows.conf");
    ensure!(data["apps"][2]["program"] == "C:/example/MinIO server/minio.exe");
    let list = send_request(&config, &IpcRequest::List).await?;
    ensure!(
        list.ok && list.processes.is_empty(),
        "test daemon must start empty"
    );
    let apply = Commands::Apply {
        paths: vec![path],
        env: None,
        only: vec!["probe".into()],
        prune: false,
    };
    commands::run(apply, &config).await?;
    let pid = probe_pid(&config).await?;
    println!("probe-pid={pid}");
    Ok(())
}

#[derive(Deserialize)]
struct Request {
    id: Option<u64>,
    method: String,
}

enum Message {
    Reply(Value),
    Observed,
}

pub fn window(check: bool) -> Result<()> {
    let config = AppConfig::load()?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    let path = fixture()?;
    let data = load(&path)?;
    let pid = runtime.block_on(async {
        if check {
            return probe_pid(&config).await.map(Some);
        }
        daemon::ensure_daemon_running(&config).await?;
        ensure!(send_request(&config, &IpcRequest::Ping).await?.ok);
        Ok(None)
    })?;

    let events = EventLoopBuilder::<Message>::with_user_event().build();
    let proxy = events.create_proxy();
    let window = WindowBuilder::new()
        .with_title("OxMgr Desktop · 架构验证（只读）")
        .with_visible(!check)
        .build(&events)?;
    let mut context = WebContext::new(Some(env::current_dir()?.join("WebView2")));
    let mut builder = WebViewBuilder::new_with_web_context(&mut context)
        .with_url(ORIGIN)
        .with_devtools(false)
        .with_navigation_handler(|url| url == ORIGIN)
        .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
        .with_initialization_script(include_str!("bridge.js"))
        .with_ipc_handler(move |request| {
            if request.uri().to_string() != ORIGIN {
                return;
            }
            let Ok(message) = serde_json::from_str::<Request>(request.body()) else {
                return;
            };
            if check && message.method == "observed" {
                let _ = proxy.send_event(Message::Observed);
                return;
            }
            let Some(id) = message.id else { return };
            let response = match message.method.as_str() {
                "load" => json!({"id": id, "ok": true, "data": data}),
                _ => json!({"id": id, "ok": false, "error": "架构验证窗口只读。"}),
            };
            let _ = proxy.send_event(Message::Reply(response));
        });
    if let Some(pid) = pid {
        builder = builder.with_initialization_script(
            include_str!("observe.js").replace("__PROBE_PID__", &pid.to_string()),
        );
    }
    let view = builder.build(&window)?;
    let deadline = Instant::now() + Duration::from_secs(25);
    events.run(move |event, _, flow| {
        let _keep_alive = (&window, &context);
        *flow = if check {
            ControlFlow::WaitUntil(deadline)
        } else {
            ControlFlow::Wait
        };
        if check && Instant::now() >= deadline {
            eprintln!("panel did not show both the live PID and the two offline definitions");
            *flow = ControlFlow::ExitWithCode(2);
            return;
        }
        match event {
            Event::UserEvent(Message::Reply(reply)) => {
                if let Err(err) = view.evaluate_script(&format!("window.oxDesktop.reply({reply})"))
                {
                    eprintln!("{err}");
                    *flow = ControlFlow::ExitWithCode(3);
                }
            }
            Event::UserEvent(Message::Observed) if check => {
                println!("panel-ok");
                *flow = ControlFlow::Exit;
            }
            Event::WindowEvent {
                event: WindowEvent::CloseRequested,
                ..
            } => {
                *flow = ControlFlow::ExitWithCode(i32::from(check));
            }
            _ => (),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_desktop_empty_template_and_array() -> Result<()> {
        let path = env::temp_dir().join(format!("ox-desktop-{}.toml", std::process::id()));
        for text in ["version = 1\n", "version = 1\napps = []\n"] {
            fs::write(&path, text)?;
            ensure!(load(&path)?["apps"] == json!([]));
        }
        fs::write(&path, "version = 2\n")?;
        ensure!(load(&path).is_err());
        fs::remove_file(path)?;
        Ok(())
    }

    #[test]
    fn preserves_utf8_around_variables() -> Result<()> {
        ensure!(crate::env_expand::expand("中文 $$ 目录")? == "中文 $ 目录");
        Ok(())
    }
}
