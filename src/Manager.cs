using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Threading;

namespace OxDesktop
{
    internal sealed class Service
    {
        public int id { get; set; }
        public string name { get; set; }
        public string command { get; set; }
        public string[] args { get; set; }
        public string cwd { get; set; }
        public int? pid { get; set; }
        public string status { get; set; }
        public string desired_state { get; set; }
        public string restart_policy { get; set; }
        public string last_error { get; set; }
        public long? last_started_at { get; set; }

        public bool Active { get { return pid.HasValue || status == "restarting" || status == "scheduled"; } }

        public bool SameRun(Service other)
        {
            return other != null && other.name == name && other.id == id && pid == other.pid && last_started_at == other.last_started_at;
        }
    }

    internal sealed class ExitSnapshot
    {
        public Service[] Active { get; private set; }
        public Service[] Session { get; private set; }

        public ExitSnapshot(Service[] all, IEnumerable<Service> started)
        {
            Active = all.Where(p => p.Active).ToArray();
            Session = started.Where(run => Active.Any(run.SameRun)).ToArray();
        }
    }

    internal sealed class Manager
    {
        private int daemon;
        private long daemonStart;
        private bool owned;
        private readonly string marker = Path.Combine(Portable.State, "desktop-daemon.txt");
        private readonly Dictionary<string, Service> started = new Dictionary<string, Service>();

        public static int CheckPorts()
        {
            int control = TcpPorts.Owner(Portable.ControlPort);
            int web = TcpPorts.Owner(Portable.PanelPort);
            if (control != 0 && !IsLocalEngine(control)) throw new InstanceConflict(Portable.ControlPort, control);
            if (web != 0 && web != control) throw new InstanceConflict(Portable.PanelPort, web);
            return control;
        }

        private static bool IsLocalEngine(int pid)
        {
            try
            {
                using (var process = Process.GetProcessById(pid))
                    return String.Equals(process.MainModule.FileName, Portable.Engine, StringComparison.OrdinalIgnoreCase);
            }
            catch (ArgumentException) { return false; }
            catch (System.ComponentModel.Win32Exception) { return false; }
        }

        // 冷启动前阻止 0.7.0 自动恢复上次非正常退出时的运行项。在线状态永不改写。
        private static void PrepareOfflineState()
        {
            var path = Path.Combine(Portable.State, "state.json");
            if (!File.Exists(path)) return;
            var text = File.ReadAllText(path, Portable.Utf8);
            var state = Portable.Json.Deserialize<Dictionary<string,object>>(text);
            bool changed = false;
            foreach (Dictionary<string,object> service in (System.Collections.IEnumerable)state["processes"])
            {
                if (service["pid"] != null)
                {
                    int pid = Convert.ToInt32(service["pid"]);
                    try
                    {
                        using (var process = Process.GetProcessById(pid))
                        {
                            var exe = Path.GetFileNameWithoutExtension((string)service["command"]);
                            if (String.Equals(process.ProcessName, exe, StringComparison.OrdinalIgnoreCase))
                                throw new InvalidOperationException("上次的 " + service["name"] + " 进程可能仍在运行（PID " + pid +
                                    "）。为避免重复启动或误停，请检查后重试。");
                        }
                    }
                    catch (ArgumentException) { }
                }
                if (service["pid"] == null && (string)service["desired_state"] == "stopped") continue;
                service["pid"] = null;
                service["desired_state"] = "stopped";
                service["status"] = "stopped";
                changed = true;
            }
            if (!changed) return;
            if (TcpPorts.Owner(Portable.ControlPort) != 0 || File.ReadAllText(path, Portable.Utf8) != text)
                throw new InvalidOperationException("OxMgr 状态已变化，请重新打开。");
            Portable.Replace(path, Portable.Json.Serialize(state), path + ".before-desktop-" + DateTime.Now.ToString("yyyyMMdd-HHmmss"));
            Portable.Log("已备份离线状态，取消上次异常退出后的自动启动。");
        }

