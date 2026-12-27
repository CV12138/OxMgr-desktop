param([Parameter(Mandatory)][string]$Zip)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$path = (Resolve-Path -LiteralPath $Zip).ProviderPath
$digest = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
$expected = "$digest  $([IO.Path]::GetFileName($path))"
if ((Get-Content -LiteralPath "$path.sha256" -Raw).Trim() -ne $expected) {
    throw 'Package checksum or filename mismatch'
}

$allowed = @(
    'OxMgrDesktop.exe','oxmgr.exe','oxfile.toml','Tomlyn.dll','WebView2Loader.dll',
    'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.WinForms.dll',
    'LICENSE','README.md','ROADMAP.md','CHANGELOG.md','CONTRIBUTING.md',
    'docs/configuration.md','docs/architecture.md','docs/database-shutdown.md',
    'docs/development.md','docs/verification.md','docs/release-checklist.md',
    'docs/rust-preview.md',
    'docs/images/dashboard.png','licenses/figtree.txt','licenses/OxMgr.txt',
    'licenses/react-dom.txt','licenses/react.txt','licenses/scheduler.txt',
    'licenses/space-grotesk.txt','licenses/space-mono.txt','licenses/Tomlyn.txt',
    'licenses/WebView2-Notice.txt','licenses/WebView2.txt'
)
$archive = [IO.Compression.ZipFile]::OpenRead($path)
try {
    $entries = @{}
    foreach ($entry in $archive.Entries) {
        $key = $entry.FullName.Replace('\','/')
        if ($key -cin @('docs/','docs/images/','licenses/')) { continue }
        if ($key -cnotin $allowed -or $entries.ContainsKey($key) -or !$entry.Length) {
            throw "Unexpected, empty or duplicate ZIP member $key"
        }
        $entries[$key] = $entry
    }
    foreach ($key in $allowed) {
        if (!$entries.ContainsKey($key)) { throw "Missing ZIP member $key" }
        if ($key -notlike '*.md' -and $key -ne 'oxfile.toml') { continue }
        $reader = [IO.StreamReader]::new($entries[$key].Open(), [Text.UTF8Encoding]::new($false,$true))
        try { $content = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($key -eq 'oxfile.toml' -and $content.Trim() -cne 'version = 1') {
            throw 'Release configuration must be empty'
        }
        foreach ($match in [regex]::Matches($content,'\]\((?!https://|#)([^)#]+)(?:#[^)]*)?\)')) {
            $target = $match.Groups[1].Value
            $base = [Uri]::new("https://package.invalid/$key")
            $url = [Uri]::new($base,$target)
            if ($url.Host -ne $base.Host -or $url.AbsolutePath.TrimStart('/') -cnotin $allowed) {
                throw "Unresolved link in $key to $target"
            }
        }
    }
    Write-Output "OK $($entries.Count) package files, empty configuration, local links and checksum"
} finally {
    $archive.Dispose()
}
