# 参与 OxMgr Desktop

请先阅读[路线图](ROADMAP.md)、[开发指南](docs/development.md)和[工程交接](docs/handoff.md)。开发目标是 Windows x64 上的 Rust 桌面版。旧的 C# Demo 和只读实验保留供追溯。

## 反馈问题

在 [Issues](https://github.com/CV12138/OxMgr-desktop/issues/new/choose) 中写明系统、桌面及核心版本、复现步骤、期望和实际结果。请区分进程异常退出与程序使用标准错误输出。只附虚构路径和脱敏配置片段。不要上传数据库、凭据、运行目录、完整日志或 `.lab`。

## 修改和验证

1. 确定本次改动要验证的行为。接口或兼容性变更先说明迁移和回退影响。
2. 新增逻辑优先放在 `rust/src/desktop`、`web/src` 或 `examples`。上游差异通过补丁维护。服务特定的停机逻辑放在脚本中。
3. 只用自己创建的隔离测试进程、目录、端口和数据。不得接管开发者正在运行的服务。停机失败保留实例，不通过强杀让测试通过。
4. 运行 `.\build.ps1 -Test -PackageOnly` 和 `git diff --check`。按涉及范围补充数据库隔离验证。同步更新 `ROADMAP.md`、验证记录和已知限制。
5. 提交前检查暂存清单、隐私、许可和依赖变化。不要提交构建目录、配置、缓存、密钥或打包结果。正式发行需维护者单独授权。
