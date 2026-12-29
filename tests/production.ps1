#Requires -Version 7.2
param([Parameter(Mandatory)][string]$Binary)
$ErrorActionPreference = 'Stop'
$lab = (Resolve-Path "$PSScriptRoot\..\.lab").Path
$dir = New-Item -Type Directory "$lab\production-$([guid]::NewGuid().ToString('N'))"
$exe = Join-Path $dir 'OxMgrDesktop.exe'
Copy-Item -LiteralPath $Binary -Destination $exe
$metadata = cargo metadata --no-deps --locked --format-version 1 --manifest-path "$PSScriptRoot\..\Cargo.toml"
if ($LASTEXITCODE) {throw 'Cannot read Cargo metadata'}
$package = ($metadata | ConvertFrom-Json).packages | Where-Object name -eq 'oxmgr-desktop'
$engine = $package.metadata.oxmgr.version
$version = $package.version
if (!$engine -or !$version) {throw 'Missing engine or desktop version'}
function Test-Argument([string]$Option, [string]$Expected, [int]$Code) {
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.ArgumentList.Add($Option)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WindowStyle = 'Hidden'
    $info.WorkingDirectory = $dir.FullName
    $info.RedirectStandardError = $true
    $info.RedirectStandardOutput = $true
    $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (!$process.WaitForExit(10000)) {
        $process.Kill()
        throw "Timeout during $Option"
    }
    $output = ($stdout.Result + $stderr.Result).Trim()
    if ($process.ExitCode -ne $Code -or !$output.StartsWith($Expected)) {
        throw "Unexpected result for $Option $output"
    }
}
Test-Argument '--version' "oxmgr $engine" 0
Test-Argument '--desktop-version' "OxMgr Desktop $version" 0
Test-Argument 'validate' '配置有效，共 0 个服务' 0
Test-Argument '--verify-window' '可用命令' 1
Test-Argument '--test-request' '可用命令' 1
if ((Get-Content "$dir\oxfile.toml" -Raw).Trim() -ne 'version = 1' -or !(Test-Path "$dir\state\tmp")) {
    throw 'Incorrect first launch layout'
}
Copy-Item -LiteralPath "$PSScriptRoot\..\examples\services.toml" -Destination "$dir\oxfile.toml" -Force
Test-Argument 'validate' '配置有效，共 3 个服务' 0
Write-Output 'PASS release engine and desktop versions, portable layout, verification commands excluded'
