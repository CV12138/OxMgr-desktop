#Requires -Version 7.2
param(
    [Parameter(Mandatory)][string]$Server,
    [Parameter(Mandatory)][string]$Client,
    [ValidateRange(1024,65534)][int]$Port = 39000
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows) {throw 'Requires Windows'}
$lab = New-Item -ItemType Directory -Force -Path "$PSScriptRoot\..\.lab"
$work = New-Item -ItemType Directory -Path "$lab\minio-test-$([guid]::NewGuid().ToString('N'))"
$serverPath = Join-Path $work 'minio.exe'
$clientPath = Join-Path $work 'mc.exe'
Copy-Item -LiteralPath $Server -Destination $serverPath
Copy-Item -LiteralPath $Client -Destination $clientPath
foreach ($name in 'data','home','temp','certs','mc','config') {
    New-Item -ItemType Directory "$work\$name" | Out-Null
}
$user = 'ox' + [guid]::NewGuid().ToString('N').Substring(0,14)
$secret = [guid]::NewGuid().ToString('N')
$consolePort = $Port + 1
$aliasName = 'oxprobe'
$target = "$aliasName/isolated"
$source = Join-Path $work 'payload.bin'
$copy = Join-Path $work 'restored.bin'
[IO.File]::WriteAllBytes($source,[Security.Cryptography.RandomNumberGenerator]::GetBytes(1048576))
$endpoint = "http://127.0.0.1:$Port"

function Start-IsolatedBinary([string]$File,[string[]]$Arguments,[string]$Password = $secret) {
    $info = [Diagnostics.ProcessStartInfo]::new($File)
    $info.UseShellExecute = $false
    $info.WindowStyle = 'Hidden'
    $info.CreateNoWindow = $true
    $info.WorkingDirectory = $work.FullName
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $true
    foreach ($key in @($info.Environment.Keys)) {
        if ($key -match '^(MINIO_|MC_|AWS_|OXMGR_|HTTPS?_PROXY|ALL_PROXY)') {
            [void]$info.Environment.Remove($key)
        }
    }
    foreach ($key in 'HOME','USERPROFILE','APPDATA','LOCALAPPDATA') {
        $info.Environment[$key] = "$work\home"
    }
    foreach ($key in 'TEMP','TMP') { $info.Environment[$key] = "$work\temp" }
    $info.Environment['NO_PROXY'] = '127.0.0.1,localhost'
    if ($File -eq $serverPath) {
        $info.Environment['MINIO_ROOT_USER'] = $user
        $info.Environment['MINIO_ROOT_PASSWORD'] = $secret
        $info.Environment['MINIO_CONFIG_DIR'] = "$work\config"
        $info.Environment['MINIO_BROWSER'] = 'off'
        $info.Environment['MINIO_UPDATE'] = 'off'
    } else {
        $info.Environment['MC_CONFIG_DIR'] = "$work\mc"
        $info.Environment['MC_HOST_oxprobe'] = "http://$user`:$Password@127.0.0.1:$Port"
        $info.Environment['MC_DISABLE_PAGER'] = '1'
    }
    foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($info)
    $process.StandardInput.Close()
    [pscustomobject]@{
        Process=$process
        Output=$process.StandardOutput.ReadToEndAsync()
        Errors=$process.StandardError.ReadToEndAsync()
    }
}

function Get-LocalListeners {
    Get-NetTCPConnection -State Listen | Where-Object LocalPort -in $Port,$consolePort
}

function Assert-IsolatedService {
    $ports = @(Get-LocalListeners)
    if (!$service -or $service.Process.HasExited -or $service.Process.Path -ne $serverPath -or
        !($ports | Where-Object { $_.LocalPort -eq $Port -and $_.LocalAddress -eq '127.0.0.1' }) -or
        ($ports | Where-Object { $_.LocalAddress -notin '127.0.0.1','::1' -or $_.OwningProcess -ne $service.Process.Id })) {
        throw 'Cannot verify ownership of isolated MinIO ports'
    }
}

