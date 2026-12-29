#Requires -Version 7.2
param(
    [Parameter(Mandatory)][ValidateSet('check','stop')][string]$Action,
    [Parameter(Mandatory)][ValidateRange(1,65535)][int]$Port,
    [string]$Data = 'data',
    [string]$ClientFile = 'client.ini'
)
$ErrorActionPreference = 'Stop'
trap {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 78
}
$base = (Get-Location).Path
$dataPath = (Resolve-Path -LiteralPath $Data).Path.TrimEnd('\','/')
$client = (Resolve-Path -LiteralPath $ClientFile).Path
$server = (Resolve-Path -LiteralPath "$base\bin\mysqld.exe").Path
$instance = Get-Process -Id ([int]$env:OXMGR_SERVICE_PID)
$null = $instance.Handle
if ($instance.Path -ne $server) {throw 'Unexpected server executable'}

function Get-InstanceListener {
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port)
    if (!$listeners -or ($listeners | Where-Object LocalAddress -notin '127.0.0.1','::1')) {
        throw 'Expected a private loopback listener'
    }
    $ids = @($listeners.OwningProcess | Sort-Object -Unique)
    if ($ids.Count -ne 1 -or $instance.HasExited) {throw 'Unknown port owner'}
    $process = Get-Process -Id $ids[0]
    $null = $process.Handle
    if ($process.Path -ne $server -or $process.StartTime -lt $instance.StartTime) {throw 'Unexpected listener'}
    if ($process.Id -ne $instance.Id) {
        $child = Get-CimInstance Win32_Process -Filter "ProcessId = $($process.Id)"
        if ($child.ParentProcessId -ne $instance.Id) {throw 'Not a child of the managed server'}
    }
    return $process
}

$listener = Get-InstanceListener
foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
    if ($name -like 'MYSQL*') { [Environment]::SetEnvironmentVariable($name,$null,'Process') }
}
$env:MYSQL_TEST_LOGIN_FILE = Join-Path $base '.unused-login'
if (Test-Path -LiteralPath $env:MYSQL_TEST_LOGIN_FILE) {throw 'Unexpected login file'}
$flags = @("--defaults-file=$client",'--protocol=TCP','--host=127.0.0.1',"--port=$Port",'--connect-timeout=3')
$result = & "$base\bin\mysql.exe" @flags --batch --skip-column-names --execute='SELECT @@port, HEX(@@datadir)' 2>$null
if ($LASTEXITCODE -ne 0 -or !$result) {throw 'Cannot query this instance'}
$fields = $result -split "`t"
$actual = [Text.Encoding]::UTF8.GetString([Convert]::FromHexString($fields[1]))
if ([int]$fields[0] -ne $Port -or [IO.Path]::GetFullPath($actual).TrimEnd('\','/') -ne $dataPath) {
    throw 'Instance port or data directory mismatch'
}
if ($listener.HasExited -or $instance.HasExited -or (Get-InstanceListener).Id -ne $listener.Id) {
    throw 'Listener changed during verification'
}
if ($Action -eq 'stop') {
    & "$base\bin\mysqladmin.exe" @flags shutdown
    if ($LASTEXITCODE -ne 0) {throw 'mysqladmin shutdown failed'}
    if (!$listener.WaitForExit(45000) -or $listener.ExitCode -ne 0) {throw 'Listener did not exit normally'}
}
