use std::process::Stdio;
use std::time::Duration;

use anyhow::{Context, Result};
use tokio::process::Command;

use super::spawn::parse_command_line;
use crate::process::{HealthCheck, ManagedProcess};

pub(super) async fn execute_health_check(
    process: &ManagedProcess,
    check: &HealthCheck,
) -> Result<()> {
    let (command, args) = parse_command_line(&check.command)?;

    let program = crate::desktop::adapter::program_path(&command).context("健康检查程序不可用")?;
    let mut child = Command::new(program);
    child.creation_flags(0x08000000).kill_on_drop(true);
    child.env_remove("OXMGR_SERVICE_PORT");
    if let Some(port) = crate::desktop::lifecycle::port(&process.env)? {
        child.env("OXMGR_SERVICE_PORT", port.to_string());
    }
    let mut child = child
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .current_dir(process.cwd.as_ref().unwrap_or(&std::env::current_dir()?))
        .envs(
            process
                .env
                .iter()
                .filter(|(k, _)| !crate::desktop::lifecycle::reserved(k)),
        )
        .env(
            "OXMGR_SERVICE_PID",
            process.pid.context("服务未运行")?.to_string(),
        )
        .spawn()
        .context("健康检查命令启动失败")?;

    match tokio::time::timeout(Duration::from_secs(check.timeout_secs.max(1)), child.wait()).await {
        Ok(wait_result) => {
            let status = wait_result.context("等待健康检查失败")?;
            if status.success() {
                Ok(())
            } else {
                anyhow::bail!("健康检查返回 {:?}", status.code())
            }
        }
        Err(_) => {
            let _ = child.kill().await;
            anyhow::bail!("健康检查超时（{} 秒）", check.timeout_secs)
        }
    }
}
