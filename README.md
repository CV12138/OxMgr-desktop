# OxMgr Desktop

用一个中文桌面窗口管理 Windows 上的本机开发服务。把常用的 EXE 和脚本添加到列表，按需启动、停止、重启，或打开日志查看实时输出。

**[下载 Windows x64 免安装包](https://github.com/CV12138/OxMgr-desktop/releases/latest/download/OxMgr-Desktop-win-x64.zip)** · [SHA-256 校验文件](https://github.com/CV12138/OxMgr-desktop/releases/latest/download/OxMgr-Desktop-win-x64.zip.sha256) · [版本说明](https://github.com/CV12138/OxMgr-desktop/releases/latest) · [反馈问题或建议](https://github.com/CV12138/OxMgr-desktop/issues/new/choose)

这是基于 [OxMgr 0.7.0](https://github.com/Vladimir-Urik/OxMgr/tree/v0.7.0) 的独立社区项目。桌面版通过 WebView2 加载本地化的 OxMgr 面板，增加了服务编辑表单、配置校验和退出选项。

![OxMgr Desktop 服务列表与近期事件，使用模拟数据](docs/images/dashboard.png)

## 第一次使用

1. 准备 Windows 10 或 11 x64、.NET Framework 4.8 和近期版本的 [Microsoft Edge WebView2 运行库](https://developer.microsoft.com/microsoft-edge/webview2/#download)。系统已有这两项时可直接使用。也可以将 WebView2 固定版本 x64 解压到程序旁，确保存在 `WebView2Runtime\msedgewebview2.exe`。
2. 下载上方的 `OxMgr-Desktop-win-x64.zip`，完整解压到当前用户可写的文件夹。双击 **`OxMgrDesktop.exe`**，保留同目录的 `oxmgr.exe` 和 DLL。首次打开时列表为空。
3. 点击「添加服务」，选择程序，填写参数和工作目录，点击「保存配置」。新服务显示为「已停止」。点击「启动」后可查看日志。编辑运行中的服务并保存，修改会在下次启动或重启时生效。

想先试一下，可以把服务命名为 `probe`，程序填 `ping.exe`，参数填 `-t 127.0.0.1`，工作目录选一个已有的可写文件夹。保持「从不自动重启」，启动后打开日志，就能看到本机的连续响应。试完点击「停止」。

发布包包含桌面程序和 OxMgr 引擎。各服务的程序、运行库和数据需要自行准备。运行桌面版无需 Node.js、.NET SDK、Docker、WSL 或注册 Windows 服务。下载的二进制文件未做代码签名，可用 `Get-FileHash .\OxMgr-Desktop-win-x64.zip -Algorithm SHA256` 核对下载内容。

## 换电脑、重装系统或升级

**先私下备份程序旁的 `oxfile.toml`，再分别备份每个服务的配置、数据和必要的凭据。** 服务清单只记录如何启动程序。数据库请使用各自的备份与恢复工具。

1. 在旧电脑确认可以中断服务后，选择「停止全部服务并退出」。没有运行中的服务时选择「退出管理器」。检查备份可用，再移动文件或重装系统。
2. 在新电脑或新目录完整解压发布包。把可信备份中的 `oxfile.toml` 放到新程序旁，替换包内的空模板。升级时也请使用新目录，直接覆盖解压可能清空原服务清单。
3. 恢复各服务的程序、配置和数据。盘符或目录有变化时，在表单中编辑路径，或直接修改 UTF-8 的 `oxfile.toml` 后点击「刷新配置」。核对启动参数、环境变量和端口，再逐项启动。

新副本会自动创建 `state\` 和 `WebView2\`。旧副本的日志、历史、身份密钥和浏览器缓存无需迁移。`oxfile.toml`、`oxfile.toml.bak` 和运行状态可能包含明文密码或令牌，请勿上传到公开仓库或问题单。

## 关闭窗口时如何选择

没有服务运行时，只需决定是否保留后台管理器。「仅关闭窗口」保留管理器，「退出管理器」会释放端口。有服务运行时，弹窗会列出服务名称和启动来源。

| 我想做的事 | 选择 | 结果 |
| --- | --- | --- |
| 稍后回来继续用 | 仅关闭窗口 | 所有服务和后台管理器继续运行，再次双击同一目录的程序即可连接 |
| 结束本次工作 | 停止本次服务并关闭 | 只停止本窗口启动且仍是同一进程的服务。桌面版启动的管理器在空闲时退出 |
| 切换目录、升级或释放端口 | 停止全部服务并退出 | 停止本实例管理的所有活动服务，包括打开窗口前已运行的服务，然后退出管理器 |

重复打开同一副本会唤醒已有窗口。其他副本占用端口时，程序会显示占用信息。确认来源后可选择「打开已有管理器」。若要切换目录，请先让原副本完整退出。

## 使用边界

- 请在可信的本机开发环境中使用。管理接口和面板分别监听 `127.0.0.1:47930`、`127.0.0.1:47931`。面板无需登录，本机其他进程也能访问，请勿转发到外部网络。
- 通用停止操作可能强制结束进程树。接入有持久化数据的服务前，先在独立目录验证停机流程。当前版本对 Redis 提供专用停机流程，暂不接管 MySQL 和 PostgreSQL。
- 日志按标准输出和标准错误分流。MinIO 等程序也会向 `stderr` 写启动信息。请结合运行状态、日志内容和服务响应判断是否异常。

## 文档与反馈

**开发进度**　[单 EXE 的 Rust 预览版](docs/rust-preview.md)已能管理服务，支持分组、排序、复制配置、停止后改名和移除登记，以及合并查看日志。当前正式包仍为 v0.1.0。日常使用和换机请下载上方免安装包。开发预览请使用独立目录和测试数据。

- [开发路线与进度](ROADMAP.md) 记录架构验证、功能计划和下次发布前的必备项。
- [架构验证](docs/architecture.md) 记录 Rust 单文件原型、兼容性实验与迁移条件。当前正式版继续使用 C# 和 WebView2。
- [服务配置指南](docs/configuration.md) 包含 Redis、MinIO、脚本示例和运行目录说明。
- [安装验证与故障排查](docs/verification.md) 说明如何测试启停、日志和配置变更。
- [数据库停机验证](docs/database-shutdown.md) 记录 MySQL、PostgreSQL 的原生停机测试及限制。
- [从源码构建](docs/development.md) 说明如何生成本地运行目录和干净的 ZIP。
- [更新记录](CHANGELOG.md) 区分正式版和开发分支。开发分支启动后会异步查询 GitHub 正式版本，详见[更新检测](docs/verification.md#更新检测)。
- [贡献指南](CONTRIBUTING.md) 和[发布前检查清单](docs/release-checklist.md) 介绍测试、反馈与发布流程。

欢迎通过 [GitHub Issues](https://github.com/CV12138/OxMgr-desktop/issues) 分享使用场景或反馈问题。请注明 Windows、桌面版和 OxMgr 引擎版本，并附上复现步骤和脱敏后的报错。

## 许可证

桌面版新增代码采用 [MIT 许可证](LICENSE)。引擎和原始 [React 面板](https://github.com/Vladimir-Urik/OxMgr/tree/v0.7.0/web) 来自 OxMgr，保留[上游许可与署名](licenses/OxMgr.txt)。其他依赖遵循各自的许可证，发布包的 `licenses` 目录附带相应许可文件。
