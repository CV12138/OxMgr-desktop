# 服务配置指南

表单和文本编辑器共用 EXE 同目录下的 UTF-8 文件 `oxfile.toml`。保存不会启动服务。第一次可直接用 ZIP 内的 `portable-demo` 测试。手工登记时以 `version = 1` 开头，每个项目使用一个 `[[apps]]`。示例文件 `examples/services.toml` 的路径和端口需要按本机调整，复制单项时只复制对应的 `[[apps]]` 段。

## 填写表单

| 字段 | 使用说明 |
| --- | --- |
| 名称 `name` | 英文字母、数字、下划线和短横线。不能以短横线开头，不接受纯数字、`all` 或仅大小写不同的重复名称。 |
| 程序路径与启动参数 `command` | 表单分开填写，文件里合成一条命令。脚本要指定解释器。含空格的参数用单引号包裹。避免裸反斜杠，优先用 `/`。 |
| 工作目录 `cwd` | 建议指向服务目录。相对路径从管理器目录解析。选择 EXE 时可自动填入父目录。 |
| 环境变量 `env` | 表单每行一个 `KEY=value`，只按第一个等号拆分。文件用字符串键值表。变量从管理器环境展开，字面美元符可写 `$$`。`OXMGR_SERVICE_PID`、`OXMGR_SERVICE_PORT` 和内部控制字段由管理器保留。 |
| 分组与排序 | `namespace` 和 `start_order` 用于列表组织，排序数字越小越靠前。 |
| 退出策略 `restart_policy` | 新增表单默认 `never`。可选 `on_failure` 或 `always`。手写文件省略且没有默认值时，上游使用 `on_failure`。手动停止优先。 |
| 停机方式 `stop_method` | `generic` 通用停机、`redis` Redis 原生停机或 `custom` 自定义停止命令。未填写时，有非空停止命令即沿用自定义，否则使用通用。 |
| 允许强制结束进程 `allow_force_kill` | 布尔值，默认 `false`。开启会影响该服务的所有停机路径，存在数据丢失风险。 |
| 自定义停止命令 `desktop_stop_command` | 仅 `custom` 需要，不能与其他方式同时设置。首项须为带目录的 EXE 路径。例 `./tools/control.exe stop --pid ${OXMGR_SERVICE_PID}`。请核对命令会操作正确的实例。 |
| 停止等待时间 `stop_timeout_secs` | 1 到 60 秒，默认 5 秒。包含启动辅助命令、等待其返回和等待服务进程实际退出。 |
| 本机 TCP 端口 `desktop_port` | 可选。只适合主进程直接监听本机 IPv4 的情况。启动前查占用，常驻服务启动后最多等 10 秒，停机前再核实 PID。不会修改服务实际监听配置。 |

程序、停止工具和健康工具的相对 EXE 路径从管理器目录解析。单独的程序名可按系统 PATH 查找，停止工具需要显式目录。启动、停止和检测命令不自动经过 Shell，管道、重定向等需自行提供脚本。参数中的相对路径由目标程序在 `cwd` 下解析。用 `${OXMGR_DESKTOP_DIR}` 引用管理器目录，包含空格时仍按一个参数处理。

可在表单中使用独立临时目录，将 `TEMP` 和 `TMP` 指向工作目录下的 `tmp`。管理器会在启动前创建这个子目录。数据目录和服务自身的日志位置还需在对应配置或启动参数里指定。

## 如何停机

在编辑窗口中用鼠标悬停或用 Tab 聚焦字段旁的问号来查看说明，按 Esc 关闭气泡。定时任务、定时重启与持续健康检测在折叠区。以下是普通 EXE 的示例。

```toml
version = 1

[[apps]]
name = "api-local"
command = "./services/api/server.exe --port 8080"
cwd = "./services/api"
restart_policy = "never"
stop_method = "generic"
allow_force_kill = false
stop_timeout_secs = 5
```

- **通用停机**优先请求关闭目标程序的可见顶层窗口。没有可见窗口时，尝试向独享控制台发送 Ctrl+C。没有可用控制台时也会尝试隐藏窗口。共享控制台拒绝广播。未处理 Ctrl+C 的程序可能直接中断，即使关闭强制开关也无法保证它保存数据。
- **Redis 原生停机**需要手动选择，支持本机单机简单配置。用原生协议核对实例并保存退出，详见[数据库说明](database-shutdown.md)。
- **自定义停止命令**只执行配置的工具。失败后不会换用通用信号。工具应在不能确认目标时返回退出码 `78`，明确拒绝强制结束。其他非零退出码视作命令失败。如果旧工具没有此约定，请关闭强制开关。

停止工具接收环境变量 `OXMGR_SERVICE_PID`，配置了端口时另有 `OXMGR_SERVICE_PORT`。停止参数支持 `${OXMGR_SERVICE_PID}` 和 `${OXMGR_SERVICE_PORT}` 占位符。健康工具可以读取相同的环境变量，端口值只代表配置，检测脚本需自行核实目标。

