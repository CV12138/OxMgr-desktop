#Requires -Version 7.2
param(
    [Parameter(Mandatory)][string]$Prototype,
    [Parameter(Mandatory)][string]$Baseline,
    [Parameter(Mandatory)][string]$Panel
)
$ErrorActionPreference = 'Stop'
$baselinePath = (Resolve-Path -LiteralPath $Baseline).Path
$version = (Get-Content -LiteralPath "$PSScriptRoot\upstream.json" -Raw | ConvertFrom-Json).version
$panelPath = (Resolve-Path -LiteralPath $Panel).Path
$lab = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..\.lab").Path
$run = New-Item -ItemType Directory -Path "$lab\run-$([guid]::NewGuid().ToString('N'))"
$exe = Join-Path $run.FullName 'OxDesktopProbe.exe'
Copy-Item -LiteralPath $Prototype -Destination $exe
if ((Get-ChildItem -LiteralPath $run.FullName -Force).Count -ne 1) { throw 'Unexpected runtime files' }
$control = 49930
$panelPort = 49931
$daemon = $null

function Get-ProbeListeners {
    Get-NetTCPConnection -State Listen | Where-Object LocalPort -in $control,$panelPort
}

function Assert-ProbeDaemon {
    $listeners = @(Get-ProbeListeners)
    if (!$daemon -or $daemon.HasExited -or $listeners.Count -ne 2 -or
        ($listeners | Where-Object { $_.OwningProcess -ne $daemon.Id -or $_.LocalAddress -ne '127.0.0.1' })) {
        throw 'Probe does not own both loopback ports'
    }
}

function Start-ProbeProcess([string]$Binary, [string[]]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new($Binary)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WindowStyle = 'Hidden'
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $info.WorkingDirectory = $run.FullName
    $info.Environment['OXMGR_HOME'] = Join-Path $run.FullName 'probe-state'
    $info.Environment['OXMGR_DAEMON_ADDR'] = "127.0.0.1:$control"
    $info.Environment['OXMGR_API_ADDR'] = "127.0.0.1:$panelPort"
    $info.Environment['OXMGR_DASHBOARD'] = '1'
    foreach ($item in $Arguments) { $info.ArgumentList.Add($item) }
    [Diagnostics.Process]::Start($info)
}

function Invoke-Probe([string]$Binary, [string[]]$Arguments) {
    if ($Arguments[0] -ne '--version') { Assert-ProbeDaemon }
    $child = Start-ProbeProcess $Binary $Arguments
    $output = $child.StandardOutput.ReadToEndAsync()
    $errors = $child.StandardError.ReadToEndAsync()
    if (!$child.WaitForExit(45000)) {
        $child.Kill()
        throw "Timed out waiting for test command $Arguments"
    }
    if ($child.ExitCode -ne 0) {
        throw "Probe $Arguments failed with code $($child.ExitCode) $($errors.Result)"
    }
    $output.Result.Trim()
}

function Start-ProbeDaemon([string]$Binary) {
    if (Get-ProbeListeners) { throw 'Probe ports in use. No existing process will be stopped.' }
    $script:daemon = Start-ProbeProcess $Binary @('daemon','run')
    $script:daemonOut = $daemon.StandardOutput.ReadToEndAsync()
    $script:daemonErr = $daemon.StandardError.ReadToEndAsync()
    for ($i=0; $i -lt 30; $i++) {
        if ($daemon.HasExited) { throw "Probe daemon exited $($daemonErr.Result)" }
        if (@(Get-ProbeListeners).Count -eq 2) { break }
        Start-Sleep -Milliseconds 100
    }
    Assert-ProbeDaemon
}

function Stop-ProbeDaemon {
    if (!$daemon -or $daemon.HasExited) { return }
    Assert-ProbeDaemon
    Invoke-Probe $exe @('daemon','stop') | Out-Null
    if (!$daemon.WaitForExit(15000)) { throw 'Probe daemon failed to exit' }
    if (Get-ProbeListeners) { throw 'Probe ports still in use' }
}

