use super::{config, platform};
use anyhow::{ensure, Context, Result};
use semver::Version;
use serde_json::{json, Value};
use std::{
    fs,
    path::Path,
    sync::Mutex,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const API: &str = "https://api.github.com/repos/CV12138/OxMgr-desktop/releases/latest";
const PAGE: &str = "https://github.com/CV12138/OxMgr-desktop/releases/latest";
static CHECK: Mutex<()> = Mutex::new(());

fn compare(release: &Value, current: &str) -> Result<Value> {
    ensure!(
        release["draft"] == false && release["prerelease"] == false,
        "不是正式版"
    );
    let tag = release["tag_name"].as_str().context("缺少版本号")?;
    let version = Version::parse(tag.strip_prefix('v').unwrap_or(tag))?;
    ensure!(version.pre.is_empty(), "忽略预发行版");
    Ok(
        if version.cmp_precedence(&Version::parse(current)?).is_gt() {
            json!({"status":"available","version":format!("v{version}")})
        } else {
            json!({"status":"current"})
        },
    )
}

fn due(path: &Path, now: u64, manual: bool) -> Result<bool> {
    if !manual && path.try_exists()? {
        let last = fs::read_to_string(path)?
            .trim()
            .parse::<u64>()
            .unwrap_or_default();
        if now.saturating_sub(last) < 86400 {
            return Ok(false);
        }
    }
    config::replace(path, now.to_string().as_bytes())?;
    Ok(true)
}

fn query(manual: bool) -> Result<Value> {
    let Ok(_lock) = CHECK.try_lock() else {
        return Ok(json!({"status":"skipped"}));
    };
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    if !due(Path::new("state/update-checked"), now, manual)? {
        return Ok(json!({"status":"skipped"}));
    }
    if cfg!(feature = "verification") {
        return Ok(json!({"status":"unpublished"}));
    }
    latest(env!("CARGO_PKG_VERSION"))
}

fn latest(current: &str) -> Result<Value> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(8)))
        .max_redirects(0)
        .build()
        .into();
    let response = agent
        .get(API)
        .header("User-Agent", "OxMgr-Desktop")
        .header("Accept", "application/vnd.github+json")
        .call();
    release_status(response, current)
}

fn release_status(
    response: Result<ureq::http::Response<ureq::Body>, ureq::Error>,
    current: &str,
) -> Result<Value> {
    let mut response = match response {
        Err(ureq::Error::StatusCode(404)) => return Ok(json!({"status":"unpublished"})),
        result => result?,
    };
    ensure!(response.status() == 200, "无法获取版本");
    let text = response
        .body_mut()
        .with_config()
        .limit(524288)
        .read_to_string()?;
    compare(&serde_json::from_str(&text)?, current)
}

pub fn check(manual: bool) -> Value {
    query(manual).unwrap_or_else(|_| json!({"status":"unavailable"}))
}

pub fn open() -> bool {
    use std::ptr::null_mut;
    use windows_sys::Win32::UI::{Shell::ShellExecuteW, WindowsAndMessaging::SW_SHOWNORMAL};
    if cfg!(feature = "verification") {
        return false;
    }
    unsafe {
        ShellExecuteW(
            null_mut(),
            platform::wide("open").as_ptr(),
            platform::wide(PAGE).as_ptr(),
            null_mut(),
            null_mut(),
            SW_SHOWNORMAL,
        ) as isize
            > 32
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[ignore = "uses the public GitHub Releases API"]
    fn live_release_check() -> Result<()> {
        let result = latest("0.0.1")?;
        assert!(matches!(
            result["status"].as_str(),
            Some("available" | "current" | "unpublished")
        ));
        println!("Release check {result}");
        Ok(())
    }

    #[test]
    fn missing_release_is_distinct_from_a_request_failure() -> Result<()> {
        let check = |code| release_status(Err(ureq::Error::StatusCode(code)), "0.1.0");
        assert_eq!(check(404)?["status"], "unpublished");
        for status in [403, 429, 500] {
            assert!(check(status).is_err());
        }
        Ok(())
    }

    #[test]
    fn stable_only_and_semver() -> Result<()> {
        let mut data = json!({"draft":false,"prerelease":false,"tag_name":"v0.10.0"});
        assert_eq!(compare(&data, "0.9.9")?["status"], "available");
        assert_eq!(compare(&data, "0.10.0+rust.preview")?["status"], "current");
        data["draft"] = json!(true);
        assert!(compare(&data, "0.1.0").is_err());
        data["draft"] = json!(false);
        data["prerelease"] = json!(true);
        assert!(compare(&data, "0.1.0").is_err());
        data["prerelease"] = json!(false);
        for tag in ["v1.0.0-rc.1", "v1.0", "bad"] {
            data["tag_name"] = json!(tag);
            assert!(compare(&data, "0.1.0").is_err());
        }
        Ok(())
    }

    #[test]
    fn release_candidate_can_upgrade_to_the_matching_stable_release() -> Result<()> {
        let release = json!({"draft":false,"prerelease":false,"tag_name":"v0.2.0"});
        assert_eq!(compare(&release, "0.2.0-rc.1")?["status"], "available");
        assert_eq!(compare(&release, "0.2.0")?["status"], "current");
        Ok(())
    }

    #[test]
    fn clock_rollback_interval_and_manual() -> Result<()> {
        let d = tempfile::tempdir()?;
        let path = d.path().join("checked");
        assert!(due(&path, 200000, false)?);
        assert!(!due(&path, 190000, false)?);
        assert!(!due(&path, 286399, false)?);
        assert!(due(&path, 286400, false)?);
        assert!(due(&path, 286401, true)?);
        assert!(!due(&path, 286402, false)?);
        Ok(())
    }
}
