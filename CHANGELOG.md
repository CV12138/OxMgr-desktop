# 更新记录

[返回首页](README.md) · [开发路线](ROADMAP.md) · [正式发行包](https://github.com/CV12138/OxMgr-desktop/releases)

## 尚未发布 · Rust Windows 候选版

- 仓库根目录作为 Rust 工程，构建、测试和打包统一从根目录执行。C# 源码归档到 `legacy/csharp/`。
- 采用 Rust 和 WebView2。`OxMgrDesktop.exe` 同时提供桌面、后台和 CLI。
- 支持服务编辑、复制、分组、排序、批量启停、目录入口、日志合并、搜索和导出。通过 `oxfile.toml` 与配置备份管理路径和环境变量。
- 「自定义停止命令」留空时使用通用停机，尝试关闭窗口或向独享控制台发送 Ctrl+C。填写后只执行指定的工具。所有停机路径都核实目标、等待原进程实际退出并区分正常、中断与强制结束。
- 强制结束按服务授权，默认关闭。只有正常停机失败或超时且再次核验通过时才会执行。
- 服务表单收紧布局，补充示例、可键盘聚焦的帮助气泡、开关和直接可见的风险提示。
- 支持 UTC 定时任务、定时重启、持续健康检查与失败恢复。重启次数用尽后按该实例的配置停机。自动停机失败后暂停该实例的自动重启。
- Redis 和 MySQL 通过自定义命令接入。服务专用参数、工具和脚本集中在 `examples`，详见[数据库停机指南](docs/database-shutdown.md)与[验证范围](docs/verification.md)。
- 本地 ZIP 附带可自行正常结束的示例、操作文档和许可证。更新检查仅提示正式发行，默认不下载安装。

## [v0.1.0](https://github.com/CV12138/OxMgr-desktop/releases/tag/v0.1.0)

首个 Windows x64 免安装版本，使用 OxMgr 0.7.0。

- WebView2 中文面板支持添加、编辑、按需启停和重启服务，提供实时日志和历史。
- 服务配置保存在 `oxfile.toml`，保存后下次启动或重启生效。
- 提供 Redis 专用停机流程、端口冲突提示、重复打开和按范围退出。MySQL 与 PostgreSQL 暂未接管。
