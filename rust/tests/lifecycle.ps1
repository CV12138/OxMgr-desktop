function Test-Lifecycle {
    $file = "$run\oxfile.toml"
    $initial = Invoke-Bridge 'load'
    $app = @{
        name='probe'
        program='./probe.exe'
        args='serve'
        desktop_stop_command='./probe.exe stop'
        cwd='中文 目录'
        env=@{HELLO='中文 $$100'}
        restart_policy='never'
    }
    New-Item -ItemType Directory "$run\中文 目录" | Out-Null
    $saved = Invoke-Bridge 'save' @{original='';revision=$initial.revision;app=$app}
    Assert-True ((Invoke-Client @('list','--json')) -eq '[]') 'Saving must not register or start'
    $text = Get-Content $file -Raw
    $replacement = $text.Replace('[[apps]]',"[defaults]`nstop_timeout_secs = 1`n`n[[apps]]")
    [IO.File]::WriteAllText($file,$replacement,$utf)
    $conflict = Invoke-Bridge 'save' @{original='probe';revision=$saved.revision;app=$app} -Fail
    Assert-True ($conflict.Contains('刷新') -and (Get-Content $file -Raw) -ceq $replacement) 'External file conflict'
    $saved = Invoke-Bridge 'load'
    $first = Invoke-Client @('start','probe') | ConvertFrom-Json
    $live = Invoke-Bridge 'inspect'
    $pid1 = $first.current.pid
    Invoke-Bridge 'clearLogs' @{expected=$live[0]} -Fail | Out-Null
    Assert-True ($pid1 -gt 0 -and $live.Count -eq 1) 'Missing CLI live process'
    $public = Invoke-RestMethod "http://127.0.0.1:$panelPort/api/processes"
    Assert-True (!(($public | ConvertTo-Json -Depth 10).Contains('HELLO'))) 'HTTP exposes environment'
    $write = Invoke-WebRequest "http://127.0.0.1:$panelPort/api/processes/probe/stop" -Method Post -SkipHttpErrorCheck
    Assert-True ($write.StatusCode -eq 403) 'HTTP writes must be denied'
    Invoke-Client @('daemon','stop') -Fail | Out-Null
    Invoke-Client @('start','probe') -Fail | Out-Null
    Invoke-Bridge 'remove' @{name='probe';revision=$saved.revision} -Fail | Out-Null
    $app.name = 'bad-rename'
    Invoke-Bridge 'save' @{original='probe';revision=$saved.revision;app=$app} -Fail | Out-Null
    $app.name = 'probe'
    $app.program = 'missing-program.exe'
    $saved = Invoke-Bridge 'save' @{original='probe';revision=$saved.revision;app=$app}
    Assert-True ($saved.apps[0].pending -eq $true) 'Missing pending marker'
    Invoke-Client @('restart','probe') -Fail | Out-Null
    Assert-True ((Invoke-Client @('status','probe') | ConvertFrom-Json).pid -eq $pid1) 'Failed restart interrupted previous process'
    $app.program = './probe.exe'
    $app.env.HELLO = '修改后'
    $saved = Invoke-Bridge 'save' @{original='probe';revision=$saved.revision;app=$app}
    $second = Invoke-Client @('restart','probe') | ConvertFrom-Json
    Assert-True ($second.current.pid -ne $pid1) 'Restart did not change PID'
    Invoke-Bridge 'action' @{revision=$saved.revision;name='probe';action='stop';expected=$live[0]} -Fail | Out-Null
    Invoke-Bridge 'exit' @{expected=$live;stop=$live} -Fail | Out-Null
    Assert-True ((Invoke-Client @('status','probe') | ConvertFrom-Json).pid -eq $second.current.pid) 'Stale exit snapshot was accepted'
    $logs = Invoke-Client @('logs','probe') | ConvertFrom-Json
    Assert-True ((Test-Path $logs.stdout) -and $logs.stdout.StartsWith($run.FullName)) 'Unexpected log path'
    [IO.File]::WriteAllText($file,'broken = [',$utf)
    Invoke-Client @('validate') -Fail | Out-Null
    Invoke-Client @('stop','probe') | Out-Null
    Copy-Item -LiteralPath "$file.bak" -Destination $file -Force
    $saved = Invoke-Bridge 'load'
    $app.program='OxMgrDesktop.exe'
    $app.name='blocked'
    $saved = Invoke-Bridge 'save' @{original='probe';revision=$saved.revision;app=$app}
    Invoke-Client @('start','blocked') -Fail | Out-Null
    $saved = Invoke-Bridge 'remove' @{name='blocked';revision=$saved.revision}
    Assert-True ($saved.apps.Count -eq 0 -and (Invoke-Client @('list','--json')) -eq '[]') 'Stale registration after rename or removal'
    Write-Output 'PASS external edits, CLI coexistence, preflight, HTTP read-only, stale exit, broken file, recursive launch guard'
    if ($TestRedis) {Test-RedisLifecycle}
}