function Read-ProbeList([string]$Binary) {
    $json = Invoke-Probe $Binary @('list','--json')
    if (!$json.StartsWith('[')) { throw 'Missing CLI output' }
    $json | ConvertFrom-Json
}

if ($env:OXMGR_DASHBOARD_USER -or $env:OXMGR_DASHBOARD_PASS) {
    throw 'Use a clean test session without dashboard credentials'
}
foreach ($binary in $exe,$baselinePath) {
    if ((Invoke-Probe $binary @('--version')) -ne "oxmgr $version") { throw 'Unexpected engine version' }
}
Write-Output "Testing $exe"
try {
    Start-ProbeDaemon $exe
    $result = Invoke-Probe $exe @('--verify-core')
    if ($result -notmatch 'probe-pid=(\d+)') { throw 'Missing PID from direct Rust IPC call' }
    $probePid = [int]$Matches[1]
    $cli = @(Read-ProbeList $exe)
    $stock = @(Read-ProbeList $baselinePath)
    if ($cli.Count -ne 1 -or $stock.Count -ne 1 -or $cli[0].pid -ne $probePid -or
        $stock[0].pid -ne $probePid -or $cli[0].name -ne 'probe') { throw 'Inconsistent process list' }
    Write-Output 'OK one EXE, CLI, daemon, direct Rust apply and original CLI share one test process'
    foreach ($file in 'index.html','assets/app.js','assets/app.css','favicon.svg') {
        $route = if ($file -eq 'index.html') { '' } else { $file }
        $response = Invoke-WebRequest "http://127.0.0.1:$panelPort/$route" -NoProxy -TimeoutSec 5
        $response.RawContentStream.Position = 0
        if ((Get-FileHash -InputStream $response.RawContentStream).Hash -ne
            (Get-FileHash -LiteralPath (Join-Path $panelPath $file)).Hash) { throw "Mismatched $file" }
    }
    $panel = Invoke-Probe $exe @('--verify-panel')
    if ($panel -ne 'panel-ok' -or !(Test-Path "$run\WebView2\*")) { throw "Missing WebView2 result $panel" }
    Write-Output 'OK embedded React assets, WebView2, desktop bridge, WebSocket PID and stopped definitions'
    $after = @(Read-ProbeList $exe)
    if ($after.Count -ne 1 -or $after[0].pid -ne $probePid) { throw 'Closing the probe UI changed the service' }
    $logs = Invoke-RestMethod "http://127.0.0.1:$panelPort/api/processes/probe/logs?stream=stdout&lines=25" -NoProxy -TimeoutSec 5
    if ($logs.lines.Count -eq 0) { throw 'Missing ping output' }
    Invoke-Probe $baselinePath @('stop','probe') | Out-Null
    Stop-ProbeDaemon
    $state = Get-Content -LiteralPath "$run\probe-state\state.json" -Raw | ConvertFrom-Json
    $saved = $state.processes[0]
    if ($saved.desired_state -ne 'stopped' -or $saved.pid -or $saved.env.PROBE_MESSAGE -ne '中文值 $100' -or
        !$saved.cwd.EndsWith('中文 目录') -or (Get-Process -Id $probePid -ErrorAction SilentlyContinue)) {
        throw 'Persisted state, environment or process exit mismatch'
    }
    $configHash = (Get-FileHash "$run\probe.toml").Hash
    Write-Output 'OK UI close preserved PID, logs, original CLI stop, Unicode config and persisted stop intent'
    foreach ($binary in $baselinePath,$exe) {
        Start-ProbeDaemon $binary
        $list = @(Read-ProbeList $binary)
        if ($list.Count -ne 1 -or $list[0].id -ne $saved.id -or $list[0].status -ne 'stopped' -or
            $list[0].pid -or $list[0].name -ne 'probe') { throw 'Round-trip state mismatch' }
        Stop-ProbeDaemon
        if ((Get-FileHash "$run\probe.toml").Hash -ne $configHash) { throw 'Configuration changed' }
    }
    Write-Output "OK prototype -> stock $version -> prototype, unchanged registration and TOML, both ports released"
} finally {
    Stop-ProbeDaemon
}
