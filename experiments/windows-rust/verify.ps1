#Requires -Version 7.2
param([string]$Upstream)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'This experiment requires Windows x64'
}
$base = Get-Content -LiteralPath "$PSScriptRoot\upstream.json" -Raw | ConvertFrom-Json
$pin = $base.commit
$tag = "v$($base.version)"
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
$lab = New-Item -ItemType Directory -Path "$root\.lab" -Force
$job = New-Item -ItemType Directory -Path "$lab\verify-$([guid]::NewGuid().ToString('N'))"
$source = Join-Path $job 'source'
$web = Join-Path $job 'web'
$original = Join-Path $job 'oxmgr-original.exe'
$previous = @{}
foreach ($key in 'CARGO_TARGET_DIR','OXMGR_BUILD_VERSION','CARGO_PROFILE_DEV_DEBUG') {
    $previous[$key] = [Environment]::GetEnvironmentVariable($key)
}

function Invoke-Checked([string]$Command, [string[]]$Arguments) {
    & $Command @Arguments
    if ($LASTEXITCODE) { throw "Failed running $Command $Arguments" }
}

function Test-Core([string[]]$Filters) {
    $testArgs = @('test','--locked','--bin','oxmgr','--','oxfile::','env_expand::','storage::','commands::apply::')
    Invoke-Checked cargo ($testArgs + $Filters + '--test-threads=1')
}

Push-Location
try {
    $env:CARGO_TARGET_DIR = Join-Path $lab 'rust-target'
    $env:CARGO_PROFILE_DEV_DEBUG = '0'
    $env:OXMGR_BUILD_VERSION = $base.version
    if (!$Upstream) {
        $Upstream = Join-Path $lab "upstream-$tag"
        if (!(Test-Path -LiteralPath $Upstream)) {
            Invoke-Checked git @('clone','--depth','1','--branch',$tag,'https://github.com/Vladimir-Urik/OxMgr.git',$Upstream)
        }
    }
    $Upstream = (Resolve-Path -LiteralPath $Upstream).Path
    $commit = git -C $Upstream rev-parse "$tag^{commit}"
    if ($LASTEXITCODE -or $commit -ne $pin) { throw "Expected the pinned upstream $tag commit" }
    $archive = Join-Path $job 'upstream.zip'
    Invoke-Checked git @('-C',$Upstream,'archive','--format=zip',"--output=$archive",$pin)
    Expand-Archive -LiteralPath $archive -DestinationPath $source
    Set-Location -LiteralPath $source
    Invoke-Checked cargo @('build','--locked','--release')
    $binary = Join-Path $env:CARGO_TARGET_DIR 'release\oxmgr.exe'
    Copy-Item -LiteralPath $binary -Destination $original
    Test-Core @()

    New-Item -ItemType Directory -Path $web | Out-Null
    foreach ($item in 'src','public','index.html','package.json','package-lock.json','tsconfig.json','vite.config.ts') {
        Copy-Item -LiteralPath "$root\web\$item" -Destination $web -Recurse
    }
    Set-Location -LiteralPath $web
    Invoke-Checked npm.cmd @('ci','--include=dev','--include=optional','--no-audit','--no-fund')
    Invoke-Checked npm.cmd @('run','build')
    Set-Location -LiteralPath $source
    foreach ($entry in 'index.html','assets/app.css','assets/app.js','favicon.svg') {
        Copy-Item -LiteralPath "$web\dist\$entry" -Destination "web\dist\$entry" -Force
    }

    Invoke-Checked git @('init','--quiet')
    Invoke-Checked git @('apply','--no-index','--unidiff-zero','--whitespace=error',"$PSScriptRoot\core.patch")
    if (!(Select-String -LiteralPath 'src\main.rs' -SimpleMatch 'desktop::prepare()?' -Quiet) -or
        !(Select-String -LiteralPath 'src\env_expand.rs' -SimpleMatch 'out.push_str(&text[..len]);' -Quiet)) {
        throw 'Desktop integration patch was skipped'
    }
    foreach ($file in 'desktop.rs','bridge.js','observe.js','probe.toml') {
        Copy-Item -LiteralPath "$PSScriptRoot\$file" -Destination src
    }
    Copy-Item -LiteralPath "$PSScriptRoot\Cargo.lock" -Destination . -Force
    Get-Content "$PSScriptRoot\desktop.toml" -Raw | Add-Content Cargo.toml -Encoding utf8NoBOM
    Test-Core @('desktop::')
    Invoke-Checked cargo @('build','--locked','--release')
    Get-Item -LiteralPath $original,$binary | Select-Object Name,Length
    & "$PSScriptRoot\test.ps1" -Prototype $binary -Baseline $original -Panel "$web\dist"
} finally {
    Pop-Location
    foreach ($key in $previous.Keys) {
        [Environment]::SetEnvironmentVariable($key, $previous[$key])
    }
}
