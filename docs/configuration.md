# 服务配置指南

[返回使用指南](../README.md) · [安装与功能验证](verification.md) · [数据库停机边界](database-shutdown.md)

## 填写添加或编辑表单

| 字段 | 填写方法 |
| --- | --- |
| 服务名称 | 使用英文字母、数字、下划线或短横线。不能以短横线开头，不能是纯数字或 `all`。已在 OxMgr 登记的名称不可在表单中修改 |
| 程序路径 | 选择 EXE，或填写能在 PATH 中找到的程序名。表单会处理程序路径的引号 |
| 启动参数 | 只填写程序名之后的参数。建议用 `/` 写路径，含空格时用单引号包住，例如 `--config 'C:/My Services/demo.yaml'` |
| 工作目录 | 选择实际存在的文件夹。服务通常以此为基准读取相对路径，建议每项填写绝对路径 |
| 环境变量 | 每行一个 `KEY=VALUE`。变量名忽略大小写，字面量 `$` 按 OxMgr 规则写作 `$$` |
| 重启策略 | 可选 `never`、`on_failure`、`always`。按需启动的本地服务建议保留表单默认值 `never` |

用「使用独立临时目录」将 `TEMP`、`TMP` 指向工作目录下的 `tmp`，启动时会自动创建这个子目录。数据和日志路径仍由各服务自己的参数或配置决定。某些程序会额外写入用户目录。

运行脚本时请选择解释器，例如 `powershell.exe` 配合 `-NoProfile -File 'C:/services/demo/run.ps1'`，或 `cmd.exe` 配合 `/d /c start.cmd`。脚本应保持前台运行，等待子进程完成。脚本如果启动后台进程后立即退出，面板可能无法正确显示或停止实际服务。

## 直接修改 oxfile.toml

文件位于 `OxMgrDesktop.exe` 旁，使用 UTF-8。新文件只有 `version = 1`。每个服务对应一个 `[[apps]]`，程序和参数合并写在 `command` 中。以下示例使用虚构路径，请先准备服务程序和数据目录，再按本机情况调整。

```toml
version = 1

[[apps]]
name = "Redis"
command = "C:/services/Redis/redis-server.exe redis.windows.conf"
cwd = "C:/services/Redis"
restart_policy = "never"

[[apps]]
name = "MinIO"
command = "C:/services/MinIO/minio.exe server ./data --address 127.0.0.1:9000 --console-address 127.0.0.1:9001"
cwd = "C:/services/MinIO"
restart_policy = "never"

[apps.env]
TEMP = "C:/services/MinIO/tmp"
TMP = "C:/services/MinIO/tmp"
```

- 保存文件后点击「刷新配置」。刷新和表单的「保存配置」都不会启动或重启进程。表单会校验配置、重新排版 TOML，并把上一版保留在 `oxfile.toml.bak`。打开表单后若文件另有修改，需刷新后重新编辑。
- 表单只展示该服务单独设置的环境变量。手工配置的 `defaults` 仍由 OxMgr 合并。桌面版支持有名称的单实例常驻服务，暂不支持集群、多实例和定时任务。
- 手工删除条目不会停止进程或清除 OxMgr 历史登记。已登记项可能仍在列表中，可查看日志或停止。桌面版不会主动执行 `apply --prune`。具体行为见[配置验证结果](verification.md)。

### Redis

请直接选择 `redis-server.exe`，只传一个配置文件路径，重启策略设为 `never`。Redis 配置需显式写入 `bind 127.0.0.1`。支持简单的 `requirepass`，请让密码留在私有的 Redis 配置中。暂不支持 `include`、`rename-command` 或带转义符的引号口令。

桌面版启动时核对端口和 PID，按需认证并发送 `PING`。停止或重启时通过 `SHUTDOWN SAVE` 请求保存并退出。保存失败时不会自动强杀。请从桌面窗口操作，直接使用原网页面板或 CLI 可能跳过此流程。

### MinIO 和其他通用服务

示例让 MinIO 在本机回环地址提供 API 和控制台，数据位于工作目录下的 `data`。请先按所用版本的说明设置私有凭据，避免使用默认密码。启动信息可能写入 `stderr`，可在「日志」里切换输出通道。判断是否正常可同时查看运行状态和本机控制台。

通用停止操作可能强制结束整个进程树。MinIO 的[独立测试](verification.md#minio)验证了官方客户端 `mc admin service stop`，桌面按钮尚未调用它。对有数据的单机实例，先确认别名指向目标实例、停止写入、禁用自动重启，再使用对应版本支持的原生停机方式。该命令可能停止整个部署，切勿对共享或集群别名试用。MySQL 与 PostgreSQL 尚未集成原生停机流程，请勿通过脚本绕过限制。

## 本地文件与管理端口

| 相对路径 | 用途 |
| --- | --- |
| `oxfile.toml` 和 `oxfile.toml.bak` | 当前服务清单和上次通过表单保存前的副本 |
| `state\` | 管理器状态、身份密钥、历史和临时文件 |
| `state\logs\` | 服务输出和桌面诊断日志 `desktop.log` |
| `WebView2\` | 当前副本的浏览器用户数据和缓存 |
| `WebView2Runtime\` | 可选的 WebView2 固定版本 x64 运行库，优先于系统运行库 |

桌面版只连接本目录同一进程提供的管理接口和面板。默认地址为 `127.0.0.1:47930` 和 `127.0.0.1:47931`。如有其他进程占用端口，先核对提示中的 PID 和路径。启用了 `OXMGR_DASHBOARD_USER` 或 `OXMGR_DASHBOARD_PASS` 的环境暂不支持，请保留原有安全设置，另选可信的本地环境运行。

上次意外关机后，桌面版检查离线状态。发现待恢复的运行项时，先将原状态备份到 `state/state.json.before-desktop-时间`，再取消自动启动。若旧 PID 仍可能对应原程序，会提示先行检查。不要在后台管理器运行时直接修改 `state`。