function Test-PortablePaths {
    $file = "$run\oxfile.toml"
    $folder = New-Item -ItemType Directory "$run\本地 工具"
    $copy = Join-Path $folder 'probe.exe'
    Copy-Item -LiteralPath "$run\probe.exe" -Destination $copy
    $base = '${OXMGR_DESKTOP_DIR}'
    $app = @{
        name='portable'
        program='./本地 工具/probe.exe'
        args='serve'
        desktop_stop_command='./probe.exe stop'
        cwd="$base/本地 工具"
        env=@{TEMP="$base/本地 工具/tmp";TMP="$base/本地 工具/tmp"}
        restart_policy='never'
        stop_timeout_secs=1
    }
    $cfg = Invoke-Bridge 'load'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    $first = Invoke-Client @('start','portable') | ConvertFrom-Json
    Assert-True ((Get-Process -Id $first.current.pid).Path -eq $copy) 'Relative exe resolved incorrectly'
    Assert-True (Test-Path "$folder\tmp" -PathType Container) 'Portable temp missing'
    $app.stop_timeout_secs = 2
    $cfg = Invoke-Bridge 'save' @{original='portable';revision=$cfg.revision;app=$app}
    Assert-True (($cfg.apps | Where-Object name -eq 'portable').pending -eq $true) 'Timeout did not trigger pending'
    $app.program = "$base/本地 工具/probe.exe"
    $cfg = Invoke-Bridge 'save' @{original='portable';revision=$cfg.revision;app=$app}
    $second = Invoke-Client @('restart','portable') | ConvertFrom-Json
    Assert-True ((Get-Process -Id $second.current.pid).Path -eq $copy) 'Directory variable resolved incorrectly'
    $registered = Invoke-Client @('status','portable') | ConvertFrom-Json
    Assert-True ($registered.stop_timeout_secs -eq 2) 'Manager did not apply custom stop timeout'
    $saved = (Invoke-Bridge 'load').apps | Where-Object name -eq 'portable'
    Assert-True (!$saved.pending -and $saved.program -eq $app.program -and $saved.stop_timeout_secs -eq 2) 'Lost portable settings'
    Assert-True ((Get-Content $file -Raw).Contains($base)) 'Missing portable variable'
    Invoke-Client @('stop','portable') | Out-Null
    Invoke-Bridge 'remove' @{revision=$cfg.revision;name='portable'} | Out-Null
    Write-Output 'PASS relative executable, portable working and temp directories, timeout pending and restart'
}

function Test-CustomStop {
    $dir = New-Item -ItemType Directory "$run\停机 测试"
    $port = 39337
    Set-Content -LiteralPath "$dir\server.ps1" -Encoding ascii -Value @'
$ErrorActionPreference = 'Stop'
if ($env:OXMGR_DESKTOP_INTERNAL_STOP_V1) {exit 9}
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,39337)
try {
    $listener.Start()
    $end = [datetime]::UtcNow.AddSeconds(80)
    while (!(Test-Path "$PSScriptRoot\done") -and [datetime]::UtcNow -lt $end) {
        Start-Sleep -Milliseconds 60
    }
} finally { $listener.Stop() }
'@
    Set-Content -LiteralPath "$dir\stop.ps1" -Encoding ascii -Value @'
