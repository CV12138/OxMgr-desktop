# 从源码构建

[返回首页](../README.md) · [交接说明](handoff.md) · [验证记录](verification.md)

当前开发和持续集成只构建 Rust。Windows x64 本机使用 Rust 1.95.0 MSVC、Node.js 22、npm、Git、PowerShell 7.2 以上、Visual Studio C++ 构建工具与 Windows SDK。窗口测试需要 WebView2。首次构建会访问 GitHub、npm 和 crates.io。建议用较短的本地路径克隆。

## 工程入口

直接在仓库根目录工作。`Cargo.toml` 和 `Cargo.lock` 管理 Rust 依赖，`src/main.rs` 是桌面、守护进程与 CLI 共用的入口。`build.rs` 读取核心版本号。PowerShell 脚本负责获取固定版本的上游、应用补丁、构建面板与打包。

首次克隆、切换核心版本、修改 `patches/` 或 `web/` 后，请先执行 `.\build.ps1 -PrepareOnly`。随后可以在根目录使用 `cargo check --locked`、`cargo build --locked` 或下方的定向测试。普通 Rust 源码修改无需重新生成上游。`upstream/`、`target/`、`web/dist/` 和 `.lab/` 都不纳入版本控制。不要在 `upstream/` 直接开发，修改核心的流程见[补丁维护](handoff.md#维护上游补丁)。

## 常用命令

在仓库根目录打开 PowerShell 7，按需选择一条。

```powershell
.\build.ps1
.\build.ps1 -Test -PackageOnly
.\build.ps1 -PrepareOnly
.\build.ps1 -Test -TestRedis 'C:\tools\redis\redis-server.exe' -TestMySQL 'C:\tools\mysql-8.0.11'
```

| 参数 | 行为 |
| --- | --- |
| 默认 | 从固定上游还原源码、应用补丁、执行 `npm ci` 和 TypeScript 检查、打包面板、`cargo build --locked --release`、生成并回读 ZIP，更新本地候选目录。 |
| `-PackageOnly` | 生成 ZIP 和校验文件，不写 `out`。推荐用于 CI 和日常回归。 |
| `-Test` | 增加 Rust 格式、两种特性的 Clippy、定向单测、隐藏 WebView2 和独立进程测试、发行构建检查及 ZIP 解压运行。 |
| `-TestRedis` | 自动启用 `-Test`。指定可信的 Windows Redis 5.0.14.1 `redis-server.exe`，同目录需有 `redis-cli.exe`。复制程序并使用新目录和独立配置，分别测试无口令和随机口令的回环实例。 |
| `-TestMySQL` | 自动启用 `-Test`。指定可信 MySQL 8.0.11 根目录，包含 `bin` 和 `share`。只复制程序、DLL 和资源，独立初始化。 |
| `-PrepareOnly` | 生成 `upstream/` 下的源码、上游测试样例与面板资源后返回，适合直接使用 Cargo 调试。 |
| `-Upstream` | 指定本地上游 Git 仓库，必须包含 `upstream.json` 对应的标签和提交。脚本使用 Git archive，不使用工作树改动。 |

编译产物位于 `target/release/OxMgrDesktop.exe`，候选目录位于 `out/OxMgr-Desktop-Candidate`，传输包位于 `release/OxMgr-Desktop-Candidate-win-x64.zip`。构建不会读取现有运行目录来制作 ZIP。重复构建保留候选目录的配置和已有示例脚本，更新 EXE 前检测是否有该路径的运行实例。如需体验新示例，请在新目录解压。

测试用到 `49930/49931`、`39337–39339`，可选 Redis 用 `38818`，可选 MySQL 用 `39360` 并预留 `39361`。解压后的优化版测试必须独占 `47930/47931`。如已占用，请用原管理器完成正常退出，或先只运行下方的定向测试。避免同机并发运行多组集成测试。准备或打包成功后，脚本会清理本次 `.lab/prepare-*` 暂存目录。上游缓存、独立测试目录和失败现场仍保留在 `.lab/`，可能含凭据、数据库和日志，不要上传。

## 验证 ZIP 的无参数窗口

执行 `.\tests\window.ps1`。脚本校验本机构建的 ZIP，解压到独立目录，用 Win32 创建不切换前台的临时桌面，在该桌面无参数启动优化版。核对窗口标题、WebView2 目录、更新检查标记、重复启动的退出码和管理端 PID。最后让测试窗口的消息循环退出，使用 `daemon stop` 关闭空闲的测试管理端。此步骤需要本机交互式 Windows 会话、可用的 WebView2 和空闲的 `47930/47931`，不加入常规 CI。正常退出弹窗另由隐藏 WebView2 交互测试覆盖。

## 定向调试

```powershell
.\build.ps1 -PrepareOnly
$env:CARGO_PROFILE_DEV_DEBUG = '0'
cargo test --locked --features verification --bin OxMgrDesktop -- desktop:: oxfile:: env_expand:: storage:: commands::apply:: commands::validate:: schedule:: process_manager::scheduled:: process_manager::tests::cron:: --test-threads=1
cargo build --locked --features verification
.\tests\integration.ps1 -PanelOnly
.\tests\integration.ps1 -StopOnly -TestRedis 'C:\tools\redis\redis-server.exe'
.\tests\integration.ps1 -TimersOnly
.\tests\integration.ps1 -DatabaseOnly -TestMySQL 'C:\tools\mysql-8.0.11'
cargo test --locked --features verification --bin OxMgrDesktop -- desktop::updates::tests::live_release_check --ignored --exact --nocapture
```

`-StopOnly` 验证窗口、控制台、授权强制、身份拒绝及定时和健康触发的停机，指定 `-TestRedis` 后再验证 Redis 自定义停止命令，包括 `redis-cli.exe` 和 Windows PowerShell 5.1 示例脚本。`-PanelOnly` 在两个尺寸的真实 WebView2 里检查表单。独立的 Windows 信号实验见[验证说明](verification.md#通用停机)。`-TimersOnly` 只运行健康检查及多种自动恢复条件的组合测试。完整计划任务和定时重启请运行无筛选的 `.\tests\integration.ps1`。联网检查单独执行，需要能访问 GitHub。不要在用户目录中运行测试或将 `verification` 特性打入试用包。

## CI 和维护

[Windows 工作流](../.github/workflows/windows.yml) 在推送到 main、拉取请求或手动触发时，使用只读权限执行 `.\build.ps1 -Test -PackageOnly`。CI 不下载数据库，不创建标签、草稿或 Release。核心版本核对可用 `.\scripts\check-upstream.ps1`，补丁生成和审查流程见[交接说明](handoff.md)。
