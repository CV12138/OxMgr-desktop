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
    time::{sleep, timeout},
};

use crate::process::ManagedProcess;

pub const STOP: &str = "OXMGR_DESKTOP_INTERNAL_STOP_V1";
pub const PORT: &str = "OXMGR_DESKTOP_INTERNAL_PORT_V1";

pub fn reserved(key: &str) -> bool {
    [STOP, PORT, "OXMGR_SERVICE_PID", "OXMGR_SERVICE_PORT"]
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

pub async fn stop(process: &ManagedProcess, service: &Process, pid: u32, line: &str) -> Result<()> {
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
    let seconds = process.stop_timeout_secs.clamp(1, 60);
    timeout(Duration::from_secs(seconds), async {
        if service.running()? {
            if let Some(port) = target {
                ensure!(
                    owner(port)? == Some(pid) && service.running()?,
                    "无法确认端口 {port} 仍属于 PID {pid}，已取消停止"
                );
            }
            let status = command.status().await.context("无法执行停止命令")?;
            ensure!(status.success(), "停止命令返回 {status}，未强制结束服务");
        }
        while service.running()? {
            sleep(Duration::from_millis(100)).await;
        }
        ensure!(service.successful()?, "服务退出码异常，请检查日志");
        Ok(())
    })
    .await
    .with_context(|| format!("等待停止超时（{seconds} 秒），未强制结束服务，请核对进程和日志"))?
}
