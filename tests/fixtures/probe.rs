use std::{
    env, fs,
    io::Write,
    net::TcpListener,
    path::Path,
    process,
    thread::sleep,
    time::{Duration, Instant},
};

use std::sync::atomic::{AtomicU32, Ordering};

#[link(name = "kernel32")]
extern "system" {
    fn FreeConsole() -> i32;
    fn SetConsoleCtrlHandler(handler: Option<extern "system" fn(u32) -> i32>, add: i32) -> i32;
}

#[repr(C)]
#[derive(Default)]
struct Message {
    hwnd: isize,
    code: u32,
    wparam: usize,
    lparam: isize,
    time: u32,
    point: [i32; 2],
    private: u32,
}

#[link(name = "user32")]
extern "system" {
    fn CreateWindowExW(
        style: u32,
        class: *const u16,
        title: *const u16,
        base: u32,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        parent: isize,
        menu: isize,
        instance: isize,
        param: *const u8,
    ) -> isize;
    fn PeekMessageW(msg: *mut Message, hwnd: isize, min: u32, max: u32, remove: u32) -> i32;
    fn DispatchMessageW(msg: *const Message) -> isize;
}

static SIGNAL: AtomicU32 = AtomicU32::new(u32::MAX);

extern "system" fn handler(kind: u32) -> i32 {
    SIGNAL.store(kind, Ordering::Relaxed);
    1
}

fn record(text: &str) {
    let mut file = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open("events.txt")
        .unwrap();
    writeln!(file, "{text}").unwrap();
}

fn option(name: &str) -> String {
    fs::read_to_string(name)
        .unwrap_or_default()
        .trim()
        .to_owned()
}

fn main() {
    let mut args = env::args().skip(1);
    let mode = args.next().unwrap_or_default();
    let pid = process::id();
    let target = env::var("OXMGR_SERVICE_PID").unwrap_or_default();
    let delay = |ms| sleep(Duration::from_millis(ms));
    match mode.as_str() {
        "stop" => {
            assert!(!target.is_empty());
            if let Some(id) = args.next() {
                assert_eq!(id, target);
            }
            record(&format!("stop {target}"));
            match option("stop.mode").as_str() {
                "error" => process::exit(7),
                "veto" => process::exit(78),
                "timeout" => delay(20000),
                "pretend" => return,
                "release" => fs::write(format!("{target}.release"), "").unwrap(),
                _ => fs::write(format!("{target}.stop"), "").unwrap(),
            }
        }
        "check" => {
            assert!(!target.is_empty());
            record(&format!("check {target}"));
            match option("health.mode").as_str() {
                "error" => process::exit(5),
                "timeout" => delay(10000),
                _ => {}
            }
        }
        "job" => {
            record(&format!("begin {pid}"));
            println!("job {pid}");
            delay(args.next().unwrap().parse().unwrap());
            record(&format!("end {pid}"));
            if option("job.mode") == "error" {
                process::exit(6);
            }
        }
        _ => {
            assert!(env::var_os("OXMGR_DESKTOP_INTERNAL_STOP_V1").is_none());
            assert!(env::var_os("OXMGR_DESKTOP_INTERNAL_FORCE_V1").is_none());
            let window = mode == "window";
            if window {
                let class = "STATIC\0".encode_utf16().collect::<Vec<_>>();
                unsafe {
                    FreeConsole();
                    assert_ne!(
                        CreateWindowExW(
                            0,
                            class.as_ptr(),
                            class.as_ptr(),
                            0,
                            0,
                            0,
                            25,
                            25,
                            0,
                            0,
                            0,
                            std::ptr::null()
                        ),
                        0
                    );
                }
            } else if mode == "detached" {
                unsafe {
                    FreeConsole();
                }
            } else if mode != "default" {
                unsafe {
                    assert_ne!(SetConsoleCtrlHandler(None, 0), 0);
                    assert_ne!(SetConsoleCtrlHandler(Some(handler), 1), 0);
                }
            }
            let mut shared = if mode == "shared" {
                let child = process::Command::new(env::current_exe().unwrap())
                    .arg("serve")
                    .spawn()
                    .unwrap();
                fs::write("shared.pid", child.id().to_string()).unwrap();
                Some(child)
            } else {
                None
            };
            let mut listener = args
                .next()
                .map(|port| TcpListener::bind(format!("127.0.0.1:{port}")).unwrap());
            let end = Instant::now() + Duration::from_secs(180);
            record(&format!("start {pid}"));
            println!(
                "unique-stdout 127.0.0.1 {}",
                env::var("GREETING").unwrap_or_default()
            );
            eprintln!("unique-stderr");
            while Instant::now() < end {
                if window {
                    let mut message = Message::default();
                    let mut close = false;
                    unsafe {
                        while PeekMessageW(&mut message, 0, 0, 0, 1) != 0 {
                            if message.code == 0x10 {
                                record(&format!("wm-close {pid}"));
                                close = true;
                                break;
                            }
                            DispatchMessageW(&message);
                        }
                    }
                    if close {
                        break;
                    }
                }
                if SIGNAL.swap(u32::MAX, Ordering::Relaxed) == 0 {
                    record(&format!("ctrl-c {pid}"));
                    if mode != "ignore" {
                        break;
                    }
                }
                if Path::new(&format!("{pid}.fail")).exists() {
                    process::exit(5);
                }
                if Path::new(&format!("{pid}.stop")).exists() {
                    break;
                }
                if Path::new(&format!("{pid}.release")).exists() {
                    listener.take();
                }
                delay(40);
            }
            if let Some(child) = &mut shared {
                fs::write(format!("{}.stop", child.id()), "").unwrap();
                child.wait().unwrap();
            }
            delay(300);
            record(&format!("exit {pid}"));
        }
    }
}
