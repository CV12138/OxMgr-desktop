use super::lifecycle::Unverified;
use super::platform::{self, Process};
use anyhow::{ensure, Context, Result};
use std::{
    env,
    io::{self, Read},
    mem::size_of,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    process::{self, Stdio},
};
use tokio::{io::AsyncWriteExt, process::Command};
use windows_sys::Win32::{
    Foundation::{HWND, INVALID_HANDLE_VALUE},
    System::{Console::*, Diagnostics::ToolHelp::*},
    UI::WindowsAndMessaging::*,
};

struct WindowSearch {
    pid: u32,
    visible: Vec<HWND>,
    hidden: Vec<HWND>,
}

unsafe extern "system" fn collect_window(window: HWND, data: isize) -> i32 {
    let search = &mut *(data as *mut WindowSearch);
    let mut pid = 0;
    if GetWindowThreadProcessId(window, &mut pid) != 0
        && pid == search.pid
        && GetWindow(window, GW_OWNER).is_null()
    {
        if IsWindowVisible(window) != 0 {
            search.visible.push(window);
        } else {
            search.hidden.push(window);
        }
    }
    1
}

fn close_windows(pid: u32, target: &Process, visible_only: bool) -> Result<bool> {
    let mut search = WindowSearch {
        pid,
        visible: vec![],
        hidden: vec![],
    };
    let data = &mut search as *mut WindowSearch as isize;
    if unsafe { EnumWindows(Some(collect_window), data) } == 0 {
        return Err(io::Error::last_os_error()).context("无法枚举程序窗口");
    }
    let windows = if !search.visible.is_empty() || visible_only {
        search.visible
    } else {
        search.hidden
    };
    let mut sent = false;
    for window in windows {
        if !target.running()? {
            return Ok(true);
        }
        let mut owner = 0;
        unsafe {
            if GetWindowThreadProcessId(window, &mut owner) != 0
                && owner == pid
                && PostMessageW(window, WM_CLOSE, 0, 0) != 0
            {
                sent = true;
            }
        }
    }
    Ok(sent)
}

pub async fn request(pid: u32, target: &Process) -> Result<bool> {
    if close_windows(pid, target, true)? {
        return Ok(false);
    }
    let mut child = Command::new(env::current_exe()?)
        .arg("--internal-console-request")
        .creation_flags(0x08000000)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .context("无法启动控制台通知助手")?;
    child
        .stdin
        .take()
        .context("无法连接控制台通知助手")?
        .write_all(&pid.to_le_bytes())
        .await?;
    let output = child.wait_with_output().await?;
    if output.status.success() {
        return Ok(true);
    }
    if output.status.code() != Some(1) {
        return Err(anyhow::anyhow!(
            "控制台核验未通过。{}",
            String::from_utf8_lossy(&output.stderr).trim()
        )
        .context(Unverified));
    }
    if close_windows(pid, target, false)? {
        return Ok(false);
    }
    anyhow::bail!(
        "无法发送通用关闭请求。{}。请配置原生停机或自定义停止命令",
        String::from_utf8_lossy(&output.stderr).trim()
    )
}

fn verify_parent(target: u32) -> Result<()> {
    let daemon = platform::verify_daemon()?;
    let snapshot = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) };
    ensure!(snapshot != INVALID_HANDLE_VALUE, "无法核验进程关系");
    let handle = unsafe { OwnedHandle::from_raw_handle(snapshot) };
    let mut entry = PROCESSENTRY32W {
        dwSize: size_of::<PROCESSENTRY32W>() as u32,
        ..Default::default()
    };
    let mut seen = 0;
    let mut ok = unsafe { Process32FirstW(handle.as_raw_handle(), &mut entry) };
    while ok != 0 {
        if entry.th32ProcessID == target || entry.th32ProcessID == process::id() {
            ensure!(entry.th32ParentProcessID == daemon, "进程不属于当前管理器");
            seen += 1;
        }
        ok = unsafe { Process32NextW(handle.as_raw_handle(), &mut entry) };
    }
    ensure!(seen == 2, "无法确认目标与通知助手的父进程");
    Ok(())
}

pub fn console_request() -> Result<()> {
    let mut bytes = [0; 4];
    io::stdin().read_exact(&mut bytes)?;
    let pid = u32::from_le_bytes(bytes);
    let target = Process::open(pid)
        .context(Unverified)?
        .context("目标进程已经退出")
        .context(Unverified)?;
    verify_parent(pid).context(Unverified)?;
    unsafe {
        FreeConsole();
        ensure!(AttachConsole(pid) != 0, "程序没有可用的控制台");
        ensure!(SetConsoleCtrlHandler(None, 1) != 0, "无法保护通知助手");
        let mut members = [0; 3];
        if GetConsoleProcessList(members.as_mut_ptr(), 3) != 2
            || !members.contains(&pid)
            || !members.contains(&process::id())
            || !target.running().context(Unverified)?
        {
            return Err(
                anyhow::anyhow!("控制台被共享或实例已退出，取消发送 Ctrl+C").context(Unverified)
            );
        }
        ensure!(
            GenerateConsoleCtrlEvent(CTRL_C_EVENT, 0) != 0,
            "发送 Ctrl+C 失败"
        );
    }
    Ok(())
}