        public void Connect()
        {
            if (Portable.Run("--version") != "oxmgr 0.7.0") throw new InvalidOperationException("需要 oxmgr.exe 0.7.0。");
            using (var gate = new Mutex(false, @"Local\OxDesktop-Connect-" + Portable.ControlPort))
            {
                try
                {
                    if (!gate.WaitOne(15000)) throw new TimeoutException("其他窗口正在连接 OxMgr，请稍后再试。");
                }
                catch (AbandonedMutexException) { }
                try { ConnectLocked(); }
                finally { gate.ReleaseMutex(); }
            }
        }

        private void ConnectLocked()
        {
            int control = CheckPorts();
            if (control == 0)
            {
                if (!String.IsNullOrEmpty(Environment.GetEnvironmentVariable("OXMGR_DASHBOARD_USER")) ||
                    !String.IsNullOrEmpty(Environment.GetEnvironmentVariable("OXMGR_DASHBOARD_PASS")))
                    throw new InvalidOperationException("当前环境启用了 OxMgr 网页登录。桌面版仅支持未设置网页登录的本机面板，未启动后台进程。");
                foreach (var process in Process.GetProcessesByName("oxmgr"))
                    using (process)
                        if (IsLocalEngine(process.Id))
                            throw new InvalidOperationException("本目录已有其他 OxMgr 进程，但未监听 47930。请检查端口或稍后重试。");
                PrepareOfflineState();
                using (var child = Process.Start(Portable.Command("daemon run")))
                {
                    daemon = child.Id;
                    for (int i = 0; i < 100; i++)
                    {
                        if (child.HasExited) throw new InvalidOperationException("OxMgr 启动失败，请检查 state 目录、状态文件和端口。");
                        if (TcpPorts.Owner(Portable.ControlPort) == daemon && TcpPorts.Owner(Portable.PanelPort) == daemon) break;
                        Thread.Sleep(100);
                    }
                }
            }
            else daemon = control;

            using (var engine = Process.GetProcessById(daemon))
                daemonStart = engine.StartTime.ToUniversalTime().Ticks;
            Verify();
            List();
            var request = WebRequest.CreateHttp(Portable.Origin + "api/session");
            request.Proxy = null;
            request.Timeout = 5000;
            request.AllowAutoRedirect = false;
            WebResponse response;
            try { response = request.GetResponse(); }
            catch (WebException ex)
            {
                if (ex.Response != null) ex.Response.Dispose();
                throw new InvalidOperationException("无法读取本机面板。请确认已开启 OXMGR_DASHBOARD=1，并使用未额外设置登录口令的回环面板。", ex);
            }
            using (var res = response)
            using (var stream = new StreamReader(res.GetResponseStream()))
            {
                var data = Portable.Json.Deserialize<Dictionary<string,object>>(stream.ReadToEnd());
                if (!data.ContainsKey("version") || (string)data["version"] != "0.7.0")
                    throw new InvalidOperationException("Web 面板版本不匹配。");
            }
            var identity = daemon + "/" + daemonStart;
            if (control == 0) File.WriteAllText(marker, identity);
            owned = File.Exists(marker) && File.ReadAllText(marker) == identity;
            Portable.Log((control == 0 ? "已启动" : "已连接") + " OxMgr，PID " + daemon);
        }

        private void Verify()
        {
            if (daemon == 0 || TcpPorts.Owner(Portable.ControlPort) != daemon || !IsLocalEngine(daemon))
                throw new InvalidOperationException("本目录 OxMgr 已断开或管理端口已变更，请重新打开桌面程序。");
            using (var engine = Process.GetProcessById(daemon))
                if (engine.StartTime.ToUniversalTime().Ticks != daemonStart)
                    throw new InvalidOperationException("OxMgr 实例已变化，请重新打开桌面程序。");
            int web = TcpPorts.Owner(Portable.PanelPort);
            if (web == 0) throw new InvalidOperationException("OxMgr 网页面板未监听 47931，请检查 OXMGR_DASHBOARD=1 和 OXMGR_API_ADDR。");
            if (web != daemon) throw new InstanceConflict(Portable.PanelPort, web);
        }

        private Service[] List()
        {
            Verify();
            return Portable.Json.Deserialize<Service[]>(Portable.Run("list --json"));
        }

        private Service Find(string name)
        {
            return List().SingleOrDefault(p => p.name == name);
        }

