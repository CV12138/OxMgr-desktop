use std::collections::HashMap;
use std::path::PathBuf;

pub(crate) fn system_program(name: &str) -> String {
    PathBuf::from(std::env::var_os("SystemRoot").expect("Windows system root"))
        .join("System32")
        .join(name)
        .to_str()
        .unwrap()
        .replace('\\', "/")
}

pub(crate) fn service(millis: u32) -> (String, Vec<String>) {
    (
        system_program("WindowsPowerShell/v1.0/powershell.exe"),
        vec![
            "-NoProfile".into(),
            "-NonInteractive".into(),
            "-Command".into(),
            format!("Start-Sleep -Milliseconds {millis}"),
        ],
    )
}

pub(crate) fn command() -> String {
    let (exe, args) = service(700);
    shell_words::join(std::iter::once(exe).chain(args))
}

pub(crate) fn stop_env() -> HashMap<String, String> {
    // A successful helper cannot finish a stop until the timed child exits.
    let helper = format!("'{}' /D /C exit 0", system_program("cmd.exe"));
    HashMap::from([(super::lifecycle::STOP.to_string(), helper)])
}
