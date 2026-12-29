#Requires -Version 7.2
param(
    [switch]$Test,
    [string]$TestRedis,
    [string]$TestMySQL,
    [switch]$PackageOnly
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
    if ($Directory.Name -notmatch '^(package|unit)-[0-9a-f]{32}$' -or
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
if ($TestRedis) {
    $TestRedis = (Resolve-Path -LiteralPath $TestRedis).Path
    $Test = $true
}
if ($TestMySQL) {
    $TestMySQL = (Resolve-Path -LiteralPath $TestMySQL).Path
    $Test = $true
}
$oldTarget = $env:CARGO_TARGET_DIR
$oldDebug = $env:CARGO_PROFILE_DEV_DEBUG
Push-Location "$root\web"
try {
    Invoke-Checked npm.cmd @('ci','--include=dev','--include=optional','--no-audit','--no-fund')
    Invoke-Checked npm.cmd @('run','build')
    Set-Location $root
    $env:CARGO_TARGET_DIR = "$PSScriptRoot\target"
    $env:CARGO_PROFILE_DEV_DEBUG = '0'
    if ($Test) {
        Invoke-Checked cargo @('fmt','--check')
        Invoke-Checked cargo @('clippy','--locked','--bin','OxMgrDesktop','--example','window-check','--','-D','warnings')
        Invoke-Checked cargo @('clippy','--locked','--features','verification','--bin','OxMgrDesktop','--','-D','warnings')
        $scratch = New-Item -ItemType Directory -Path "$lab\unit-$([guid]::NewGuid().ToString('N'))"
        $saved = @{}
        foreach ($key in 'TEMP','TMP','GIT_DIR','GIT_WORK_TREE','GIT_INDEX_FILE','GIT_CONFIG_GLOBAL','GIT_CONFIG_NOSYSTEM') {
            $saved[$key] = [Environment]::GetEnvironmentVariable($key)
        }
        try {
            $env:TEMP = $env:TMP = $scratch.FullName
            $env:GIT_DIR = $env:GIT_WORK_TREE = $env:GIT_INDEX_FILE = $null
            $env:GIT_CONFIG_GLOBAL = 'NUL'
            $env:GIT_CONFIG_NOSYSTEM = '1'
            Invoke-Checked cargo @('test','--locked','--features','verification','--','--test-threads=1')
        } finally {
            foreach ($key in $saved.Keys) {
                [Environment]::SetEnvironmentVariable($key, $saved[$key])
            }
        }
        Remove-BuildStage $scratch
        Invoke-Checked cargo @('build','--locked','--features','verification')
        & "$PSScriptRoot\tests\integration.ps1" -TestRedis $TestRedis -TestMySQL $TestMySQL
    }
    Invoke-Checked cargo @('build','--locked','--release')
    if ($Test) {
        & "$PSScriptRoot\tests\production.ps1" -Binary "$env:CARGO_TARGET_DIR\release\OxMgrDesktop.exe"
    }
    $job = New-Item -ItemType Directory -Path "$lab\package-$([guid]::NewGuid().ToString('N'))"
    & "$PSScriptRoot\scripts\package.ps1" -Binary "$env:CARGO_TARGET_DIR\release\OxMgrDesktop.exe" -Stage $job.FullName -Test:$Test -PackageOnly:$PackageOnly
    Remove-BuildStage $job
} finally {
    Pop-Location
    $env:CARGO_TARGET_DIR = $oldTarget
    $env:CARGO_PROFILE_DEV_DEBUG = $oldDebug
}
