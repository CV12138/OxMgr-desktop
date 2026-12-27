# 更新记录

[返回首页](README.md) · [开发路线](ROADMAP.md) · [正式发行包](https://github.com/CV12138/OxMgr-desktop/releases)

## 尚未发布

- Rust 预览版增加便携路径示例和程序目录变量，支持为普通服务设置停止等待时间。通过 GitHub Releases 真实接口验证版本判断。

- 增加 [MinIO 原生停机测试](docs/verification.md#minio)，验证错误口令保护、停机后端口释放和重启后的对象完整性。桌面端尚未集成该命令。
- 增加 [Qdrant 重启读回测试](docs/verification.md#qdrant)，明确 Windows Ctrl+C 可能中断在途 HTTP 请求的限制。

- Rust 预览版支持按当前筛选范围选择服务，批量启停和重启，逐项反馈。停止和重启时核对确认前的进程身份。手工编辑清单后可移除已失效的停机登记。
- 增加配置文件、服务工作目录和管理器日志目录入口。清屏与磁盘清理分开，清理前核对停机状态、登记身份和默认日志位置。
- GitHub Actions 验证 Windows 两套构建，保留 C# 候选 ZIP 和校验文件。创建发行草稿需要手动选择已批准的标签。

- [Rust 预览版](docs/rust-preview.md)将 Wry 窗口、本地管理端和有限 CLI 编入同一 EXE。写操作经身份校验，网页面板仅供查看。保留 C# 构建和已有稳定包。
- Rust 表单可分组、排序、查看待生效标记，停止服务后可重命名或删除登记。配置修改前检查版本并备份，保存不会启动服务。
- 共享面板支持复制表单、合并日志、筛选和清屏。Rust 预览版可以导出筛选结果，并为 Windows 本地编码的程序输出提供回退处理。
- Rust 预览版验证了隔离 Redis 的认证、保存停机和异常恢复保护。保留 MySQL 和 PostgreSQL 接管限制。

- 桌面版增加更新检测。启动后异步查询 GitHub 正式版，自动请求间隔至少 24 小时，也可手动检查。发现新版本时在右下角提示，点击后用默认浏览器查看发布说明。
- 构建完成后核对 ZIP 成员、空白清单、文档链接和 SHA-256。安装包附带路线图、更新记录与贡献指南。
- 新增独立的 [Rust 架构验证](docs/architecture.md)，实现单 EXE 的只读实验和跨版本状态回读。正式包继续使用 C# 宿主和 OxMgr 0.7.0。

## [v0.1.0](https://github.com/CV12138/OxMgr-desktop/releases/tag/v0.1.0)

首个 Windows x64 免安装版本，使用 OxMgr 0.7.0。

- WebView2 中文面板支持添加、编辑、按需启停和重启服务，提供实时日志和历史。
- 服务配置保存在 `oxfile.toml`，保存后下次启动或重启生效。
- 提供 Redis 专用停机流程、端口冲突提示、重复打开和按范围退出。MySQL 与 PostgreSQL 暂未接管。
