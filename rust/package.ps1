#Requires -Version 7.2
param(
    [Parameter(Mandatory)][string]$Binary,
    [Parameter(Mandatory)][string]$Stage,
    [switch]$Test,
    [switch]$PackageOnly
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
$release = New-Item -ItemType Directory -Path "$root\release" -Force
$bundle = New-Item -ItemType Directory -Path "$Stage\bundle"
$files = [ordered]@{
    'OxMgrDesktop.exe' = $Binary
    'oxfile.toml' = "$root\examples\try.toml"
    'README.md' = "$root\docs\rust-preview.md"
    'configuration.md' = "$root\docs\configuration.md"
    'database-shutdown.md' = "$root\docs\database-shutdown.md"
    'examples/portable-demo.ps1' = "$root\examples\portable-demo.ps1"
    'examples/mysql-control.ps1' = "$root\examples\mysql-control.ps1"
    'examples/redis-stop.ps1' = "$root\examples\redis-stop.ps1"
    'examples/services.toml' = "$root\examples\services.toml"
    'LICENSE' = "$root\LICENSE"
    'licenses/OxMgr.txt' = "$root\licenses\OxMgr.txt"
}
foreach ($module in 'react','react-dom','scheduler','@fontsource/space-mono','@fontsource/space-grotesk','@fontsource/figtree') {
    $label = Split-Path -Leaf $module
    $files["licenses/$label.txt"] = "$root\web\node_modules\$module\LICENSE"
}
foreach ($entry in $files.GetEnumerator()) {
    $destination = Join-Path $bundle $entry.Key
    New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
    Copy-Item -LiteralPath $entry.Value -Destination $destination
}
$zip = 'OxMgr-Desktop-Candidate-win-x64.zip'
$archive = "$Stage\$zip"
[IO.Compression.ZipFile]::CreateFromDirectory($bundle.FullName, $archive)
$check = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    $list = @($check.Entries | ForEach-Object { $_.FullName.Replace('\','/') })
    if (Compare-Object -CaseSensitive -ReferenceObject @($files.Keys) -DifferenceObject $list) {
        throw 'Unexpected file list in candidate ZIP'
    }
} finally {
    $check.Dispose()
}
$unpacked = "$Stage\解压 test"
Expand-Archive -LiteralPath $archive -DestinationPath $unpacked
foreach ($entry in $files.GetEnumerator()) {
    if ((Get-FileHash -LiteralPath "$unpacked\$($entry.Key)").Hash -ne (Get-FileHash -LiteralPath $entry.Value).Hash) {
        throw "Damaged file in candidate ZIP $($entry.Key)"
    }
}
if ($Test) {
    & "$PSScriptRoot\tests\candidate.ps1" -Directory $unpacked
}
$hash = (Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$archive.sha256" -Value "$hash  $zip" -Encoding ascii
Copy-Item -LiteralPath $archive,"$archive.sha256" -Destination $release -Force
if ((Get-FileHash -LiteralPath "$release\$zip").Hash -ne $hash) {throw 'Failed to copy candidate ZIP'}
Write-Output "Candidate ZIP $release\$zip ($hash)"
if ($PackageOnly) {return}
$out = New-Item -ItemType Directory -Path "$root\out\OxMgr-Desktop-Candidate" -Force
$exe = "$out\OxMgrDesktop.exe"
if (Get-Process -Name OxMgrDesktop -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) {
    throw 'Close the candidate window and stop its daemon first. The ZIP is ready.'
}
if ((Test-Path -LiteralPath "$out\oxmgr.exe") -or (Test-Path -LiteralPath "$out\OxMgrDesktop.dll")) {
    throw 'Another version is installed in the candidate directory'
}
foreach ($name in $files.Keys) {
    $target = Join-Path $out $name
    if (($name -eq 'oxfile.toml' -or $name.StartsWith('examples/')) -and (Test-Path -LiteralPath $target)) {
        continue
    }
    New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
    Copy-Item -LiteralPath "$bundle\$name" -Destination $target -Force
}
Write-Output "Candidate ready $exe"
