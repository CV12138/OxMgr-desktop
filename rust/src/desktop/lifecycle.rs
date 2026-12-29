use super::{
    adapter::program_path,
    platform::{owner, Process},
};
use anyhow::{ensure, Context, Result};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokio::{
    net::TcpStream,
    process::Command,
    time::{sleep, timeout, timeout_at, Instant},
};

use super::{
    generic,
    redis::{self, Redis},
};
use crate::process::ManagedProcess;
use serde::{Deserialize, Serialize};
use windows_sys::Win32::Foundation::STATUS_CONTROL_C_EXIT;

pub const FORCE: &str = "OXMGR_DESKTOP_INTERNAL_FORCE_V1";
pub const REDIS: &str = "OXMGR_DESKTOP_INTERNAL_REDIS_V1";

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Method {
    #[default]
    Generic,
    Custom,
    Redis,
}

impl Method {
    pub fn label(self) -> &'static str {
        match self {
            Self::Generic => "generic",
            Self::Custom => "custom",
            Self::Redis => "redis",
        }
    }

    pub fn resolve(method: Option<Self>, command: &str) -> Result<Self> {
        let has_command = !command.trim().is_empty();
        let selected = method.unwrap_or(if has_command {
            Self::Custom
        } else {
            Self::Generic
        });
        ensure!(
            selected != Self::Custom || has_command,
            "自定义停机需要填写停止命令"
        );
        ensure!(
            selected == Self::Custom || !has_command,
            "请移除与当前停机方式冲突的自定义停止命令"
        );
        Ok(selected)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Outcome {
    Normal,
    Interrupted,
    Forced,
}

impl Outcome {
    pub fn description(self) -> &'static str {
        match self {
            Self::Normal => "已正常停止",
            Self::Interrupted => "已通过 Ctrl+C 中断，未确认程序正常收尾",
            Self::Forced => "已强制结束进程，请核对数据完整性",
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct StopState {
    pub stop_method: Method,
    pub allow_force_kill: bool,
    pub last_stop_method: Option<Outcome>,
    pub last_stop_code: Option<i32>,
}

impl StopState {
    pub fn from_env(env: &HashMap<String, String>) -> Self {
        Self {
            stop_method: if env.contains_key(REDIS) {
                Method::Redis
            } else if env.contains_key(STOP) {
                Method::Custom
            } else {
                Method::Generic
            },
            allow_force_kill: env.get(FORCE).is_some_and(|v| v == "1"),
            ..Default::default()
        }
    }

    pub fn record(&mut self, result: Stopped) {
        self.last_stop_method = Some(result.method);
        self.last_stop_code = Some(result.code);
    }
}

pub struct Stopped {
    pub method: Outcome,
    pub code: i32,
}

pub const STOP: &str = "OXMGR_DESKTOP_INTERNAL_STOP_V1";
pub const PORT: &str = "OXMGR_DESKTOP_INTERNAL_PORT_V1";

pub fn reserved(key: &str) -> bool {
    [
        STOP,
        PORT,
        REDIS,
        FORCE,
        "OXMGR_SERVICE_PID",
        "OXMGR_SERVICE_PORT",
    ]
    .iter()
    .any(|name| key.eq_ignore_ascii_case(name))
}

pub fn port(env: &HashMap<String, String>) -> Result<Option<u16>> {
    env.get(PORT)
        .map(|v| {
            let n = v.parse::<u16>().context("无效的服务端口")?;
            ensure!(n > 0, "无效的服务端口");
            Ok(n)
        })
        .transpose()
}

pub fn available(port: u16, current: Option<u32>) -> Result<()> {
    if let Some(pid) = owner(port)? {
        ensure!(Some(pid) == current, "端口 {port} 已被 PID {pid} 占用");
    }
    Ok(())
}

pub async fn ready(pid: u32, port: u16) -> Result<()> {
    let service = Process::open(pid)?.context("进程已退出，请检查服务日志")?;
    timeout(Duration::from_secs(10), async {
        loop {
            ensure!(service.running()?, "进程已退出，请检查服务日志");
            if let Some(listener) = owner(port)? {
                ensure!(listener == pid, "端口 {port} 属于其他进程");
                if let Ok(socket) = TcpStream::connect(("127.0.0.1", port)).await {
                    ensure!(
                        service.running()? && owner(port)? == Some(pid),
                        "端口 {port} 的归属已变化"
                    );
                    drop(socket);
                    return Ok(());
                }
            }
            sleep(Duration::from_millis(100)).await;
        }
    })
    .await
    .with_context(|| format!("10 秒内未能确认本机端口 {port} 就绪，请检查进程和日志"))?
}

pub fn helper(line: &str) -> Result<(PathBuf, Vec<String>)> {
    let mut words = shell_words::split(line).context("停止命令的引号不匹配")?;
    ensure!(!words.is_empty(), "缺少停止程序");
    let program = words.remove(0);
    ensure!(
        Path::new(&program).components().count() > 1
            && program.to_ascii_lowercase().ends_with(".exe"),
        "停止程序需填写含目录的 EXE 路径，脚本请显式指定解释器"
    );
    let path = program_path(&program).context("找不到停止程序，请核对路径")?;
    Ok((path, words))
}

fn custom(process: &ManagedProcess, pid: u32, line: &str) -> Result<Command> {
    let (program, args) = helper(line)?;
    let target = port(&process.env)?;
    let port_value = target.map(|v| v.to_string());
    let pid_value = pid.to_string();
    let args = args.iter().map(|arg| {
        let arg = arg.replace("${OXMGR_SERVICE_PID}", &pid_value);
        match &port_value {
            Some(v) => arg.replace("${OXMGR_SERVICE_PORT}", v),
            None => arg,
        }
    });
    let mut command = Command::new(program);
    command
        .creation_flags(0x08000000)
        .args(args)
        .current_dir(process.cwd.as_deref().unwrap_or(Path::new(".")))
        .envs(process.env.iter().filter(|(k, _)| !reserved(k)))
        .env("OXMGR_SERVICE_PID", pid.to_string())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    command.env_remove("OXMGR_SERVICE_PORT");
    if let Some(port) = target {
        command.env("OXMGR_SERVICE_PORT", port.to_string());
    } else {
        ensure!(
            !line.contains("${OXMGR_SERVICE_PORT}"),
            "使用端口变量需先填写服务端口"
        );
    }
    Ok(command)
}

fn verify(p: &ManagedProcess, service: &Process, pid: u32, target: Option<u16>) -> Result<()> {
    ensure!(p.pid == Some(pid), "登记 PID 已变化");
    service.verify_pid(pid)?;
    ensure!(
        service.path()?.canonicalize()? == program_path(&p.command)?,
        "进程路径已变化，已取消停止"
    );
    if let Some(port) = target {
        ensure!(
            owner(port)? == Some(pid),
            "无法确认端口 {port} 仍属于 PID {pid}，已取消停止"
        );
    }
    ensure!(service.running()?, "原进程已退出");
    Ok(())
}

async fn wait_exit(service: &Process) -> Result<i32> {
    while service.running()? {
        sleep(Duration::from_millis(50)).await;
    }
    service.exit_code()
}

#[derive(Debug, thiserror::Error)]
#[error("无法确认停机目标，禁止强制结束")]
pub(super) struct Unverified;

pub async fn stop(p: &ManagedProcess, service: &Process, pid: u32) -> Result<Stopped> {
    service.verify_pid(pid)?;
    if !service.running()? {
        ensure!(service.exit_code()? == 0, "进程已异常退出，请核对日志");
        return Ok(Stopped {
            method: Outcome::Normal,
            code: 0,
        });
    }
    let seconds = p.stop_timeout_secs.clamp(1, 60);
    let deadline = Instant::now() + Duration::from_secs(seconds);
    let choice = StopState::from_env(&p.env);
    let redis = redis_config(&p.env, p.cwd.as_deref(), &p.args)?;
    let target = redis.as_ref().map(Redis::port).or(port(&p.env)?);
    verify(p, service, pid, target).context(Unverified)?;
    let prepared = match redis {
        Some(config) => Some(
            timeout_at(deadline, config.prepare_shutdown(pid))
                .await
                .context("Redis 身份核验超时，禁止强制结束")?
                .context(Unverified)?,
        ),
        None => None,
    };
    let mut checking_console = false;
    let graceful = timeout_at(deadline, async {
        let mut console = false;
        if let Some(instance) = prepared {
            if let Err(err) = instance.shutdown().await {
                if redis::is_identity_error(&err) {
                    return Err(err.context(Unverified));
                }
                return Err(err);
            }
        } else if let Some(line) = p.env.get(STOP) {
            let mut command = custom(p, pid, line)?;
            verify(p, service, pid, target).context(Unverified)?;
            let status = command.status().await.context("无法执行停止命令")?;
            if status.code() == Some(78) {
                return Err(anyhow::anyhow!("停止命令拒绝操作，返回 78").context(Unverified));
            }
            ensure!(status.success(), "停止命令返回 {status}");
        } else {
            checking_console = true;
            console = generic::request(pid, service).await?;
            checking_console = false;
        }
        let code = wait_exit(service).await?;
        let method = match code {
            0 => Outcome::Normal,
            STATUS_CONTROL_C_EXIT if console => Outcome::Interrupted,
            _ => anyhow::bail!("受管进程异常退出（退出码 {code}），请检查日志"),
        };
        Ok(Stopped { method, code })
    })
    .await
    .unwrap_or_else(|_| {
        let err = anyhow::anyhow!("等待停止超时（{seconds} 秒）");
        Err(if checking_console {
            err.context(Unverified)
        } else {
            err
        })
    });
    let failure = match graceful {
        Ok(result) => return Ok(result),
        Err(err) => err,
    };
    if failure.is::<Unverified>() || !service.running()? {
        return Err(failure);
    }
    ensure!(
        choice.allow_force_kill,
        "{failure:#}。未启用强制结束，已保留进程，请核对实例和停机方式"
    );
    verify(p, service, pid, target)
        .with_context(|| format!("{failure:#}。实例核验失败，禁止强制结束"))?;
    tracing::warn!(
        "{} PID {pid} 正常停机失败，执行已授权的强制结束。{failure:#}",
        p.name
    );
    service.force(pid)?;
    let code = timeout(Duration::from_secs(5), wait_exit(service))
        .await
        .context("已发送强制结束请求，但未确认进程退出，禁止启动替代进程")??;
    Ok(Stopped {
        method: Outcome::Forced,
        code,
    })
}

pub fn redis_config(
    env: &HashMap<String, String>,
    cwd: Option<&Path>,
    args: &[String],
) -> Result<Option<Redis>> {
    if !env.contains_key(REDIS) {
        return Ok(None);
    }
    let config = Redis::read(cwd.unwrap_or(Path::new(".")), args)?;
    if let Some(port) = port(env)? {
        ensure!(
            port == config.port(),
            "Redis 配置端口与登记的 TCP 端口不一致"
        );
    }
    Ok(Some(config))
}