$ErrorActionPreference = 'Stop'
if (!$env:OXMGR_SERVICE_PID -or $env:OXMGR_DESKTOP_INTERNAL_STOP_V1) {exit 8}
$mode = Get-Content "$PSScriptRoot\mode"
if ($mode -eq 'error') {exit 7}
if ($mode -eq 'timeout') {Start-Sleep -Seconds 20; exit 6}
Set-Content -LiteralPath "$PSScriptRoot\done" -Value $env:OXMGR_SERVICE_PID
'@
    $pwsh = (Join-Path $PSHOME 'pwsh.exe').Replace('\','/')
    $app = @{
        name='custom-stop'
        program=$pwsh
        args='-NoProfile -NonInteractive -File server.ps1'
        cwd='停机 测试'
        env=@{}
        restart_policy='never'
        desktop_port=$port
        desktop_stop_command="'$pwsh' -NoProfile -NonInteractive -File stop.ps1"
        stop_timeout_secs=3
    }
    $cfg = Invoke-Bridge 'load'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    $occupied = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$port)
    try {
        $occupied.Start()
        $failure = Invoke-Client @('start','custom-stop') -Fail
        Assert-True ($failure.Contains('占用')) 'Port check failed'
    } finally { $occupied.Stop() }
    try {
        $start = Invoke-Client @('start','custom-stop') | ConvertFrom-Json
        $expected = $start.current.pid
        Assert-True ((Get-NetTCPConnection -LocalPort $port -State Listen).OwningProcess -eq $expected) 'Wrong service listener'
        $app.desktop_stop_command = './missing/stop.exe'
        $cfg = Invoke-Bridge 'save' @{original='custom-stop';revision=$cfg.revision;app=$app}
        Assert-True (($cfg.apps | Where-Object name -eq 'custom-stop').pending) 'Stop command change missing pending flag'
        Invoke-Client @('restart','custom-stop') -Fail | Out-Null
        foreach ($mode in 'error','timeout') {
            Set-Content "$dir\mode" $mode
            $failure = Invoke-Client @('stop','custom-stop') -Fail
            $reason = if ($mode -eq 'error') {'返回'} else {'超时'}
            Assert-True ($failure.Contains($reason)) "Unexpected stop error $failure"
            Assert-True ((Get-NetTCPConnection -LocalPort $port -State Listen).OwningProcess -eq $expected) 'Service killed after stop failure'
        }
        Set-Content "$dir\mode" 'ok'
        Invoke-Client @('stop','custom-stop') | Out-Null
        Assert-True ((Get-Content "$dir\done") -eq $expected -and !(Get-Process -Id $expected -ErrorAction SilentlyContinue)) 'Graceful stop failed'
    } finally {
        Set-Content "$dir\mode" 'ok'
        if (!(Test-Path "$dir\done")) { Set-Content "$dir\done" 'finish' }
    }
    Invoke-Bridge 'remove' @{name='custom-stop';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS TCP conflict, readiness, running stop command retained, failure and timeout preserve PID, native exit'
}

function Assert-RedisOwner([int]$Port, [int]$ManagedId, [string]$Server) {
    $owner = @(Get-NetTCPConnection -State Listen -LocalPort $Port)
    Assert-True ($owner.Count -eq 1 -and $owner[0].OwningProcess -eq $ManagedId -and $owner[0].LocalAddress -eq '127.0.0.1') 'Wrong Redis owner'
    Assert-True ((Get-Process -Id $ManagedId).Path -eq $Server) 'Redis path mismatch'
}

function Test-RedisReadback([int]$Port, [int]$ManagedId, [string]$Server, [string]$Password, [switch]$Write) {
    Assert-RedisOwner $Port $ManagedId $Server
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$Port)
    try {
        Assert-RedisOwner $Port $ManagedId $Server
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        $reader = [IO.StreamReader]::new($stream)
        if ($Password) {
            $auth = $utf.GetBytes("AUTH $Password`r`n")
            $stream.Write($auth,0,$auth.Length)
            Assert-True ($reader.ReadLine() -eq '+OK') 'Isolated Redis AUTH failed'
        }
        if ($Write) {
            $set = $utf.GetBytes("SET shutdown-test saved`r`n")
            $stream.Write($set,0,$set.Length)
            Assert-True ($reader.ReadLine() -eq '+OK') 'Failed to set isolated Redis key'
        } else {
            $read = $utf.GetBytes("GET shutdown-test`r`n")
            $stream.Write($read,0,$read.Length)
            Assert-True ($reader.ReadLine() -eq '$5' -and $reader.ReadLine() -eq 'saved') 'Redis shutdown did not preserve the isolated key'
        }
    } finally { $client.Dispose() }
}

