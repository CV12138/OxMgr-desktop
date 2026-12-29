#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
$zip = "$root\release\OxMgr-Desktop-Candidate-win-x64.zip"
$expected = (Get-Content -LiteralPath "$zip.sha256" -Raw).Split(' ')[0]
if ((Get-FileHash -LiteralPath $zip).Hash -ne $expected) {throw 'ZIP hash mismatch'}
$lab = New-Item -ItemType Directory -Path "$root\.lab" -Force
if ($lab.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Invalid test root'}
$dir = "$lab\窗口验收 $([guid]::NewGuid().ToString('N'))"
Expand-Archive -LiteralPath $zip -DestinationPath $dir
$exe = "$dir\OxMgrDesktop.exe"
function Get-CandidatePorts { Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 47930,47931 }
if (Get-CandidatePorts) {throw 'Ports occupied'}
try {
    cargo run --locked --manifest-path "$root\Cargo.toml" --example window-check -- $dir
    if ($LASTEXITCODE) {throw "Window verification failed in $dir"}
} finally {
    $ports=@(Get-CandidatePorts)
    if ($ports.Count -eq 2 -and $ports[0].OwningProcess -eq $ports[1].OwningProcess) {
        $owner=Get-Process -Id $ports[0].OwningProcess
        if ($owner.Path -eq $exe) {
            $cli=Start-Process -WindowStyle Hidden -FilePath $exe -WorkingDirectory $dir -ArgumentList 'daemon','stop' -PassThru
            if (!$cli.WaitForExit(9000) -or $cli.ExitCode -or !$owner.WaitForExit(5000)) {throw 'Unexpected daemon status'}
        }
    }
    if ((Get-Process -Name OxMgrDesktop -ErrorAction SilentlyContinue|Where-Object Path -eq $exe) -or (Get-CandidatePorts)) {throw 'Test did not exit'}
}
Write-Output 'PASS isolated window closed and empty daemon stopped'
