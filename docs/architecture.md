# Windows 架构验证记录

[开发路线](../ROADMAP.md) · [现有桌面版的构建与使用](development.md)

本文保留 2026-12-26 选型实验。当前 Rust 候选版的行为、补丁和测试见[工程交接](handoff.md)。只读原型和早期 C# Demo 仅供追溯。

## 上游基线

2026-12-26 核对 [OxMgr 发行记录](https://github.com/Vladimir-Urik/OxMgr/releases) 和完整 Git 历史。最新正式版仍是 [v0.7.0](https://github.com/Vladimir-Urik/OxMgr/tree/632b69dc184ab493f3a969bbae6c8e3b46c9beb9)。默认分支 `master` 当时在 [e384b10](https://github.com/Vladimir-Urik/OxMgr/compare/632b69dc184ab493f3a969bbae6c8e3b46c9beb9...e384b101cd9557c073de03156eb123368c7a4471)，领先 8 个提交。面板、配置、持久化和 IPC 源码均未变动。运行逻辑的变化在 [9a4a06c](https://github.com/Vladimir-Urik/OxMgr/commit/9a4a06c057c1f81b6e7b081656c7b47b99bcf48b)，进程退出时最多等待一秒，让日志管道读完尾部输出。新增的两个回归测试仅适用于 Unix。此改动不改变 MinIO 等程序自行选择的输出通道。

`Cargo.toml` 的包版本仍为 `0.6.0`。[发布工作流](https://github.com/Vladimir-Urik/OxMgr/blob/v0.7.0/.github/workflows/release.yml) 取标签去掉 `v` 后传给 `OXMGR_BUILD_VERSION`，由 `build.rs` 写入实际版本。上游是单一二进制 crate，未提供可直接引用的 `lib.rs`。四个 `web/dist` 资源随源码提交，Rust 编译时用 `include_str!` 嵌入。

## 原版编译和测试

在独立目录运行。Windows x64、MSVC、Rust 1.95.0，未修改上游代码。

```powershell
git clone https://github.com/Vladimir-Urik/OxMgr.git
Set-Location OxMgr
git checkout --detach 632b69dc184ab493f3a969bbae6c8e3b46c9beb9
$env:OXMGR_BUILD_VERSION = '0.7.0'
cargo build --locked --release
.\target\release\oxmgr.exe --version
cargo test --locked --bin oxmgr -- oxfile:: env_expand:: storage:: commands::apply:: --test-threads=1
```

编译成功，程序报告 `oxmgr 0.7.0`，Git 工作树干净。覆盖配置、变量展开、状态读写和应用计划的 25 个定向测试通过，另有 294 个测试未运行。该结果不代表完整上游测试集或其他平台。

## Fork 与维护方式

| 方案 | 优点 | 维护代价 |
| --- | --- | --- |
| 继续用官方 EXE 和 C# 窗口 | 已有停机和退出保护，可以独立升级桌面 | 需要额外文件和 CLI 调用，两个实现要保持一致 |
| 长期复制整套上游源码和面板 | 初期修改方便 | 两套界面容易分歧，难以看清本地对核心的改动 |
| 固定上游提交，维护小范围的 Fork 差异 | 能直接复用 Rust 模块，保留上游版本和清楚的差异 | 内部 API 没有稳定承诺，升级需要重新编译和验证 |

本阶段在本地实现第三种方案。保留现有仓库和上游 MIT 署名，不另建公开仓库。源码基线、必要修正、桌面入口和共享面板分别维护。未来如需长期分支，将纯上游镜像分支与桌面集成分支分开，尽量将通用修正单独提交给上游。

升级时先固定候选正式标签和提交，核对 `Cargo.lock`、版本注入、进程生命周期、配置解析、状态文件、IPC 及面板协议的差异。先跑原版测试，再在隔离目录应用本地差异并测试。若旧版不能回读测试状态或无法原样回退，保留上一个基线。绝不在用户运行目录中试升级。

## 桌面选型

使用同一份上游清单和锁文件，在 `x86_64-pc-windows-msvc` 上分别加入两种候选依赖。统计 `cargo tree --target x86_64-pc-windows-msvc --prefix none --edges normal,build --no-dedupe` 的去重输出行，包含根包和构建依赖，排除开发依赖。该指标反映依赖规模，无法直接推断启动速度、内存或发行包体积。

| 路线 | 本次解析到的包数 | 对项目的影响 |
| --- | ---: | --- |
| 原版 OxMgr | 174 | CLI 和守护进程已经可以共用一个程序 |
| Wry 0.58.2 + Tao 0.38.0 | 193 | 只启用 Windows 所需的 `os-webview` 和 `rwh_06`。可在同一入口按参数分流，事件循环、托盘、退出策略和窗口约束由项目实现 |
| Tauri 2.13.1 + tauri-build 2 | 284 | 默认特性会引入同样的 Wry 和 Tao。已有权限模型、托盘和打包插件，也要维护配置、命令权限和插件版本 |

Tauri 只做了稳定版依赖解析与接口评估，没有测量 Tauri 的运行性能。现有面板和 IPC 可复用，Windows 免安装交付暂时用不到安装器或自动升级插件，优先采用 Wry + Tao。如果未来多平台打包、权限控制或插件维护的工作显著增加，再复评 Tauri。

## 单 EXE 和兼容性实验

原型使用固定的上游提交，保留原 CLI 的 `clap` 分发和 `daemon run`。无参数时运行 Tao 主线程和 Wry 窗口，后台管理器仍是独立进程。一个可执行文件可以承担三种角色。Windows 仍需 WebView2 Runtime，程序运行时会生成状态、配置、缓存与日志。

实验只修改上游两个文件。`main.rs` 增加入口分流。`env_expand.rs` 以 UTF-8 字符串片段复制变量之间的普通文本，避免逐字节转换损坏中文。上游 `Oxfile.apps` 为必填，桌面适配层单独接受只有 `version = 1` 的初始文件，`apps = []` 直接交给原解析器。后续保留 `oxfile.toml` 原文，保存操作不能把展开后的变量写回用户配置。

| 验证 | 结果与范围 |
| --- | --- |
| 原版回归和新增测试 | 25 个原版测试和 2 个原型测试通过。覆盖空配置、版本拒绝和中文变量展开 |
| 统一 React 面板 | 比对 HTTP 返回的 HTML、JS、CSS、图标与当前仓库构建结果，四项一致。真实 WebView2 隐藏窗口显示 WebSocket 推送的测试 PID，以及从 Rust 桥接读取的两条未启动配置 |
| 直接调用内核 | 使用 `oxfile::load_with_profile`、`commands::run(Commands::Apply)` 和 `ipc::send_request`。只选中本机回环 `ping.exe`，不解析 CLI 文本做进程控制 |
| 单文件运行 | 初始目录仅放一个 EXE，能创建运行文件，读取内嵌配置并加载面板。启动时无需旁置前端资源、WebView2Loader.dll 或第二个管理器 EXE |
| 三种入口共存 | 原型 CLI、官方 0.7.0 CLI 与窗口看到同一 PID。关闭窗口保留进程，日志可读，官方 CLI 可停止服务。通过重定向和等待进程退出验证 CLI 输出，尚未覆盖所有交互终端 |
| 状态往返 | 测试配置包含与桌面版一致的 Redis、MinIO 参数格式，以及含空格的路径、中文工作目录和环境变量。原型 → 官方版 → 原型分别重启守护进程，登记 ID 和已停止状态保留，配置摘要不变，端口释放 |

最后一次独立构建的原版 EXE 为 5,910,016 字节，实验 EXE 为 6,246,912 字节，包含本地化前端和实验代码。首次验证使用官方发行的 EXE，脚本复跑使用相同标签和锁文件本地编译的 EXE。体积会随工具链和界面变化。

只使用合成配置、单个可丢弃的测试进程和独立状态。没有复制、运行或改写用户的 Redis、MinIO、数据库、密钥及 WebView2 配置。验证仅证明本次覆盖的 TOML 和进程状态可以互读，未验证真实数据库迁移、所有配置选项、跨引擎版本升级或异常恢复。

## 技术决定

后续桌面内核采用 **固定上游版本的小范围 Rust Fork + Wry + Tao + 现有 React 面板**。同一 EXE 按参数运行 CLI、窗口或守护进程。桌面端可以直接使用类型化命令，进程的唯一管理者仍为守护进程。CLI 与桌面操作要经过相同的身份校验和服务适配规则。React 静态资源只构建一份，窗口调用本地桥，状态、历史和日志复用上游 HTTP 和 WebSocket。浏览器打开时不得获得桌面权限。

当前实现位于 `rust/`。桌面端管理服务的写入请求由守护进程串行处理，HTTP 面板限制为只读。Windows 保留创建进程时的原始句柄。健康命令异步运行，结果回到同一管理循环核对实例。`lifecycle.rs` 统一控制停机策略、超时和结果记录。没有自定义停止命令时，`generic.rs` 请求关闭窗口或向独享控制台发送 Ctrl+C。有命令时，管理器只启动指定工具，并等待工具成功及原进程退出。各服务使用的协议、客户端与凭据处理放在外部命令或示例脚本中。只有明确授权且再次核验成功，才可使用原始句柄强制结束该进程。详见 [Windows 停机实验](windows-stop-evidence.md)。

## 复现历史实验

复现实验需要 Windows x64、Rust MSVC、Visual C++ 构建工具、Windows SDK、Node.js、PowerShell 7.2 以上和 WebView2。先确认 `49930` 和 `49931` 空闲。在仓库根目录运行以下命令。

```powershell
.\experiments\windows-rust\verify.ps1
```

脚本会在 `.lab` 中取固定上游标签、编译原版、构建共享面板、应用实验差异、执行单元和进程测试。可用 `-Upstream 'C:\src\OxMgr'` 指定包含该标签的 Git 仓库。测试只使用回环端口，工作目录独立于 `out` 和 `release`。请勿公开实验运行目录。
