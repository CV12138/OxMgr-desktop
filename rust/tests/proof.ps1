function Wait-Condition([string]$Label,[scriptblock]$Check,[int]$Seconds = 15) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        if (& $Check) {return}
        Start-Sleep -Milliseconds 140
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timeout waiting for $Label"
}

function Test-StopProof {
    $dir = New-Item -ItemType Directory "$run\proof"
    $port = 39338
    $app = @{
        name='proof'
        program='./probe.exe'
        args="serve $port"
        cwd='proof'
        env=@{}
        restart_policy='never'
        desktop_port=$port
        stop_timeout_secs=2
    }
    $cfg = Invoke-Bridge 'load'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    $warning = Invoke-Client @('start','proof') -Fail
    Assert-True ($warning.Contains('停止命令')) 'Missing opt-in warning'
    $target = (Invoke-Client @('start','proof','--allow-no-stop') | ConvertFrom-Json).current.pid
    try {
        $errorText = Invoke-Client @('stop','proof') -Fail
        Assert-True ($errorText.Contains('停止命令') -and (Get-Process -Id $target).Path -eq "$run\probe.exe") 'Unconfigured stop was not blocked'
    } finally {
        Set-Content "$dir\$target.stop" 'ok'
    }
    Wait-Condition 'external exit' { (Invoke-Bridge 'inspect').Count -eq 0 }
    $app.desktop_stop_command = './probe.exe stop ${OXMGR_SERVICE_PID}'
    $cfg = Invoke-Bridge 'save' @{original='proof';revision=$cfg.revision;app=$app}
    $target = (Invoke-Client @('start','proof') | ConvertFrom-Json).current.pid
    try {
        foreach ($mode in 'pretend','release') {
            Set-Content "$dir\stop.mode" $mode
            $errorText = Invoke-Client @('restart','proof') -Fail
            Assert-True ($errorText.Contains('超时') -and (Get-Process -Id $target).Path -eq "$run\probe.exe") "False success $mode"
            Assert-True ((Invoke-Client @('status','proof') | ConvertFrom-Json).pid -eq $target) 'PID changed during failed restart'
        }
        $other = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$port)
        try {
            $other.Start()
            $errorText = Invoke-Client @('stop','proof') -Fail
            Assert-True ($errorText.Contains('端口') -and (Get-Process -Id $target).Path -eq "$run\probe.exe") 'Changed port owner not rejected'
        } finally { $other.Stop() }
        Assert-True (@(Get-Content "$dir\events.txt" | Where-Object {$_ -eq "stop $target"}).Count -eq 2) 'Unexpected helper execution'
    } finally {
        Set-Content "$dir\$target.stop" 'ok'
    }
    Wait-Condition 'external shutdown' { (Invoke-Bridge 'inspect').Count -eq 0 }
    Invoke-Bridge 'remove' @{name='proof';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS missing stop requires confirmation, no fallback kill, false command success, port release and foreign owner rejected'
}
