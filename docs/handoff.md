# OxMgr Desktop 工程交接

更新于 2026-12-29。交付目标是可在本地试用的 Windows x64 Rust 候选版。桌面开发标识 `0.1.0+rust.candidate` 仅用于辨认构建，核心固定为 OxMgr v0.7.0。下一次正式版本号尚未确定。保留历史 C# Demo、v0.1.0 Release 与用户目录，停止 C# 功能开发。当前没有发行授权。

## 十分钟内了解项目

1. 阅读[试用指南](rust-preview.md)与[服务配置](configuration.md)。从源码运行 `pwsh -NoProfile -File .\build.ps1`，前置工具和可选参数见[开发指南](development.md)。首次下载与编译另需时间。
2. 双击 `out\OxMgr-Desktop-Candidate\OxMgrDesktop.exe`。先用已停止的 `portable-demo` 检查启动、健康、编辑、日志、重启和停止。ZIP 在 `release\OxMgr-Desktop-Candidate-win-x64.zip`。旧目录 `out\OxMgr-Desktop` 与 `out\OxMgr-Desktop-Preview` 不参与构建。
3. 熟悉[验证记录](verification.md)、[开发路线](../ROADMAP.md)和[发布清单](release-checklist.md)。现阶段先等试用反馈。真实数据库迁移、破坏性动作、兼容性调整、打标签和发布均需另行确认。快装和可编辑环境清单留给后续版本。

## 目录与调用关系

| 文件 | 职责 |
| --- | --- |
| `build.ps1`、`rust/build.ps1`、`rust/package.ps1` | 入口、固定上游投影和测试、白名单打包。`rust/upstream`、`rust/docs/examples`、`web/dist` 都是生成物。 |
| `rust/src/main.rs`、`rust/src/desktop/mod.rs` | 同一 EXE 按参数进入桌面、CLI 或 daemon。设置相对根目录、配置、临时目录和 WebView2。请求经认证 IPC 到守护进程的 `dispatch` 和 `execute`。 |
| `rust/src/desktop/host.rs`、`bridge.js`、`platform.rs` | Wry/Tao 宿主、同源限制、目录级单窗口事件、Windows 监听 PID 与启动句柄。桌面会话按 activation 识别本窗口启动的进程，自动换 PID 后仍能正确退出。 |
| `config.rs`、`offline.rs` | 保留 TOML 原文和注释，用 revision 防外部改动覆盖，写入前备份。冷启动检查旧 PID，存活或身份不明时中止。需要恢复时留存 `state/state.json.before-recovery`。 |
| `adapter.rs`、`lifecycle.rs` | 程序与参数预检、可选 TCP 就绪、停止命令解析、辅助进程与受管句柄退出确认。旧 `redis.rs` 只保留源码，未加入模块树。 |
| `monitor.rs`、`rust/patches/desktop.patch` | 上游管理器接入异步健康 JoinSet、退出事件、时钟、计划执行、重启和停机保护。`monitor.rs` 用路径属性编入 `process_manager` 内部，减少对原有模块可见性的修改。 |
| `web/src/desktop.ts`、`components` | React 的桌面桥、配置与登记合并、表单、批量、日志和窗口退出。服务快照、历史和实时日志复用上游 HTTP 和 WebSocket。普通浏览器没有桌面写权限。 |
| `rust/tests`、`examples` | 隔离回归和可供用户审查的外部停机示例。`probe.rs` 是测试专用进程。`scripts` 下另有历史独立验证工具。 |

Windows 的管理端口为 `127.0.0.1:47930` 和 `47931`。验证构建改为 `49930/49931`，要求在带 `verification.marker` 的目录运行。连接前核对两个端口归属和 EXE 路径。桌面和 CLI 共享守护进程。不要在窗口中直接启动服务，也不要放开上游写请求绕过停机逻辑。

## 行为约定和排错顺序

