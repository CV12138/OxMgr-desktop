function Get-Record([string]$Name) {
    Invoke-Client @('status',$Name) | ConvertFrom-Json
}

function Test-CronRestart {
    $dir = New-Item -ItemType Directory "$run\cron"
    $app = @{
        name='rotate'
        program='./probe.exe'
        args='serve 39339'
        desktop_port=39339
        cwd='cron'
        env=@{}
        restart_policy='on_failure'
        desktop_stop_command='./probe.exe stop'
        stop_timeout_secs=3
        cron_restart='*/3 * * * * *'
    }
    $cfg = Invoke-Bridge 'load'
    $app.schedule = '* * * * *'
    Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app} -Fail | Out-Null
    $app.Remove('schedule')
    Set-Content "$dir\stop.mode" 'error'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    $first = (Invoke-Client @('start','rotate') | ConvertFrom-Json).current.pid
    try {
        Wait-Condition 'cron refusal' { (Get-Record 'rotate').last_error -like '*定时重启失败*' }
        $old = Get-Record 'rotate'
        Assert-True ($old.pid -eq $first -and $old.status -eq 'running' -and !$old.restart_count) 'Failed cron restart lost process'
    } finally { Set-Content "$dir\stop.mode" 'ok' }
    Start-Sleep -Seconds 4
    $paused = Get-Record 'rotate'
    Assert-True ($paused.pid -eq $first -and !$paused.next_cron_restart -and $paused.last_error.Contains('暂停自动重启')) 'Failed cron retried'
    $first = (Invoke-Client @('restart','rotate') | ConvertFrom-Json).current.pid
    Wait-Condition 'successful cron restart' { (Get-Record 'rotate').restart_count -ge 1 }
    $new = Get-Record 'rotate'
    Assert-True ($new.pid -and $new.pid -ne $first -and !$new.last_error -and $new.next_cron_restart) 'Cron did not replace process'
    Assert-True ((Get-NetTCPConnection -LocalPort 39339 -State Listen).OwningProcess -eq $new.pid) 'Wrong listener after automatic restart'
    Wait-Condition 'cron start log' { (Get-Content "$dir\events.txt") -contains "start $($new.pid)" }
    $events = @(Get-Content "$dir\events.txt")
    $ended = $events.IndexOf("exit $first")
    Assert-True ($ended -gt 0 -and $events.IndexOf("start $($new.pid)") -gt $ended) 'New process launched before old exit'
    Invoke-Client @('stop','rotate') | Out-Null
    Start-Sleep -Seconds 4
    $record = Get-Record 'rotate'
    Assert-True (!$record.pid -and !$record.next_cron_restart -and $record.status -eq 'stopped') 'Cron revived stopped service'
    Invoke-Bridge 'remove' @{name='rotate';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS cron refused conflict, preserved failed stop, next cycle replaced PID after exit, manual stop disarmed cron'
}

