# 同步 OxMgr 官方源码

[构建与测试](development.md) · [桌面架构](handoff.md) · [验证范围](verification.md) · [发布前检查](release-checklist.md)

## 基线和来源

| 项目 | 约定 |
| --- | --- |
| 桌面仓库 | [CV12138/OxMgr-desktop](https://github.com/CV12138/OxMgr-desktop)，远端名 `origin` |
| 官方仓库 | [Vladimir-Urik/OxMgr](https://github.com/Vladimir-Urik/OxMgr)，远端名 `upstream`，默认分支 `master` |
| 核心基线 | [v0.7.0](https://github.com/Vladimir-Urik/OxMgr/tree/632b69dc184ab493f3a969bbae6c8e3b46c9beb9)，提交 `632b69dc184ab493f3a969bbae6c8e3b46c9beb9` |
| 版本来源 | `Cargo.toml` 中 `[package].version` 是桌面版本。`[package.metadata.oxmgr]` 保存引擎版本、完整提交号和来源仓库。`build.rs` 读取版本供 CLI 和面板使用。 |
| 版权 | [Vladimír Urík 的 MIT 许可](../licenses/OxMgr.txt)与[桌面版许可](../LICENSE)均随 ZIP 分发。 |

官方 v0.7.0 的 Cargo 包版本仍写着 `0.6.0`。以官方发行标签和核实过的提交为准。单独引入修复时保留基线，在提交说明和更新记录中写明来源。完整同步正式标签后再调整引擎元数据。桌面版本单独决定。

迁移提交 `b124b1c` 的第一父提交是原桌面版 `afe3653`，第二父提交是官方 v0.7.0。首次接入时先保留桌面树，再在同一次合并中引入官方 `src/`、测试样例和已有桌面改动。已有桌面入口、依赖锁、React 面板、许可和 CI 保持独立。发行脚本、原版 CLI 端到端测试及无关文档可在官方提交中查阅。

**上游同步从 `devloop` 切出 `sync/*` 分支。** 验证后用普通合并或快进合回 `devloop`。将来发版时用合并提交将 `devloop` 合入 `main`。不要压缩、变基或只摘取同步合并提交，否则新引入的上游父提交可能丢失。后续同步按常规三方合并处理，不再使用 `--allow-unrelated-histories`、`-s ours` 或整树覆盖。

## 换机后首次设置

仅维护上游时需要远端。普通编译不需要。使用完整 Git 克隆。远端设置只存在本地，先执行 `git remote -v`。如果已经有 `upstream`，核对地址后跳过添加步骤。为避免与桌面版发行标签重名，官方标签单独保存到 `refs/tags/upstream/`。

```powershell
git remote add --no-tags upstream https://github.com/Vladimir-Urik/OxMgr.git
git config remote.upstream.pushurl DISABLED
.\scripts\check-upstream.ps1
git merge-base HEAD upstream/master
git merge-base --is-ancestor refs/tags/upstream/v0.7.0 HEAD
```

最后一条成功时无输出且退出码为 0。如果不满足祖先关系，检查分支、浅克隆和标签来源。上游已配置但未禁用自动取标签时运行 `git config remote.upstream.tagOpt --no-tags`。不要将上游标签批量推送到 `origin`。

## 查看候选变更

```powershell
.\scripts\check-upstream.ps1
.\scripts\check-upstream.ps1 -Target master
.\scripts\check-upstream.ps1 -Target v0.7.0
.\scripts\check-upstream.ps1 -Offline -Target 9a4a06c057c1f81b6e7b081656c7b47b99bcf48b
```

默认查询 GitHub 最新正式发行。显式指定目标可以跳过发行接口。联网模式只获取官方 `master` 和指定的标签，检查基线标签对应的提交及祖先关系。`-Offline` 只读本地引用，默认比较上次获取的 `upstream/master`。完整提交号必须在官方主分支历史中。检查不会把修改合入当前分支。

输出的提交数与文件清单相对记录的基线计算，包含文档。候选列表按代码和测试路径筛选，并排除已合并或差异等价的普通提交。手动解决过冲突的修复可能再次出现。同步前用 `git show <完整提交号>` 看实际内容，并查阅已有提交中的 `cherry picked from commit` 记录。

## 只引入一项修复

适合需要提前修正某个问题的情况。先确认 `git status -sb` 显示当前分支为已同步的 `devloop` 且工作区干净。以下使用实际演练过的日志修复为例。标题只提到了文档，但它也改动了进程退出事件和测试。当前桌面基线尚未采用该修复。

```powershell
$fix = '9a4a06c057c1f81b6e7b081656c7b47b99bcf48b'
.\scripts\check-upstream.ps1 -Target $fix
git show --stat $fix
git show $fix -- src
git switch -c sync/stderr-tail
git cherry-pick -x $fix
```

有冲突时先按下文解决并暂存，再执行 `git cherry-pick --continue`。检查 `git log -1 --format=%B` 保留来源提交。放弃尚未完成的操作用 `git cherry-pick --abort`。若依赖多个提交，先核对每个提交的前置条件，再从早到晚逐个处理。

## 同步一个正式版本

从已同步的 `devloop` 开始，工作区保持干净。将下列变量设为实际要同步的正式标签。示例以当前基线演示，已经合入的版本无需再次合并。

```powershell
$tag = 'v0.7.0'
.\scripts\check-upstream.ps1 -Target $tag
if ($LASTEXITCODE) { throw '先确认上游版本和历史' }
$ref = "refs/tags/upstream/$tag"
git show --no-patch --format='%H %s' $ref
git log --oneline "HEAD..$ref"
```

确认目标确有更新后再执行以下步骤。日常开发优先同步正式标签。若要评估主分支，单独建立实验分支并将目标改为已检查的 `upstream/master`。

```powershell
git switch -c "sync/oxmgr-$tag"
git merge --no-ff --no-commit $ref
```

解决冲突、核实核心版本与许可后，同步 `Cargo.toml` 的引擎版本和完整提交号。提交前查看 `git diff --cached --stat` 和 `git diff --cached --check`。完成合并使用 `git commit`，再执行 `git merge-base --is-ancestor $ref HEAD` 核对第二条历史仍可追溯。放弃未完成的合并使用 `git merge --abort`。

## 冲突与验证

1. 用 `git status --short` 和 `git diff --cc` 查冲突。合并时可用 `git show :1:src/process_manager.rs` 查看共同基线。把前缀改为 `:2:` 查看桌面侧，改为 `:3:` 查看上游侧。对照各自改动逐段处理。只暂存已审核文件。
2. 优先核对 `src/process_manager.rs`、`src/process_manager/`、`src/daemon.rs`、`src/daemon/http.rs`、`src/desktop/`、持久化和启动参数。保留原句柄与 PID 核验、停止授权、退出确认、自动恢复失败暂停、只读 HTTP 和冷启动保护。演练中的日志修复只引入有界的日志读取等待，不能顺带恢复上游进程树清理。
3. 核对桌面包名、入口、Windows 依赖、两份锁文件和工作流权限。文档按适用范围合并。保留桌面的构建与发布流程，核对 `web/src/`、`web/public/`、入口和 Vite 配置。
4. 官方会提交 `web/dist/`。合并或摘取时，即使有忽略规则，也可能出现“桌面已删除、上游已修改”的冲突，或直接暂存上游新增的生成物。先用 `git status --short -- web/dist` 和 `git ls-files --stage -- web/dist` 查看。确认是生成物后逐项保留删除，例如 `git rm -- web/dist/assets/app.js`。不要删除对应源码或将重建结果暂存。核对忽略规则仍在，按[开发指南](development.md#修改面板)重建，再确认 `git ls-files -- web/dist` 没有输出。
5. 用独立测试目录运行下列检查。涉及数据库时按[开发指南](development.md)补充 `-TestRedis` 和 `-TestMySQL`。在新目录核实 ZIP、WebView2、双版本号和已有配置兼容性。通过后更新验证记录和更新日志。完整版本合回 `devloop` 后再用 `git merge-base --is-ancestor $ref devloop` 验证祖先关系。单项修复则核对来源提交说明。

```powershell
cargo fmt --check
cargo check --locked
cargo test --locked
.\build.ps1 -Test -PackageOnly
.\tests\window.ps1
git diff --check
```

## 回退

迁移前的提交保留在 `afe3653`，原开发机另有本地分支 `backup/before-git-upstream-afe3653`。要看旧代码，可以在新目录执行 `git worktree add --detach ..\OxMgr-before-migration afe3653`，无需重写现有分支。已完成的实验可以直接切回原桌面分支。涉及持久化变动时，使用隔离配置副本验证回退，禁止新旧版本并行连接同一数据目录。
