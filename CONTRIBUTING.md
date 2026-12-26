# 参与 OxMgr Desktop

欢迎在 [Issues](https://github.com/CV12138/OxMgr-desktop/issues/new/choose) 报告问题或提议新功能。描述服务类型、Windows 版本、窗口标题中的桌面版本、面板引擎版本、复现步骤和预期结果。截图、日志和命令示例请先移除私人路径、密码、环境变量值与令牌。

## 修改前

1. 阅读[路线图](ROADMAP.md)，确认工作范围。涉及真实数据、升级或停止方式时，先说明风险和回退路径。
2. 按[开发指南](docs/development.md)准备环境，使用单独目录和临时服务。从新建分支开始，尽量让每个提交只做一件事。
3. 默认程序由 `src/` 和 `web/` 构建。Rust 原型保留在 `experiments/windows-rust/`，请复用同一份面板，不要将原型或个人配置放入发行包。

## 提交前

- 保持中文界面和现有控件风格。注释放在单独一行。命令和配置示例使用虚构路径。
- 执行 `.\build.ps1 -PackageOnly -Test` 和 `git diff --check`。修改 Rust 实验、共享面板或引擎版本时，也请运行[架构验证](docs/architecture.md)。
- 为新行为补上回归测试。修改服务生命周期时验证保存与启动分离、跨会话操作和正常停机。使用临时数据，避免接入日常运行的实例。
- 在同一组修改中更新 [ROADMAP](ROADMAP.md)、[验证记录](docs/verification.md) 和 [CHANGELOG](CHANGELOG.md)。注明适用版本、实际测试条件和暂未覆盖的范围。
- 提交前检查文件清单。只提交必要的源文件和脱敏样例，排除运行目录、测试目录、下载缓存、数据库文件和浏览器配置。

桌面版新增代码采用 [MIT 许可证](LICENSE)，上游代码保留[原有署名](licenses/OxMgr.txt)。引入新依赖前请确认许可与分发要求，并同步更新[发布清单](docs/release-checklist.md)。
