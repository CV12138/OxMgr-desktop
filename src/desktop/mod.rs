pub(crate) mod adapter;
mod config;
#[cfg(test)]
pub(crate) mod fixtures;
mod generic;
mod host;
pub(crate) mod lifecycle;
mod locations;
mod logs;
pub(crate) mod offline;
pub(crate) mod platform;
mod updates;

use crate::{
    config::AppConfig,
    daemon,
    ipc::{self, IpcRequest, IpcResponse},
    process::{ManagedProcess, ProcessStatus},
    process_manager::ProcessManager,
};
use anyhow::{ensure, Context, Result};
use config::{App, Config, FILE};
use platform::{CONTROL, PANEL};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{env, fs, path::Path, time::Duration};
use tokio::sync::mpsc::UnboundedSender;

pub fn csp() -> String {
    format!("default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' data:; img-src 'self' data:; connect-src 'self' ws://127.0.0.1:{PANEL}; base-uri 'none'; frame-ancestors 'none'")
}

pub fn prepare() -> Result<AppConfig> {
    platform::isolate_stdio();
    let root = env::current_exe()?
        .parent()
        .context("无法定位程序目录")?
        .to_owned();
    ensure!(
        !root.join("oxmgr.exe").exists() && !root.join("OxMgrDesktop.dll").exists(),
        "请将候选版放在独立目录，避免覆盖旧版"
    );
    #[cfg(feature = "verification")]
    ensure!(
        root.join("verification.marker").is_file(),
        "验证程序只能在测试目录运行"
    );
    ensure!(
        env::var_os("OXMGR_DASHBOARD_USER").is_none()
            && env::var_os("OXMGR_DASHBOARD_PASS").is_none(),
        "请取消外部面板认证设置后再启动"
    );
    env::set_current_dir(&root)?;
    let state = root.join("state");
    let temp = state.join("tmp");
    fs::create_dir_all(&temp)?;
    for key in ["TEMP", "TMP"] {
        env::set_var(key, &temp);
    }
    env::set_var("OXMGR_HOME", &state);
    env::set_var("OXMGR_DESKTOP_DIR", &root);
    env::set_var("OXMGR_DAEMON_ADDR", format!("127.0.0.1:{CONTROL}"));
    env::set_var("OXMGR_API_ADDR", format!("127.0.0.1:{PANEL}"));
    env::set_var("OXMGR_DASHBOARD", "1");
    env::set_var("OXMGR_DASHBOARD_LABEL", "Rust 候选");
    env::set_var("WEBVIEW2_USER_DATA_FOLDER", root.join("WebView2"));
    let fixed = root.join("WebView2Runtime");
    if fixed.join("msedgewebview2.exe").is_file() {
        env::set_var("WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", fixed);
    }
    if !Path::new(FILE).try_exists()? {
        use std::io::Write;
        fs::File::create_new(FILE)?.write_all(b"version = 1\n")?;
    }
    AppConfig::load()
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Run {
    name: String,
    id: u64,
    pid: Option<u32>,
    started: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    activation: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    force: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    method: Option<lifecycle::Method>,
}

impl From<&ManagedProcess> for Run {
    fn from(p: &ManagedProcess) -> Self {
        Self {
            name: p.name.clone(),
            id: p.id,
            pid: p.pid,
            started: p.last_started_at,
            activation: None,
            force: None,
            method: None,
        }
    }
}

fn active(p: &ManagedProcess) -> bool {
    p.pid.is_some()
        || matches!(
            p.status,
            ProcessStatus::Running | ProcessStatus::Restarting | ProcessStatus::Scheduled
        )
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "method", content = "payload", rename_all = "camelCase")]
pub enum Operation {
    Load {},
    Save {
        revision: String,
        original: String,
        app: Box<App>,
    },
    Remove {
        revision: String,
        name: String,
    },
    Forget {
        revision: String,
        name: String,
        id: u64,
    },
    ClearLogs {
        expected: Run,
    },
    Action {
        revision: String,
        name: String,
        action: String,
        #[serde(default)]
        expected: Option<Run>,
    },
    Inspect {},
    Exit {
        expected: Vec<Run>,
        stop: Vec<Run>,
    },
}