function Invoke-Client([string[]]$Arguments) {
    Assert-IsolatedService
    $job = Start-IsolatedBinary $clientPath $Arguments
    if (!$job.Process.WaitForExit(45000)) {
        $job.Process.Kill()
        throw 'Local mc command timed out'
    }
    if ($job.Process.ExitCode -ne 0) {
        $safe = $job.Errors.Result.Replace($secret,'***').Replace($user,'***')
        throw "mc command failed $safe"
    }
}

foreach ($binary in $serverPath,$clientPath) {
    $job = Start-IsolatedBinary $binary @('--version')
    if (!$job.Process.WaitForExit(15000) -or $job.Process.ExitCode -ne 0) {throw 'Cannot read version'}
    Write-Output ($job.Output.Result -split "\r?\n")[0]
}

foreach ($round in 1,2) {
    if (Get-LocalListeners) {throw 'MinIO test ports are occupied'}
    $service = Start-IsolatedBinary $serverPath @('server',"$work\data",'--certs-dir',"$work\certs",'--address',"127.0.0.1:$Port",'--console-address',"127.0.0.1:$consolePort")
    $requested = $false
    try {
        $ready = $false
        for ($i=0; $i -lt 100; $i++) {
            if ($service.Process.HasExited) {
                throw $service.Errors.Result.Replace($secret,'***').Replace($user,'***')
            }
            try {
                $response = Invoke-WebRequest -Uri "$endpoint/minio/health/ready" -NoProxy -TimeoutSec 2 -MaximumRedirection 0
                if ($response.StatusCode -eq 200) { $ready = $true; break }
            } catch {}
            Start-Sleep -Milliseconds 150
        }
        if (!$ready) {throw 'MinIO did not become ready'}
        if ($round -eq 1) {
            Invoke-Client @('mb',$target)
            Invoke-Client @('cp',$source,"$target/object.bin")
            Assert-IsolatedService
            $invalid = Start-IsolatedBinary $clientPath @('admin','service','stop',$aliasName) ([guid]::NewGuid().ToString('N'))
            if (!$invalid.Process.WaitForExit(30000)) {
                $invalid.Process.Kill()
                throw 'Timed out testing invalid credentials'
            }
            if ($invalid.Process.ExitCode -eq 0 -or $invalid.Errors.Result -notmatch 'signature|access denied|forbidden') {
                throw 'Expected an authentication error'
            }
            Invoke-Client @('stat',"$target/object.bin")
            Write-Output 'PASS invalid credentials refused, same server still serving the test object'
        } else {
            Invoke-Client @('cp',"$target/object.bin",$copy)
            if ((Get-FileHash $source).Hash -ne (Get-FileHash $copy).Hash) {throw 'Object changed'}
        }
        Invoke-Client @('admin','service','stop',$aliasName)
        $requested = $true
        if (!$service.Process.WaitForExit(30000) -or $service.Process.ExitCode -ne 0) {
            throw "Unexpected MinIO exit $($service.Process.ExitCode)"
        }
        if (Get-LocalListeners) {throw 'MinIO ports still occupied'}
        $outCount = $service.Output.Result.Length
        $errCount = $service.Errors.Result.Length
        Write-Output "PASS cycle $round, exit 0, ports released, stdout $outCount chars, stderr $errCount chars"
    } finally {
        if (!$service.Process.HasExited -and !$requested) {
            try { Invoke-Client @('admin','service','stop',$aliasName) } catch {}
        }
        if (!$service.Process.HasExited -and !$service.Process.WaitForExit(15000)) {
            Write-Warning "Check the isolated test instance PID $($service.Process.Id) in $work. It was not force-stopped."
        }
    }
}
Write-Output 'PASS isolated MinIO upload, native stop, restart and SHA-256 object verification'