function Test-RedisLifecycle {
    $redisExe = (Resolve-Path -LiteralPath $TestRedis).Path
    Assert-True ((Split-Path $redisExe -Leaf) -ieq 'redis-server.exe') 'Invalid test Redis binary'
    $redisCli = Join-Path (Split-Path -Parent $redisExe) 'redis-cli.exe'
    Assert-True (Test-Path -LiteralPath $redisCli -PathType Leaf) 'Place redis-cli.exe beside redis-server.exe'
    $dir = New-Item -ItemType Directory "$run\redis"
    $port = 38818
    $password = [guid]::NewGuid().ToString('N')
    $redisFile = "$dir\redis.conf"
    $settings = "bind 127.0.0.1`nport $port`nrequirepass $password`ndir ./`ndbfilename isolated.rdb`nsave `"`"`n"
    [IO.File]::WriteAllText($redisFile,$settings,$utf)
    $server = "$dir\redis-server.exe"
    Copy-Item -LiteralPath $redisExe,$redisCli -Destination $dir.FullName
    Copy-Item -LiteralPath "$PSScriptRoot\..\..\examples\redis-stop.ps1" -Destination $dir.FullName
    $powershell = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe').Replace('\','/')
    $app = @{
        name='isolated-redis'
        desktop_port=$port
        desktop_stop_command="'$powershell' -NoProfile -NonInteractive -File redis-stop.ps1 -Config redis.conf"
        allow_force_kill=$false
        stop_timeout_secs=45
        program=$server
        args='redis.conf'
        cwd=$dir.FullName
        env=@{TEMP="$dir\tmp";TMP="$dir\tmp"}
        restart_policy='never'
    }
    $before = Invoke-Bridge 'load'
    $saved = Invoke-Bridge 'save' @{original='';revision=$before.revision;app=$app}
    $selected = (Invoke-Bridge 'load').apps | Where-Object name -eq $app.name
    Assert-True ($selected.desktop_stop_command -eq $app.desktop_stop_command -and $selected.desktop_port -eq $port -and !$selected.allow_force_kill) 'Redis custom command did not round-trip'
    $occupied = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$port)
    try {
        $occupied.Start()
        $failure = Invoke-Client @('start','isolated-redis') -Fail
        Assert-True ($failure.Contains('占用')) 'Port check failed'
    } finally { $occupied.Stop() }
    $start = Invoke-Client @('start','isolated-redis') | ConvertFrom-Json
    $redisPid = $start.current.pid
    Test-RedisReadback $port $redisPid $server $password -Write
    foreach ($file in "$run\oxfile.toml","$run\state\state.json") {
        Assert-True (!(Get-Content -LiteralPath $file -Raw).Contains($password)) 'Redis password leaked to manager files'
    }
    $foreign = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
    try {
        $foreign.Start()
        [IO.File]::WriteAllText($redisFile,$settings.Replace("port $port","port $($foreign.LocalEndpoint.Port)"),$utf)
        $rejected = Invoke-Client @('stop','isolated-redis') -Fail
        Assert-True ($rejected.Contains('78') -and !$foreign.Pending()) 'Port mismatch not rejected by stop script'
        Assert-RedisOwner $port $redisPid $server
        [IO.File]::WriteAllText($redisFile,$settings.Replace($password,'invalid'),$utf)
        $rejected = Invoke-Client @('stop','isolated-redis') -Fail
        Assert-True ($rejected.Contains('78') -and !$rejected.Contains($password) -and !$rejected.Contains('invalid')) 'Bad password not rejected by stop script'
        Test-RedisReadback $port $redisPid $server $password
    } finally {
        $foreign.Stop()
        [IO.File]::WriteAllText($redisFile,$settings,$utf)
    }
    Write-Output 'PASS Redis port conflict, script veto for wrong port and wrong password, unchanged live PID and test key'
    $restarted = Invoke-Client @('restart','isolated-redis') | ConvertFrom-Json
    Assert-True ($restarted.stopResult -eq 'normal' -and $restarted.current.pid -ne $redisPid -and (Get-Item "$dir\isolated.rdb").Length -gt 0) 'Redis restart failed to save'
    Test-RedisReadback $port $restarted.current.pid $server $password
    Invoke-Client @('stop','isolated-redis') | Out-Null
    Assert-True (!(Get-Process -Id $restarted.current.pid -ErrorAction SilentlyContinue)) 'Redis still running'
    Assert-True ((Get-Record 'isolated-redis').last_stop_method -eq 'normal') 'Script shutdown was not recorded as normal'
    Assert-True (Test-Path "$dir\tmp") 'Missing local temp'
    $removed = Invoke-Bridge 'remove' @{name='isolated-redis';revision=$saved.revision}
    Write-Output 'PASS authenticated Redis via Windows PowerShell stop script, SHUTDOWN SAVE, restart and RDB readback'
    $script:redisSettings = @{App=$app;Password=$password;Port=$port}
    $local = $app.Clone()
    $local.name = 'local-cache'
    $local.desktop_stop_command = './redis/redis-cli.exe -h 127.0.0.1 -p ${OXMGR_SERVICE_PORT} SHUTDOWN SAVE'
    $local.args = 'local.conf'
    [IO.File]::WriteAllText("$dir\local.conf",$settings.Replace("requirepass $password`n",'').Replace('isolated.rdb','local.rdb'),$utf)
    $saved = Invoke-Bridge 'save' @{original='';revision=$removed.revision;app=$local}
    $started = Invoke-Client @('start',$local.name) | ConvertFrom-Json
    Test-RedisReadback $port $started.current.pid $server '' -Write
    $restarted = Invoke-Client @('restart',$local.name) | ConvertFrom-Json
    Assert-True ($restarted.stopResult -eq 'normal' -and $restarted.current.pid -ne $started.current.pid -and (Get-Item "$dir\local.rdb").Length -gt 0) 'Redis CLI restart failed to save'
    Test-RedisReadback $port $restarted.current.pid $server ''
    Invoke-Client @('stop',$local.name) | Out-Null
    Assert-True ((Get-Record $local.name).last_stop_method -eq 'normal' -and !(Get-Process -Id $restarted.current.pid -ErrorAction SilentlyContinue)) 'Redis CLI did not stop the managed process'
    Invoke-Bridge 'remove' @{name=$local.name;revision=$saved.revision} | Out-Null
    Write-Output 'PASS loopback Redis without password, redis-cli port placeholder, normal restart, RDB readback and stop'
}

