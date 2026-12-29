# 数据库停机指南

候选版只管理自己启动的进程，手动和自动操作共用停机策略。请先用空闲回环端口、全新目录和测试数据验证。**不要将示例直接指向系统服务、现有集群或原数据目录。** 任何数据库迁移都需要单独备份、验证恢复、确认关闭旧实例，并在操作前取得环境负责人的同意。

请在启动数据库前配置并核对「自定义停止命令」，为保存数据留足时间。**建议保留 `allow_force_kill = false`。** 停止命令留空会使用通用停机，Ctrl+C 可能直接中断进程。强制结束还可能留下监听子进程。

## Redis

### 无口令的本机测试副本

用 Redis 自带的 `redis-cli.exe` 发送 `SHUTDOWN SAVE` 即可请求保存退出，无需脚本。仅在可信、独占端口的本机测试环境中使用无口令示例，其他本机进程也能连接。已启用认证的实例请保留认证，改用下方脚本示例。

将 `redis-server.exe` 和 `redis-cli.exe` 放到管理器目录下的 `services/redis`。在这个全新的测试目录内创建 `redis.conf`，`dir ./` 以服务工作目录为准。

```text
bind 127.0.0.1
port 16379
dir ./
dbfilename dump.rdb
```

可从随包 `examples/services.toml` 复制 `redis-lab` 一项，也可以在表单中填写以下内容。

| 字段 | 示例 |
| --- | --- |
| 服务名称 | `redis-lab` |
| 程序路径 | `./services/redis/redis-server.exe` |
| 工作目录 | `./services/redis` |
| 启动参数 | `redis.conf` |
| 本机 TCP 端口 | `16379` |
| 重启策略 | 退出后不自动重启（`never`） |
| 自定义停止命令（可选） | `./services/redis/redis-cli.exe -h 127.0.0.1 -p ${OXMGR_SERVICE_PORT} SHUTDOWN SAVE` |
| 停止等待（秒） | `45` |
| 允许强制结束进程 | 关闭 |

本例必须填写与 `redis.conf` 一致的本机 TCP 端口。停止前，管理器核对监听 PID，将 `${OXMGR_SERVICE_PORT}` 替换为登记端口，再调用 `redis-cli.exe`。工具独立建立连接，请确保端口未被复用。即使命令返回成功，管理器仍会等待原进程实际退出。第一次请用测试数据核对保存文件，重启后读回同一条记录。

### 使用简单口令的测试副本

如果使用 `requirepass`，可把上表的自定义停止命令换成下面这一行。它调用 Windows PowerShell 5.1 和随包的 `examples/redis-stop.ps1`，无需另外安装 PowerShell 7。请按系统目录调整解释器路径。

```text
C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -NonInteractive -File '${OXMGR_DESKTOP_DIR}/examples/redis-stop.ps1' -Config redis.conf
```

- `-Config` 从 Redis 工作目录解析。使用其他文件名时，启动参数和 `-Config` 应指向同一份配置，例如 `redis.windows.conf`。
- 脚本适用于程序名为 `redis-server.exe`、显式设置 `bind 127.0.0.1`、在文件中写明 `port` 且端口与登记一致的单机副本。请使用 UTF-8 配置，`requirepass` 只支持未加引号的简单值，字符限英文字母、数字和 `_.!-`。不要将口令写入表单、命令行或公开配置。
- 脚本用 `Get-NetTCPConnection` 核对监听者和实际连接的 PID，在同一连接内执行认证、`PING` 和 `SHUTDOWN SAVE`，随后等待进程退出，最多 30 秒。桌面设置的 45 秒还包含启动解释器和核对实例的时间。脚本核验或认证失败时返回 `78`，请核对进程和配置。
- 脚本不支持 `include`、ACL、重命名命令、集群或复制。复杂配置请保留原有安全设置，使用另行验证的工具或脚本。请勿为了适配示例降低密码强度。

## MySQL

当前仅提供自定义命令示例。使用 PowerShell 7.2 以上和 Windows 网络及 CIM 命令。`examples/services.toml` 中的解释器路径请改为实际位置，例如 `'${OXMGR_DESKTOP_DIR}/tools/pwsh/pwsh.exe'`。不要直接在未核对的模板上批量启动。

在隔离的 Windows x64 MySQL 8.0.11 副本上，管理器启动的 `mysqld.exe` 与实际监听端口的子进程 PID 不同。因此示例留空 `desktop_port`，通过 `examples/mysql-control.ps1` 做持续检测和停机。

1. 使用一个已正确初始化的**独立测试**目录。`examples/services.toml` 假定工作目录是 `services/mysql`，包含 `bin/mysqld.exe`、`bin/mysql.exe`、`bin/mysqladmin.exe`、运行所需的库和资源、`data`、`tmp`。示例将 `--no-defaults` 放在第一个参数位置，绑定 `127.0.0.1:13306` 并关闭 X 协议。启动参数通过 `${OXMGR_DESKTOP_DIR}` 展开为绝对路径。不要把 `--tmpdir` 简写为 `./tmp`，8.0.11 可能在切换工作目录后无法创建 InnoDB 临时文件。
2. 在该工作目录内准备仅当前用户能读取的 `client.ini`，使用 `[client]` 下的 `user` 和 `password` 指定专用本地账号。检测要能连接并读取服务器变量，停机需要 `SHUTDOWN` 权限。脚本禁止读取默认登录文件，不要在参数或 Git 中保存密码。
3. 核对表单里两条命令的解释器路径、`-Port` 与实际监听端口。`-Data` 默认 `data`，`-ClientFile` 默认 `client.ini`。先检查 `-Action check` 的健康状态。脚本核对 Windows 进程路径、启动顺序、直接父子关系、监听地址、唯一 PID，以及 SQL 查询的 `@@port` 和 `@@datadir`。
4. 停止时脚本重新核对监听者，再调用 `mysqladmin shutdown`，等监听进程正常退出。管理器还会等它管理的原始进程退出。给停机留足时间，桌面版当前最多等 60 秒。若超时，不要立即再次启动，先核对日志、进程和数据文件状态。

历史隔离测试覆盖写入 InnoDB、错误目录拒绝、正常重启、回读同一记录及最后停机。示例仅适用于本机单实例、直接进程或一级子进程。SQL 查询和停机使用不同连接，无法保证两次连接间端口永不换主。不要在不可信主机、共用端口、活跃事务、复制集群或不明版本上直接使用。

## PostgreSQL 及其他服务

历史独立试验中，PostgreSQL 17.6 使用 `pg_ctl -D <测试数据目录> -m fast -w -t 45 stop` 后完成检查点，`pg_controldata` 显示正常关闭，重启后数据可读。`fast` 会断开连接并回滚未提交事务。仍需针对桌面链路验证 `SHOW data_directory`、`postmaster.pid`、监听归属、受管 PID 及停机超时。不可用立即返回的启动器替代常驻进程。

MinIO 只通过单机原生工具实验。Qdrant 在 Windows 收到 Ctrl+C 后可能中断请求。两者和 Nacos 均未在本候选版完成停机验收。无可靠方式时，请使用服务自身工具正常退出。更多信息见[验证记录](https://github.com/CV12138/OxMgr-desktop/blob/main/docs/verification.md)。