- 保存只改文件，当前实例和自动计划保留启动时的配置。手动重启先预检新配置，再按旧命令停机。新程序无法启动时不保证自动回滚。修改配置前先备份，停止后改名或删除，旧登记与新配置有冲突时先刷新。
- 常驻进程缺少停机命令时，GUI 先确认，CLI 需显式附加 `--allow-no-stop`。运行中再添加命令也不能改变旧进程的停机权限。需使用服务原生工具自行收尾。
- 手动、批量、窗口退出、计划或健康触发统一使用 `adapter::stop`。Windows 保留启动句柄，核对程序路径和可选监听者。辅助工具接收 `OXMGR_SERVICE_PID`，配置端口时还会收到 `OXMGR_SERVICE_PORT`。停止成功必须等实际受管进程正常退出。超时只取消辅助程序，不强杀服务。脚本不能自行转交无法追踪的后台任务。固定目标需使用者自行核实。
- 健康检查每次完成后再排下一次，命令返回 0 清零连续失败。异步报告需匹配 PID 和仍存活的旧句柄。健康失败达到阈值时即使 `never` 也会尝试正常重启，达到上限则尝试正常停止。失败保留进程并暂停自动重启，持续探测继续。`paused` 按登记 ID 管理，手动操作才能解除。计划重启也增加重启计数。
- UTC Cron 使用 5 或 6 个字段。短任务启用后等下一次，跳过重叠，最多保存 20 次历史。常驻服务使用 `cron_restart`。仅关窗口时计划继续，完全退出管理端后需手动重新启用。
- 先看 `state/logs/desktop-daemon.log` 和对应服务的 stdout、stderr。停机失败先核对可执行路径、PID、监听者、数据目录与凭据。不要删状态、按进程名终止或把第二个数据库指向同一目录。MySQL 子进程方案见[数据库说明](database-shutdown.md)。管理器看不到任意脚本内部实际操作的目标。
- 当前只支持 Windows x64 本地单实例。管理循环会等待停止命令，慢停机可能延迟其他操作或计划。多服务退出时已停机的项目不回滚。Windows 原生对话框、长时间压力、活动事务、多版本数据库和不同系统环境仍需验收。

## 调试命令

在独立运行目录使用同一份 EXE。GUI 子系统的控制台输出可用管道或重定向接收。`validate` 与版本命令可离线执行，其他命令需先打开窗口或单独启动 `daemon run`。`daemon stop` 只在没有活动服务和计划时成功。

```powershell
.\OxMgrDesktop.exe --desktop-version | Out-String
.\OxMgrDesktop.exe --version | Out-String
.\OxMgrDesktop.exe validate | Out-String
.\OxMgrDesktop.exe list --json | ConvertFrom-Json
.\OxMgrDesktop.exe start portable-demo | Out-String
.\OxMgrDesktop.exe status portable-demo | ConvertFrom-Json
.\OxMgrDesktop.exe logs portable-demo | Out-String
.\OxMgrDesktop.exe restart portable-demo | Out-String
.\OxMgrDesktop.exe stop portable-demo | Out-String
```

`logs` 返回日志路径。桌面窗口提供实时日志。自动测试用 `ProcessStartInfo` 重定向 UTF-8 管道，检查退出码。集成测试失败时，先看首行的临时目录和该目录的日志，确认两个监听者都指向测试 EXE。只可用测试副本处理自己启动的服务。若 MySQL 仍在运行，请保留独立测试目录中的 `client.ini`，核对实例后正常停机，最后再处理临时凭据。测试输出和目录不要提交。

## 维护上游补丁

基线为 `632b69dc184ab493f3a969bbae6c8e3b46c9beb9`。先运行 `.\build.ps1 -PrepareOnly` 获取上游。以下步骤从固定提交创建独立 LF 工作树，不会触碰上游检出或运行目录。每次先检查上一步退出码，应用失败立即停止。

```powershell
$repo = $PWD.Path
$pin = Get-Content .\rust\upstream.json -Raw | ConvertFrom-Json
$source = "$repo\.lab\upstream-v$($pin.version)"
$patch = "$repo\rust\patches\desktop.patch"
$work = New-Item -ItemType Directory "$repo\.lab\patch-$([guid]::NewGuid().ToString('N'))"
git -C $source -c core.autocrlf=false archive --format=zip "--output=$work\src.zip" $pin.commit src
Expand-Archive -LiteralPath "$work\src.zip" -DestinationPath $work
git -C $work init -q
git -C $work config core.autocrlf false
git -C $work add -- src
git -C $work apply --unidiff-zero --whitespace=error $patch
```

只在 `$work\src` 编辑需要改变的上游模块。入口由 `rust/src/main.rs` 覆盖，桌面增量模块直接在仓库修改。确认工作树的基准索引仍是原版。重建补丁后检查差异，再从仓库根目录运行测试。

```powershell
git -C $work diff --check
git -C $work diff --unified=0 "--output=$patch" -- src
git diff -- rust/patches/desktop.patch
.\build.ps1 -Test -PackageOnly
```

升级上游时先看 `scripts/check-upstream.ps1` 和[架构记录](architecture.md)。零上下文补丁要逐块核对位置，尤其是 `daemon.rs`、`process_manager.rs`、`health.rs`、Windows 终止路径、持久化和 HTTP 权限。同步清单及锁文件后复测。不要用用户的真实状态目录试升级。