function Test-Schedule {
    $dir = New-Item -ItemType Directory "$run\scheduled"
    $app = @{
        name='periodic'
        program='./probe.exe'
        args='job 2550'
        cwd='scheduled'
        env=@{}
        restart_policy='always'
        schedule='*/2 * * * * *'
    }
    $cfg = Invoke-Bridge 'load'
    $app.schedule='bad schedule'
    Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app} -Fail | Out-Null
    $app.schedule='*/2 * * * * *'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    Start-Sleep -Milliseconds 2200
    Assert-True (!(Test-Path "$dir\events.txt")) 'Saved job started without activation'
    $job = Invoke-Client @('start','periodic') | ConvertFrom-Json
    Assert-True (!$job.current.pid) 'Scheduled job spawned immediately'
    Wait-Condition 'second scheduled run' { (Get-Record 'periodic').job_runs.Count -ge 2 }
    Set-Content "$dir\job.mode" 'error'
    Wait-Condition 'scheduled error exit' { (Get-Record 'periodic').job_runs[-1].exit_code -eq 6 }
    Set-Content "$dir\job.mode" 'ok'
    Wait-Condition 'success after scheduled failure' {
        $record = Get-Record 'periodic'
        $record.status -eq 'scheduled' -and $record.job_runs[-1].success
    }
    Invoke-Client @('stop','periodic') | Out-Null
    $paused = Get-Record 'periodic'
    Assert-True ($paused.status -eq 'stopped' -and !$paused.next_run_at) 'Paused schedule still armed'
    $events = Get-Content "$dir\events.txt"
    Assert-True ($events.Count -ge 8 -and $events.Count % 2 -eq 0) 'Missing job events'
    for ($i=0; $i -lt $events.Count; $i+=2) {
        Assert-True ($events[$i].StartsWith('begin ') -and $events[$i+1] -eq $events[$i].Replace('begin ','end ')) 'Overlapping jobs'
    }
    Start-Sleep -Milliseconds 2400
    Assert-True ((Get-Content "$dir\events.txt").Count -eq $events.Count) 'Paused job still running'
    $resumed = Invoke-Client @('start','periodic') | ConvertFrom-Json
    Assert-True (!$resumed.current.pid -and $resumed.current.id -eq $job.current.id) 'Resume launched immediately'
    Wait-Condition 'resumed job history' {
        $record = Get-Record 'periodic'
        $record.status -eq 'scheduled' -and $record.job_runs.Count -gt $paused.job_runs.Count
    }
    Invoke-Client @('stop','periodic') | Out-Null
    $app.args = 'serve'
    $app.desktop_stop_command = './probe.exe stop'
    $cfg = Invoke-Bridge 'save' @{original='periodic';revision=$cfg.revision;app=$app}
    Invoke-Client @('start','periodic') | Out-Null
    Wait-Condition 'job waiting for explicit stop' { (Get-Record 'periodic').pid }
    $running = Get-Record 'periodic'
    Invoke-Client @('stop','periodic') | Out-Null
    $ended = Get-Record 'periodic'
    Assert-True ($ended.status -eq 'stopped' -and !$ended.pid -and $ended.job_runs[-1].success -and $ended.job_runs[-1].exit_code -eq 0) 'Stopped run missing from job history'
    Assert-True ((Get-Content "$dir\events.txt") -contains "exit $($running.pid)") 'Job bypassed stop command'
    Invoke-Bridge 'remove' @{name='periodic';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS recurring UTC job, no overlap, nonzero exit, history retained, pause and resume'
}

