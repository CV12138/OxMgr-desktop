param([string]$Config = 'redis.conf')
$ErrorActionPreference = 'Stop'
trap {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 78
}
$port = [int]$env:OXMGR_SERVICE_PORT
$service = Get-Process -Id ([int]$env:OXMGR_SERVICE_PID)
if ($service.ProcessName -ne 'redis-server' -or $port -lt 1 -or $port -gt 65535) {throw 'Unexpected target'}
$null = $service.Handle
$lines = @(Get-Content -LiteralPath $Config -Encoding UTF8)
if ($lines -match '^\s*(include|aclfile|user|rename-command|replicaof|slaveof|sentinel)\s' -or
    $lines -match '^\s*(cluster-enabled|daemonize)\s+(?!no\s*$)') {throw 'Unsupported settings'}
$bindings = @($lines -match '^\s*bind\s')
if ($bindings.Count -ne 1 -or $bindings[0].Trim() -notmatch '^bind\s+127\.0\.0\.1$') {throw 'Expected a private loopback listener'}
$ports = @($lines -match '^\s*port\s')
if ($ports.Count -ne 1 -or $ports[0].Trim() -notmatch "^port\s+$port$") {throw 'Configured port does not match managed port'}
$passwords = @($lines | Where-Object { $_ -match '^\s*requirepass\s' })
if ($passwords.Count -gt 1) {throw 'Multiple passwords'}
$client = New-Object Net.Sockets.TcpClient
try {
    $client.Connect('127.0.0.1',$port)
    $owner = @(Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $port -State Listen)
    if ($owner.Count -ne 1 -or $owner[0].OwningProcess -ne $service.Id -or $service.HasExited) {throw 'Wrong instance'}
    $peerPort = $client.Client.LocalEndPoint.Port
    $connection = @(Get-NetTCPConnection -State Established -LocalAddress 127.0.0.1 -LocalPort $port -RemoteAddress 127.0.0.1 -RemotePort $peerPort)
    if ($connection.Count -ne 1 -or $connection[0].OwningProcess -ne $service.Id -or $service.HasExited) {throw 'Wrong connection owner'}
    $stream = $client.GetStream()
    $stream.ReadTimeout = 3000
    $reader = New-Object IO.StreamReader($stream)
    function Send-RequestLine([string]$Line) {
        $bytes = [Text.Encoding]::UTF8.GetBytes("$Line`r`n")
        $stream.Write($bytes,0,$bytes.Length)
    }
    if ($passwords.Count) {
        if ($passwords[0] -notmatch '^\s*requirepass\s+([a-zA-Z0-9_.!-]+)\s*$') {throw 'Unsupported password format'}
        Send-RequestLine "AUTH $($Matches[1])"
        if ($reader.ReadLine() -ne '+OK') {throw 'Redis authentication failed'}
    }
    Send-RequestLine 'PING'
    if ($reader.ReadLine() -ne '+PONG' -or $service.HasExited) {throw 'PING failed'}
    Send-RequestLine 'SHUTDOWN SAVE'
    if (!$service.WaitForExit(30000) -or $service.ExitCode -ne 0) {throw 'Redis shutdown failed'}
} finally { $client.Dispose() }
