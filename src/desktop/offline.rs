use super::{config, platform::Process};
use crate::{
    process::{DesiredState, ProcessStatus},
    storage::PersistedState,
};
use anyhow::{ensure, Context, Result};
use std::{fs, path::Path};

pub fn prepare(path: &Path) -> Result<()> {
    if !path.try_exists()? {
        return Ok(());
    }
    let bytes = fs::read(path)?;
    let mut state: PersistedState = serde_json::from_slice(&bytes)
        .context("状态文件异常，已保留原文件，请检查 state/state.json")?;
    let mut changed = false;
    for proc in &mut state.processes {
        if let Some(pid) = proc.pid {
            ensure!(
                Process::open(pid)?.is_none(),
                "旧状态中的 PID {pid} 仍存活，已取消启动，请先核对进程归属"
            );
        }
        if proc.pid.is_some() || proc.desired_state == DesiredState::Running {
            proc.pid = None;
            proc.desired_state = DesiredState::Stopped;
            proc.status = ProcessStatus::Stopped;
            proc.next_run_at = None;
            changed = true;
        }
    }
    if changed {
        config::replace(&path.with_extension("json.before-recovery"), &bytes)?;
        config::replace(path, &serde_json::to_vec_pretty(&state)?)?;
    }
    Ok(())
}