fn tracked(manager: &ProcessManager, p: &ManagedProcess) -> Run {
    Run {
        force: Some(p.desktop_stop.allow_force_kill),
        method: Some(p.desktop_stop.stop_method),
        activation: manager.activations.get(&p.name).cloned(),
        ..Run::from(p)
    }
}

fn running(manager: &ProcessManager) -> Vec<Run> {
    manager
        .list_processes()
        .iter()
        .filter(|p| active(p))
        .map(|p| tracked(manager, p))
        .collect()
}

pub async fn stop_for_signal(manager: &mut ProcessManager) -> Result<()> {
    for run in running(manager) {
        manager.stop_process(&run.name).await?;
    }
    Ok(())
}

pub async fn dispatch(
    request: &IpcRequest,
    manager: &mut ProcessManager,
    shutdown: &UnboundedSender<()>,
) -> Option<IpcResponse> {
    let result = match request {
        IpcRequest::Ping
        | IpcRequest::List
        | IpcRequest::Logs { .. }
        | IpcRequest::Status { .. } => return None,
        IpcRequest::Desktop { operation } => execute(operation, manager, shutdown).await,
        _ => Err(anyhow::anyhow!(
            "此命令不适用于桌面版，请通过桌面版管理服务"
        )),
    };
    Some(match result {
        Ok(value) => IpcResponse::ok(value.to_string()),
        Err(err) => IpcResponse::error(format!("{err:#}")),
    })
}

