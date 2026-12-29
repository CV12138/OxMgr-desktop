function Test-MySqlInstance([string]$Source) {
    $port = 39360
    $dir = New-Item -Type Directory -Path "$root\.lab\mysql-$([guid]::NewGuid().ToString('N'))"
    Write-Output "MySQL test in $dir"
    if (Get-NetTCPConnection -State Listen | Where-Object LocalPort -in $port,39361) {throw 'MySQL test ports in use'}
    foreach ($name in 'bin','data','tmp','home','empty') {
        New-Item -Type Directory -Path "$dir\$name" | Out-Null
    }
    foreach ($name in 'mysql.exe','mysqld.exe','mysqladmin.exe') {
        Copy-Item -LiteralPath "$Source\bin\$name" -Destination "$dir\bin"
    }
    Get-ChildItem -LiteralPath "$Source\bin" -Filter '*.dll' -File | Copy-Item -Destination "$dir\bin"
    Copy-Item -LiteralPath "$Source\share" -Destination "$dir\share" -Recurse
    Copy-Item -LiteralPath "$PSScriptRoot\..\..\examples\mysql-control.ps1" -Destination $dir
    $homeDir = "$dir\home"
    $settings = @{
        APPDATA=$homeDir
        LOCALAPPDATA=$homeDir
        USERPROFILE=$homeDir
        TEMP="$dir\tmp"
        TMP="$dir\tmp"
        MYSQL_TEST_LOGIN_FILE="$homeDir\.unused"
        MYSQL_HOME=$dir.FullName
        MYSQL_TCP_PORT="$port"
    }
    function Invoke-TestBinary([string]$Tool,[string[]]$Options) {
        $info = [Diagnostics.ProcessStartInfo]::new("$dir\bin\$Tool.exe")
        $info.UseShellExecute = $false
        $info.WindowStyle = 'Hidden'
        $info.CreateNoWindow = $true
        $info.WorkingDirectory = $dir.FullName
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.RedirectStandardInput = $true
        foreach ($key in @($info.Environment.Keys)) {
            if ($key -like 'MYSQL*') { [void]$info.Environment.Remove($key) }
        }
        foreach ($key in $settings.Keys) { $info.Environment[$key] = $settings[$key] }
        foreach ($arg in $Options) { $info.ArgumentList.Add($arg) }
        $p = [Diagnostics.Process]::Start($info)
        $p.StandardInput.Close()
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        if (!$p.WaitForExit(120000)) { throw "Timed out waiting for $Tool PID $($p.Id)" }
        if ($p.ExitCode) {throw "$Tool failed $($p.ExitCode) $($stderr.Result.Replace($secret,'***'))"}
        return $stdout.Result.Trim()
    }
    $secret = 'Ox!9' + [guid]::NewGuid().ToString('N')
    $version = Invoke-TestBinary 'mysqld' @('--no-defaults','--version')
    Assert-True ($version -match '8\.0\.11\b') 'Validated only with MySQL 8.0.11'
    $login = "$dir\client.ini"
    Set-Content -LiteralPath $login -Encoding ascii -Value "[client]`nuser=root`npassword=$secret"
    $init = "$dir\initialize.sql"
    Set-Content -LiteralPath $init -Encoding ascii -Value "ALTER USER 'root'@'localhost' IDENTIFIED BY '$secret';"
    $basedir = $dir.FullName.Replace('\','/')
    $options = @('--no-defaults',"--basedir=$basedir","--datadir=$basedir/data","--tmpdir=$basedir/tmp",'--secure-file-priv=NULL','--skip-log-bin')
    try {
        Invoke-TestBinary 'mysqld' ($options + @('--initialize-insecure',"--init-file=$basedir/initialize.sql","--log-error=$basedir/initialize.log")) | Out-Null
    } catch {
        Remove-Item -LiteralPath $login
        throw
    } finally {
        Remove-Item -LiteralPath $init
    }
    $pwsh = (Join-Path $PSHOME 'pwsh.exe').Replace('\','/')
    $options += @("--port=$port",'--bind-address=127.0.0.1','--mysqlx=0','--console',"--pid-file=$basedir/server.pid")
    $script = "'$pwsh' -NoProfile -NonInteractive -File mysql-control.ps1"
    $app = @{
        name='isolated-mysql'
        program="$basedir/bin/mysqld.exe"
        args=(($options | ForEach-Object {"'$_'"}) -join ' ')
        cwd=$basedir
        restart_policy='never'
        desktop_stop_command="$script -Action stop -Port $port"
        stop_timeout_secs=60
        health_cmd="$script -Action check -Port $port"
        health_interval_secs=3
        health_timeout_secs=15
        health_max_failures=100
        env=$settings
    }
    $cfg = Invoke-Bridge 'load'
    $cfg = Invoke-Bridge 'save' @{original='';revision=$cfg.revision;app=$app}
    function Confirm-TestMySql([int]$ManagedId) {
        $process = Get-Process -Id $ManagedId
        Assert-True ($process.Path -eq "$dir\bin\mysqld.exe") 'Wrong MySQL process'
        $owner = @(Get-NetTCPConnection -LocalPort $port -State Listen)
        Assert-True ($owner.Count -eq 1 -and $owner[0].LocalAddress -eq '127.0.0.1') 'Unexpected bind'
        $ownerId = $owner[0].OwningProcess
        $entry = Get-CimInstance Win32_Process -Filter "ProcessId=$ownerId"
        Assert-True (($ownerId -eq $ManagedId -or $entry.ParentProcessId -eq $ManagedId) -and $entry.ExecutablePath -eq $process.Path) 'MySQL listener identity mismatch'
        Write-Output "Managed PID $ManagedId, listener $ownerId"
    }
    $clientOptions = @("--defaults-file=$login",'--host=127.0.0.1','--protocol=TCP',"--port=$port",'--connect-timeout=3','--batch','--raw','--skip-column-names')
    $finished = $false
    try {
        $first = (Invoke-Client @('start',$app.name) | ConvertFrom-Json).current.pid
        Wait-Condition 'MySQL verified health' { (Get-Record $app.name).health_status -eq 'healthy' } 35
        Confirm-TestMySql $first
        $savedId = $env:OXMGR_SERVICE_PID
        Push-Location $dir
        try {
            $env:OXMGR_SERVICE_PID = "$first"
            $denied = & $pwsh -NoProfile -NonInteractive -File mysql-control.ps1 -Action stop -Port $port -Data empty 2>&1
            Assert-True ($LASTEXITCODE -eq 78 -and ($denied | Out-String) -match 'directory mismatch') 'Stop accepted a different data directory'
        } finally {
            $env:OXMGR_SERVICE_PID = $savedId
            Pop-Location
        }
        Confirm-TestMySql $first
        $info = Invoke-TestBinary 'mysql' ($clientOptions + '--execute=SELECT @@datadir')
        Assert-True ($info.Replace('\','/').TrimEnd('/') -eq "$basedir/data") 'Wrong data directory'
        Invoke-TestBinary 'mysql' ($clientOptions + '--execute=CREATE DATABASE isolated; CREATE TABLE isolated.items (k INT PRIMARY KEY) ENGINE=InnoDB; INSERT INTO isolated.items VALUES(7138);') | Out-Null
        $second = (Invoke-Client @('restart',$app.name) | ConvertFrom-Json).current.pid
        Assert-True ($first -ne $second -and !(Get-Process -Id $first -ErrorAction SilentlyContinue)) 'Replaced a live server'
        Wait-Condition 'restarted MySQL health' { (Get-Record $app.name).health_status -eq 'healthy' } 35
        Confirm-TestMySql $second
        $value = Invoke-TestBinary 'mysql' ($clientOptions + '--execute=SELECT k FROM isolated.items')
        Assert-True ($value -eq '7138') 'InnoDB data missing'
        Invoke-Client @('stop',$app.name) | Out-Null
        Assert-True (!(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $port)) 'MySQL port still occupied'
        Assert-True (!(Get-Process -Id $second -ErrorAction SilentlyContinue)) 'Managed MySQL did not exit'
        $finished = $true
        Invoke-Bridge 'remove' @{name=$app.name;revision=$cfg.revision} | Out-Null
        Write-Output 'PASS MySQL 8.0.11 managed startup, health, wrong datadir rejected, mysqladmin shutdown, restart and InnoDB readback'
    } finally {
        if ($finished) { Remove-Item -LiteralPath $login }
        else { Write-Warning "Check the isolated instance and client file in $dir" }
    }
}
