function Get-Record([string]$Name) {
    Invoke-Client @('status',$Name) | ConvertFrom-Json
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
