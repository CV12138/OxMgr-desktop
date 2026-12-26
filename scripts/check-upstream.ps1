#Requires -Version 7.2
param([string]$Target)

$ErrorActionPreference = 'Stop'
$repo = 'Vladimir-Urik/OxMgr'
$pin = Get-Content -LiteralPath "$PSScriptRoot\..\experiments\windows-rust\upstream.json" -Raw | ConvertFrom-Json
$api = "https://api.github.com/repos/$repo"
$headers = @{ 'User-Agent' = 'OxMgr-Desktop-maintenance'; 'Accept' = 'application/vnd.github+json' }
function Get-UpstreamData([string]$Path) {
    Invoke-RestMethod -Uri "$api/$Path" -Headers $headers -TimeoutSec 20 -MaximumRetryCount 1
}
$latest = Get-UpstreamData 'releases/latest'
$baseline = Get-UpstreamData "commits/v$($pin.version)"
if ($pin.commit -ne $baseline.sha) { throw 'Pinned commit and upstream tag no longer match' }
if (!$Target) { $Target = $latest.tag_name }
if ($Target -notmatch '^(?:v[0-9]+\.[0-9]+\.[0-9]+|[a-fA-F0-9]{40}|master)$') {
    throw 'Pass an upstream release tag, a full commit hash or master'
}
$result = Get-UpstreamData "compare/$($pin.commit)...$Target"
if ($result.status -notin @('ahead','identical')) { throw "History requires manual review $($result.html_url)" }
[PSCustomObject]@{
    Pinned = "v$($pin.version)"
    Latest = $latest.tag_name
    Compared = $Target
    Commits = $result.ahead_by
    CompareUrl = $result.html_url
} | Format-List
if ($result.files.Count -ge 300) { Write-Warning 'GitHub limits file lists. Review the full diff in Git.' }
foreach ($file in $result.files) {
    $area = switch -Regex ($file.filename) {
        '^web/' { 'React'; break }
        '^src/(process|daemon|storage|ipc|oxfile|env_expand|config)' { 'Lifecycle, IPC or compatibility'; break }
        '^(Cargo\.|build.rs|\.github/workflows/)' { 'Build'; break }
        '^src/' { 'Core'; break }
        default { 'Other' }
    }
    [PSCustomObject]@{ Area = $area; Change = $file.status; File = $file.filename }
}
