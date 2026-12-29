use anyhow::{ensure, Context, Result};
use std::{
    env,
    ffi::{OsStr, OsString},
    io,
    mem::size_of,
    os::windows::{
        ffi::{OsStrExt, OsStringExt},
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    path::PathBuf,
    ptr::{null, null_mut},
};
use windows_sys::Win32::{
    Foundation::{
        GetLastError, ERROR_ALREADY_EXISTS, ERROR_INSUFFICIENT_BUFFER, ERROR_INVALID_PARAMETER,
        WAIT_OBJECT_0, WAIT_TIMEOUT,
    },
    NetworkManagement::IpHelper::{
        GetExtendedTcpTable, MIB_TCPROW_OWNER_PID, MIB_TCP_STATE_ESTAB,
        TCP_TABLE_OWNER_PID_CONNECTIONS, TCP_TABLE_OWNER_PID_LISTENER,
    },
    Networking::WinSock::AF_INET,
    System::Threading::*,
    UI::WindowsAndMessaging::{MessageBoxW, MB_ICONERROR, MB_OK},
};

pub const CONTROL: u16 = if cfg!(feature = "verification") {
    49930
} else {
    47930
};
pub const PANEL: u16 = CONTROL + 1;

pub fn decode_log(bytes: &[u8]) -> String {
    use windows_sys::Win32::Globalization::{MultiByteToWideChar, CP_OEMCP};
    if let Ok(text) = std::str::from_utf8(bytes) {
        return text.to_owned();
    }
    let mut wide = vec![0u16; bytes.len()];
    let n = unsafe {
        MultiByteToWideChar(
            CP_OEMCP,
            0,
            bytes.as_ptr(),
            bytes.len() as i32,
            wide.as_mut_ptr(),
            wide.len() as i32,
        )
    };
    if n > 0 {
        String::from_utf16_lossy(&wide[..n as usize])
    } else {
        String::from_utf8_lossy(bytes).into_owned()
    }
}

pub fn isolate_stdio() {
    use windows_sys::Win32::{
        Foundation::{SetHandleInformation, HANDLE_FLAG_INHERIT},
        System::Console::{GetStdHandle, STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE},
    };
    for slot in [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE] {
        unsafe {
            SetHandleInformation(GetStdHandle(slot), HANDLE_FLAG_INHERIT, 0);
        }
    }
}

pub fn wide(text: &str) -> Vec<u16> {
    OsStr::new(text).encode_wide().chain(Some(0)).collect()
}

pub fn error(message: &str) {
    unsafe {
        MessageBoxW(
            null_mut(),
            wide(message).as_ptr(),
            wide("OxMgr Desktop").as_ptr(),
            MB_OK | MB_ICONERROR,
        );
    }
}

pub fn window_event() -> Result<Option<OwnedHandle>> {
    let file = env::current_exe()?.to_string_lossy().to_lowercase();
    let name = wide(&format!(
        r"Local\OxMgrDesktop-{}",
        crate::hash::sha256_hex(file.as_bytes())
    ));
    unsafe {
        let event = CreateEventW(null(), 0, 0, name.as_ptr());
        let err = GetLastError();
        ensure!(!event.is_null(), "无法建立窗口事件 ({err})");
        let handle = OwnedHandle::from_raw_handle(event);
        if err == ERROR_ALREADY_EXISTS {
            ensure!(SetEvent(event) != 0, "无法激活已有窗口");
            return Ok(None);
        }
        Ok(Some(handle))
    }
}

pub fn wait_window(handle: &OwnedHandle) -> bool {
    unsafe { WaitForSingleObject(handle.as_raw_handle(), INFINITE) == WAIT_OBJECT_0 }
}

pub fn owner(port: u16) -> Result<Option<u32>> {
    tcp_owner(port, None)
}

pub fn connection_owner(port: u16, client_port: u16) -> Result<Option<u32>> {
    tcp_owner(port, Some(client_port))
}

fn tcp_owner(port: u16, client_port: Option<u16>) -> Result<Option<u32>> {
    let class = if client_port.is_some() {
        TCP_TABLE_OWNER_PID_CONNECTIONS
    } else {
        TCP_TABLE_OWNER_PID_LISTENER
    };
    let mut len = 0;
    let mut table = Vec::<u32>::new();
    for _ in 0..5 {
        let addr = if table.is_empty() {
            null_mut()
        } else {
            table.as_mut_ptr().cast()
        };
        let code = unsafe { GetExtendedTcpTable(addr, &mut len, 0, AF_INET.into(), class, 0) };
        if code == ERROR_INSUFFICIENT_BUFFER {
            table.resize((len as usize).div_ceil(4), 0);
            continue;
        }
        ensure!(
            code == 0 && !table.is_empty(),
            "无法读取本地监听端口 ({code})"
        );
        let n = table[0] as usize;
        ensure!(
            n <= (table.len() - 1) * 4 / size_of::<MIB_TCPROW_OWNER_PID>(),
            "端口表不完整"
        );
        let rows = unsafe {
            std::slice::from_raw_parts(table[1..].as_ptr().cast::<MIB_TCPROW_OWNER_PID>(), n)
        };
        let mut found = None;
        for row in rows {
            if let Some(remote) = client_port {
                if row.dwState != MIB_TCP_STATE_ESTAB as u32
                    || row.dwLocalAddr != 0x0100007f
                    || row.dwRemoteAddr != 0x0100007f
                    || u16::from_be(row.dwRemotePort as u16) != remote
                {
                    continue;
                }
            }
            if matches!(row.dwLocalAddr, 0 | 0x0100007f)
                && u16::from_be(row.dwLocalPort as u16) == port
            {
                ensure!(
                    found.is_none_or(|p| p == row.dwOwningPid),
                    "端口 {port} 存在多个监听进程"
                );
                found = Some(row.dwOwningPid);
            }
        }
        return Ok(found);
    }
    anyhow::bail!("无法确认端口 {port} 的归属")
}

pub struct Process(OwnedHandle);

impl Process {
    pub fn duplicate(&self) -> Result<Self> {
        Ok(Self(self.0.try_clone()?))
    }

    pub fn capture(child: &tokio::process::Child) -> Result<Self> {
        use std::os::windows::io::BorrowedHandle;
        let raw = child.raw_handle().context("进程句柄不可用")?;
        let borrowed = unsafe { BorrowedHandle::borrow_raw(raw) };
        Ok(Self(borrowed.try_clone_to_owned()?))
    }

    pub fn open(pid: u32) -> Result<Option<Self>> {
        let raw = unsafe {
            OpenProcess(
                PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_SYNCHRONIZE,
                0,
                pid,
            )
        };
        if raw.is_null() {
            let err = io::Error::last_os_error();
            if err.raw_os_error() == Some(ERROR_INVALID_PARAMETER as i32) {
                return Ok(None);
            }
            return Err(err).with_context(|| format!("无法确认 PID {pid} 的归属"));
        }
        let child = Self(unsafe { OwnedHandle::from_raw_handle(raw) });
        Ok(child.running()?.then_some(child))
    }

    pub fn running(&self) -> Result<bool> {
        match unsafe { WaitForSingleObject(self.0.as_raw_handle(), 0) } {
            WAIT_OBJECT_0 => Ok(false),
            WAIT_TIMEOUT => Ok(true),
            _ => Err(io::Error::last_os_error().into()),
        }
    }

    pub fn verify_pid(&self, pid: u32) -> Result<()> {
        ensure!(
            pid != 0 && unsafe { GetProcessId(self.0.as_raw_handle()) } == pid,
            "进程句柄与 PID 不匹配，已取消停止"
        );
        Ok(())
    }

    pub fn force(&self, pid: u32) -> Result<()> {
        self.verify_pid(pid)?;
        ensure!(self.running()?, "进程已退出，已取消强制结束");
        if unsafe { TerminateProcess(self.0.as_raw_handle(), 1) } == 0 {
            return Err(io::Error::last_os_error()).context("Windows 拒绝强制结束受管进程");
        }
        Ok(())
    }

    pub fn exit_code(&self) -> Result<i32> {
        let mut code = 0;
        ensure!(
            unsafe { GetExitCodeProcess(self.0.as_raw_handle(), &mut code) } != 0,
            "无法确认退出状态"
        );
        Ok(code as i32)
    }

    pub fn path(&self) -> Result<PathBuf> {
        let mut buf = vec![0u16; 32768];
        let mut len = buf.len() as u32;
        ensure!(
            unsafe {
                QueryFullProcessImageNameW(self.0.as_raw_handle(), 0, buf.as_mut_ptr(), &mut len)
            } != 0,
            "无法确认进程路径"
        );
        Ok(PathBuf::from(OsString::from_wide(&buf[..len as usize])))
    }
}

pub fn verify_daemon() -> Result<u32> {
    let pid = owner(CONTROL)?.context("管理器尚未启动")?;
    ensure!(
        owner(PANEL)? == Some(pid),
        "端口 {CONTROL} 和 {PANEL} 不属于同一管理器"
    );
    let guard = Process::open(pid)?.context("管理器已退出")?;
    ensure!(
        guard.path()?.canonicalize()? == env::current_exe()?.canonicalize()?,
        "端口 {CONTROL} 和 {PANEL} 正被其他程序或另一份 OxMgr 使用，请先从原目录安全退出管理器"
    );
    Ok(pid)
}

#[cfg(test)]
mod tests {
    use super::Process;

    #[test]
    fn wrong_pid_never_authorizes_a_handle() {
        let pid = std::process::id();
        let handle = Process::open(pid).unwrap().unwrap();
        assert!(handle.verify_pid(pid).is_ok());
        assert!(handle.verify_pid(0).is_err());
        assert!(handle
            .force(pid + 1)
            .unwrap_err()
            .to_string()
            .contains("不匹配"));
        assert!(handle.running().unwrap());
    }
}
