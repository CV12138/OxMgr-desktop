#Requires -Version 7.2
param([Parameter(Mandatory)][string]$TestRedis)
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Windows required' }
$source = Get-Item -LiteralPath $TestRedis
if ($source.Name -ine 'redis-server.exe' -or $source.VersionInfo.FileVersion -ne '5.0.14.1') {
    throw 'Provide the trusted redis-server.exe 5.0.14.1'
}
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$work = New-Item -ItemType Directory -Path "$root\.lab\win-stop-$([guid]::NewGuid().ToString('N'))"
Write-Output "Isolation $work"
$port = 39784
$taskkill = Join-Path ([Environment]::SystemDirectory) 'taskkill.exe'
$probe = "$work\stop-probe.exe"
$redis = "$work\redis-server.exe"
Copy-Item -LiteralPath $source.FullName -Destination $redis

@'
use std::{
    env, fs,
    sync::atomic::{AtomicU32, Ordering},
    thread::sleep,
    time::{Duration, Instant},
};

#[link(name = "kernel32")]
extern "system" {
    fn FreeConsole() -> i32;
    fn AttachConsole(pid: u32) -> i32;
    fn GetConsoleProcessList(pids: *mut u32, size: u32) -> u32;
    fn GenerateConsoleCtrlEvent(kind: u32, group: u32) -> i32;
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

fn main() {
    let mode = env::args().nth(1).unwrap();
    let me = std::process::id();
    if mode == "launcher" {
        let mut child = std::process::Command::new(env::args().nth(2).unwrap())
            .args(env::args().skip(3))
            .stdin(std::process::Stdio::null())
            .spawn()
            .unwrap();
        unsafe {
            assert_ne!(FreeConsole(), 0);
        }
        fs::write(format!("{me}.pid"), child.id().to_string()).unwrap();
        let code = child.wait().unwrap().code().unwrap();
        fs::write(format!("{me}.exit"), code.to_string()).unwrap();
        return;
    }
    if mode == "notify" {
        let target: u32 = env::args().nth(2).unwrap().parse().unwrap();
        let marker = fs::read_to_string(format!("{target}.ready")).unwrap();
        assert!(matches!(marker.as_str(), "default" | "handled"));
        unsafe {
            FreeConsole();
            assert_ne!(AttachConsole(target), 0);
            assert_ne!(SetConsoleCtrlHandler(None, 1), 0);
            let mut ids = [0u32; 2];
            assert_eq!(GetConsoleProcessList(ids.as_mut_ptr(), 2), 2);
            assert!(ids.contains(&me) && ids.contains(&target));
            assert_ne!(GenerateConsoleCtrlEvent(0, 0), 0);
            sleep(Duration::from_millis(300));
            FreeConsole();
        }
        return;
    }

    let window = mode == "window" || mode == "refuse";
    if window {
        let class = "STATIC\0".encode_utf16().collect::<Vec<_>>();
        unsafe {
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
    } else if mode == "handled" {
        unsafe {
            assert_ne!(SetConsoleCtrlHandler(Some(handler), 1), 0);
        }
    }
    let started = Instant::now();
    fs::write(format!("{me}.ready"), &mode).unwrap();
    loop {
        if window {
            let mut msg = Message::default();
            unsafe {
                while PeekMessageW(&mut msg, 0, 0, 0, 1) != 0 {
                    if msg.code == 0x10 {
                        fs::write(format!("{me}.result"), "WM_CLOSE").unwrap();
                        if mode == "refuse" {
                            continue;
                        }
                        return;
                    }
                    DispatchMessageW(&msg);
                }
            }
        }
        let signal = SIGNAL.load(Ordering::Relaxed);
        if signal != u32::MAX {
            fs::write(format!("{me}.result"), format!("Console event {signal}")).unwrap();
            return;
        }
        if started.elapsed() > Duration::from_secs(45)
            || std::path::Path::new(&format!("{me}.stop")).exists()
        {
            if mode != "refuse" {
                fs::write(format!("{me}.result"), "normal self-exit").unwrap();
            }
            return;
        }
        sleep(Duration::from_millis(20));
    }
}
'@ | Set-Content -LiteralPath "$work\probe.rs" -Encoding utf8NoBOM
& rustc --edition 2021 "$work\probe.rs" -o $probe
if ($LASTEXITCODE) { throw 'Failed to compile the isolated probe' }

function Start-EvidenceProcess([string]$Executable,[string[]]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new($Executable)
    $info.WorkingDirectory = $work.FullName
    $info.CreateNoWindow = $true
    $info.WindowStyle = 'Hidden'
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment['TMP'] = $work.FullName
    $info.Environment['TEMP'] = $work.FullName
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    $child = [Diagnostics.Process]::Start($info)
    $null = $child.Handle
    $child.StandardInput.Close()
    return $child
}

function Assert-EvidenceProcess([Diagnostics.Process]$Target,[string]$Expected) {
    if ($Expected -notin $probe,$redis -or $Target.HasExited -or $Target.Path -ne $Expected) {
        throw 'Unexpected process identity'
    }
    $record = Get-CimInstance Win32_Process -Filter "ProcessId=$($Target.Id)"
    if ($launcher.HasExited -or $record.ParentProcessId -ne $launcher.Id -or $record.ExecutablePath -ne $Expected) {
        throw 'Target is not the trusted launcher child'
    }
    $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($Target.Id)")
    if ($children.Count -or $Target.HasExited) {throw "Refusing to target a tree with $($children.Count) children or an exited process"}
}

function Start-PrivateTarget([string]$Executable,[string]$Argument) {
    $script:launcher = Start-EvidenceProcess $probe @('launcher',$Executable,$Argument)
    $file = "$work\$($launcher.Id).pid"
    for ($i=0; $i -lt 100 -and !$launcher.HasExited; $i++) {
        if ((Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).Length -gt 0) {break}
        Start-Sleep -Milliseconds 50
    }
    $child = Get-Process -Id ([int](Get-Content -LiteralPath $file -Raw))
    $null = $child.Handle
    if ($child.Path -ne $Executable -or $launcher.HasExited) {throw 'Private target startup failed'}
    return $child
}

function Get-PrivateExit {
    if (!$launcher.WaitForExit(3000)) {throw 'Launcher did not reap its target'}
    Get-Content -LiteralPath "$work\$($launcher.Id).exit" -Raw
}

function Invoke-NonForcedTaskkill([Diagnostics.Process]$Target,[string]$Executable,[string]$Label) {
    Assert-EvidenceProcess $Target $Executable
    $tool = Start-EvidenceProcess $taskkill @('/PID',"$($Target.Id)",'/T')
    if (!$tool.WaitForExit(8000)) {throw 'taskkill has not returned'}
    $stopped = $Target.WaitForExit(5000)
    $code = if ($stopped) {Get-PrivateExit} else {'running'}
    Write-Output "$Label taskkill=$($tool.ExitCode) exited=$stopped exitCode=$code"
}

foreach ($mode in 'handled','default','window','refuse') {
    $target = Start-PrivateTarget $probe $mode
    $id = $target.Id
    try {
        for ($i=0;$i -lt 60 -and !$target.HasExited;$i++) {
            if (Test-Path -LiteralPath "$work\$id.ready") {break}
            Start-Sleep -Milliseconds 100
        }
        if (!(Test-Path -LiteralPath "$work\$id.ready")) { throw 'Probe did not start' }
        Invoke-NonForcedTaskkill $target $probe $mode
        if ($mode -in 'handled','default' -and !$target.HasExited) {
            Assert-EvidenceProcess $target $probe
            $sender = Start-EvidenceProcess $probe @('notify',"$id")
            if (!$sender.WaitForExit(5000) -or $sender.ExitCode) {throw "Unable to deliver CTRL_C_EVENT to private console $id"}
            $stopped = $target.WaitForExit(4000)
            $code = if ($stopped) {Get-PrivateExit} else {'running'}
            Write-Output "$mode CTRL_C_EVENT exited=$stopped exitCode=$code"
        }
        $result = if (Test-Path -LiteralPath "$work\$id.result") {Get-Content -LiteralPath "$work\$id.result" -Raw} else {'no cleanup marker'}
        Write-Output "$mode result=$result"
    } finally {
        if (!$target.HasExited) {
            Set-Content -LiteralPath "$work\$id.stop" -Value 'stop'
            if (!$target.WaitForExit(5000)) {throw 'Probe self-exit failed'}
        }
        Get-PrivateExit | Out-Null
        $launcher.Dispose()
        $target.Dispose()
    }
}

if (Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $port) {throw 'Redis test port occupied'}
$password = [guid]::NewGuid().ToString('N')
$token = [guid]::NewGuid().ToString('N')
$config = "$work\isolated.conf"
$settings = "bind 127.0.0.1`nport $port`nrequirepass $password`ndir ./`ndbfilename isolated.rdb`nsave `"`"`n"
Set-Content -LiteralPath $config -Value $settings -Encoding ascii
$server = Start-PrivateTarget $redis 'isolated.conf'
$client = [Net.Sockets.TcpClient]::new()
$verified = $false
try {
    for ($i=0; $i -lt 20 -and !$server.HasExited; $i++) {
        $owner = @(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $port)
        if ($owner.Count) {break}
        Start-Sleep -Milliseconds 100
    }
    if ($server.HasExited -or $server.Path -ne $redis -or $owner.Count -ne 1 -or
        $owner[0].LocalAddress -ne '127.0.0.1' -or $owner[0].OwningProcess -ne $server.Id) { throw 'Unexpected Redis listener' }
    $client.Connect('127.0.0.1',$port)
    $active = @(Get-NetTCPConnection -State Established -LocalAddress '127.0.0.1' -LocalPort $port -RemotePort $client.Client.LocalEndPoint.Port)
    if ($active.Count -ne 1 -or $active[0].OwningProcess -ne $server.Id -or $server.HasExited) {throw 'Wrong Redis connection owner'}
    $stream = $client.GetStream()
    $stream.ReadTimeout = 4000
    $reader = [IO.StreamReader]::new($stream)
    $bytes = [Text.Encoding]::ASCII.GetBytes("AUTH $password`r`nPING`r`n")
    $stream.Write($bytes,0,$bytes.Length)
    if ($reader.ReadLine() -ne '+OK' -or $reader.ReadLine() -ne '+PONG') {throw 'Cannot authenticate disposable Redis'}
    $verified = $true
    $bytes = [Text.Encoding]::ASCII.GetBytes("SET test $token`r`n")
    $stream.Write($bytes,0,$bytes.Length)
    if ($reader.ReadLine() -ne '+OK') {throw 'Cannot write to disposable Redis'}
    Invoke-NonForcedTaskkill $server $redis 'Redis'
    Write-Output "Redis snapshotAfterTaskkill=$(Test-Path -LiteralPath "$work\isolated.rdb")"
    if (!$server.HasExited) {
        $bytes = [Text.Encoding]::ASCII.GetBytes("GET test`r`n")
        $stream.Write($bytes,0,$bytes.Length)
        if ($reader.ReadLine() -ne '$32' -or $reader.ReadLine() -ne $token) {throw 'Failed to read test data'}
        Write-Output 'Redis remains responsive and test record matches'
    }
} finally {
    try {
        if (!$server.HasExited -and $verified) {
            $bytes = [Text.Encoding]::ASCII.GetBytes("SHUTDOWN SAVE`r`n")
            $stream.Write($bytes,0,$bytes.Length)
            if (!$server.WaitForExit(15000)) {throw 'Redis did not exit after SHUTDOWN SAVE'}
            $exitCode = Get-PrivateExit
            if ($exitCode -ne '0' -or (Get-Item -LiteralPath "$work\isolated.rdb").Length -eq 0) {throw 'Redis stop or save failed'}
            Write-Output "Redis SHUTDOWN SAVE exitCode=$exitCode snapshot=True"
        }
    } finally {
        $client.Dispose()
        if ($server.HasExited) {Remove-Item -LiteralPath $config}
        else {Write-Warning "Verify isolated Redis PID $($server.Id) at $work"}
        $launcher.Dispose()
        $server.Dispose()
    }
}
if (Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $port) { throw 'Redis test port not released' }
