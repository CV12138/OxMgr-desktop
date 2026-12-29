#Requires -Version 7.2
param(
    [string]$Binary = "$PSScriptRoot\..\target\debug\OxMgrDesktop.exe",
    [string]$TestRedis,
    [string]$TestMySQL,
    [switch]$DatabaseOnly,
    [switch]$TimersOnly,
    [switch]$StopOnly,
    [switch]$PanelOnly
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lifecycle.ps1"
. "$PSScriptRoot\proof.ps1"
. "$PSScriptRoot\timers.ps1"
. "$PSScriptRoot\mysql.ps1"
$root = (Resolve-Path "$PSScriptRoot\..").Path
$run = New-Item -ItemType Directory -Path "$root\.lab\rust-验证 $([guid]::NewGuid().ToString('N'))"
$exe = Join-Path $run.FullName 'OxMgrDesktop.exe'
Copy-Item -LiteralPath $Binary -Destination $exe
New-Item -ItemType File -Path "$run\verification.marker" | Out-Null
& rustc --edition 2021 "$PSScriptRoot\fixtures\probe.rs" -o "$run\probe.exe"
if ($LASTEXITCODE) {throw 'Could not compile the disposable service'}
$utf = [Text.UTF8Encoding]::new($false)
$control = 49930
$panelPort = 49931
$daemon = $null
function Get-Listeners {
    Get-NetTCPConnection -State Listen | Where-Object LocalPort -in $control,$panelPort
}
function Start-Client([string[]]$Arguments, [string]$InputText = '') {
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WindowStyle = 'Hidden'
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $true
    $info.StandardInputEncoding = $utf
    $info.StandardOutputEncoding = $utf
    $info.StandardErrorEncoding = $utf
    $info.WorkingDirectory = $run.FullName
    foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
    $child = [Diagnostics.Process]::Start($info)
    if ($InputText) { $child.StandardInput.Write($InputText) }
    $child.StandardInput.Close()
    $child
}
function Invoke-Client([string[]]$Arguments,[string]$InputText='', [switch]$Fail) {
    $child = Start-Client $Arguments $InputText
    $stdout = $child.StandardOutput.ReadToEndAsync()
    $stderr = $child.StandardError.ReadToEndAsync()
    if (!$child.WaitForExit(80000)) {
        $child.Kill()
        throw "Test timed out $Arguments"
    }
    if ($Fail) {
        if (!$child.ExitCode) { throw "Expected a rejection for $Arguments" }
        return $stderr.Result.Trim()
    }
    if ($child.ExitCode) { throw "Failed $Arguments $($child.ExitCode) $($stderr.Result)" }
    $stdout.Result.Trim()
}
function Invoke-Bridge([string]$Method, [hashtable]$Payload=@{}, [switch]$Fail) {
    $text = @{method=$Method;payload=$Payload} | ConvertTo-Json -Depth 12 -Compress
    $out = Invoke-Client @('--test-request') $text -Fail:$Fail
    if ($Fail) { return $out }
    ConvertFrom-Json -InputObject $out -AsHashtable -NoEnumerate
}
function Assert-True([bool]$Pass,[string]$Message) {
    if (!$Pass) {throw $Message}
}
function Get-TestDaemon {
    $owners = @(Get-Listeners)
    Assert-True ($owners.Count -eq 2 -and $owners[0].OwningProcess -eq $owners[1].OwningProcess) 'Missing isolated listeners'
    $proc = Get-Process -Id $owners[0].OwningProcess
    Assert-True ($proc.Path -eq $exe) 'Wrong daemon path'
    $proc
}
function Test-Panel {
    $window = Start-Client @('--verify-window')
    $stdout = $window.StandardOutput.ReadToEndAsync()
    $stderr = $window.StandardError.ReadToEndAsync()
    for ($i=0;$i -lt 40 -and !$window.HasExited;$i++) {
        if (@(Get-Listeners).Count -eq 2) {break}
        Start-Sleep -Milliseconds 100
    }
    if ($window.HasExited) {throw "Window startup failed $($stderr.Result)"}
    $script:daemon = Get-TestDaemon
    $duplicate = Invoke-Client @('--verify-window')
    Assert-True (!$duplicate -and (Get-TestDaemon).Id -eq $daemon.Id) 'Duplicate window'
    if (!$window.WaitForExit(75000)) {
        $window.Kill()
        throw 'WebView2 test timeout'
    }
    Assert-True ($stdout.Wait(3000) -and $stderr.Wait(3000)) 'Window pipes remained open after exit'
    Assert-True ($window.ExitCode -eq 0 -and $stdout.Result.Contains('panel=true')) "WebView2 test failed $($stderr.Result)"
    Assert-True (Test-Path "$run\WebView2") 'Missing portable cache'
    Assert-True (Test-Path "$run\state\update-checked") 'Missing update stamp'
    $filtered = Get-Content "$run\filtered.log" -Raw
    Assert-True ($filtered.Contains('unique-stderr') -and !$filtered.Contains('unique-stdout')) 'Log export ignored active filter'
    $raw = Get-Content "$run\state\logs\ui-probe.out.log" -Raw -Encoding utf8
    Assert-True ($raw.Contains('127.0.0.1') -and !$raw.Contains([char]0xfffd)) 'Broken local code page handling'
    Write-Output 'PASS desktop bootstrap, duplicate, WebView2, CRUD, actions, pending, logs, session'
    Set-Content "$run\verification.marker" 'compact' -Encoding utf8NoBOM
    $compact = Invoke-Client @('--verify-window')
    Assert-True ($compact -eq 'panel=true') 'Small WebView2 layout failure'
    Write-Output 'PASS minimum 840 x 560 WebView2 layout, scrolling, visible actions and unobstructed keyboard/mouse tooltips'
}
function Stop-TestDaemon {
    if (!$script:daemon -or $script:daemon.HasExited) {return}
    Assert-True ((Get-TestDaemon).Id -eq $script:daemon.Id) 'Unexpected daemon'
    $items = Invoke-Bridge 'inspect'
    foreach ($item in $items) {
        Invoke-Client @('stop',$item.name) | Out-Null
    }
    Invoke-Client @('daemon','stop') | Out-Null
    Assert-True ($script:daemon.WaitForExit(6000)) 'Daemon still running'
}
if (Get-Listeners) {throw 'Test ports already occupied'}
Write-Output "Isolated run in $run"
try {
    Assert-True ((Invoke-Client @('--version')) -eq 'oxmgr 0.7.0') 'Engine version'
    if ($DatabaseOnly -or $TimersOnly -or $StopOnly) {
        $script:daemon = Start-Client @('daemon','run')
        Wait-Condition 'isolated daemon' { @(Get-Listeners).Count -eq 2 }
        Assert-True ((Get-TestDaemon).Id -eq $daemon.Id) 'Wrong test daemon'
        if ($StopOnly) {
            Test-StopProof
            Test-ForceAutomation
            if ($TestRedis) { Test-RedisLifecycle }
        } elseif ($DatabaseOnly) {
            if (!$TestMySQL) {throw 'Missing MySQL installation path'}
            Test-MySqlInstance $TestMySQL
        } else {Test-Health}
        return
    }
    Test-Panel
    if (!$PanelOnly) {
        Test-Lifecycle
        Test-PortablePaths
        Test-CustomStop
        Test-StopProof
        Test-Schedule
        Test-CronRestart
        Test-ExitPolicies
        Test-Health
        Test-ForceAutomation
        Test-Batch
        if ($TestMySQL) {Test-MySqlInstance $TestMySQL}
        Test-ExitScope
        if ($TestRedis) { Test-Recovery }
    }
} finally {
    Stop-TestDaemon
}
