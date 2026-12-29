#Requires -Version 7.2
param(
    [string]$Upstream,
    [switch]$Test,
    [string]$TestRedis,
    [string]$TestMySQL,
    [switch]$PackageOnly,
    [switch]$PrepareOnly
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'Windows x64 required'
}
function Invoke-Checked([string]$Command, [string[]]$Arguments) {
    & $Command @Arguments
    if ($LASTEXITCODE) { throw "Failed running $Command $Arguments" }
}
function Remove-BuildStage([IO.DirectoryInfo]$Directory) {
    $path = (Resolve-Path -LiteralPath $Directory.FullName).Path
    $parent = Get-Item -LiteralPath "$PSScriptRoot\.lab" -Force
    if ($Directory.Name -notmatch '^prepare-[0-9a-f]{32}$' -or
        $path -ne (Join-Path $parent.FullName $Directory.Name) -or
        ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $path -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1)) {
        throw "Unexpected build stage $path"
    }
    Remove-Item -LiteralPath $path -Recurse -Force
}
$root = $PSScriptRoot
$lab = New-Item -ItemType Directory -Path "$root\.lab" -Force
$pin = Get-Content "$PSScriptRoot\upstream.json" -Raw | ConvertFrom-Json
$tag = "v$($pin.version)"
$job = New-Item -ItemType Directory -Path "$lab\prepare-$([guid]::NewGuid().ToString('N'))"
$stage = "$job\upstream"
$source = "$PSScriptRoot\upstream"
if ($TestRedis) {
    $TestRedis = (Resolve-Path -LiteralPath $TestRedis).Path
    $Test = $true
}
if ($TestMySQL) {
    $TestMySQL = (Resolve-Path -LiteralPath $TestMySQL).Path
    $Test = $true
}
if (!$Upstream) {
    $Upstream = "$lab\upstream-$tag"
    if (!(Test-Path -LiteralPath $Upstream)) {
        Invoke-Checked git @('clone','--depth','1','--branch',$tag,'https://github.com/Vladimir-Urik/OxMgr.git',$Upstream)
    }
}
$Upstream = (Resolve-Path -LiteralPath $Upstream).Path
$commit = git -C $Upstream rev-parse "$tag^{commit}"
if ($LASTEXITCODE -or $commit -ne $pin.commit) { throw "Wrong upstream commit for $tag" }
$archive = "$job\source.zip"
Invoke-Checked git @('-C',$Upstream,'-c','core.autocrlf=false','archive','--format=zip',"--output=$archive",$commit,'src','docs/examples')
Expand-Archive -LiteralPath $archive -DestinationPath $stage
Invoke-Checked git @('-C',$stage,'init','--quiet')
$patch = "$PSScriptRoot\patches\desktop.patch"
Invoke-Checked git @('-C',$stage,'-c','core.autocrlf=false','apply','--no-index','--unidiff-zero','--whitespace=error',$patch)
if (!(Select-String -LiteralPath "$stage\src\daemon.rs" -SimpleMatch 'crate::desktop::dispatch' -Quiet) -or
    !(Select-String -LiteralPath "$stage\src\process_manager.rs" -SimpleMatch 'crate::desktop::adapter::stop' -Quiet)) {
    throw 'Missing desktop integration patch'
}
if (!(Test-Path -LiteralPath "$stage\src\modules.rs")) {throw 'Missing upstream module declarations'}
$oldTarget = $env:CARGO_TARGET_DIR
$oldDebug = $env:CARGO_PROFILE_DEV_DEBUG
Push-Location "$root\web"
try {
    Invoke-Checked npm.cmd @('ci','--include=dev','--include=optional','--no-audit','--no-fund')
    Invoke-Checked npm.cmd @('run','build')
    New-Item -ItemType Directory -Path "$source\web\dist\assets" -Force | Out-Null
    foreach ($entry in 'index.html','assets/app.css','assets/app.js','favicon.svg') {
        Copy-Item -LiteralPath "dist\$entry" -Destination "$source\web\dist\$entry" -Force
    }
    Set-Location $PSScriptRoot
    Copy-Item -LiteralPath "$stage\src" -Destination $source -Recurse -Force
    Copy-Item -LiteralPath "$stage\docs" -Destination $source -Recurse -Force
    if ($PrepareOnly) {
        Remove-BuildStage $job
        return
    }
    $env:CARGO_TARGET_DIR = "$PSScriptRoot\target"
    $env:CARGO_PROFILE_DEV_DEBUG = '0'
    if ($Test) {
        $files = (Get-ChildItem 'src\desktop\*.rs').FullName
        Invoke-Checked rustfmt (@('--edition','2021','--config','skip_children=true','--check','build.rs','src/main.rs') + $files)
        Invoke-Checked cargo @('clippy','--locked','--bin','OxMgrDesktop','--','-D','warnings')
        Invoke-Checked cargo @('clippy','--locked','--features','verification','--bin','OxMgrDesktop','--','-D','warnings')
        Invoke-Checked cargo @('test','--locked','--features','verification','--bin','OxMgrDesktop','--','desktop::','oxfile::','env_expand::','storage::','commands::apply::','commands::validate::','schedule::','process_manager::scheduled::','process_manager::tests::cron::','--test-threads=1')
        Invoke-Checked cargo @('build','--locked','--features','verification')
        & "$PSScriptRoot\tests\integration.ps1" -TestRedis $TestRedis -TestMySQL $TestMySQL
    }
    Invoke-Checked cargo @('build','--locked','--release')
    if ($Test) {
        & "$PSScriptRoot\tests\production.ps1" -Binary "$env:CARGO_TARGET_DIR\release\OxMgrDesktop.exe"
    }
    & "$PSScriptRoot\scripts\package.ps1" -Binary "$env:CARGO_TARGET_DIR\release\OxMgrDesktop.exe" -Stage $job.FullName -Test:$Test -PackageOnly:$PackageOnly
    Remove-BuildStage $job
} finally {
    Pop-Location
    $env:CARGO_TARGET_DIR = $oldTarget
    $env:CARGO_PROFILE_DEV_DEBUG = $oldDebug
}