function Test-Recovery {
    $data = $script:redisSettings
    $saved = Invoke-Bridge 'load'
    Invoke-Bridge 'save' @{original='';revision=$saved.revision;app=$data.App} | Out-Null
    $future = [DateTime]::UtcNow.AddHours(1)
    $plan = @{
        name='after-crash'
        program='./probe.exe'
        cwd=$run.FullName
        args='job 100'
        schedule=$future.ToString('mm HH') + ' * * *'
        env=@{}
        restart_policy='never'
    }
    $cfg = Invoke-Bridge 'load'
    Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$plan} | Out-Null
    Invoke-Client @('start',$plan.name) | Out-Null
    Assert-True ((Get-Record $plan.name).next_run_at -gt 0) 'Missing armed job'
    $started = Invoke-Client @('start','isolated-redis') | ConvertFrom-Json
    $proc = Get-Process -Id $started.current.pid
    $null = $proc.Handle
    Assert-RedisOwner $data.Port $proc.Id $data.App.program
    Assert-True ((Get-TestDaemon).Id -eq $daemon.Id) 'Unexpected test daemon'
    $state = "$run\state\state.json"
    $before = (Get-FileHash $state).Hash
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1',$data.Port)
        Assert-RedisOwner $data.Port $proc.Id $data.App.program
        $client.ReceiveTimeout = 3000
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        $reader = [IO.StreamReader]::new($stream)
        $auth = $utf.GetBytes("AUTH $($data.Password)`r`n")
        $stream.Write($auth,0,$auth.Length)
        Assert-True ($reader.ReadLine() -eq '+OK') 'Test recovery AUTH failed'
        $set = $utf.GetBytes("SET recovery-test saved`r`n")
        $stream.Write($set,0,$set.Length)
        Assert-True ($reader.ReadLine() -eq '+OK') 'Failed to write isolated test key'
        try {
            $daemon.Kill()
            Assert-True ($daemon.WaitForExit(5000)) 'Isolated daemon still running'
            Assert-True (!$proc.HasExited) 'Redis unexpectedly terminated with daemon'
            $errorText = Invoke-Client @('daemon','run') -Fail
            Assert-True ($errorText.Contains("PID $($proc.Id)") -and !$proc.HasExited) 'Live PID guard failed'
            Assert-True ((Get-FileHash $state).Hash -eq $before) 'State was overwritten despite live PID'
        } finally {
            if (!$proc.HasExited) {
                $stop = $utf.GetBytes("SHUTDOWN SAVE`r`n")
                $stream.Write($stop,0,$stop.Length)
                Assert-True ($proc.WaitForExit(15000) -and $proc.ExitCode -eq 0) "Unexpected isolated Redis exit $($proc.ExitCode)"
            }
        }
    } finally { $client.Dispose() }
    $script:daemon = Start-Client @('daemon','run')
    for ($i=0;$i -lt 40 -and !$daemon.HasExited;$i++) {
        if (@(Get-Listeners).Count -eq 2) {break}
        Start-Sleep -Milliseconds 100
    }
    Assert-True ((Get-TestDaemon).Id -eq $daemon.Id) 'Recovery daemon missing'
    $live = Invoke-Bridge 'inspect'
    Assert-True ($live.Count -eq 0 -and (Get-FileHash "$state.before-recovery").Hash -eq $before) 'Unwanted automatic launch or missing recovery backup'
    $cold = Get-Record $plan.name
    Assert-True ($cold.status -eq 'stopped' -and !$cold.next_run_at) 'Scheduled job rearmed on cold start'
    Invoke-Client @('start',$plan.name) | Out-Null
    Assert-True ((Get-Record $plan.name).next_run_at -gt 0) 'Manual job reactivation failed'
    Invoke-Client @('stop',$plan.name) | Out-Null
    $restored = Invoke-Client @('start','isolated-redis') | ConvertFrom-Json
    Assert-RedisOwner $data.Port $restored.current.pid $data.App.program
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$data.Port)
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        $reader = [IO.StreamReader]::new($stream)
        $read = $utf.GetBytes("AUTH $($data.Password)`r`nGET recovery-test`r`n")
        $stream.Write($read,0,$read.Length)
        Assert-True ($reader.ReadLine() -eq '+OK' -and $reader.ReadLine() -eq '$5' -and $reader.ReadLine() -eq 'saved') 'Redis did not recover the isolated key'
    } finally { $client.Dispose() }
    Stop-TestDaemon
    $occupied = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$panelPort)
    try {
        $occupied.Start()
        $conflict = Invoke-Client @('daemon','run') -Fail
        Assert-True ($conflict.Contains('面板端口已占用')) 'Panel conflict was ignored'
    } finally { $occupied.Stop() }
    Assert-True (!(Get-Listeners)) 'Test listeners leaked'
    if ((Get-Process -Id $restored.current.pid -ErrorAction SilentlyContinue) -eq $null) {
        Remove-Item -LiteralPath (Join-Path $data.App.cwd 'redis.conf')
    }
    Write-Output 'PASS daemon crash isolation, live PID guard, state backup, cold start stays stopped, port conflict'
}

