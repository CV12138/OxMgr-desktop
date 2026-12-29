# 从源码构建

[返回首页](../README.md) · [交接说明](handoff.md) · [验证记录](verification.md)

## 直接使用 Cargo

在 `devloop` 分支开发，详见[分支流程](../CONTRIBUTING.md#选择分支)。Windows x64 上需准备 Rust MSVC、Visual Studio C++ 构建工具、Windows SDK、Node.js 22.12 或更新的 22.x 和 npm。无需克隆上游。首次从可信源码构建时会安装锁文件指定的 Rust 和前端依赖，自动执行 npm 脚本。

```powershell
cargo check --locked
cargo build --locked
cargo test --locked
```

调试版位于 `target/debug/OxMgrDesktop.exe`。单元测试使用临时目录、本机回环端口、Windows PowerShell 和 Git 创建的临时本地仓库。联网更新用例单独执行。`src/main.rs` 是桌面、守护进程与 CLI 的共同入口。`build.rs` 从 `Cargo.toml` 的 `[package.metadata.oxmgr]` 读取引擎版本。核心直接在 `src/` 维护，见[同步官方源码](upstream.md)。

## 修改面板

[build.rs](../build.rs) 在编译前调用 [web/prepare.mjs](../web/prepare.mjs)。首次构建或依赖清单、锁文件、Node.js 版本等变化时，脚本用 `npm ci` 安装依赖。TypeScript 检查和 Vite 构建通过后，Rust 将 HTML、JavaScript、CSS 和图标嵌入 EXE。运行时无需 npm。

脚本将输入和输出的摘要保存在 `web/node_modules/.oxmgr-dashboard`。面板源码、入口、公共资源或构建配置有变化，或者产物缺失、内容不符时，会重新构建。仅修改 Rust 源码可以复用现有面板。手动全量重建并检查当前状态可执行以下命令。

```powershell
node web/prepare.mjs --clean
cargo build --locked
git status --short -- web
git ls-files -- web/dist
```

最后一条命令应无输出。只提交源文件、配置和锁文件。`web/dist/` 和 `web/node_modules/` 都由工具生成，打包会重建这两个目录，请勿存放手工文件或在同一工作区并发运行前端构建和打包。如果更改产物文件名，需同步修改 `build.rs`、`web/prepare.mjs` 和 `src/daemon/dashboard.rs`。

**离线构建** 需要事先缓存完整的 crates 和当前平台的 npm 包。Cargo 的 `--offline` 只约束 Cargo。可在单独的 PowerShell 会话里执行以下命令。

```powershell
$env:npm_config_offline = 'true'
cargo build --offline --locked
```

## 常用命令

完整打包另需 PowerShell 7.2 以上和 Git。窗口验证需 WebView2 和交互式 Windows 会话。首次安装前端依赖需访问 npm。请在仓库根目录按需选择一条。

```powershell
.\build.ps1
.\build.ps1 -Test -PackageOnly
.\build.ps1 -Test -TestRedis 'C:\tools\redis\redis-server.exe' -TestMySQL 'C:\tools\mysql-8.0.11'
```

| 参数 | 行为 |
| --- | --- |
| 默认 | 执行 `npm ci` 和 TypeScript 检查、打包面板、`cargo build --locked --release`、生成并回读 ZIP，更新本地候选目录。 |
| `-PackageOnly` | 生成 ZIP 和校验文件，不写 `out`。推荐用于 CI 和日常回归。 |
| `-Test` | 增加 Rust 格式、两种特性的 Clippy、完整单测（联网用例除外）、隐藏 WebView2 和独立进程测试、发行构建检查及 ZIP 解压运行。 |
| `-TestRedis` | 自动启用 `-Test`。指定可信的 Windows Redis 5.0.14.1 `redis-server.exe`，同目录需有 `redis-cli.exe`。复制程序并使用新目录和独立配置，分别测试无口令和随机口令的回环实例。 |
| `-TestMySQL` | 自动启用 `-Test`。指定可信 MySQL 8.0.11 根目录，包含 `bin` 和 `share`。只复制程序、DLL 和资源，独立初始化。 |

编译产物位于 `target/release/OxMgrDesktop.exe`，候选目录位于 `out/OxMgr-Desktop-Candidate`，传输包位于 `release/OxMgr-Desktop-Candidate-win-x64.zip`。构建不会读取现有运行目录来制作 ZIP。重复构建保留候选目录的配置和已有示例脚本，更新 EXE 前检测是否有该路径的运行实例。如需体验新示例，请在新目录解压。

测试用到 `49930/49931`、`39337–39339`，可选 Redis 用 `38818`，可选 MySQL 用 `39360` 并预留 `39361`。解压后的优化版测试必须独占 `47930/47931`。如已占用，请用原管理器完成正常退出，或先只运行下方的定向测试。避免同机并发运行多组集成测试。脚本成功后清理本次单测和打包暂存目录。其余隔离测试与失败现场保留在 `.lab/`，可能含数据库、日志和凭据，不要上传。

## 验证 ZIP 的无参数窗口

执行 `.\tests\window.ps1`。脚本校验本机构建的 ZIP，解压到 `.lab/` 下的独立目录，再通过 Cargo 运行 [Rust 窗口验收助手](../tests/fixtures/window.rs)。助手用 Win32 创建不切换前台的临时桌面，在该桌面无参数启动优化版。核对窗口标题、WebView2 目录、更新检查标记、重复启动的退出码和管理端 PID。最后让测试窗口的消息循环退出，使用 `daemon stop` 关闭空闲的测试管理端。此步骤需要本机交互式 Windows 会话、可用的 WebView2 和空闲的 `47930/47931`，不加入常规 CI。正常退出弹窗另由隐藏 WebView2 交互测试覆盖。

## 定向调试

```powershell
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

[Windows 工作流](../.github/workflows/windows.yml) 在推送到 `devloop` 或 `main`、拉取请求或手动触发时，使用只读权限验证干净检出。CI 拒绝跟踪 `web/dist/`，先运行 `cargo check --locked` 验证从源码生成面板以及删除生成的 JS 后自动恢复，再执行 `.\build.ps1 -Test -PackageOnly`，最后检查工作区干净。CI 不下载数据库，不创建标签、草稿或 Release。官方版本和修复核对见[上游维护](upstream.md)。
