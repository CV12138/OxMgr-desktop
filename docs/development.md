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

## 同步上游和验证发行包

在源码根目录使用 PowerShell 7.2 或更新版本运行下列命令。脚本通过 GitHub 公共接口检查上游标签是否仍对应实验锁定的提交，列出版本差异和涉及的模块。它只读取上游信息，更新版本由维护者审核后提交。

```powershell
.\scripts\check-upstream.ps1
.\scripts\check-upstream.ps1 -Target master
.\experiments\windows-rust\verify.ps1
```

默认比较最新正式版，也可用 `-Target` 指定标签或完整提交。升级时先审查差异，尤其是状态格式、IPC、生命周期和面板协议。当前预览工程使用 `rust/upstream.json`、`rust/patches/desktop.patch` 和 `rust/Cargo.lock`。按[预览版开发指南](rust-preview.md)重新构建和验证。`experiments/windows-rust` 保留第二阶段原始基线。稳定宿主升级时另行核对引擎接口、版本检查、官方下载地址、压缩包和 EXE 的 SHA-256。任一兼容性检查失败时不要替换稳定引擎。

构建结束后自动检查发行包，具体项目见[发布前检查清单](release-checklist.md)。从 GitHub 下载后也可以手工运行以下命令。

```powershell
.\scripts\test-package.ps1 -Zip .\release\OxMgr-Desktop-win-x64.zip
```

此脚本验证当前源码对应的发行包。旧版本包含的文件可能不同，请按对应标签的校验值和说明验证。

## 服务停机回归

[单机 MinIO 验证](verification.md#minio)使用独立的 `scripts/test-minio.ps1`。本机提供可信的服务端和客户端程序，不需要传入已有数据目录、别名或口令。此项测试不会进入发行包或常规 CI。

[Qdrant 停机验证](verification.md#qdrant)使用 Python 标准库。检查脚本的退出码以及 HTTP 服务器的停机日志。数据读回成功并不代表在途请求能够完成。

## GitHub Actions

[Windows 工作流](https://github.com/CV12138/OxMgr-desktop/actions/workflows/windows.yml)在主分支推送和拉取请求时分别验证 C# 和 Rust。普通运行只有读取代码的权限，C# 候选包与 SHA-256 作为构建产物保留七天。Rust 任务跑隔离窗口，但不下载 Redis 或上传预览二进制。发布前在本机补做 Redis 测试。

正式发布另需授权。维护者可从已批准的稳定版本标签手动运行工作流并选择创建草稿。检查桌面版本、两项构建、校验和与标签提交后，仅创建草稿。按[发布清单](release-checklist.md)复核说明、产物和授权后再发布。普通推送、拉取请求和创建标签都不会自动发布。
