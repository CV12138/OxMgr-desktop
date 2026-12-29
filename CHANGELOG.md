# 更新记录

[返回首页](README.md) · [开发路线](ROADMAP.md) · [正式发行包](https://github.com/CV12138/OxMgr-desktop/releases)

## 尚未发布 · Rust Windows 候选版

- 开发入口统一到 Rust 和 WebView2。`OxMgrDesktop.exe` 同时提供桌面、后台和 CLI。历史 C# 代码与旧发行包保留。
- 支持服务编辑、复制、分组、排序、批量启停、目录入口、日志合并、搜索和导出。通过 `oxfile.toml` 与配置备份管理路径和环境变量。
- 常驻服务采用可配置的正常停机命令，保留启动时的进程句柄。未配置时需确认启动并自行正常关闭。**从旧版迁移 Redis 时，需显式配置停止命令。**
- 支持 UTC 定时任务、定时重启、持续健康检查、失败恢复及预算耗尽时的正常停机。自动停机失败后暂停该实例的自动重启。
- 使用单独的 Redis 和 MySQL 示例脚本验证隔离副本停机与重启读回。详见[验证范围](docs/verification.md)。
- 本地 ZIP 附带可自行正常结束的示例、操作文档和许可证。更新检查仅提示正式发行，默认不下载安装。

## [v0.1.0](https://github.com/CV12138/OxMgr-desktop/releases/tag/v0.1.0)

首个 Windows x64 免安装版本，使用 OxMgr 0.7.0。

- WebView2 中文面板支持添加、编辑、按需启停和重启服务，提供实时日志和历史。
- 服务配置保存在 `oxfile.toml`，保存后下次启动或重启生效。
- 提供 Redis 专用停机流程、端口冲突提示、重复打开和按范围退出。MySQL 与 PostgreSQL 暂未接管。