async fn execute(
    op: &Operation,
    manager: &mut ProcessManager,
    shutdown: &UnboundedSender<()>,
) -> Result<Value> {
    let path = env::current_dir()?.join(FILE);
    let live = manager.list_processes();
    let lookup = |name: &str| live.iter().find(|p| p.name == name);
    match op {
        Operation::Inspect {} => Ok(json!(running(manager))),
        Operation::Exit { expected, stop } => {
            ensure!(
                &running(manager) == expected && stop.iter().all(|r| expected.contains(r)),
                "运行列表已变化，请重新确认"
            );
            for item in stop {
                manager
                    .stop_process(&item.name)
                    .await
                    .with_context(|| format!("停止 {} 失败", item.name))?;
            }
            let idle = running(manager).is_empty();
            if idle {
                shutdown.send(())?;
            }
            Ok(json!({"shutdown":idle}))
        }
        Operation::Load {} => Ok(Config::read(&path)?.snapshot(&live, "")),
        Operation::Save {
            revision,
            original,
            app,
        } => {
            let file = Config::read(&path)?;
            file.check(revision)?;
            let rename = !original.is_empty() && original != &app.name;
            ensure!(
                !rename || lookup(original).is_none_or(|p| !active(p)),
                "请先停止服务再重命名"
            );
            ensure!(
                !live
                    .iter()
                    .any(|p| p.name.eq_ignore_ascii_case(&app.name) && &p.name != original),
                "名称与已有登记冲突"
            );
            let saved = file.edit(&path, original, Some(app))?;
            if rename && lookup(original).is_some() {
                manager
                    .delete_process(original)
                    .await
                    .context("已保存新名称，旧登记清理失败，请刷新")?;
            }
            let msg = if lookup(original).is_some_and(active) {
                "已保存，当前进程和自动计划沿用原配置。手动重启或重排计划后生效。"
            } else {
                "已保存到 oxfile.toml，服务未启动。"
            };
            let inherited = saved
                .apps
                .iter()
                .find(|v| v.name == app.name)
                .is_some_and(|v| !v.same_automation(app));
            let message = if inherited {
                format!("{msg} 已继承 [defaults] 的计划或健康命令，请在启动前核对。")
            } else {
                msg.to_owned()
            };
            Ok(saved.snapshot(&manager.list_processes(), &message))
        }
        Operation::ClearLogs { expected } => {
            let record = lookup(&expected.name).context("登记已移除，请刷新")?;
            ensure!(
                !active(record) && Run::from(record) == *expected,
                "服务正在运行或登记已变化，请重新核对"
            );
            let count = logs::clear(&env::current_dir()?, record, &live)?;
            Ok(json!({"count": count}))
        }
        Operation::Forget { revision, name, id } => {
            let file = Config::read(&path)?;
            file.check(revision)?;
            ensure!(
                !file.apps.iter().any(|app| app.name == *name),
                "服务仍在配置中，请使用编辑窗口"
            );
            let record = lookup(name).context("登记已移除，请刷新")?;
            ensure!(
                record.id == *id && !active(record),
                "登记已变化或服务正在运行，取消移除"
            );
            manager.delete_process(name).await?;
            Ok(file.snapshot(&manager.list_processes(), "已移除旧登记，保留数据和日志。"))
        }
        Operation::Remove { revision, name } => {
            let file = Config::read(&path)?;
            file.check(revision)?;
            ensure!(
                lookup(name).is_none_or(|p| !active(p)),
                "请先停止服务再删除"
            );
            let saved = file.edit(&path, name, None)?;
            if lookup(name).is_some() {
                manager
                    .delete_process(name)
                    .await
                    .context("已删除配置，旧登记清理失败，请刷新")?;
            }
            Ok(saved.snapshot(
                &manager.list_processes(),
                "已移除服务登记，保留程序、数据和日志。",
            ))
        }
        Operation::Action {
            revision,
            name,
            action,
            expected,
        } => {
            let existing = lookup(name);
            let previous = existing.filter(|p| active(p)).map(|p| tracked(manager, p));
            if let Some(expected) = expected {
                let current = previous.as_ref().context("服务已停止，请刷新")?;
                ensure!(
                    expected == current
                        || (expected.activation.is_none()
                            && *expected
                                == Run {
                                    activation: None,
                                    force: None,
                                    method: None,
                                    ..current.clone()
                                }),
                    "进程已变化，请核对后重试"
                );
            }
            if action == "stop" {
                ensure!(previous.is_some(), "服务未运行，请刷新列表");
                let stopped = manager.stop_process(name).await?;
                let result = existing
                    .filter(|p| p.pid.is_some())
                    .and(stopped.desktop_stop.last_stop_method);
                let text = result.map(|m| m.description()).unwrap_or("已停止");
                return Ok(
                    json!({"message":format!("{name} {text}。"),"previous":previous,"stopResult":result}),
                );
            }
            ensure!(action == "start" || action == "restart", "无效操作");
            ensure!(previous.is_none() || action == "restart", "服务正在运行");
            let file = Config::read(&path)?;
            file.check(revision)?;
            let spec = file
                .specs
                .into_iter()
                .find(|s| s.name.as_ref() == Some(name))
                .context("配置中找不到该服务")?;
            ensure!(
                !live
                    .iter()
                    .any(|p| p.name != *name && p.name.eq_ignore_ascii_case(name)),
                "已有登记的名称大小写不一致"
            );
            adapter::preflight(&spec, previous.as_ref().and_then(|r| r.pid))?;
            let old = if previous.is_some() {
                Some(manager.stop_process(name).await?)
            } else {
                None
            };
            let stopped = old
                .as_ref()
                .filter(|_| existing.is_some_and(|p| p.pid.is_some()))
                .and_then(|p| p.desktop_stop.last_stop_method);
            let detail = stopped
                .map(|m| format!("原进程{}。", m.description()))
                .unwrap_or_default();
            let launch = async {
                if existing.is_some_and(|p| {
                    p.config_fingerprint == spec.config_fingerprint()
                        && spec.stdout_log_override.is_none()
                        && spec.stderr_log_override.is_none()
                }) {
                    manager.restart_process(name).await
                } else {
                    if existing.is_some() {
                        manager.delete_process(name).await?;
                    }
                    let started = manager.start_process(spec).await?;
                    if let Some(stopped) = old.as_ref().or(existing) {
                        manager.retain_stop_result(name, stopped)?;
                    }
                    Ok(started)
                }
            }
            .await;
            let process = match stopped {
                Some(_) => launch.with_context(|| format!("{detail}新进程启动或登记失败"))?,
                None => launch?,
            };
            let activation = format!(
                "{}-{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)?
                    .as_nanos()
            );
            manager.activations.insert(name.clone(), activation);
            let readiness = adapter::ready(&process)
                .await
                .err()
                .map(|e| format!("{e:#}"));
            let verb = if process.is_job() {
                "启用计划，等待下次执行"
            } else if action == "start" {
                "启动"
            } else {
                "重启"
            };
            Ok(
                json!({"message":format!("{name} 已{verb}。{detail}"),"previous":previous,"current":tracked(manager,&process),"readinessError":readiness,"stopResult":stopped}),
            )
        }
    }
}

