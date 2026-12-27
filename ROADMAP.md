# OxMgr Desktop 开发路线

[返回首页](README.md) · [正式版本](https://github.com/CV12138/OxMgr-desktop/releases) · [提出建议](https://github.com/CV12138/OxMgr-desktop/issues/new/choose)

轻量、便携、免安装的本地开发服务管理器。先支持 Windows，保留未来跨平台的可能性。

**当前稳定版为 [v0.1.0](https://github.com/CV12138/OxMgr-desktop/releases/tag/v0.1.0)，使用 OxMgr 0.7.0。** [Rust 单 EXE 预览](docs/rust-preview.md)已进入服务操作验证。下方勾选项包含通过隔离验证的开发功能，已发布范围以[更新记录](CHANGELOG.md)为准。正式发布前仍需在候选包复测。

## 维护约定

- 每完成一项，在同一组修改中勾选任务，补充验证步骤、结果和限制。已验证的原型和已发布的功能分别记录。
- 每次发布前核对更新检测、数据安全、便携性和升级路径。在发布记录中写明桌面与引擎版本，只有验证稳定的功能才进入正式包。
- 尽量减少上游核心改动。隔离验证通过后再启动正式迁移，保留稳定版、用户配置和回退路径。

## 第一阶段 · 基础版本 v0.1.0

[安装与功能验证](docs/verification.md) · [服务配置指南](docs/configuration.md)

- [x] Windows 免安装运行
- [x] WebView2 桌面窗口
- [x] 中文服务管理面板
- [x] 服务添加、编辑、启动、停止与重启
- [x] 实时日志查看
- [x] `oxfile.toml` 配置管理
- [x] Redis 专用安全停机
- [x] 重复启动与端口冲突处理
- [x] 退出行为管理
- [x] GitHub 开源及 MIT 许可证
- [x] 发布免安装 ZIP

## 第二阶段 · 技术架构验证

已选定小范围 Rust Fork、Wry + Tao 与现有 React 面板。保留只读实验作为对照，正式迁移工作在 `rust/` 中进行。兼容性结论限于隔离测试数据。[查看技术选型、验证记录和迁移条件](docs/architecture.md)

- [x] 调研 OxMgr 上游最新源码和版本变化
- [x] 评估 Fork 仓库及长期维护方案
- [x] 验证 Rust 原版工程编译
- [x] 评估 Wry + Tao、Tauri 等桌面方案
- [x] 验证统一使用原有 React 面板
- [x] 验证 Rust 直接调用 OxMgr 内部能力
- [x] 验证单 EXE 分发可行性
- [x] 验证 CLI、桌面、守护进程共存
- [x] 验证现有配置和数据兼容性
- [x] 确定最终技术架构

## 第三阶段 · 工程规范化

[开发指南](docs/development.md) · [更新记录](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md) · [发布前检查清单](docs/release-checklist.md)

- [x] 完善标准工程结构
- [x] 模块化桌面功能与服务适配
- [x] 建立上游版本同步机制
- [x] 区分桌面版本和核心版本
- [x] 完善单元测试、集成测试
- [x] GitHub Actions 自动构建与候选包校验（[首次双构建通过](https://github.com/CV12138/OxMgr-desktop/actions/runs/52052360971)）
- [ ] GitHub Actions 发行流程（已实现按标签创建草稿，待下次授权发版验证，保留发布前人工审核）
- [x] 完善 CHANGELOG、贡献指南
- [x] 建立发布前检查清单

## 第四阶段 · 服务管理功能

本阶段勾选项已在 [Rust 预览窗口](docs/rust-preview.md)隔离验证。复制表单和合并日志也进入共享面板。手工修改文件后点击刷新，已停止的旧登记由用户确认移除。系统文件打开与保存对话框只验证了目标解析，仍需人工验收。

- [x] 删除服务（仅移除已停止服务的登记，保留数据和日志）
- [x] 重命名服务（需先停机）
- [x] 复制服务配置（表单字段）
- [x] 自定义排序
- [x] 服务分组
- [x] 配置与实际登记状态同步（手动刷新、重启应用、移除失效登记）
- [x] 配置修改待生效提示
- [x] 批量启动、停止、重启（选择范围、确认、逐项反馈）
- [x] 打开服务工作目录、配置文件和管理器日志目录
- [x] 合并查看 `stdout` 和 `stderr`
- [x] 日志搜索、视图清屏和筛选结果导出
- [x] 磁盘日志清理（限已停机服务当前的默认日志，保留轮转备份）

## 第五阶段 · 服务生命周期与安全

[数据库停机验证与限制](docs/database-shutdown.md) · [Redis 停机验证](docs/verification.md)

- [x] Redis 专属停机流程
- [x] MySQL 原生停机方式独立验证
- [x] PostgreSQL 原生停机方式独立验证
- [x] 统一服务适配接口（Rust 预览版的启动前检查、就绪确认和停止流程）
- [ ] MySQL 正常启停接入
- [ ] PostgreSQL 正常启停接入
- [x] [MinIO 停机安全验证](docs/verification.md#minio)（隔离单机、原生管理命令，尚未接入桌面）
- [ ] [Qdrant 停机安全验证](docs/verification.md#qdrant)（空闲时读回通过，Windows 下 Ctrl+C 不等待 HTTP 请求完成）
- [ ] Nacos 启停适配
- [x] [自定义启动与停止命令](docs/rust-preview.md#自定义停机与端口检查)（Rust 预览版普通服务，支持显式脚本解释器）
- [x] 自定义停止等待时间（Rust 预览版普通服务，1 到 60 秒）
- [x] 本机 IPv4 TCP 端口占用检测与启动就绪检查（Rust 预览版）
- [ ] 持续健康检查和应用协议探测

## 第六阶段 · 便携性与使用体验

- [x] [相对路径支持](docs/rust-preview.md#便携路径)（Rust 预览版）
- [x] 程序目录变量 `${OXMGR_DESKTOP_DIR}`（Rust 预览版）
- [ ] 配置导入与导出
- [ ] 敏感配置独立存储
- [ ] 换机路径自动适配
- [ ] 系统托盘
- [ ] 最小化到托盘
- [ ] 深色与浅色主题
- [ ] 关于页面
- [ ] 日志与缓存管理

## 下一次正式发布前 · 更新检测

该项独立于各阶段。已在 C# 开发版和共享 React 面板中验证。Rust 预览版已实测 GitHub 请求，默认浏览器跳转仍需单独复测。v0.1.0 和早期只读实验不含此功能。[查看更新检测验证记录](docs/verification.md#更新检测)

- [x] 启动后异步检查 GitHub Releases
- [x] 每 24 小时最多自动检查一次
- [x] 只检查正式发行版本
- [x] 正确比较语义化版本号
- [x] 在右下角显示轻量更新提示
- [x] 点击后通过默认浏览器打开发行页
- [x] 支持关闭提示
- [x] 支持手动检查更新
- [x] 网络异常静默处理
- [x] 不弹窗、不自动下载、不自动安装
