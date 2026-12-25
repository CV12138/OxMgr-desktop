# 从源码构建

[返回使用指南](../README.md) · [安装与功能验证](verification.md)

如果只想在另一台电脑使用，请直接下载 [Windows x64 免安装包](https://github.com/CV12138/OxMgr-desktop/releases/latest/download/OxMgr-Desktop-win-x64.zip)。GitHub 自动生成的 Source code 压缩包需要自行构建。

## 环境准备

- Windows x64，.NET Framework 4.8，Windows PowerShell 5.1 或 PowerShell 7。脚本使用系统 `Framework64\v4.0.30319\csc.exe`。
- Git 和带 npm 的 Node.js。推荐 Node.js 22.12 或更新的受支持 LTS 版本，已使用 22.23.2 构建。
- 首次构建需要访问 GitHub Releases、NuGet 和 npm。运行窗口另需 WebView2 运行库。

在 PowerShell 中执行以下命令。

```powershell
git clone https://github.com/CV12138/OxMgr-desktop.git
Set-Location OxMgr-desktop
.\build.ps1 -Test
```

构建成功后，双击 `out\OxMgr-Desktop\OxMgrDesktop.exe`。日常使用固定在这个目录，服务清单保存在同目录的 `oxfile.toml`。再次构建前，在该副本选择「退出管理器」或「停止全部服务并退出」。如果希望保留当前运行状态，可以使用 `.\build.ps1 -PackageOnly` 单独打包。

## 构建参数与产物

| 参数 | 用途 |
| --- | --- |
| `-Test` | 运行隔离测试，覆盖配置保存、服务操作、重新连接与退出 |
| `-Test -TestRedis 'C:\tools\redis\redis-server.exe'` | 额外使用临时配置和数据测试 Redis |
| `-PackageOnly` | 生成 ZIP 和校验文件，跳过更新 `out` |
| `-Engine 'C:\tools\oxmgr\oxmgr.exe'` | 指定官方 OxMgr 0.7.0 Windows x64 MSVC 版可执行文件 |
| `-SkipWeb` | 复用已有 `web\dist` 和 `web\node_modules`，仅适用于前端和依赖都未改动的本地构建 |

脚本优先使用显式指定的引擎，再查找 `.deps\engine\oxmgr.exe` 和 `out\OxMgr-Desktop\oxmgr.exe`。找不到时自动下载 [OxMgr v0.7.0](https://github.com/Vladimir-Urik/OxMgr/releases/tag/v0.7.0) 的官方压缩包。引擎和 NuGet 依赖使用脚本内固定的 SHA-256 校验，前端使用 `npm ci` 和仓库的锁文件。如果校验失败，请先核对下载来源和版本，确认缓存文件损坏后仅清除对应文件再试。

- `out\OxMgr-Desktop\` 用于本地运行。构建保留已有的服务清单、状态、日志和 WebView2 用户数据。
- `release\OxMgr-Desktop-win-x64.zip` 从独立暂存目录打包，清单来自 `oxfile.example.toml`。同目录的 `.zip.sha256` 记录校验值。
- `.deps\` 保存构建缓存，`.lab\` 保存隔离测试的临时目录。运行目录和测试目录都可能包含敏感信息，请勿提交。

## 代码结构

`src\` 中的 C# 代码负责 WinForms 窗口、WebView2、配置校验以及 OxMgr 进程控制。`web\` 基于上游 React 面板，静态资源由 Vite 构建后嵌入桌面 EXE。实时状态和日志仍来自 OxMgr。表单和启停操作依赖桌面程序提供的消息接口，请在完整桌面窗口中验证这些交互。

提交修改前运行 `.\build.ps1 -Test`，再按[安装验证](verification.md)从 ZIP 解压到新目录检查首次运行。对外提供的包应只含空白清单、程序、依赖、文档和许可文件。