function Test-Health {
    $dir = New-Item -ItemType Directory "$run\health"
    $app = @{
        name='watch'
        program='./probe.exe'
        args='serve'
        cwd='health'
        env=@{}
        restart_policy='never'
        desktop_stop_command='./probe.exe stop'
        stop_timeout_secs=3
        health_cmd='./probe.exe check private-marker'
        health_interval_secs=1
        health_timeout_secs=2
        health_max_failures=2
        max_restarts=1
    }
    $cfg = Invoke-Bridge 'load'
    $app.schedule = '* * * * *'
    Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app} -Fail | Out-Null
    $app.Remove('schedule')
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    $first = (Invoke-Client @('start','watch') | ConvertFrom-Json).current.pid
    try {
        Wait-Condition 'initial healthy' { (Get-Record 'watch').health_status -eq 'healthy' }
        $stamp = (Get-Record 'watch').last_health_check
        Wait-Condition 'repeated health' { (Get-Record 'watch').last_health_check -gt $stamp }
        $public = (Invoke-WebRequest "http://127.0.0.1:$panelPort/api/processes").Content
        Assert-True (!$public.Contains('private-marker')) 'Health command leaked to HTTP'
        Set-Content "$dir\health.mode" 'timeout'
        Wait-Condition 'probe timeout' { (Get-Record 'watch').last_health_error -like '*超时*' }
        Set-Content "$dir\health.mode" 'ok'
        Wait-Condition 'recovered health' { (Get-Record 'watch').health_status -eq 'healthy' }
        $ok = Get-Record 'watch'
        Assert-True ($ok.pid -eq $first -and !$ok.health_failures) 'Failed to reset failures'
        Set-Content "$dir\health.mode" 'error'
        Wait-Condition 'unhealthy' { (Get-Record 'watch').health_failures -eq 1 }
        Assert-True ((Get-Record 'watch').pid -eq $first) 'Restart before threshold'
        Wait-Condition 'restart after failures' { (Get-Record 'watch').restart_count -eq 1 }
        Set-Content "$dir\health.mode" 'ok'
        Wait-Condition 'new PID healthy' { (Get-Record 'watch').health_status -eq 'healthy' }
        $second = (Get-Record 'watch').pid
        Assert-True ($second -and $second -ne $first) 'No replacement'
        $events = @(Get-Content "$dir\events.txt")
        Assert-True ($events.Contains("stop $first") -and $events.IndexOf("exit $first") -gt 0 -and $events.IndexOf("exit $first") -lt $events.IndexOf("start $second")) 'Health restart bypassed helper'
        Set-Content "$dir\health.mode" 'error'
        Wait-Condition 'budget stop' { (Get-Record 'watch').status -eq 'errored' }
        $final = Get-Record 'watch'
        Assert-True ($final.last_stopped_at -and $final.last_exit_code -eq 0 -and !$final.next_health_check) 'Missing actual exit metadata'
    Assert-True (!$final.pid -and $final.last_error.Contains('重启上限') -and (Get-Content "$dir\events.txt") -contains "exit $second") 'Budget did not stop service normally'
        foreach ($limit in 0,2) {
            $app.max_restarts = $limit
            $app.restart_policy = 'always'
            $app.health_max_failures = 1
            $cfg = Invoke-Bridge 'save' @{original='watch';revision=$cfg.revision;app=$app}
            Set-Content "$dir\stop.mode" 'error'
            $old = (Invoke-Client @('start','watch') | ConvertFrom-Json).current.pid
            Wait-Condition 'pause on failed stop' { (Get-Record 'watch').last_error -like '*暂停自动重启*' }
            Set-Content "$dir\stop.mode" 'ok'
            Start-Sleep -Seconds 3
            $paused = Get-Record 'watch'
            Assert-True ($paused.pid -eq $old -and $paused.status -eq 'running' -and $paused.health_failures -ge 2) 'Auto retry or lost monitoring'
            Assert-True (@(Get-Content "$dir\events.txt" | Where-Object { $_ -eq "stop $old" }).Count -eq 1) 'Repeated stop after failure'
            Invoke-Client @('stop','watch') | Out-Null
        }
        $app.cron_restart = '*/2 * * * * *'
        Set-Content "$dir\stop.mode" 'error'
        $cfg = Invoke-Bridge 'save' @{original='watch';revision=$cfg.revision;app=$app}
        $old = (Invoke-Client @('start','watch') | ConvertFrom-Json).current.pid
        Wait-Condition 'one failed attempt across triggers' { (Get-Record 'watch').last_error -like '*暂停自动重启*' }
        Set-Content "$dir\stop.mode" 'ok'
        Start-Sleep -Seconds 3
        $paused = Get-Record 'watch'
        Assert-True ($paused.pid -eq $old -and !$paused.next_cron_restart -and $paused.health_failures -gt 0) 'Health and cron failed to share pause'
        Assert-True (@(Get-Content "$dir\events.txt" | Where-Object { $_ -eq "stop $old" }).Count -eq 1) 'Repeated helper after paused automation'
        Set-Content "$dir\$old.stop" 'delayed'
        Wait-Condition 'late exit while paused' { (Get-Record 'watch').status -eq 'stopped' }
        Start-Sleep -Seconds 3
        Assert-True (!(Get-Record 'watch').pid) 'Always restarted after late exit'
        $app.Remove('cron_restart')
        Set-Content "$dir\health.mode" 'timeout'
        $app.health_timeout_secs = 8
        $cfg = Invoke-Bridge 'save' @{original='watch';revision=$cfg.revision;app=$app}
        $old = (Invoke-Client @('start','watch') | ConvertFrom-Json).current.pid
        Wait-Condition 'slow check started' { (Get-Content "$dir\events.txt") -contains "check $old" }
        $elapsed = Measure-Command { Invoke-Client @('stop','watch') | Out-Null }
        Assert-True ($elapsed.TotalSeconds -lt 6) 'Slow health check blocked stop'
        Set-Content "$dir\health.mode" 'ok'
        $new = (Invoke-Client @('start','watch') | ConvertFrom-Json).current.pid
        Start-Sleep -Seconds 9
        $current = Get-Record 'watch'
        Assert-True ($current.pid -eq $new -and $current.health_status -eq 'healthy') 'Stale health check affected new instance'
        Invoke-Client @('stop','watch') | Out-Null
    } finally {
        Set-Content "$dir\health.mode" 'ok'
        Set-Content "$dir\stop.mode" 'ok'
    }
    Invoke-Bridge 'remove' @{name='watch';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS periodic health, timeout recovery, threshold, safe restart, budget stop, failure pause, slow and stale checks'
}

