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
    foreach ($mode in 'serve','window','default','ignore') {
        $app.args = "$mode $port"
        $cfg = Invoke-Bridge 'save' @{original='proof';revision=$cfg.revision;app=$app}
        $target = (Invoke-Client @('start','proof') | ConvertFrom-Json).current.pid
        Assert-True ((Get-Process -Id $target).Path -eq "$run\probe.exe") 'Unknown target'
        try {
            if ($mode -eq 'ignore') {
                $failText = Invoke-Client @('stop','proof') -Fail
                Assert-True ($failText.Contains('超时') -and $failText.Contains('保留进程')) "Expected timeout, got $failText"
                Assert-True ((Get-Record 'proof').pid -eq $target -and (Get-Content "$dir\events.txt") -contains "ctrl-c $target") 'Ignore mode did not receive Ctrl+C or lost PID'
                $app.allow_force_kill = $true
                $cfg = Invoke-Bridge 'save' @{original='proof';revision=$cfg.revision;app=$app}
                $live = Get-Record 'proof'
                Assert-True (!$live.allow_force_kill -and $cfg.apps[-1].pending) 'Pending force flag already applied'
                Invoke-Client @('restart','proof') -Fail | Out-Null
                Assert-True ((Get-Record 'proof').pid -eq $target) 'Pending force changed running policy'
            } else {
                $response = Invoke-Client @('stop','proof') | ConvertFrom-Json
                $item = Get-Record 'proof'
                Assert-True (!$item.pid -and $item.status -eq 'stopped' -and !$item.allow_force_kill) 'Wrong status after generic stop'
                $events = @(Get-Content "$dir\events.txt")
                if ($mode -eq 'default') {
                    Assert-True ($response.stopResult -eq 'interrupted' -and $item.last_exit_code -eq -1073741510 -and $response.message.Contains('中断')) 'Interrupted process misreported'
                } else {
                    $signal = if ($mode -eq 'window') {'wm-close'} else {'ctrl-c'}
                    Assert-True ($response.stopResult -eq 'normal' -and $item.last_exit_code -eq 0 -and $events.Contains("$signal $target") -and $events.Contains("exit $target")) "Unconfirmed generic stop $mode"
                }
            }
        } finally {
            Set-Content "$dir\$target.stop" 'ok'
        }
        Wait-Condition 'external exit' { !(Get-Record 'proof').pid }
    }
    Write-Output 'PASS GUI WM_CLOSE, console Ctrl+C, interrupted vs orderly exit, refused stop, pending force protected'
    $target = (Invoke-Client @('start','proof') | ConvertFrom-Json).current.pid
    try {
        $old = Get-Record 'proof'
        Assert-True ($old.allow_force_kill -and $old.stop_method -eq 'generic') 'Force not enabled'
        $result = Invoke-Client @('restart','proof') | ConvertFrom-Json
        $current = Get-Record 'proof'
        Assert-True ($result.stopResult -eq 'forced' -and $result.message.Contains('强制') -and $current.last_stop_method -eq 'forced') 'Missing forced restart outcome'
        Assert-True ($target -ne $current.pid -and !(Get-Process -Id $target -ErrorAction SilentlyContinue)) 'Forced restart did not replace process'
        $target = $current.pid
        $result = Invoke-Client @('stop','proof') | ConvertFrom-Json
        Assert-True ($result.stopResult -eq 'forced' -and (Get-Record 'proof').last_exit_code -eq 1 -and !(Get-Process -Id $target -ErrorAction SilentlyContinue)) 'Forced stop not confirmed'
    } finally { Set-Content "$dir\$target.stop" 'ok' }
    foreach ($allowed in $false,$true) {
        $app.args = "detached $port"
        $app.allow_force_kill = $allowed
        $cfg = Invoke-Bridge 'save' @{original='proof';revision=$cfg.revision;app=$app}
        $target = (Invoke-Client @('start','proof') | ConvertFrom-Json).current.pid
        try {
            if ($allowed) {
                $result = Invoke-Client @('stop','proof') | ConvertFrom-Json
                Assert-True ($result.stopResult -eq 'forced' -and !(Get-Process -Id $target -ErrorAction SilentlyContinue)) 'Detached process force not confirmed'
            } else {
                $err = Invoke-Client @('stop','proof') -Fail
                Assert-True ($err.Contains('通用关闭请求') -and $err.Contains('保留进程') -and (Get-Record 'proof').pid -eq $target) "Unsignallable service lost $err"
            }
        } finally { Set-Content "$dir\$target.stop" 'ok' }
        Wait-Condition 'detached probe released' { !(Get-Record 'proof').pid }
    }
    Write-Output 'PASS no console or window, failed generic request preserved or forced according to authorization'
    $app.args = "shared $port"
    $cfg = Invoke-Bridge 'save' @{original='proof';revision=$cfg.revision;app=$app}
    $target = (Invoke-Client @('start','proof') | ConvertFrom-Json).current.pid
    try {
        $peer = [int](Get-Content "$dir\shared.pid")
        Wait-Condition 'shared console' { (Get-Content "$dir\events.txt") -contains "start $peer" }
        $err = Invoke-Client @('stop','proof') -Fail
        Assert-True ($err.Contains('共享') -and $err.Contains('禁止强制')) "Shared console was not rejected $err"
        Start-Sleep -Milliseconds 450
        foreach ($id in $target,$peer) {
            Assert-True ((Get-Process -Id $id).Path -eq "$run\probe.exe" -and (Get-Content "$dir\events.txt") -notcontains "ctrl-c $id") 'Shared console broadcast'
        }
    } finally { Set-Content "$dir\$target.stop" 'ok' }
    Wait-Condition 'shared probe released' { !(Get-Record 'proof').pid }
    Write-Output 'PASS shared console refused without signal or forced fallback even with authorization'
    $app.allow_force_kill = $false
    $app.args = "serve $port"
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
    $app.allow_force_kill = $true
    $cfg = Invoke-Bridge 'save' @{original='proof';revision=$cfg.revision;app=$app}
    foreach ($mode in 'ok','error','timeout','pretend','veto','release') {
        Set-Content "$dir\stop.mode" $mode
        $target = (Invoke-Client @('start','proof') | ConvertFrom-Json).current.pid
        try {
            if ($mode -in 'veto','release') {
                $err = Invoke-Client @('stop','proof') -Fail
                Assert-True ($err.Contains('禁止强制') -and (Get-Record 'proof').pid -eq $target) "Force bypassed identity refusal $err"
            } else {
                $result = Invoke-Client @('stop','proof') | ConvertFrom-Json
                $expected = if ($mode -eq 'ok') {'normal'} else {'forced'}
                Assert-True ($result.stopResult -eq $expected -and !(Get-Process -Id $target -ErrorAction SilentlyContinue)) "Wrong custom result $mode"
                Assert-True ((Get-Content "$dir\events.txt") -contains "stop $target") 'Custom command was skipped'
            }
        } finally { Set-Content "$dir\$target.stop" 'ok' }
        Wait-Condition 'test probe released' { !(Get-Record 'proof').pid }
    }
    Invoke-Bridge 'remove' @{name='proof';revision=$cfg.revision} | Out-Null
    Write-Output 'PASS forced stop and restart, custom success, error, timeout, false command success, lost port, explicit veto and foreign owner rejected'
}
