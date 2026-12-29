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

fn powershell(script: &str) -> (String, Vec<String>) {
    let script = script.replace("__RUN__", &std::process::id().to_string());
    (
        system_program("WindowsPowerShell/v1.0/powershell.exe"),
        vec![
            "-NoProfile".into(),
            "-NonInteractive".into(),
            "-Command".into(),
            script,
        ],
    )
}

pub(crate) fn service() -> (String, Vec<String>) {
    powershell(
        r#"
        $ErrorActionPreference = 'Stop'
        $name = 'Local\OxMgrUnit-__RUN__-' + $PID
        $signal = [Threading.EventWaitHandle]::new($false, 'ManualReset', $name)
        try {
            if (!$signal.WaitOne(30000)) {exit 2}
        } finally {
            $signal.Dispose()
        }
    "#,
    )
}

pub(crate) fn command() -> String {
    let (exe, args) = service();
    shell_words::join(std::iter::once(exe).chain(args))
}

pub(crate) fn stop_env() -> HashMap<String, String> {
    let (exe, args) = powershell(
        r#"
        $ErrorActionPreference = 'Stop'
        $name = 'Local\OxMgrUnit-__RUN__-' + [int]$env:OXMGR_SERVICE_PID
        for ($i = 0; $i -lt 100; $i++) {
            $signal = $null
            if ([Threading.EventWaitHandle]::TryOpenExisting($name, [ref]$signal)) {
                try {
                    if ($signal.Set()) {exit 0}
                } finally {
                    $signal.Dispose()
                }
            }
            Start-Sleep -Milliseconds 40
        }
        exit 78
    "#,
    );
    let helper = shell_words::join(std::iter::once(exe).chain(args));
    HashMap::from([(super::lifecycle::STOP.to_string(), helper)])
}
