# 参与 OxMgr Desktop

请先阅读[路线图](ROADMAP.md)、[开发指南](docs/development.md)和[工程交接](docs/handoff.md)。开发目标是 Windows x64 上的 Rust 桌面版。仓库根目录为 Cargo 工程。

## 反馈问题

在 [Issues](https://github.com/CV12138/OxMgr-desktop/issues/new/choose) 中写明系统、桌面及核心版本、复现步骤、期望和实际结果。请区分进程异常退出与程序使用标准错误输出。只附虚构路径和脱敏配置片段。不要上传数据库、凭据、运行目录、完整日志或 `.lab`。

## 选择分支

GitHub 默认分支 `main` 用于发版，`devloop` 用于日常开发和集成。提交功能或修复时请将 PR 的目标分支选为 **`devloop`**。首次克隆开发分支可用 `git clone --branch devloop https://github.com/CV12138/OxMgr-desktop.git`。

| 分支 | 用法 |
| --- | --- |
| `devloop` | 维护者可直接提交小改动。一个提交聚焦一个可验证的改动，说明目的和验证方式。 |
| `feature/*`、`fix/*` | 从 `devloop` 切出。独立功能或修复完成后，可用 Squash and merge 将试错提交整理为一条。 |
| `sync/*` | 从 `devloop` 切出，按[上游流程](docs/upstream.md)合回。保留官方合并历史及摘取来源。 |
| `main` | 完成[候选版验收](docs/release-checklist.md)并获确认后，用 Create a merge commit 合入 `devloop`。 |

`devloop` 与 `main` 之间不压缩合并，不对共享分支变基或强推。用 `git log --first-parent --oneline origin/main` 查看主线合并记录。CI 只构建和验证，不自动发布。

## 修改和验证

1. 确定本次改动要验证的行为。接口或兼容性变更先说明迁移和回退影响。
2. 桌面逻辑放在 `src/desktop`，核心改动放在对应 Rust 模块。修改面板时提交 `web/src/`、静态资源和相关配置，依赖变更同步提交锁文件。`web/dist/` 由构建生成，不纳入 Git。服务专用参数和脚本放在 `examples`，说明适用版本、实例核验方式和限制。
3. 只用自己创建的隔离测试进程、目录、端口和数据。不得接管开发者正在运行的服务。只在可丢弃的探针上测试强制结束。核验失败不得强杀，不用清理手段掩盖停机失败。
4. 运行 `.\build.ps1 -Test -PackageOnly` 和 `git diff --check`。按涉及范围补充数据库隔离验证。同步更新 `ROADMAP.md`、验证记录和已知限制。
5. 提交前检查暂存清单、隐私、许可和依赖变化。不要提交构建目录、配置、缓存、密钥或打包结果。正式发行需维护者单独授权。
