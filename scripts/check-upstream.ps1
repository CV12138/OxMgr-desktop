#Requires -Version 7.2
param(
    [string]$Target,
    [switch]$Offline
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..").Path
$repository = 'https://github.com/Vladimir-Urik/OxMgr.git'
$master = 'refs/remotes/upstream/master'
$versionPattern = '^v[0-9]+\.[0-9]+\.[0-9]+$'

function Invoke-RepositoryGit([string[]]$Arguments) {
    & git -C $root -c core.quotepath=false @Arguments
    if ($LASTEXITCODE) { throw "Git 命令失败：git $Arguments" }
}

function Resolve-UpstreamCommit([string]$Ref) {
    $commit = git -C $root rev-parse --verify --quiet "$Ref^{commit}"
    if ($LASTEXITCODE) { throw "无法解析 $Ref。请配置 upstream 并去掉 -Offline 后重试。" }
    return $commit
}

function Assert-Ancestor([string]$Parent, [string]$Child) {
    git -C $root merge-base --is-ancestor $Parent $Child
    if ($LASTEXITCODE) { throw "$Parent 不是 $Child 的祖先。请先检查仓库历史，不要直接合并。" }
}

if ((Invoke-RepositoryGit @('rev-parse','--is-shallow-repository')) -eq 'true') {
    throw '请先运行 git fetch --unshallow --no-tags origin 获取完整历史。'
}
$metadata = cargo metadata --format-version 1 --locked --no-deps --offline --manifest-path "$root\Cargo.toml"
if ($LASTEXITCODE) { throw '无法读取 Cargo.toml 中的 OxMgr 基线。' }
$package = ($metadata | ConvertFrom-Json).packages | Where-Object name -eq 'oxmgr-desktop'
$pin = $package.metadata.oxmgr
$baseline = "v$($pin.version)"
if ($pin.repository -ne $repository -or $baseline -cnotmatch $versionPattern -or $pin.commit -cnotmatch '^[a-f0-9]{40}$') {
    throw '请核对 Cargo.toml 的 [package.metadata.oxmgr] 来源、版本和完整提交号。'
}

if (!$Offline) {
    if ('upstream' -notin (Invoke-RepositoryGit @('remote'))) {
        throw "请先执行 git remote add --no-tags upstream $repository 和 git config remote.upstream.pushurl DISABLED"
    }
    if ((Invoke-RepositoryGit @('remote','get-url','upstream')) -ne $repository) {
        throw "upstream 地址与 $repository 不符，请核实 git remote -v。"
    }
    if (!$Target) {
        $headers = @{ 'User-Agent' = 'OxMgr-Desktop-maintenance'; 'Accept' = 'application/vnd.github+json' }
        try {
            $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/Vladimir-Urik/OxMgr/releases/latest' -Headers $headers -TimeoutSec 20
        } catch {
            throw "GitHub 正式版查询失败。可用 -Target master 跳过 API 或 -Offline 使用缓存。$($_.Exception.Message)"
        }
        if ($release.draft -or $release.prerelease -or $release.tag_name -cnotmatch $versionPattern) {
            throw '无法确认最新正式版，请用 -Target 指定标签。'
        }
        $Target = $release.tag_name
    }
} elseif (!$Target) {
    $Target = 'master'
}
if ($Target -cne 'master' -and $Target -cnotmatch $versionPattern -and $Target -notmatch '^[0-9a-f]{40}$') {
    throw '请指定 master、正式标签（如 v0.7.0）或 master 历史中的 40 位提交号。'
}

if (!$Offline) {
    $refs = @("refs/heads/master:$master","refs/tags/$($baseline):refs/tags/upstream/$baseline")
    if ($Target -cmatch $versionPattern -and $Target -ne $baseline) {
        $refs += "refs/tags/$($Target):refs/tags/upstream/$Target"
    }
    Invoke-RepositoryGit (@('fetch','--atomic','--no-tags','--no-prune','--refmap=',
        '--no-write-fetch-head','--no-recurse-submodules','upstream') + $refs)
}

$base = Resolve-UpstreamCommit "refs/tags/upstream/$baseline"
if ($base -ne $pin.commit) { throw "上游标签 $baseline 与记录的提交号不符，请检查标签是否移动。" }
Assert-Ancestor $base HEAD
if ($Target -cmatch $versionPattern) {
    $tip = Resolve-UpstreamCommit "refs/tags/upstream/$Target"
} elseif ($Target -eq 'master') {
    $tip = Resolve-UpstreamCommit $master
} else {
    $tip = Resolve-UpstreamCommit $Target
    Assert-Ancestor $tip (Resolve-UpstreamCommit $master)
}
Assert-Ancestor $base $tip

$count = Invoke-RepositoryGit @('rev-list','--count',"$base..$tip")
Write-Output "桌面版本 $($package.version)"
Write-Output "上游基线 $baseline $base"
Write-Output "比较目标 $Target $tip"
Write-Output "上游新增 $count 个提交"
if ($count -eq 0) { return }
Write-Output "https://github.com/Vladimir-Urik/OxMgr/compare/$base...$tip"
Write-Output '上游文件变更（相对记录的基线）'
foreach ($change in Invoke-RepositoryGit @('diff','--no-renames','--name-status',$base,$tip)) {
    $status, $file = $change -split '\t', 2
    $area = switch -Regex ($file) {
        '^web/dist/' { '面板生成物，按桌面源码重建'; break }
        '^web/' { 'React 面板'; break }
        '^src/(process|daemon|storage|ipc|oxfile|env_expand|config|schedule|ecosystem)' { '生命周期、接口与兼容性'; break }
        '^(Cargo\.|build\.rs|\.github/workflows/|scripts/)' { '构建与自动化'; break }
        '^src/' { '核心'; break }
        default { '其他' }
    }
    Write-Output "$status [$area] $file"
}
Write-Output '待审查的代码和测试提交（排除已合并或补丁等价的普通提交，按路径筛选，需人工确认）'
$candidates = Invoke-RepositoryGit @('log','--right-only','--cherry-pick','--no-merges','--reverse','--format=%H %s',
    "HEAD...$tip",'--','src','tests','web/src','web/package.json','web/package-lock.json','Cargo.toml','Cargo.lock','build.rs')
if ($candidates) { Write-Output $candidates } else { Write-Output '无' }
