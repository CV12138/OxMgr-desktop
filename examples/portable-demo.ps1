#Requires -Version 5.1
param([Parameter(Mandatory)][ValidateSet('run','check','stop')][string]$Action)
$ErrorActionPreference = 'Stop'
if ($Action -eq 'run') {
    $signal = [Threading.EventWaitHandle]::new($false, 'ManualReset', "Local\OxMgrDesktopDemo-$PID")
    try {
        Write-Output "Demo started, PID $PID"
        Write-Output "Working directory: $((Get-Location).Path)"
        Write-Output "Message: $env:DEMO_MESSAGE"
        [Console]::Error.WriteLine('Demo stderr sample')
        for ($i=0; $i -lt 120; $i++) {
            if ($signal.WaitOne(5000)) {break}
            Write-Output "Heartbeat $($i + 1)"
        }
        Write-Output 'Demo finished normally'
    } finally {
        $signal.Dispose()
    }
} else {
    $target = [int]$env:OXMGR_SERVICE_PID
    if ($target -le 0) {throw 'Missing managed PID'}
    $instance = Get-Process -Id $target
    $null = $instance.Handle
    if ($instance.ProcessName -ne 'powershell') {throw 'Unexpected target'}
    $signal = [Threading.EventWaitHandle]::OpenExisting("Local\OxMgrDesktopDemo-$target")
    try {
        if ($instance.HasExited -or $signal.WaitOne(0)) {throw 'Demo is stopping'}
        if ($Action -eq 'stop' -and !$signal.Set()) {throw 'Cannot notify the demo'}
    } finally {
        $signal.Dispose()
    }
}