        public object Save(string revision, string original, AppEntry app)
        {
            var config = Configuration.Read(revision);
            var current = List();
            if (original != app.name && current.Any(p => p.name == original))
                throw new InvalidOperationException("已登记的服务不能在表单中改名。");
            if (original != app.name && current.Any(p => p.name.Equals(app.name, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("OxMgr 中已存在该名称，请更换名称。");
            var saved = config.Save(original, app);
            Portable.Log("已保存 " + app.name);
            return saved.Result("已保存 " + app.name + "，下次启动或重启时生效。");
        }

        private static string Executable(string path)
        {
            string exe = Path.GetFileNameWithoutExtension(path).ToLowerInvariant();
            if (new [] { "mysqld", "mysqld-nt", "mariadbd", "postgres", "pg_ctl", "postmaster" }.Contains(exe))
                throw new InvalidOperationException("该数据库需要专用停机流程，第一版不接管。请使用数据库自带管理工具。");
            return exe;
        }

        private static string RedisPath(string cwd, string[] args, string policy)
        {
            if (policy != "never" || args == null || args.Length != 1 || String.IsNullOrWhiteSpace(args[0]))
                throw new InvalidOperationException("Redis 需使用 never 重启策略，并且仅传入一个配置文件路径。");
            return Path.GetFullPath(Path.Combine(cwd ?? Portable.Root, args[0]));
        }

        private static string CheckProgram(AppEntry app)
        {
            string exe = Executable(app.program);
            string cwd = Path.GetFullPath(String.IsNullOrEmpty(app.cwd) ? Portable.Root : app.cwd);
            if (!Directory.Exists(cwd)) throw new DirectoryNotFoundException("找不到工作目录 " + cwd);
            if (app.program.IndexOfAny(new [] {'/', '\\'}) >= 0)
            {
                if (!File.Exists(app.program)) throw new FileNotFoundException("找不到程序 " + app.program);
            }
            else
            {
                var paths = new [] { Portable.Root, Environment.SystemDirectory }
                    .Concat(Environment.GetEnvironmentVariable("PATH").Split(';'));
                if (!paths.Any(p => File.Exists(Path.Combine(p.Trim('"'), app.program)) ||
                    File.Exists(Path.Combine(p.Trim('"'), app.program + ".exe"))))
                    throw new FileNotFoundException("在 PATH 中找不到 " + app.program + "，请填写程序的完整路径。");
            }
            if (Path.GetExtension(app.program).Equals(".ps1", StringComparison.OrdinalIgnoreCase))
                throw new ArgumentException("请将程序设为 powershell.exe，启动参数使用 -NoProfile -File '脚本路径'。");
            var tmp = Path.Combine(cwd, "tmp");
            foreach (var pair in app.env)
                if ((pair.Key.Equals("TEMP", StringComparison.OrdinalIgnoreCase) || pair.Key.Equals("TMP", StringComparison.OrdinalIgnoreCase))
                    && Path.IsPathRooted(pair.Value) && Path.GetFullPath(pair.Value).Equals(tmp, StringComparison.OrdinalIgnoreCase))
                    Directory.CreateDirectory(tmp);
            if (exe != "redis-server") return null;
            string tail;
            string path = AppEntry.FirstWord(app.args, out tail);
            if (tail.Length != 0) throw new ArgumentException("Redis 只支持单个配置文件参数。");
            return RedisPath(cwd, new [] {path}, app.restart_policy);
        }

        private void Stop(Service service)
        {
            Verify();
            AppEntry.CheckName(service.name);
            if (Executable(service.command) == "redis-server" && service.pid.HasValue)
            {
                RedisControl.Shutdown(RedisPath(service.cwd, service.args, service.restart_policy), service.pid.Value);
                for (int i = 0; i < 30; i++)
                {
                    var next = Find(service.name);
                    if (next == null) break;
                    if (!next.Active)
                    {
                        // Redis 自行退出后 0.7.0 仍可能保留 running 意图。确认已无 PID 后再同步。
                        if (next.desired_state == "running") Portable.Run("stop " + service.name);
                        break;
                    }
                    if (next.pid != service.pid || i == 29)
                        throw new InvalidOperationException("Redis 已退出，但 OxMgr 尚未确认停止，请刷新状态。");
                    Thread.Sleep(150);
                }
            }
            else Portable.Run("stop " + service.name);
            started.Remove(service.name);
            Portable.Log("已停止 " + service.name);
        }

        public object Action(string name, string action, string revision)
        {
            AppEntry.CheckName(name);
            var current = Find(name);
            bool active = current != null && current.Active;
            if (action == "stop")
            {
                if (!active) throw new InvalidOperationException(name + " 已经停止。");
                Stop(current);
                return new { message = name + " 已停止。" };
            }
            if (action != "start" && action != "restart") throw new ArgumentException("未知操作。");
            if (active != (action == "restart"))
                throw new InvalidOperationException("运行状态已变更，请刷新后重试。");
            var config = Configuration.Read(revision);
            var app = config.Apps.SingleOrDefault(x => x.name == name);
            if (app == null) throw new InvalidOperationException("配置中未找到可用服务 " + name);
            var redis = CheckProgram(app);
            config.Execute(null);
            bool ownRun = !active || (started.ContainsKey(name) && started[name].SameRun(current));
            Configuration.Read(revision);
            var latest = Find(name);
            if (active && !current.SameRun(latest) || !active && latest != null && latest.Active)
                throw new InvalidOperationException("运行状态已变更，已取消操作。");
            if (redis != null) RedisControl.CheckStart(redis, active && Executable(current.command) == "redis-server" ? current.pid : null);
            if (active) Stop(current);
            if (redis != null) RedisControl.CheckStart(redis);
            Verify();
            string result = config.Execute(name);
            Portable.Log(name + " " + result);
            Thread.Sleep(350);
            var next = Find(name);
            if (next == null || next.status != "running" || !next.pid.HasValue)
                throw new InvalidOperationException(name + " 未保持运行，请检查日志。\n" + (next == null ? result : next.last_error));
            if (ownRun) started[name] = next;
            if (redis != null) RedisControl.WaitReady(redis, next.pid.Value);
            return new { message = name + (action == "restart" ? " 已重启" : " 已启动") +
                " · PID " + next.pid + (redis == null ? "" : " · PONG") };
        }

        public ExitSnapshot InspectExit()
        {
            return new ExitSnapshot(List(), started.Values);
        }

        public void StopSession(ExitSnapshot snapshot = null)
        {
            foreach (var item in (snapshot ?? InspectExit()).Session.Reverse())
            {
                var current = Find(item.name);
                if (item.SameRun(current) && current.Active) Stop(current);
            }
            if (owned) ShutdownIfIdle(false);
        }

        public void StopAll(ExitSnapshot snapshot)
        {
            var planned = snapshot.Active;
            var active = List().Where(p => p.Active).ToArray();
            if (active.Any(p => !planned.Any(p.SameRun))) throw Changed();
            foreach (var item in active)
            {
                AppEntry.CheckName(item.name);
                if (Executable(item.command) == "redis-server" && item.pid.HasValue)
                    RedisPath(item.cwd, item.args, item.restart_policy);
            }
            foreach (var item in active.Reverse())
            {
                var current = Find(item.name);
                if (current == null || !current.Active) continue;
                if (!item.SameRun(current)) throw Changed();
                Stop(current);
            }
            ShutdownIfIdle(true);
        }

        private static InvalidOperationException Changed()
        {
            return new InvalidOperationException("运行中的服务已变化。请核对服务列表，再选择退出方式。");
        }

        private void ShutdownIfIdle(bool all)
        {
            if (List().Any(p => p.Active))
            {
                if (all) throw Changed();
                return;
            }
            using (var process = Process.GetProcessById(daemon))
            {
                Verify();
                Portable.Run("daemon stop");
                if (!process.WaitForExit(10000) || TcpPorts.Owner(Portable.ControlPort) == daemon ||
                    TcpPorts.Owner(Portable.PanelPort) == daemon)
                    throw new TimeoutException("未确认 OxMgr 已退出，请检查管理端口。");
            }
            if (owned && File.Exists(marker) && File.ReadAllText(marker) == daemon + "/" + daemonStart)
                File.Delete(marker);
            Portable.Log(all ? "已停止全部服务并退出 OxMgr。" : "已关闭空闲 OxMgr。");
            daemon = 0;
        }
    }
}