function Test-ExitScope {
    $before = Invoke-Bridge 'load'
    foreach ($name in 'external','owned') {
        $app = @{
            name=$name
            program='./probe.exe'
            args='serve'
            desktop_stop_command='./probe.exe stop'
            cwd=$run.FullName
            env=@{}
            restart_policy='never'
        }
        if ($name -eq 'owned') {
            $app.Remove('desktop_stop_command')
            $app.args = 'ignore'
            $app.allow_force_kill = $true
            $app.stop_timeout_secs = 2
        }
        $before = Invoke-Bridge 'save' @{original='';revision=$before.revision;app=$app}
    }
    $external = Invoke-Client @('start','external') | ConvertFrom-Json
    $managerId = $daemon.Id
    foreach ($mode in 'owned','window','all') {
        Set-Content "$run\verification.marker" $mode -Encoding utf8NoBOM
        Invoke-Client @('--verify-window') | Out-Null
        if ($mode -eq 'all') {
            Assert-True ($daemon.WaitForExit(5000)) 'All services stopped but daemon remained'
            Assert-True (!(Get-Process -Id $external.current.pid -ErrorAction SilentlyContinue)) 'External service survived stop-all'
            break
        }
        Assert-True ((Get-TestDaemon).Id -eq $managerId) 'Daemon changed after closing window'
        $live = Invoke-Bridge 'inspect'
        Assert-True ($live.Count -eq 1 -and $live[0].pid -eq $external.current.pid) 'Wrong service stopped'
        $owned = Invoke-Client @('status','owned') | ConvertFrom-Json
        Assert-True ($owned.status -eq 'stopped' -and $owned.last_started_at -and $owned.last_stop_method -eq 'forced') 'Missing owned service history'
    }
    Write-Output 'PASS reconnect, stop this window only, close window only, stop all and exit'
    if (!$TestRedis) {return}
    $script:daemon = Start-Client @('daemon','run')
    for ($i=0;$i -lt 40 -and !$daemon.HasExited;$i++) {
        if (@(Get-Listeners).Count -eq 2) {break}
        Start-Sleep -Milliseconds 100
    }
    Assert-True ((Get-TestDaemon).Id -eq $daemon.Id) 'Failed to reopen test daemon'
}

