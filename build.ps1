param(
    [string]$Engine,
    [switch]$SkipWeb,
    [switch]$PackageOnly,
    [switch]$Test,
    [string]$TestRedis
)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$runDir = Join-Path $PWD 'out\OxMgr-Desktop'
$release = Join-Path $PWD 'release'
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$engineDir = Join-Path $PWD '.deps\engine'
$engineName = 'oxmgr-v0.7.0-x86_64-pc-windows-msvc.zip'
$archiveHash = '5EEEA1EADA648D6D6A6065FBE7EF01F770D901D7EBBE2B6BBFFECEDCAB6882DA'
$engineHash = '9676C49949D4FC033CC30A501645EF5981B539615D17C38DB1C6709F08C1C09D'

function Assert-DesktopInactive {
    $executables = @("$runDir\OxMgrDesktop.exe", "$runDir\oxmgr.exe")
    $running = Get-Process -Name OxMgrDesktop,oxmgr -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -in $executables }
    foreach ($process in $running) {
        throw "Cannot update $runDir while $($process.Name) (PID $($process.Id)) is running. Use the desktop's Stop all and exit option, then rebuild."
    }
}

function Save-VerifiedArchive([string]$Url, [string]$Archive, [string]$Hash) {
    if (Test-Path -LiteralPath $Archive -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne $Hash) {
            throw "SHA-256 mismatch in $Archive. Check the file and remove the invalid cache before retrying."
        }
        return
    }
    $temp = "$Archive.$([Guid]::NewGuid().ToString('N')).partial"
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $temp -TimeoutSec 180
        if ((Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -ne $Hash) {
            throw "Downloaded file failed SHA-256 verification: $Url"
        }
        Move-Item -LiteralPath $temp -Destination $Archive
    }
    finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp }
    }
}

function Get-VerifiedPackage([string]$Name, [string]$Version, [string]$Hash) {
    $archive = Join-Path $PWD ".deps\$Name.zip"
    $url = "https://api.nuget.org/v3-flatcontainer/$Name/$Version/$Name.$Version.nupkg"
    Save-VerifiedArchive $url $archive $Hash
    Expand-Archive -LiteralPath $archive -DestinationPath ".deps\$Name" -Force
}

