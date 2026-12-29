# OxMgr Desktop 协作约定

- 使用中文沟通，代码不写行尾注释。根目录是 Windows x64 Rust 工程，桌面逻辑优先放在 `src/desktop/`，面板源码在 `web/src/`。
- 开始前运行 `git status -sb`，保留用户未提交的修改。GitHub 默认分支为 `main`，日常开发和集成在 `devloop`。不向 `main` 直接提交日常改动，不强推或重写共享历史。
- 一个提交聚焦一个可验证的改动。较大功能或修复从 `devloop` 切出 `feature/*` 或 `fix/*`，合回时可压缩。官方变更用 `sync/*`，遵循[上游维护流程](docs/upstream.md)，保留上游父提交或摘取来源。
- 修改面板时提交源码、静态资源、配置和依赖清单等必要文件。不要跟踪 `web/dist/`、依赖目录、编译产物、打包结果、测试数据、个人配置、状态、日志、缓存或凭据。
- 只使用隔离的进程、端口、目录和数据测试。不要接管真实服务、修改原数据、清理未知进程或削弱实例核验。真实环境验收、数据迁移和破坏性操作须先获授权。
- 每批改动按[开发指南](docs/development.md)验证，更新 [ROADMAP.md](ROADMAP.md) 和[验证记录](docs/verification.md)，写明实测结果及未覆盖项。提交前检查暂存内容及 `git diff --cached --check`。
- 试用包仅供验收。未经维护者明确确认，不将 `devloop` 合入 `main`，不打发行标签或发布 Release。发版合并保留两个父提交，详见[发布前检查](docs/release-checklist.md)。