function Test-ExitPolicies {
    $dir = New-Item -ItemType Directory "$run\policies"
    $app = @{
        name='policy'
        program='./probe.exe'
        args='serve'
        cwd='policies'
        env=@{}
        desktop_stop_command='./probe.exe stop'
        stop_timeout_secs=3
        max_restarts=2
    }
    $cfg = Invoke-Bridge 'load'
    foreach ($policy in 'never','on_failure','always') {
        $app.restart_policy = $policy
        $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
        $old = (Invoke-Client @('start','policy') | ConvertFrom-Json).current.pid
        $signal = if ($policy -eq 'always') {'stop'} else {'fail'}
        Set-Content "$dir\$old.$signal" 'end'
        if ($policy -eq 'never') {
            Wait-Condition 'no automatic recovery' { (Get-Record 'policy').status -eq 'crashed' }
            Assert-True (!(Get-Record 'policy').pid) 'Unexpected restart'
        } else {
            Wait-Condition 'restart on exit' {
                $state = Get-Record 'policy'
                $state.pid -and $state.pid -ne $old
            }
            if ($policy -eq 'on_failure') {
                $new = (Get-Record 'policy').pid
                Set-Content "$dir\$new.stop" 'end'
                Wait-Condition 'normal exit stays stopped' { (Get-Record 'policy').status -eq 'stopped' }
            } else {
                Invoke-Client @('stop','policy') | Out-Null
                Start-Sleep -Milliseconds 600
                Assert-True (!(Get-Record 'policy').pid) 'Explicit stop overruled by always'
            }
        }
        $cfg = Invoke-Bridge 'remove' @{name='policy';revision=$cfg.revision}
    }
    Write-Output 'PASS never, on_failure, always and manual stop precedence'
}

function Test-ForceAutomation {
    $dir = New-Item -ItemType Directory "$run\auto-stop"
    $app = @{
        name='auto-stop'
        program='./probe.exe'
        args='ignore'
        cwd='auto-stop'
        env=@{}
        restart_policy='never'
        stop_timeout_secs=1
        allow_force_kill=$true
        cron_restart='*/5 * * * * *'
    }
    $cfg = Invoke-Bridge 'load'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    $first = (Invoke-Client @('start',$app.name) | ConvertFrom-Json).current.pid
    Wait-Condition 'forced cron restart' { (Get-Record $app.name).restart_count -ge 1 }
    $next = Get-Record $app.name
    Assert-True ($next.pid -and $first -ne $next.pid -and $next.last_stop_method -eq 'forced' -and !(Get-Process -Id $first -ErrorAction SilentlyContinue)) 'Cron ignored force policy'
    Wait-Condition 'cron replacement ready' { (Get-Content "$dir\events.txt") -contains "start $($next.pid)" }
    Invoke-Client @('stop',$app.name) | Out-Null
    $app.Remove('cron_restart')
    $app.schedule = '*/2 * * * * *'
    $cfg = Invoke-Bridge 'save' @{original=$app.name;revision=$cfg.revision;app=$app}
    Invoke-Client @('start',$app.name) | Out-Null
    Wait-Condition 'long-running job' {
        $job = Get-Record $app.name
        $job.pid -and (Get-Content "$dir\events.txt") -contains "start $($job.pid)"
    }
    Invoke-Client @('stop',$app.name) | Out-Null
    $job = Get-Record $app.name
    Assert-True (!$job.pid -and !$job.next_run_at -and $job.last_stop_method -eq 'forced' -and !$job.job_runs[-1].success -and $job.job_runs[-1].exit_code -eq 1) 'Forced job reported success'
    $app.Remove('schedule')
    $app.args = 'serve'
    $app.desktop_stop_command = './probe.exe stop'
    $app.health_cmd = './probe.exe check'
    $app.health_max_failures = 1
    $app.health_interval_secs = 2
    $app.health_timeout_secs = 2
    $app.max_restarts = 1
    Set-Content "$dir\stop.mode" 'error'
    Set-Content "$dir\health.mode" 'error'
    $cfg = Invoke-Bridge 'save' @{original=$app.name;revision=$cfg.revision;app=$app}
    $first = (Invoke-Client @('start',$app.name) | ConvertFrom-Json).current.pid
    Wait-Condition 'forced health restart' { (Get-Record $app.name).restart_count -eq 1 }
    $next = Get-Record $app.name
    Assert-True ($next.pid -and $first -ne $next.pid -and $next.last_stop_method -eq 'forced' -and !(Get-Process -Id $first -ErrorAction SilentlyContinue)) 'Health ignored force policy'
    Wait-Condition 'forced stop after health budget' { (Get-Record $app.name).status -eq 'errored' }
    $done = Get-Record $app.name
    Assert-True (!$done.pid -and $done.last_error.Contains('强制') -and $done.last_stop_method -eq 'forced' -and !(Get-Process -Id $next.pid -ErrorAction SilentlyContinue)) 'Health budget stop not confirmed'
    foreach ($id in $first,$next.pid) {
        Assert-True ((Get-Content "$dir\events.txt") -contains "stop $id") 'Health skipped custom command'
    }
    Invoke-Bridge 'remove' @{name=$app.name;revision=$cfg.revision} | Out-Null
    Write-Output 'PASS forced cron restart, active scheduled job failure history, health restart and exhausted budget stop'
}
