use std::{
    env, fs,
    io::Write,
    net::TcpListener,
    path::Path,
    process,
    thread::sleep,
    time::{Duration, Instant},
};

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
            delay(300);
            record(&format!("exit {pid}"));
        }
    }
}
