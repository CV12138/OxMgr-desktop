use super::{lifecycle, platform::Process, redis::Redis};
use crate::process::{ManagedProcess, RestartPolicy, StartProcessSpec};
use anyhow::{ensure, Context, Result};
use std::{
    env, fs,
    path::{Path, PathBuf},
};

#[derive(Debug, PartialEq)]
enum Service {
    Generic,
    Redis,
}

pub fn use_kill_on_close(p: &ManagedProcess) -> bool {
    matches!(classify(&p.command), Ok(Service::Generic)) && !p.env.contains_key(lifecycle::STOP)
}

pub(super) fn generic(program: &str) -> Result<bool> {
    Ok(classify(program)? == Service::Generic)
}

fn classify(program: &str) -> Result<Service> {
    let base = Path::new(program)
        .file_name()
        .and_then(|p| p.to_str())
        .context("请填写程序路径")?
        .trim_end_matches([' ', '.'])
        .to_ascii_lowercase();
    Ok(match base.strip_suffix(".exe").unwrap_or(&base) {
        "redis-server" => Service::Redis,
        "mysqld" | "mysqld-nt" | "mariadbd" | "postgres" | "postmaster" | "pg_ctl" => {
            anyhow::bail!("数据库尚未接入安全停机，已取消操作")
        }
        "oxmgrdesktop" | "oxmgr" => anyhow::bail!("不允许将管理器登记为服务"),
        _ => Service::Generic,
    })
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
    ensure!(
        classify(full.to_str().context("无效程序路径")?)? == classify(program)?,
        "程序类型与路径不符"
    );
    ensure!(
        full != env::current_exe()?.canonicalize()?,
        "不能将管理器登记为服务"
    );
    Ok(full)
}

pub fn preflight(spec: &StartProcessSpec, current: Option<u32>) -> Result<()> {
    let words = shell_words::split(&spec.command)?;
    let (exe, args) = words.split_first().context("缺少程序")?;
    let kind = classify(exe)?;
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
            kind == Service::Generic && spec.restart_policy == RestartPolicy::Never,
            "自定义停机仅支持重启策略为 never 的普通服务"
        );
        lifecycle::helper(line)?;
    }
    if let Some(port) = lifecycle::port(&spec.env)? {
        ensure!(kind == Service::Generic, "专用服务使用自身的端口检查");
        lifecycle::available(port, current)?;
    }
    if kind == Service::Redis {
        ensure!(
            spec.restart_policy == RestartPolicy::Never,
            "Redis 重启策略必须为 never"
        );
        Redis::read(cwd, args)?.check_port(current)?;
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

fn redis(p: &ManagedProcess) -> Result<Redis> {
    Redis::read(p.cwd.as_deref().unwrap_or(Path::new(".")), &p.args)
}

pub fn before_spawn(p: &ManagedProcess) -> Result<PathBuf> {
    if let Some(port) = lifecycle::port(&p.env)? {
        lifecycle::available(port, None)?;
    }
    if classify(&p.command)? == Service::Redis {
        ensure!(
            p.restart_policy == RestartPolicy::Never,
            "Redis 重启策略必须为 never"
        );
        redis(p)?.check_port(None)?;
    }
    program_path(&p.command)
}

pub async fn ready(p: &ManagedProcess) -> Result<()> {
    if let Some(port) = lifecycle::port(&p.env)? {
        return lifecycle::ready(p.pid.context("服务未启动")?, port).await;
    }
    if classify(&p.command)? == Service::Redis {
        redis(p)?
            .connect(p.pid.context("Redis 未启动")?, false)
            .await
            .context("Redis 已尝试启动，但未能确认就绪，请检查日志和配置")?;
    }
    Ok(())
}

pub async fn stop(p: &ManagedProcess, pid: u32) -> Result<bool> {
    let Some(child) = Process::open(pid)? else {
        return Ok(true);
    };
    let actual = child.path()?;
    let kind = classify(&p.command)?;
    ensure!(
        classify(actual.to_str().context("无效进程路径")?)? == kind
            && actual.canonicalize()? == program_path(&p.command)?,
        "进程路径或类型已变化，取消停止"
    );
    match kind {
        Service::Generic => {
            if let Some(line) = p.env.get(lifecycle::STOP) {
                lifecycle::stop(p, &child, pid, line).await?;
                return Ok(true);
            }
            Ok(false)
        }
        Service::Redis => {
            redis(p)?.connect(pid, true).await?;
            Ok(true)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_databases_and_recognizes_redis() {
        for name in [
            "mysqld",
            "C:/db/MYSQLD.EXE",
            "postgres.exe",
            "pg_ctl",
            "postmaster.exe",
            "mariadbd.exe",
            "mysqld-nt.exe",
        ] {
            assert!(classify(name).is_err());
        }
        assert_eq!(classify("C:/srv/Redis-Server.EXE").unwrap(), Service::Redis);
        assert_eq!(classify("MinIO.exe").unwrap(), Service::Generic);
    }
}
