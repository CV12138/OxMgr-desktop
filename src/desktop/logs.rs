use super::config;
use crate::{logging::process_logs_for_mode, process::ManagedProcess};
use anyhow::{ensure, Context, Result};
use std::{fs, os::windows::fs::MetadataExt, path::Path};
use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT;

fn plain(path: &Path, dir: bool) -> Result<()> {
    let meta = fs::symlink_metadata(path)?;
    ensure!(
        meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
            && if dir { meta.is_dir() } else { meta.is_file() },
        "日志路径包含链接或类型异常"
    );
    Ok(())
}

pub fn clear(root: &Path, service: &ManagedProcess, all: &[ManagedProcess]) -> Result<usize> {
    config::valid_name(&service.name)?;
    let state = root.join("state");
    let dir = state.join("logs");
    plain(&state, true)?;
    plain(&dir, true)?;
    let expected = process_logs_for_mode(&dir, &service.name, service.unified_logs);
    ensure!(
        expected.stdout == service.stdout_log && expected.stderr == service.stderr_log,
        "仅允许清理管理器默认的日志文件"
    );
    let mut files = vec![];
    for path in [expected.stdout, expected.stderr] {
        ensure!(
            path.parent() == Some(&dir) && !service.name.eq_ignore_ascii_case("desktop-daemon"),
            "日志不在可清理范围"
        );
        if files.contains(&path) || !path.try_exists()? {
            continue;
        }
        plain(&path, false)?;
        let target = path.canonicalize()?;
        for other in all.iter().filter(|p| p.id != service.id) {
            for sibling in [&other.stdout_log, &other.stderr_log] {
                if sibling.try_exists()? {
                    ensure!(
                        sibling.canonicalize()? != target,
                        "日志与其他服务共用，已取消清理"
                    );
                }
            }
        }
        files.push(path);
    }
    for (index, file) in files.iter().enumerate() {
        config::replace(file, &[])
            .with_context(|| format!("已清理 {index} 个文件，后续写入失败，请检查日志目录"))?;
    }
    Ok(files.len())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_directory_instead_of_log() -> Result<()> {
        let dir = tempfile::tempdir()?;
        assert!(plain(dir.path(), false).is_err());
        let file = dir.path().join("service.log");
        fs::write(&file, "log")?;
        assert!(plain(&file, true).is_err());
        plain(&file, false)?;
        Ok(())
    }
}
