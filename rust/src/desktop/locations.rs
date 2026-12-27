use super::config::{Config, FILE};
use anyhow::{ensure, Context, Result};
use std::{
    env,
    path::{Component, Path, PathBuf, Prefix},
};

fn resolve(kind: &str, name: Option<&str>, root: &Path) -> Result<PathBuf> {
    let path = match kind {
        "config" => root.join(FILE),
        "logs" => root.join("state/logs"),
        "service" => {
            let name = name.context("缺少服务名")?;
            let file = Config::read(&root.join(FILE))?;
            let spec = file
                .specs
                .iter()
                .find(|s| s.name.as_deref() == Some(name))
                .context("请刷新服务配置")?;
            spec.cwd.clone().unwrap_or_else(|| root.to_owned())
        }
        _ => anyhow::bail!("未知的打开目标"),
    };
    ensure!(local_disk(&path), "只支持本地磁盘路径");
    let resolved = path
        .canonicalize()
        .context("目录或文件不存在，请先检查配置")?;
    ensure!(local_disk(&resolved), "不能打开网络路径");
    if kind == "config" {
        ensure!(
            resolved.is_file() && resolved.file_name() == Some(FILE.as_ref()),
            "配置文件路径不正确"
        );
    } else {
        ensure!(resolved.is_dir(), "无法定位目录");
    }
    Ok(resolved)
}

fn local_disk(path: &Path) -> bool {
    matches!(path.components().next(),Some(Component::Prefix(p)) if matches!(p.kind(),Prefix::Disk(_)|Prefix::VerbatimDisk(_)))
}

pub fn open(kind: &str, name: Option<&str>) -> Result<()> {
    let path = resolve(kind, name, &env::current_dir()?)?;
    #[cfg(feature = "verification")]
    {
        use std::io::Write;
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open("locations.log")?;
        writeln!(file, "{kind} {}", path.display())?;
    }
    #[cfg(not(feature = "verification"))]
    {
        use std::{os::windows::ffi::OsStrExt, ptr::null_mut};
        use windows_sys::Win32::UI::{Shell::ShellExecuteW, WindowsAndMessaging::SW_SHOWNORMAL};
        if kind == "config" {
            let system = env::var_os("SystemRoot").context("无法定位记事本")?;
            std::process::Command::new(PathBuf::from(system).join("System32/notepad.exe"))
                .arg(path)
                .spawn()
                .context("打开记事本失败")?;
        } else {
            let display = path.to_string_lossy();
            let local = Path::new(display.strip_prefix(r"\\?\").unwrap_or(&display));
            let target: Vec<u16> = local.as_os_str().encode_wide().chain(Some(0)).collect();
            let code = unsafe {
                ShellExecuteW(
                    null_mut(),
                    super::platform::wide("open").as_ptr(),
                    target.as_ptr(),
                    null_mut(),
                    null_mut(),
                    SW_SHOWNORMAL,
                )
            };
            ensure!((code as isize) > 32, "无法打开目录");
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn restrict_to_local_config_and_directories() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        std::fs::create_dir_all(root.join("state/logs"))?;
        std::fs::create_dir(root.join("中文目录"))?;
        std::fs::write(
            root.join(FILE),
            "version=1\n[[apps]]\nname='demo'\ncommand='ping.exe'\ncwd='中文目录'\n",
        )?;
        assert!(resolve("service", Some("demo"), root)?.ends_with("中文目录"));
        assert!(resolve("config", None, root)?.ends_with(FILE));
        assert!(resolve("logs", None, root)?.ends_with("state/logs"));
        assert!(resolve("service", Some("unknown"), root).is_err());
        assert!(resolve("cmd.exe", None, root).is_err());
        assert!(!local_disk(Path::new(r"\\host\share")));
        Ok(())
    }
}
