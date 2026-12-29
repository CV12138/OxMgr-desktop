# Windows 通用停机实验

2026-12-29 在 Windows 11 专业版 x64（10.0.26200）、PowerShell 7.7、Rust 1.95.0 上复测。仅测试受控进程和测试数据。实验结论用于选择停机方式，未对任何系统服务或现有数据库实例执行停机。

## 上游实现

在 [OxMgr v0.7.0 的 Windows terminate_pid](https://github.com/Vladimir-Urik/OxMgr/blob/632b69dc184ab493f3a969bbae6c8e3b46c9beb9/src/process_manager/runtime.rs#L132-L190) 中，先调用 `taskkill /PID <pid> /T`，忽略 `stop_signal`。每 200 毫秒检查 PID，等待设定时间。进程仍在时再次调用带 `/F` 的命令，强制命令成功后直接返回。上游还使用 [Windows Job Object](https://github.com/Vladimir-Urik/OxMgr/blob/632b69dc184ab493f3a969bbae6c8e3b46c9beb9/src/process_manager/job.rs) 及[退出后清理](https://github.com/Vladimir-Urik/OxMgr/blob/632b69dc184ab493f3a969bbae6c8e3b46c9beb9/src/process_manager.rs#L1574-L1581)约束子进程。直接恢复整套代码会使关闭管理端或主进程退出时的清理绕过单项授权。

## 逐项结果

复现上游的第一条命令，每次等待原目标进程句柄最多 5 秒。实验没有运行带 `/F` 的命令。

| 测试目标 | taskkill 返回码 | 5 秒内实际结果 |
| --- | --- | --- |
| 有控制台事件处理器的 EXE | 255 | 保持运行，未收到控制台事件 |
| 使用默认处理器的控制台 EXE | 255 | 保持运行 |
| 创建隐藏顶层窗口，接受关闭 | 0 | 收到 `WM_CLOSE`，写入收尾标记，进程退出码 0 |
| 创建隐藏顶层窗口，忽略关闭 | 0 | 收到 `WM_CLOSE`，进程仍在运行，随后用测试协议通知其自行退出 |
| Redis 5.0.14.1 单机副本 | 255 | 原连接仍能读回随机测试值，无 RDB。随后用原连接发送 `SHUTDOWN SAVE`，进程退出码 0，生成非空 RDB |

另用隔离辅助进程对两个控制台探针发送 `CTRL_C_EVENT`。带处理器的探针记录事件 0 并自行退出，退出码 0。默认处理器的探针退出码为 `0xC000013A`（有符号值 -1073741510），没有写出收尾标记。未向 Redis 发送控制台事件。

**结论**　任务工具返回 0 只能说明其请求已处理，目标程序仍可能拒绝关闭。Ctrl+C 的结果取决于程序的事件处理器，不能据此保证数据落盘。对数据库，应优先使用经目标身份核验的原生协议或专用命令。对所有路径，都要观察受管进程本身的退出。上述返回码只描述本机实验，不应硬编码为跨版本判据。

## 复现与边界

在仓库根目录运行脚本。需要 Windows、PowerShell 7.2 以上、Rust 编译器、Windows 网络及 CIM 命令，以及可信的 Redis 5.0.14.1 Windows 可执行文件。

```powershell
pwsh -NoProfile -File .\rust\tests\windows-stop-evidence.ps1 -TestRedis 'C:\tools\Redis-x64-5.0.14.1\redis-server.exe'
```

- 脚本只复制服务程序到新建的 `.lab/win-stop-<随机值>`，新建配置和临时口令，使用 `127.0.0.1:39784`。如该端口已占用则跳过数据库启动并报错。核对监听和实际 TCP 连接的 PID 后才认证、写入随机数据。
- 直接用 `CREATE_NO_WINDOW` 启动控制台程序时，本机曾观察到 `conhost.exe` 作为子进程。为保证 `/T` 实验不作用于任何额外进程，脚本改为用专用启动器建立隐藏控制台，启动目标后启动器脱离控制台并保留原始子进程句柄。发送前检查父子关系、程序路径、目标存活及无子进程。测试目标在实验过程中不启动其他进程。
- 控制台通知由临时辅助进程在专属控制台执行，发送前验证成员恰好只有辅助进程和目标探针。普通探针还可接收独立的退出文件，最迟 45 秒自行结束。这个复现实验不能直接当成管理任意程序的停机脚本。
- 测试仅覆盖列出的探针与空闲单机 Redis，未覆盖 MySQL、PostgreSQL、集群、在途写入或共享控制台。不应向用户终端的共享控制台广播事件。

[Windows taskkill 文档](https://learn.microsoft.com/windows-server/administration/windows-commands/taskkill) · [控制台事件处理器](https://learn.microsoft.com/windows/console/handlerroutine) · [GenerateConsoleCtrlEvent](https://learn.microsoft.com/windows/console/generateconsolectrlevent) · [桌面版验证记录](verification.md)
