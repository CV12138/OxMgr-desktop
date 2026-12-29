# 数据库与停机脚本

候选版只管理自己启动的进程，核心使用同一套停止命令机制。请先用空闲回环端口、全新目录和测试数据验证。**不要将示例直接指向系统服务、现有集群或原数据目录。** 任何数据库迁移都需要单独备份、验证恢复、确认关闭旧实例，并在操作前取得环境负责人的同意。

两个服务示例都使用 PowerShell 7.2 以上。`examples/services.toml` 中的解释器路径是占位示例。如果采用 PowerShell 免安装包，请把路径改为实际文件，例如 `'${OXMGR_DESKTOP_DIR}/tools/pwsh/pwsh.exe'`。示例脚本也需要 Windows 网络和 CIM 命令。不要直接在未核对的模板上批量启动。

## MySQL

在隔离的 Windows x64 MySQL 8.0.11 副本上，管理器启动的 `mysqld.exe` 与实际监听端口的子进程 PID 不同。因此示例留空 `desktop_port`，通过 `examples/mysql-control.ps1` 做持续检测和停机。

1. 使用一个已正确初始化的**独立测试**目录。`examples/services.toml` 假定工作目录是 `services/mysql`，包含 `bin/mysqld.exe`、`bin/mysql.exe`、`bin/mysqladmin.exe`、运行所需的库和资源、`data`、`tmp`。示例将 `--no-defaults` 放在第一个参数位置，绑定 `127.0.0.1:13306` 并关闭 X 协议。启动参数通过 `${OXMGR_DESKTOP_DIR}` 展开为绝对路径。不要把 `--tmpdir` 简写为 `./tmp`，8.0.11 可能在切换工作目录后无法创建 InnoDB 临时文件。
2. 在该工作目录内准备仅当前用户能读取的 `client.ini`，使用 `[client]` 下的 `user` 和 `password` 指定专用本地账号。检测要能连接并读取服务器变量，停机需要 `SHUTDOWN` 权限。脚本禁止读取默认登录文件，不要在参数或 Git 中保存密码。
3. 核对表单里两条命令的解释器路径、`-Port` 与实际监听端口。`-Data` 默认 `data`，`-ClientFile` 默认 `client.ini`。先检查 `-Action check` 的健康状态。脚本核对 Windows 进程路径、启动顺序、直接父子关系、监听地址、唯一 PID，以及 SQL 查询的 `@@port` 和 `@@datadir`。
4. 停止时脚本重新核对监听者，再调用 `mysqladmin shutdown`，等监听进程正常退出。管理器还会等它管理的原始进程退出。给停机留足时间，桌面版当前最多等 60 秒。若超时，不要立即再次启动，先核对日志、进程和数据文件状态。

本次测试覆盖写入 InnoDB、错误目录拒绝、正常重启、回读同一记录及最后停机。示例仅适用于本机单实例、直接进程或一级子进程。SQL 查询和停机使用不同连接，无法保证两次连接间端口永不换主。不要在不可信主机、共用端口、活跃事务、复制集群或不明版本上直接使用。

## Redis

`examples/redis-stop.ps1` 适用于简单的单机 Redis 配置。示例工作目录为 `services/redis`，需要 `redis-server.exe` 和 `redis.conf`。在独立配置中设置 `bind 127.0.0.1`、示例端口 `16379` 和独立数据目录，确保 `desktop_port` 与之相同。请先核对文件名和保存位置。

脚本核对 PID 与监听者，在同一 TCP 连接中按需认证，检查 `PING`，再执行 `SHUTDOWN SAVE`。已实测 Redis 5.0.14.1 隔离副本、错误口令、保存和重启读回。示例只解析简单的单行未加引号 `requirepass`，不支持 include、ACL、重命名命令或复杂转义。遇到不支持的情况请使用自己审查过的脚本。旧版没有停止命令的 Redis 登记不会自动获得保存能力。

## PostgreSQL 及其他服务

历史独立试验中，PostgreSQL 17.6 使用 `pg_ctl -D <测试数据目录> -m fast -w -t 45 stop` 后完成检查点，`pg_controldata` 显示正常关闭，重启后数据可读。`fast` 会断开连接并回滚未提交事务。仍需针对桌面链路验证 `SHOW data_directory`、`postmaster.pid`、监听归属、受管 PID 及停机超时。不可用立即返回的启动器替代常驻进程。

MinIO 只通过单机原生工具实验。Qdrant 在 Windows 收到 Ctrl+C 后可能中断请求。两者和 Nacos 均未在本候选版完成停机验收。无可靠方式时，请使用服务自身工具正常退出。更多信息见[验证记录](https://github.com/CV12138/OxMgr-desktop/blob/main/docs/verification.md)。