function Test-Batch {
    $file = "$run\oxfile.toml"
    $previous = Get-Content $file -Raw
    $cfg = Invoke-Bridge 'load'
    foreach ($name in 'batch-a','bad-path','batch-b') {
        $app = @{
            name=$name
            program=if ($name -eq 'bad-path') {'missing-test.exe'} else {'./probe.exe'}
            args=if ($name -eq 'batch-b') {'ignore'} else {'serve'}
            allow_force_kill=($name -eq 'batch-b')
            stop_timeout_secs=2
            cwd='中文 目录'
            env=@{}
            restart_policy='never'
        }
        $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    }
    Set-Content "$run\verification.marker" 'batch' -Encoding utf8NoBOM
    $result = Invoke-Client @('--verify-window')
    Assert-True ($result -eq 'panel=true') 'Batch test failed'
    $locations = Get-Content "$run\locations.log"
    Assert-True ($locations.Count -eq 3 -and $locations[0].EndsWith('oxfile.toml') -and $locations[1].EndsWith('中文 目录') -and $locations[2].EndsWith('state\logs')) 'Wrong location'
    $live = @(Invoke-Client @('list','--json') | ConvertFrom-Json | ForEach-Object {$_})
    Assert-True ($live.Count -eq 2 -and !($live | Where-Object pid)) 'Unexpected batch result'
    Assert-True ((Get-Item "$run\state\logs\batch-a.out.log").Length -gt 0 -and
        (Get-Item "$run\state\logs\batch-b.out.log").Length -eq 0) 'Unexpected cleared files'
    Invoke-Bridge 'forget' @{name=$live[0].name;id=$live[0].id;revision=$cfg.revision} -Fail | Out-Null
    [IO.File]::WriteAllText($file,$previous,$utf)
    $cfg = Invoke-Bridge 'load'
    Invoke-Bridge 'forget' @{name=$live[0].name;id=99999;revision=$cfg.revision} -Fail | Out-Null
    Set-Content "$run\verification.marker" 'forget' -Encoding utf8NoBOM
    $result = Invoke-Client @('--verify-window')
    Assert-True ($result -eq 'panel=true' -and (Invoke-Client @('list','--json')) -eq '[]') 'Orphan removal failed'
    Assert-True ((Get-Content $file -Raw) -ceq $previous -and (Test-Path "$run\state\logs\batch-a.out.log")) 'Orphan removal changed config or removed logs'
    Write-Output 'PASS selective batch, partial failure, folder targets, stale and configured records protected'
    $custom = @'

[[apps]]
name = "custom"
command = "./probe.exe serve"
desktop_stop_command = "./probe.exe stop"
restart_policy = "never"
[apps.logs]
stdout = "custom-output.log"
'@
    [IO.File]::WriteAllText($file,$previous + $custom,$utf)
    Invoke-Client @('start','custom') | Out-Null
    Invoke-Client @('stop','custom') | Out-Null
    $record = Invoke-Client @('status','custom') | ConvertFrom-Json
    $before = (Get-FileHash "$run\custom-output.log").Hash
    $target = @{name='custom';id=$record.id;pid=$null;started=$record.last_started_at}
    $err = Invoke-Bridge 'clearLogs' @{expected=$target} -Fail
    Assert-True ($err.Contains('默认') -and (Get-FileHash "$run\custom-output.log").Hash -eq $before) 'Custom log not protected'
    $cfg = Invoke-Bridge 'load'
    Invoke-Bridge 'remove' @{revision=$cfg.revision;name='custom'} | Out-Null
    Write-Output 'PASS disk clear confirmation, stopped service only, custom path rejected'
}
