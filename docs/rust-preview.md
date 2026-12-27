# Rust 单 EXE 预览版

[返回首页](../README.md) · [开发路线](../ROADMAP.md) · [架构选型](architecture.md) · [验证记录](verification.md)

预览版使用 OxMgr 0.7.0、Wry、Tao 和共享 React 面板。窗口、命令行和后台进程共用 `OxMgrDesktop.exe`。开发标识 `0.1.0+rust.preview` 与正式发行计划分开。换机或重装系统请继续使用 [Windows 稳定包](https://github.com/CV12138/OxMgr-desktop/releases/latest)。

## 在独立目录试用

需要 Windows x64、PowerShell 7.2 以上、Git、Node.js 22 及 npm、Rust stable MSVC 和 rustfmt、Visual Studio C++ 构建工具、Windows SDK 和 WebView2 运行库。首次构建需要下载依赖。以下命令在仓库根目录运行。

```powershell
.\rust\build.ps1 -Test
```

- 构建输出为 `.lab\rust-preview\OxMgrDesktop.exe`。请从该目录双击运行。可选的固定运行库放在同级 `WebView2Runtime\msedgewebview2.exe`。启动前确保其他副本已经完整退出，两个版本都使用本机 `47930` 和 `47931`。占用时不会接管其他进程。
- 初次运行会在程序旁创建空的 `oxfile.toml`、`state\` 和 `WebView2\`。请用测试服务开始。不要覆盖日常程序、复制正在使用的状态库，或指向真实数据库和对象存储的数据目录。
- 试用可添加名称为 `probe` 的服务，程序填 `ping.exe`，参数填 `-t 127.0.0.1`。点击「保存配置」，确认列表显示已停止。点击「启动」后打开日志。编辑运行项并保存，列表会提示「重启后生效」。
- 回到稳定版前，先停止预览服务并退出管理器。原有稳定版目录和配置保持独立。不要直接把预览目录覆盖到旧目录。

## 表单与日志

在服务列表使用「批量操作」，选择启动、停止或重启。可选项目来自打开对话框时的列表筛选结果。下一步会列出服务名称，确认后逐项执行。单项失败不会中断后续服务，也不会回滚已完成的操作。停止与重启会核对登记编号、PID 和启动时间，若服务已变化，请重新核对列表。执行中请求关闭窗口会等操作结束后再显示退出选项。

「打开 oxfile.toml」会用记事本打开当前清单。在服务详情中可打开配置指定的工作目录和管理器的 `state/logs`。工作目录为空时打开管理器目录。只允许本地磁盘路径。

「编辑」中可复制表单字段，停止后可改名或删除。复制操作会带上表单中的环境变量，需自行调整端口、路径和敏感值。高级 TOML 字段不会随表单复制。删除只移除配置与已停机登记，保留程序、数据和日志。改名前的历史与日志使用原名称。

分组使用 `namespace`，填写后在列表中选择「按命名空间」。列表顺序使用 `start_order`，数字小的排在前面，空值按配置文件中的位置计算。该字段不触发自动启动。使用上游工具时，`start_order` 还可影响应用配置的顺序。

日志默认合并 `stdout` 和 `stderr`，仍可分别查看。`stderr` 是输出通道，MinIO 也会用它记录正常启动信息。带默认日期前缀的历史日志按秒排序，同秒内跨通道的先后顺序无法保证。实时日志按到达顺序显示。先尝试 UTF-8，解码失败时使用 Windows OEM 代码页。自定义编码或时间格式可能影响显示和排序。

「清屏」只清空当前视图，重新打开还会读取磁盘日志。「导出当前日志」保存当前筛选到的日志行，每个通道初始读取最近 200 行，实时视图最多保留 5000 行。导出前请检查凭据与私人路径。日志过大时请先缩小筛选范围。

**「清理磁盘日志」会永久清空当前服务的默认输出文件。** 先停止服务，再在日志页确认。它会同时清空两个通道，包含筛选范围之外的行，保留轮转备份。运行中、路径被改写、共用文件、链接或自定义输出位置会被拒绝。请提前导出需保留的信息。

普通服务的「停止等待时间」对应 `stop_timeout_secs`，可填 1 到 60 秒，留空继承 `[defaults]`，未设默认值时为 5 秒。修改后在下一次启动或重启时应用。它控制 Windows 通用停止请求之后等待进程退出的时间，超时可能强制结束进程树。命令执行本身还需要时间。Redis 的专用流程单独等待保存，失败时不会转为强杀。

## 便携路径

在 Rust 预览版中，可将服务放在管理器目录下面，连同各自的程序和必要文件一起迁移。以下示例假设已有 `tools/demo/demo.exe`、工作目录与配置文件。

```toml
version = 1

[[apps]]
name = "demo"
command = "'./tools/demo/demo.exe' --config '${OXMGR_DESKTOP_DIR}/tools/demo/app.toml'"
cwd = "tools/demo"
restart_policy = "never"
stop_timeout_secs = 10

[apps.env]
TEMP = "${OXMGR_DESKTOP_DIR}/tools/demo/tmp"
TMP = "${OXMGR_DESKTOP_DIR}/tools/demo/tmp"
```

相对程序路径和工作目录都从管理器目录开始。服务自行解析的相对参数通常以它的工作目录为准。程序路径与参数中的 `${OXMGR_DESKTOP_DIR}` 由预览版在拆分参数后展开，含空格的安装目录不会拆成多个参数。工作目录和环境变量由上游展开。表单会保留变量，点击「使用独立临时目录」可为相对工作目录生成便携的 `TEMP` 和 `TMP`。

这项扩展只保证在 Rust 预览版中生效。换机请先完整停止服务，使用各服务支持的备份方式，并在新目录用测试服务核对配置。旧状态、绝对路径、外部依赖和服务自身配置不会自动改写。

## 配置和服务边界

- 支持 `version = 1`、单实例 `[[apps]]`、`[defaults]`、`[apps.env]` 和内联环境表。相对工作目录以配置文件所在目录为基准。包含子目录的相对程序路径以 EXE 目录为基准。裸命令会查找本目录和系统 `PATH`。参数仍由 OxMgr 的 shell-words 规则解析，建议用正斜杠和引号。
- 原地修改前会检查文件版本，保留上一份 `oxfile.toml.bak`，通过校验后才替换。手工修改后点击「刷新配置」。发现配置损坏时仍可停止已运行服务。外部删除不会自动清理历史登记，确认服务已停止后可点击「移除记录」。配置、备份、状态和日志都可能包含敏感值。
- 使用 [Redis 配置要求](configuration.md#redis)。只支持本机单实例、单个配置文件、`never` 策略和简单密码。停机时核实端口归属，按需认证，发送 `SHUTDOWN SAVE` 并检查退出。认证失败不会强杀。管理器崩溃时 Redis 可能继续运行。再次启动若发现旧 PID 存活，会拒绝自动处理。先通过原程序的管理工具核实进程与数据，再安全停机。不要直接删除状态文件或按 PID 结束进程。
- 普通服务按上游机制停止，可能强制结束整个进程树。不要把有持久化数据的程序包装成脚本来绕过保护。直接登记的 MySQL、MariaDB 和 PostgreSQL 服务端会被拦截。计划任务、集群、多实例、监控重启及健康检查暂未接入。
- 管理接口和面板仅监听本机回环。网页只能读取状态与日志，桌面操作使用本地认证 IPC。本机其他应用仍可能读取网页可见的内容，请在可信环境使用。不要转发端口。
- 更新检测使用公共 GitHub Releases 接口，自动检查时间写在 `state\update-checked`。测试构建使用固定响应，禁用外部跳转。预览版尚未完成正式包的网络、签名、第三方许可及升级检查。

## 维护与验证

```powershell
.\rust\build.ps1 -PrepareOnly
.\rust\build.ps1 -Test -Upstream C:\src\OxMgr -TestRedis C:\tools\Redis\redis-server.exe
```

`-PrepareOnly` 重新生成上游源码和面板，随后可在 `rust\` 中运行 Cargo。`-Upstream` 可选，指定包含对应标签的本地仓库。`-TestRedis` 使用新的临时配置、随机密码和数据目录，在 `38818` 端口运行独立 Redis，包含测试管理器异常退出场景。未传入时跳过 Redis 实测。验证构建只允许在带标记的测试目录打开，使用 `49930` 和 `49931`。这些端口已占用时应先核对来源。

| 路径 | 维护内容 |
| --- | --- |
| `rust/upstream.json`、`rust/patches/desktop.patch` | 上游固定提交和少量接入改动 |
| `rust/Cargo.toml`、`rust/Cargo.lock`、`rust/build.rs` | 桌面版本、依赖和引擎版本 |
| `rust/src/main.rs`、`rust/src/desktop` | 入口、窗口、管理命令、配置、服务适配、恢复与更新 |
| `web/src` | 与 C# 宿主共用的 React 面板，通过宿主能力开关启用预览操作 |
| `rust/tests` | 隔离进程、WebView2 真实表单、退出范围与 Redis 测试 |
| `rust/upstream`、`rust/docs/examples`、`rust/target`、`.lab` | 本地生成物，不提交到 Git |

`rust/build.ps1` 验证标签提交后重新导出 `src` 和示例，以 LF 行尾应用补丁，复制项目入口和当前面板资源，再执行锁定依赖的 Cargo 构建。直接改 `rust/upstream` 的内容会被重新生成。调整上游接口后请将差异同步到补丁，并从干净检出复测。

预览版保留 `--version`、`--desktop-version`、`validate`、`list --json`、`status NAME`、`logs NAME`、`start NAME`、`stop NAME`、`restart NAME`、`daemon run` 和 `daemon stop`。`logs` 返回文件路径。除校验与版本查询外，服务命令要求同目录的后台进程已运行。`daemon stop` 仅允许空闲退出。GUI 子系统下请使用重定向并等待退出码，例如 `& .\OxMgrDesktop.exe list --json | Out-String`。不支持通过任意启动命令或 `apply` 绕过表单配置和停机保护。