async fn send(cfg: &AppConfig, request: IpcRequest) -> Result<IpcResponse> {
    platform::verify_daemon()?;
    let response = tokio::time::timeout(Duration::from_secs(170), ipc::send_request(cfg, &request))
        .await
        .context("管理器响应超时")??;
    ensure!(response.ok, "{}", response.message);
    Ok(response)
}

async fn call(cfg: &AppConfig, operation: Operation) -> Result<Value> {
    let r = send(cfg, IpcRequest::Desktop { operation }).await?;
    Ok(serde_json::from_str(&r.message)?)
}

pub fn run(args: &[String]) -> Result<()> {
    match args {
        [a] if a == "--internal-console-request" => {
            let result = generic::console_request();
            if let Err(err) = &result {
                if err.is::<lifecycle::Unverified>() {
                    eprintln!("{err:#}");
                    std::process::exit(78);
                }
            }
            return result;
        }
        [a] if a == "--version" => {
            println!("oxmgr {}", env!("OXMGR_BUILD_VERSION"));
            return Ok(());
        }
        [a] if a == "--desktop-version" => {
            println!("OxMgr Desktop {}", env!("CARGO_PKG_VERSION"));
            return Ok(());
        }
        _ => {}
    }
    let cfg = prepare()?;
    match args {
        [] => return host::window(cfg, false),
        #[cfg(feature = "verification")]
        [cmd] if cmd == "--verify-window" => return host::window(cfg, true),
        _ => {}
    }
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    runtime.block_on(run_cli(cfg, args))
}

async fn run_cli(cfg: AppConfig, args: &[String]) -> Result<()> {
    let path = env::current_dir()?.join(FILE);
    match args {
        [cmd, op] if cmd == "daemon" && op == "run" => {
            tracing_subscriber::fmt()
                .with_writer(std::io::stderr)
                .with_ansi(false)
                .init();
            daemon::run_foreground(cfg).await?;
        }
        [cmd, op] if cmd == "daemon" && op == "stop" => {
            let exit = Operation::Exit {
                expected: vec![],
                stop: vec![],
            };
            call(&cfg, exit).await?;
        }
        [cmd] if cmd == "validate" => {
            println!("配置有效，共 {} 个服务", Config::read(&path)?.apps.len());
        }
        [cmd, opt] if cmd == "list" && opt == "--json" => {
            let response = send(&cfg, IpcRequest::List).await?;
            println!("{}", serde_json::to_string(&response.processes)?);
        }
        [cmd, name] if cmd == "status" => {
            let response = send(
                &cfg,
                IpcRequest::Status {
                    target: name.clone(),
                },
            )
            .await?;
            println!("{}", json!(response.process));
        }
        [cmd, name] if cmd == "logs" => {
            let response = send(
                &cfg,
                IpcRequest::Logs {
                    target: name.clone(),
                },
            )
            .await?;
            println!("{}", json!(response.logs));
        }
        [cmd, name, flags @ ..]
            if matches!(cmd.as_str(), "start" | "stop" | "restart")
                && (flags.is_empty() || (cmd != "stop" && flags == ["--allow-no-stop"])) =>
        {
            let revision = if cmd == "stop" {
                String::new()
            } else {
                Config::read(&path)?.revision()
            };
            let op = Operation::Action {
                revision,
                name: name.clone(),
                action: cmd.clone(),
                expected: None,
            };
            let result = call(&cfg, op).await?;
            if let Some(message) = result["readinessError"].as_str() {
                anyhow::bail!("{message}");
            }
            println!("{result}");
        }
        #[cfg(feature = "verification")]
        [cmd] if cmd == "--test-request" => {
            let op = serde_json::from_reader(std::io::stdin())?;
            println!("{}", call(&cfg, op).await?);
        }
        _ => anyhow::bail!(
            "可用命令为 validate、list --json、status/logs/start/stop/restart NAME、daemon run/stop"
        ),
    }
    Ok(())
}

pub use platform::decode_log;
pub use platform::error as show_error;
