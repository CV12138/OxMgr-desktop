use super::{lifecycle, platform::Process};
use crate::process::{ManagedProcess, RestartPolicy, StartProcessSpec};
use anyhow::{ensure, Context, Result};
use std::{
    env, fs,
    path::{Path, PathBuf},
};

fn check_program(program: &str) -> Result<()> {
    let name = Path::new(program)
        .file_name()
        .and_then(|v| v.to_str())
        .context("请填写程序路径")?
        .trim_end_matches([' ', '.'])
        .to_ascii_lowercase();
    ensure!(
        !matches!(
            name.strip_suffix(".exe").unwrap_or(&name),
            "oxmgrdesktop" | "oxmgr"
        ),
        "不允许将管理器登记为服务"
    );
    Ok(())
}

pub(super) fn program_path(program: &str) -> Result<PathBuf> {
    let mut path = PathBuf::from(program);
    if path.extension().is_none() {
        path.set_extension("exe");
    }
    if path.components().count() == 1 && !path.is_file() {
        path = env::split_paths(&env::var_os("PATH").unwrap_or_default())
            .map(|dir| dir.join(&path))
            .find(|p| p.is_file())
            .context("找不到程序，请使用完整路径")?;
    }
    ensure!(path.is_file(), "找不到程序 {program}");
    let full = path.canonicalize()?;
    check_program(program)?;
    check_program(full.to_str().context("无效程序路径")?)?;
    ensure!(
        full != env::current_exe()?.canonicalize()?,
        "不能将管理器登记为服务"
    );
    Ok(full)
}

pub fn preflight(spec: &StartProcessSpec, current: Option<u32>) -> Result<()> {
    let words = shell_words::split(&spec.command)?;
    let exe = words.first().context("缺少程序")?;
    ensure!(
        !spec.cluster_mode
            && spec.schedule.is_none()
            && !spec.watch
            && spec.cron_restart.is_none()
            && !spec.wait_ready
            && spec.health_check.is_none()
            && spec.resource_limits.is_none()
            && spec.start_delay_secs == 0,
        "预览版仅支持按需启动的单进程服务，请移除自动调度、资源限制或健康检查"
    );
    ensure!(spec.stop_timeout_secs <= 60, "停止超时不能超过 60 秒");
    program_path(exe)?;
    let cwd = spec.cwd.as_deref().unwrap_or(Path::new("."));
    ensure!(cwd.is_dir(), "工作目录不存在");
    if let Some(line) = spec.env.get(lifecycle::STOP) {
        ensure!(
            spec.restart_policy == RestartPolicy::Never,
            "自定义停机仅支持重启策略为 never 的普通服务"
        );
        lifecycle::helper(line)?;
    }
    if let Some(port) = lifecycle::port(&spec.env)? {
        lifecycle::available(port, current)?;
    }
    for (k, v) in &spec.env {
        if (k.eq_ignore_ascii_case("TMP") || k.eq_ignore_ascii_case("TEMP"))
            && Path::new(v) == cwd.join("tmp")
        {
            fs::create_dir_all(v).context("创建独立临时目录失败")?;
        }
    }
    Ok(())
}

pub fn before_spawn(p: &ManagedProcess) -> Result<PathBuf> {
    if let Some(port) = lifecycle::port(&p.env)? {
        lifecycle::available(port, None)?;
    }
    program_path(&p.command)
}

pub async fn ready(p: &ManagedProcess) -> Result<()> {
    if let Some(port) = lifecycle::port(&p.env)? {
        return lifecycle::ready(p.pid.context("服务未启动")?, port).await;
    }
    Ok(())
}

pub async fn stop(p: &ManagedProcess, pid: u32, child: Option<&Process>) -> Result<()> {
    let child = child.context("缺少启动时的进程句柄，无法核对实例，已取消停止")?;
    if !child.running()? {
        ensure!(child.successful()?, "进程已异常退出，请核对日志");
        return Ok(());
    }
    ensure!(
        child.path()?.canonicalize()? == program_path(&p.command)?,
        "进程路径已变化，取消停止"
    );
    let line = p
        .env
        .get(lifecycle::STOP)
        .context("启动时未配置停止命令，请通过服务自身工具正常停机，再配置停止命令后启动")?;
    lifecycle::stop(p, child, pid, line).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn services_use_the_same_rules() {
        for exe in [
            "redis-server.exe",
            "mysqld.exe",
            "postgres.exe",
            "minio.exe",
            "tool",
        ] {
            assert!(check_program(exe).is_ok());
        }
        assert!(check_program("OxMgrDesktop.exe").is_err());
    }
}