允许使用原有固定目标命令。管理器会核对受管进程的启动句柄、程序路径和可选端口，但无法判断脚本内部选择了哪台服务器。请用原生工具核对目标，禁止把命令指向同端口的其他实例或任意同名进程。不要把密码放在命令参数里。

手动、批量、重启、窗口退出、健康恢复和定时重启使用同一规则。管理器核实原始句柄、PID、程序路径和可选监听者，等待该进程实际退出。命令返回 0 或端口消失都不足以判定成功。正常退出、Ctrl+C 中断和强制结束分别记录。中断和强制结束的任务记为失败。

正常请求失败或等待超时时，默认保留仍在运行的进程。只有启动时已授权且再次通过身份核验，才会通过原句柄强制结束该进程，并额外等待最多 5 秒确认退出。不会按名称结束程序或清理整个进程树。若核验失败、监听端口消失或换主，拒绝强制结束。工具已经发出的请求可能稍后才完成。停机失败会暂停该常驻实例的自动重启，检测仍会继续。先确认服务现状，再手动停止或重启。

## 定时任务、定时重启和持续检测

以下两个项目可放在同一份文件中。`utc-job` 每 30 秒输出一次时间。`demo` 需配合包内的示例脚本使用，在 UTC 每日 04:00 尝试正常重启。示例脚本会在约 10 分钟后自行结束，试验定时重启时可临时改为 `*/30 * * * * *`。

```toml
version = 1

[[apps]]
name = "utc-job"
command = "powershell.exe -NoProfile -NonInteractive -Command Get-Date"
schedule = "*/30 * * * * *"
restart_policy = "never"

[[apps]]
name = "demo"
command = "powershell.exe -NoProfile -NonInteractive -File portable-demo.ps1 -Action run"
cwd = "./examples"
restart_policy = "never"
desktop_stop_command = "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -NonInteractive -File portable-demo.ps1 -Action stop"
stop_timeout_secs = 15
cron_restart = "0 4 * * *"
health_cmd = "powershell.exe -NoProfile -NonInteractive -File portable-demo.ps1 -Action check"
health_interval_secs = 10
health_timeout_secs = 5
health_max_failures = 3
max_restarts = 1
```

- Cron 使用 UTC 五段「分 时 日 月 周」，六段在最前增加秒。北京时间每天 12:00 对应 `0 4 * * *`。界面会标注计划的时区和本地执行时间。
- `schedule` 用于短任务。手动启用后等下次触发，上一轮未结束时跳过，不论成功失败都等待下一轮。列表和历史中可查看最近结果，保留最近 20 条运行记录。不能同时使用 `cron_restart` 或 `health_cmd`。
- `cron_restart` 只作用于正在运行的常驻服务。它会先按当前运行配置停止，再启动。完全退出管理端后，服务和计划不会自行恢复。
- `health_cmd` 仅常驻服务可用。退出码 0 清零连续失败，超时或非零计一次失败。默认间隔 30 秒、超时 5 秒、连续失败 3 次。每次完成后再安排下一次，不叠加检查。探测程序应只读、短时、直接退出，不要生成脱离管理的子进程。
- 即使策略是 `never`，达到健康阈值也会尝试重启。`max_restarts` 默认 10，允许 0。健康恢复和意外退出会参考已重启计数，计划重启成功也增加该计数。达到上限后，再发生连续健康失败会按同一规则尝试停机。手动重启重置计数。计划重启本身按时间触发。
- 旧进程仍使用启动时的配置。表单修改在**手动重启、重排计划或下次启动**后生效。自动重启沿用已登记配置。已停止才能改名或删除，删除保留文件和日志。修改配置后重新登记可能产生新的编号和历史。

`[defaults]` 可继承上游字段。请核实是否给新服务继承了计划或健康命令，需要移除时直接编辑默认值。桌面专用字段 `stop_method`、`allow_force_kill`、`desktop_port` 与 `desktop_stop_command` 请写在各自的 `[[apps]]` 下。桌面端只管理有名称的单实例，不开放集群、文件监控、资源限制、`wait_ready` 和延时启动。`validate` 检查配置格式，程序是否存在、端口和工具是否可用会在实际操作中检查。

## 日志与隐私

本地面板的 `stdout` 和 `stderr` 是两条输出通道。MinIO 等程序可能把启动信息写入 `stderr`，请结合进程状态、健康结果和日志内容判断。合并视图支持筛选、清屏和导出。清屏只影响视图。磁盘清理需要单独确认，仅适用于已停止服务的当前默认日志。

管理器运行时数据可能包含展开后的环境值、命令和敏感输出。请限制目录访问，勿上传 `oxfile.toml`、备份、`state`、`WebView2`、日志和凭据。数据库停机请阅读[专门说明](database-shutdown.md)。