if (!(Test-Path -LiteralPath $csc -PathType Leaf)) {
    throw 'The Windows x64 .NET Framework 4.8 compiler is required.'
}
if (!$SkipWeb -and !(Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
    throw 'Install Node.js with npm before building the desktop dashboard.'
}
if (!$PackageOnly) { Assert-DesktopInactive }
New-Item -ItemType Directory -Force -Path $engineDir, $release | Out-Null
if (!$Engine) {
    $Engine = Join-Path $engineDir 'oxmgr.exe'
    if (!(Test-Path -LiteralPath $Engine -PathType Leaf)) {
        if (Test-Path -LiteralPath "$runDir\oxmgr.exe" -PathType Leaf) {
            $Engine = Join-Path $runDir 'oxmgr.exe'
        }
        else {
            $archive = Join-Path $engineDir $engineName
            Save-VerifiedArchive "https://github.com/Vladimir-Urik/OxMgr/releases/download/v0.7.0/$engineName" $archive $archiveHash
            Expand-Archive -LiteralPath $archive -DestinationPath $engineDir
        }
    }
}
if (!(Test-Path -LiteralPath $Engine -PathType Leaf)) {
    throw "OxMgr 0.7.0 executable not found at $Engine."
}
if ((Get-FileHash -LiteralPath $Engine -Algorithm SHA256).Hash -ne $engineHash) {
    throw 'Expected the official OxMgr 0.7.0 x86_64-pc-windows-msvc executable.'
}
Get-VerifiedPackage 'tomlyn' '0.18.0' '6C1A41AE8871B33E1D892E7DF2466D59728EE9F65846439EE1C6F11E6A88FE48'
Get-VerifiedPackage 'microsoft.web.webview2' '1.0.2903.40' 'EF128016DD1E51C59178C827ED5B8AA3322C57AFA8675D930F8109505542AD74'
if (!$SkipWeb) {
    Push-Location web
    try {
        npm.cmd ci --include=dev --include=optional --no-audit --no-fund
        if ($LASTEXITCODE) { throw 'npm ci failed' }
        npm.cmd run build
        if ($LASTEXITCODE) { throw 'npm build failed' }
    } finally { Pop-Location }
}

function New-DesktopPackage([string]$target) {
    New-Item -ItemType Directory -Path "$target\licenses" | Out-Null
    $wv = '.deps\microsoft.web.webview2'
    Copy-Item "$wv\lib\net462\Microsoft.Web.WebView2.Core.dll","$wv\lib\net462\Microsoft.Web.WebView2.WinForms.dll","$wv\runtimes\win-x64\native\WebView2Loader.dll",'.deps\tomlyn\lib\netstandard2.0\Tomlyn.dll' -Destination $target
    Copy-Item -LiteralPath $Engine -Destination "$target\oxmgr.exe"
    Copy-Item -LiteralPath 'oxfile.example.toml' -Destination "$target\oxfile.toml"
    Copy-Item 'licenses\*.txt' -Destination "$target\licenses"
    Copy-Item "$wv\LICENSE.txt" "$target\licenses\WebView2.txt"
    Copy-Item "$wv\NOTICE.txt" "$target\licenses\WebView2-Notice.txt"
    foreach ($lib in 'react','react-dom','scheduler','@fontsource/figtree','@fontsource/space-grotesk','@fontsource/space-mono') {
        Copy-Item "web/node_modules/$lib/LICENSE" "$target\licenses\$(Split-Path $lib -Leaf).txt"
    }
    Copy-Item -LiteralPath 'README.md' -Destination $target
    foreach ($name in 'LICENSE','LICENSE.txt','LICENSE.md','NOTICE','NOTICE.md','CONTRIBUTING.md','SECURITY.md','ROADMAP.md') {
        if (Test-Path -LiteralPath $name -PathType Leaf) { Copy-Item -LiteralPath $name -Destination $target }
    }
    $docs = Join-Path $PSScriptRoot 'docs'
    Get-ChildItem -LiteralPath $docs -File -Recurse | Where-Object Extension -in '.md','.png','.svg','.jpg','.webp' |
        ForEach-Object {
            $dest = Join-Path $target $_.FullName.Substring($PSScriptRoot.Length + 1)
            New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
            Copy-Item -LiteralPath $_.FullName -Destination $dest
        }

    Add-Type -AssemblyName System.Drawing
    $bitmap = [System.Drawing.Bitmap]::new(64,64)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.Clear([System.Drawing.Color]::FromArgb(15,15,16))
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $font = [System.Drawing.Font]::new('Consolas',35,[System.Drawing.FontStyle]::Bold)
    $brush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(232,87,42))
    $g.DrawString('ox',$font,$brush,-1,1)
    $icon = [System.Drawing.Icon]::FromHandle($bitmap.GetHicon())
    $file = [IO.File]::Create("$PWD\.deps\desktop.ico")
    try { $icon.Save($file) } finally { $file.Dispose(); $icon.Dispose(); $font.Dispose(); $brush.Dispose(); $g.Dispose(); $bitmap.Dispose() }

    $common = @('/nologo','/codepage:65001','/platform:x64','/optimize+','/r:System.Web.Extensions.dll','/r:netstandard.dll',"/r:$target\Tomlyn.dll")
    $resources = foreach ($asset in 'index.html','assets/app.js','assets/app.css','favicon.svg') {
        "/resource:web/dist/$asset,$asset"
    }
    & $csc @common /target:winexe "/out:$target\OxMgrDesktop.exe" /win32icon:.deps\desktop.ico "/r:$target\Microsoft.Web.WebView2.Core.dll" "/r:$target\Microsoft.Web.WebView2.WinForms.dll" @resources src\*.cs
    if ($LASTEXITCODE) { throw 'Compilation failed' }
    if ($Test) {
        $testDir = New-Item -ItemType Directory -Path ".lab\test-$([DateTime]::Now.Ticks)" -Force
        Copy-Item "$target\Tomlyn.dll","$target\oxmgr.exe" -Destination $testDir
        $testSources = Get-ChildItem -Path 'src\*.cs' -File | Where-Object Name -notin @('Desktop.cs', 'Dialogs.cs') | ForEach-Object FullName
        & $csc @common /define:OXDESKTOP_TEST /target:exe "/out:$testDir\Smoke.exe" tests\Smoke.cs @testSources
        if ($LASTEXITCODE) { throw 'Test compilation failed' }
        if ($TestRedis) { & "$testDir\Smoke.exe" $TestRedis } else { & "$testDir\Smoke.exe" }
        if ($LASTEXITCODE) { throw 'Smoke test failed' }
    }
}

$stage = Join-Path $PWD ('.deps\stage-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    New-DesktopPackage $stage
    $zip = Join-Path $release 'OxMgr-Desktop-win-x64.zip'
    Compress-Archive -Path "$stage\*" -DestinationPath $zip -Force
    $digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    "$digest  $([IO.Path]::GetFileName($zip))" | Set-Content -LiteralPath "$zip.sha256" -Encoding Ascii
    Get-Item -LiteralPath $zip, "$zip.sha256" | Select-Object FullName,Length
    if ($PackageOnly) { return }

    Assert-DesktopInactive
    New-Item -ItemType Directory -Force -Path $runDir | Out-Null
    Get-ChildItem -LiteralPath $stage -File | Where-Object Name -ne 'oxfile.toml' |
        Copy-Item -Destination $runDir
    Copy-Item -LiteralPath "$stage\licenses","$stage\docs" -Destination $runDir -Recurse -Force
    $config = Join-Path $runDir 'oxfile.toml'
    if (!(Test-Path -LiteralPath $config)) {
        [IO.File]::Copy("$stage\oxfile.toml", $config, $false)
    }
    Get-Item -LiteralPath "$runDir\OxMgrDesktop.exe" | Select-Object FullName,Length
}
finally {
    $resolved = (Resolve-Path -LiteralPath $stage).ProviderPath
    if ($resolved -eq $stage -and [IO.Path]::GetDirectoryName($resolved) -eq "$PSScriptRoot\.deps" -and
        !((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $resolved -Recurse
    }
}
