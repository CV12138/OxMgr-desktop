use super::{lifecycle, platform::Process};
use crate::process::{ManagedProcess, StartProcessSpec};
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

pub(crate) fn program_path(program: &str) -> Result<PathBuf> {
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
            && !spec.watch
            && !spec.wait_ready
            && spec.resource_limits.is_none()
            && spec.start_delay_secs == 0,
        "暂不支持集群、文件监控、等待就绪、延时启动和资源限制"
    );
    ensure!(spec.stop_timeout_secs <= 60, "停止超时不能超过 60 秒");
    program_path(exe)?;
    let cwd = spec.cwd.as_deref().unwrap_or(Path::new("."));
    ensure!(cwd.is_dir(), "工作目录不存在");
    if let Some(check) = &spec.health_check {
        let tokens = shell_words::split(&check.command).context("健康检查命令格式错误")?;
        program_path(tokens.first().context("缺少健康检查程序")?).context("找不到健康检查程序")?;
    }
    if let Some(redis) = lifecycle::redis_config(&spec.env, spec.cwd.as_deref(), &words[1..])? {
        redis.check_port(current)?;
    }
    if let Some(line) = spec.env.get(lifecycle::STOP) {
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
    if let Some(redis) = lifecycle::redis_config(&p.env, p.cwd.as_deref(), &p.args)? {
        redis.check_port(None)?;
    }
    if let Some(port) = lifecycle::port(&p.env)? {
        lifecycle::available(port, None)?;
    }
    program_path(&p.command)
}

pub async fn ready(p: &ManagedProcess) -> Result<()> {
    if p.is_job() {
        return Ok(());
    }
    if let Some(redis) = lifecycle::redis_config(&p.env, p.cwd.as_deref(), &p.args)? {
        return redis.connect(p.pid.context("服务未启动")?, false).await;
    }
    if let Some(port) = lifecycle::port(&p.env)? {
        return lifecycle::ready(p.pid.context("服务未启动")?, port).await;
    }
    Ok(())
}

pub async fn stop(
    p: &ManagedProcess,
    pid: u32,
    child: Option<&Process>,
) -> Result<lifecycle::Stopped> {
    let child = child.context("缺少启动时的进程句柄，无法核对实例，已取消停止")?;
    let result = lifecycle::stop(p, child, pid).await?;
    tracing::info!(
        "{} PID {pid} {}，退出码 {}",
        p.name,
        result.method.description(),
        result.code
    );
    Ok(result)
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
