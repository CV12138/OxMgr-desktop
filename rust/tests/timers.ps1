function Get-Record([string]$Name) {
    Invoke-Client @('status',$Name) | ConvertFrom-Json
}

function Test-CronRestart {
    $dir = New-Item -ItemType Directory "$run\cron"
    $app = @{
        name='rotate'
        program='./probe.exe'
        args='serve'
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
        args='job 1550'
        cwd='scheduled'
        env=@{}
        restart_policy='always'
        schedule='* * * * * *'
    }
    $cfg = Invoke-Bridge 'load'
    $app.schedule='bad schedule'
    Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app} -Fail | Out-Null
    $app.schedule='* * * * * *'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    Start-Sleep -Milliseconds 1200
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
    Start-Sleep -Milliseconds 1600
    Assert-True ((Get-Content "$dir\events.txt").Count -eq $events.Count) 'Paused job still running'
    $resumed = Invoke-Client @('start','periodic') | ConvertFrom-Json
    Assert-True (!$resumed.current.pid -and $resumed.current.id -eq $job.current.id) 'Resume launched immediately'
    Wait-Condition 'resumed job history' {
        $record = Get-Record 'periodic'
        $record.status -eq 'scheduled' -and $record.job_runs.Count -gt $paused.job_runs.Count
    }
    Invoke-Client @('stop','periodic') | Out-Null
    Invoke-Bridge 'remove' @{name='periodic';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS recurring UTC job, no overlap, nonzero exit, history retained, pause and resume'
}
