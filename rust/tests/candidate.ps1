#Requires -Version 7.2
param([Parameter(Mandatory)][string]$Directory)
$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath "$Directory\OxMgrDesktop.exe").Path
function Get-CandidateListeners {
    Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 47930,47931
}
function Start-Candidate([string[]]$Arguments) {
    $options = [Diagnostics.ProcessStartInfo]::new($exe)
    $options.WorkingDirectory = $Directory
    $options.CreateNoWindow = $true
    $options.WindowStyle = 'Hidden'
    $options.UseShellExecute = $false
    $options.RedirectStandardOutput = $true
    $options.RedirectStandardError = $true
    $options.StandardOutputEncoding = [Text.Encoding]::UTF8
    $options.StandardErrorEncoding = [Text.Encoding]::UTF8
    foreach ($arg in $Arguments) {$options.ArgumentList.Add($arg)}
    [Diagnostics.Process]::Start($options)
}
function Invoke-Candidate([string[]]$Arguments) {
    $process = Start-Candidate $Arguments
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (!$process.WaitForExit(30000)) {throw "Command timed out $Arguments"}
    if ($process.ExitCode) {throw "Failed $Arguments $($stderr.Result)"}
    $stdout.Result.Trim()
}
if ((Invoke-Candidate @('validate')) -ne '配置有效，共 1 个服务') {throw 'Unexpected sample configuration'}
if (Get-CandidateListeners) {throw 'Cannot test the unpacked binary while port 47930 or 47931 is occupied'}
$daemon = Start-Candidate @('daemon','run')
$daemonOut = $daemon.StandardOutput.ReadToEndAsync()
$daemonErr = $daemon.StandardError.ReadToEndAsync()
$verified = $false
try {
    for ($i=0; $i -lt 25 -and !$daemon.HasExited; $i++) {
        $listeners = @(Get-CandidateListeners)
        if ($listeners.Count -eq 2) {break}
        Start-Sleep -Milliseconds 150
    }
    if ($daemon.HasExited -or $listeners.Count -ne 2 -or ($listeners | Where-Object OwningProcess -ne $daemon.Id)) {
        throw 'Unable to verify the isolated production daemon'
    }
    $verified = $true
    if ((Invoke-Candidate @('list','--json')) -ne '[]') {throw 'Demo started without consent'}
    $first = (Invoke-Candidate @('start','portable-demo') | ConvertFrom-Json).current.pid
    for ($i=0; $i -lt 60; $i++) {
        $status = Invoke-Candidate @('status','portable-demo') | ConvertFrom-Json
        if ($status.health_status -eq 'healthy') {break}
        if (!$status.pid) {throw 'Demo exited early. Check Windows PowerShell script permissions.'}
        Start-Sleep -Milliseconds 250
    }
    if ($status.health_status -ne 'healthy' -or $status.pid -ne $first) {throw 'Demo health failed'}
    $next = (Invoke-Candidate @('restart','portable-demo') | ConvertFrom-Json).current.pid
    if (!$next -or $next -eq $first -or (Get-Process -Id $first -ErrorAction SilentlyContinue)) {throw 'Wrong instance after restart'}
    $logs = "$Directory\state\logs"
    for ($i=0; $i -lt 40; $i++) {
        $content = Get-Content -LiteralPath "$logs\portable-demo.out.log" -Raw
        if ($content -match "Demo started, PID $next") {break}
        Start-Sleep -Milliseconds 250
    }
    if ($content -notmatch "Demo started, PID $next" -or $content -notmatch 'hello from OxMgr Desktop' -or
        $content -notmatch 'Demo finished normally' -or
        !(Select-String -LiteralPath "$logs\portable-demo.err.log" -SimpleMatch 'Demo stderr sample' -Quiet)) {
        throw 'Missing expected demo logs'
    }
    Invoke-Candidate @('stop','portable-demo') | Out-Null
    $status = Invoke-Candidate @('status','portable-demo') | ConvertFrom-Json
    if ($status.pid -or $status.status -ne 'stopped' -or $status.last_exit_code -ne 0 -or
        !(Test-Path -LiteralPath "$Directory\state\state.json")) {throw 'Demo stop failed'}
} finally {
    if ($verified -and !$daemon.HasExited) {
        $remaining = Invoke-Candidate @('list','--json') | ConvertFrom-Json
        if ($remaining | Where-Object { $_.name -eq 'portable-demo' -and $_.pid }) {
            Invoke-Candidate @('stop','portable-demo') | Out-Null
        }
        Invoke-Candidate @('daemon','stop') | Out-Null
        if (!$daemon.WaitForExit(8000)) {throw 'Test daemon did not exit'}
    }
}
if (Get-CandidateListeners) {throw 'Candidate ports still in use'}
Write-Output 'PASS unpacked release, manual activation, health, PID replacement, environment, logs, normal exit and portable state'
