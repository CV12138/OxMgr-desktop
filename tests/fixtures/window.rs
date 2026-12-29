use anyhow::{ensure, Context, Result};
use std::{
    env, io,
    mem::size_of,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    path::{Path, PathBuf},
    ptr::{null, null_mut},
    thread,
    time::Duration,
};
use windows_sys::Win32::{
    Foundation::{HWND, LPARAM, WAIT_OBJECT_0, WAIT_TIMEOUT},
    System::{
        StationsAndDesktops::{CloseDesktop, CreateDesktopW, EnumDesktopWindows, HDESK},
        Threading::{
            CreateProcessW, GetExitCodeProcess, WaitForSingleObject, CREATE_NO_WINDOW,
            PROCESS_INFORMATION, STARTUPINFOW,
        },
    },
    UI::WindowsAndMessaging::{
        GetWindowTextW, GetWindowThreadProcessId, IsWindowVisible, PostThreadMessageW, WM_QUIT,
    },
};

#[allow(dead_code)]
#[path = "../../src/hash.rs"]
mod hash;
#[allow(dead_code)]
#[path = "../../src/desktop/platform.rs"]
mod platform;

struct Desktop(HDESK, Vec<u16>);

impl Drop for Desktop {
    fn drop(&mut self) {
        unsafe { CloseDesktop(self.0) };
    }
}

struct Window {
    process: OwnedHandle,
    pid: u32,
    thread: OwnedHandle,
    thread_id: u32,
}

impl Window {
    fn launch(desktop: &mut Desktop, dir: &Path, exe: &Path) -> Result<Self> {
        let startup = STARTUPINFOW {
            cb: size_of::<STARTUPINFOW>() as u32,
            lpDesktop: desktop.1.as_mut_ptr(),
            ..Default::default()
        };
        let mut info = PROCESS_INFORMATION::default();
        let ok = unsafe {
            CreateProcessW(
                platform::wide(exe.to_str().context("invalid executable path")?).as_ptr(),
                null_mut(),
                null(),
                null(),
                0,
                CREATE_NO_WINDOW,
                null(),
                platform::wide(dir.to_str().context("invalid directory")?).as_ptr(),
                &startup,
                &mut info,
            )
        };
        if ok == 0 {
            return Err(io::Error::last_os_error().into());
        }
        Ok(Self {
            process: unsafe { OwnedHandle::from_raw_handle(info.hProcess) },
            pid: info.dwProcessId,
            thread: unsafe { OwnedHandle::from_raw_handle(info.hThread) },
            thread_id: info.dwThreadId,
        })
    }

    fn exited(&self, ms: u32) -> Result<bool> {
        match unsafe { WaitForSingleObject(self.process.as_raw_handle(), ms) } {
            WAIT_OBJECT_0 => Ok(true),
            WAIT_TIMEOUT => Ok(false),
            _ => Err(io::Error::last_os_error().into()),
        }
    }
}

impl Drop for Window {
    fn drop(&mut self) {
        for _ in 0..6 {
            if !matches!(self.exited(0), Ok(false)) {
                return;
            }
            if unsafe { WaitForSingleObject(self.thread.as_raw_handle(), 0) } == WAIT_TIMEOUT {
                unsafe { PostThreadMessageW(self.thread_id, WM_QUIT, 0, 0) };
            }
            if !matches!(self.exited(1000), Ok(false)) {
                return;
            }
        }
        eprintln!("Window process {} still running", self.pid);
    }
}

struct Search {
    pid: u32,
    title: Option<String>,
}

unsafe extern "system" fn find_title(hwnd: HWND, data: LPARAM) -> i32 {
    let search = &mut *(data as *mut Search);
    let mut pid = 0;
    GetWindowThreadProcessId(hwnd, &mut pid);
    if pid == search.pid && IsWindowVisible(hwnd) != 0 {
        let mut text = [0u16; 512];
        let n = GetWindowTextW(hwnd, text.as_mut_ptr(), text.len() as i32);
        if n > 0 {
            let title = String::from_utf16_lossy(&text[..n as usize]);
            if title.starts_with("OxMgr Desktop") {
                search.title = Some(title);
                return 0;
            }
        }
    }
    1
}

fn main() -> Result<()> {
    let dir = PathBuf::from(env::args_os().nth(1).context("missing test directory")?);
    let lab = Path::new(env!("CARGO_MANIFEST_DIR"))
        .canonicalize()?
        .join(".lab");
    let name = dir
        .file_name()
        .and_then(|n| n.to_str())
        .context("invalid test path")?;
    let suffix = name
        .strip_prefix("窗口验收 ")
        .context("not a window test directory")?;
    ensure!(
        suffix.len() == 32
            && suffix.bytes().all(|b| b.is_ascii_hexdigit())
            && dir.canonicalize()? == lab.join(name),
        "expected isolated directory under .lab"
    );
    let exe = dir.join("OxMgrDesktop.exe");
    ensure!(
        exe.canonicalize()? == lab.join(name).join("OxMgrDesktop.exe")
            && !dir.join("state").try_exists()?
            && !dir.join("WebView2").try_exists()?,
        "expected a freshly unpacked candidate"
    );
    ensure!(
        platform::owner(47930)?.is_none() && platform::owner(47931)?.is_none(),
        "ports occupied"
    );
    let name = platform::wide(&format!("OxMgrCandidate-{}", std::process::id()));
    let desk = unsafe { CreateDesktopW(name.as_ptr(), null(), null(), 0, 0x1ff, null()) };
    if desk.is_null() {
        return Err(io::Error::last_os_error().into());
    }
    let mut desktop = Desktop(desk, name);
    let first = Window::launch(&mut desktop, &dir, &exe)?;
    let mut search = Search {
        pid: first.pid,
        title: None,
    };
    for _ in 0..80 {
        ensure!(!first.exited(0)?, "first window exited early");
        if dir.join("state/update-checked").is_file() && dir.join("WebView2/EBWebView").is_dir() {
            unsafe {
                EnumDesktopWindows(
                    desk,
                    Some(find_title),
                    (&mut search as *mut Search) as LPARAM,
                )
            };
            if search.title.is_some() {
                break;
            }
        }
        thread::sleep(Duration::from_millis(300));
    }
    println!(
        "{} PID {}",
        search.title.context("window not ready")?,
        first.pid
    );
    let pid = platform::owner(47930)?.context("missing daemon")?;
    let owner = platform::Process::open(pid)?.context("daemon exited")?;
    ensure!(
        owner.path()?.canonicalize()? == exe.canonicalize()?
            && platform::owner(47931)? == Some(pid),
        "unexpected daemon"
    );
    let duplicate = Window::launch(&mut desktop, &dir, &exe)?;
    ensure!(duplicate.exited(8000)?, "duplicate remained");
    let mut code = 0;
    ensure!(
        unsafe { GetExitCodeProcess(duplicate.process.as_raw_handle(), &mut code) } != 0
            && code == 0,
        "duplicate failed: {code}"
    );
    ensure!(
        !first.exited(0)?
            && owner.running()?
            && platform::owner(47930)? == Some(pid)
            && platform::owner(47931)? == Some(pid),
        "lost first instance"
    );
    println!("PASS no args, hidden desktop window, WebView2 data, update stamp, same-daemon duplicate launch");
    Ok(())
}
