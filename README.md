# OxMgr Desktop

用一个中文 Windows 窗口管理本机开发服务。把已有的免安装程序、参数、工作目录和环境变量登记到 `oxfile.toml`，按需启动、重启、停止和看日志。无需 Docker、WSL、虚拟机或 Windows 服务注册。

**Windows x64 试用版 `v0.2.0-rc.1` 已进入验收阶段，尚未正式发布。** 桌面版由 [CV12138](https://github.com/CV12138) 维护，使用 Rust、Wry、Tao 和 WebView2。核心和面板基于 [Vladimír Urík](https://github.com/Vladimir-Urik) 开发的 [OxMgr 0.7.0](https://github.com/Vladimir-Urik/OxMgr/tree/v0.7.0)。[查看贡献者](https://github.com/CV12138/OxMgr-desktop/graphs/contributors)

日常开发和试用请使用 [`devloop` 分支](https://github.com/CV12138/OxMgr-desktop/tree/devloop)。`main` 保留为默认分支，完成[发布前验收](docs/release-checklist.md)并确认后再合入。当前没有公开下载包。

## 在另一台电脑上运行

**已有候选 ZIP** 时，用 `Get-FileHash .\OxMgr-Desktop-Candidate-win-x64.zip` 与随包的 `.sha256` 核对。完整解压到当前用户可写的新目录，双击 `OxMgrDesktop.exe`。需要 WebView2，可使用系统运行时或在程序目录放置固定版。ZIP 不含数据库、凭据或运行状态。

**从 GitHub 获取当前代码** 时，在 Windows x64 上准备 Git、PowerShell 7.2 以上、Node.js 22.12 或更新的 22.x、npm、Rust MSVC、Visual C++ 构建工具和 Windows SDK。详见[构建说明](docs/development.md)。

```powershell
git clone --branch devloop https://github.com/CV12138/OxMgr-desktop.git
Set-Location OxMgr-desktop
pwsh -NoProfile -File .\build.ps1
```

- `out\OxMgr-Desktop-Candidate` 供本地开发验证。日常使用建议将 ZIP 解压到仓库外独立、可写的目录，双击 `OxMgrDesktop.exe`。
- 换机可复制 `release\OxMgr-Desktop-Candidate-win-x64.zip` 和同名 `.sha256` 文件。
- 首次启动看到一条已停止的 `portable-demo`。点击「启动」，查看健康状态和日志，编辑环境变量后重启，再停止。该示例使用 Windows PowerShell 5.1，无需下载服务。只复制 EXE 会生成空清单。

[试用指南](docs/usage.md) · [服务配置](docs/configuration.md) · [MySQL 与 Redis 示例](docs/database-shutdown.md)

## 日常使用

- 保存配置后服务保持原状。启动或手动重启时应用选定条目的配置。支持批量操作、分组、排序、复制、合并日志和筛选导出。
- 普通 EXE 可将「自定义停止命令」留空。管理器尝试关闭目标窗口或向独享控制台发送 Ctrl+C。未处理 Ctrl+C 的程序可能直接中断。
- 需要保存数据时，请在启动前填写服务自带的停止工具或脚本。填写后只运行该命令，管理器会等原进程实际退出。Redis 和 MySQL 的配置示例见[数据库停机指南](docs/database-shutdown.md)。
- 「允许强制结束进程」按服务设置，默认关闭。开启后，如果正常停机失败或超时，管理器会再次核对目标，确认身份后才会强制结束。列表会标明中断或强制结束。数据库建议保持关闭，避免丢失数据。
- 短任务按 UTC 计划执行，跳过重叠轮次，保留退出码和历史。常驻服务可设定时重启和持续健康检测。即使退出策略为 `never`，健康检查连续失败仍会触发恢复，重启次数用尽后会按停机配置停止。
- 仅关闭窗口时服务和计划继续运行。再次双击同一份程序即可连接。也可以停止本次或全部服务。管理端全部退出后不自动恢复计划。
- `127.0.0.1:47930` 和 `47931` 由同一管理端占用。切换目录前请从旧目录正常退出。不要让两份程序同时管理同一数据目录。

## 换机、重装和回退

优先用相对路径或 `${OXMGR_DESKTOP_DIR}`。单独备份 `oxfile.toml`、自定义脚本、服务程序与配置，再按各数据库的要求备份并验证恢复。先在新目录用示例确认窗口和权限，再逐项核对路径、停止目标、端口和环境变量。不要照搬 `state`、`WebView2`、进程标记或运行中的数据库文件。保留原目录直至新环境验证完成。

仅适合可信本机。配置和状态可能包含明文环境变量。请勿公开配置、缓存、状态、数据库文件、完整命令或原始日志。数据库示例仅面向隔离测试。真实数据库迁移需单独验收。

## 开发目录

仓库根目录就是 Rust 工程，`Cargo.toml` 指向 `src/main.rs`。仓库包含 OxMgr 核心和面板源码。准备好 Node.js、npm 和 Rust 工具链后可直接执行 `cargo check --locked`、`cargo build --locked` 和 `cargo test --locked`。Cargo 自动生成并嵌入面板，`web/dist/` 不提交。运行成品无需 Node.js 或 Rust。

| 路径 | 内容 |
| --- | --- |
| [src](src/) | OxMgr 核心、进程管理、调度与守护进程 |
| [src/desktop](src/desktop/) | Windows 宿主、服务管理、配置和日志 |
| [web](web/) | React 面板与桌面交互 |
| [Cargo.toml](Cargo.toml) | 桌面版本、依赖、上游引擎版本和基线提交 |
| [tests](tests/) | WebView2、进程、数据库副本和打包验证 |
| [examples](examples/) | 可编辑的服务配置和停机脚本示例 |
| [scripts](scripts/) | 上游核对和 ZIP 打包 |

## 文档和反馈

[开发路线](ROADMAP.md) · [同步上游与引入修复](docs/upstream.md) · [验证记录](docs/verification.md) · [架构与工程交接](docs/handoff.md) · [发布前检查](docs/release-checklist.md) · [更新记录](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md)

欢迎通过 [GitHub Issues](https://github.com/CV12138/OxMgr-desktop/issues/new/choose) 提交脱敏后的复现步骤、Windows 版本、桌面与引擎版本。

桌面新增代码采用 [MIT](LICENSE)。OxMgr 核心及面板基于 Vladimír Urík 的 [v0.7.0 源码](https://github.com/Vladimir-Urik/OxMgr/tree/632b69dc184ab493f3a969bbae6c8e3b46c9beb9)，许可见 [licenses/OxMgr.txt](licenses/OxMgr.txt)。其他依赖遵循各自的许可证。
