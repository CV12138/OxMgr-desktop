using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Threading;
using OxDesktop;

internal static class Smoke
{
    static void Assert(bool test, string label)
    {
        if (!test) throw new Exception(label);
        Console.WriteLine("OK " + label);
    }

    static Service[] Services()
    {
        return Portable.Json.Deserialize<Service[]>(Portable.Run("list --json"));
    }

    public static void Main(string[] args)
    {
        try { Run(args); }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.GetType().Name + " " + ex.Message);
            Environment.ExitCode = 1;
        }
    }

    private static void Run(string[] args)
    {
        if (TcpPorts.Owner(Portable.ControlPort) != 0 || TcpPorts.Owner(Portable.PanelPort) != 0 || File.Exists(Portable.Config))
            throw new InvalidOperationException("请在单独的空白测试目录且两个测试端口空闲时运行。");
        Portable.Prepare();
        UpdateChecks.Run();
        Assert(Configuration.Read().Apps.Count == 0, "first launch without registered services");
        File.WriteAllText(Portable.Config, "version = 1\r\napps = []\r\n");
        Assert(Configuration.Read().Apps.Count == 0, "empty TOML array accepted");
        var previousUser = Environment.GetEnvironmentVariable("OXMGR_DASHBOARD_USER");
        try
        {
            Environment.SetEnvironmentVariable("OXMGR_DASHBOARD_USER", "test");
            try { new Manager().Connect(); throw new Exception("unexpected startup with dashboard auth"); }
            catch (InvalidOperationException ex)
            {
                Assert(ex.Message.Contains("网页登录") && TcpPorts.Owner(Portable.ControlPort) == 0, "auth conflict leaves no daemon");
            }
        }
        finally { Environment.SetEnvironmentVariable("OXMGR_DASHBOARD_USER", previousUser); }
        var listener = new TcpListener(IPAddress.Loopback, Portable.PanelPort);
        listener.Start();
        try
        {
            try { new Manager().Connect(); throw new Exception("port collision"); }
            catch (InstanceConflict ex) { Assert(ex.Message.Contains(Portable.PanelPort.ToString()) && !ex.CanOpen, "port conflict"); }
        }
        finally { listener.Stop(); }

        var manager = new Manager();
        manager.Connect();
        try
        {
            var cwd = Directory.CreateDirectory(Path.Combine(Portable.Root, "中文 目录")).FullName;
            var entry = new AppEntry {
                name = "probe", program = Path.Combine(Environment.SystemDirectory, "ping.exe"),
                args = "-t 127.0.0.1", cwd = cwd, restart_policy = "never",
                env = new Dictionary<string,string> { { "SAMPLE", "你好=1" }, {"TMP", Path.Combine(cwd, "tmp")} }
            };
            string rev = Configuration.Read().Revision;
            manager.Save(rev, "", entry);
            Assert(Services().Length == 0, "save without starting");
            try { manager.Save(rev, "", entry); throw new Exception("stale save"); }
            catch (InvalidOperationException ex) { Assert(ex.Message.Contains("刷新"), "stale save rejected"); }
            rev = Configuration.Read().Revision;
            manager.Action("probe", "start", rev);
            var before = Services().Single();
            var earlier = manager.InspectExit();
            Assert(before.Active && before.cwd == cwd, "start with Unicode cwd");
            entry.env["SAMPLE"] = "更新";
            manager.Save(rev, "probe", entry);
            Assert(before.SameRun(Services().Single()), "save running without restart");
            rev = Configuration.Read().Revision;
            manager.Action("probe", "restart", rev);
            var running = Services().Single();
            Assert(!before.SameRun(running) && running.Active, "restart with new config");
            try { manager.StopAll(earlier); throw new Exception("stale shutdown"); }
            catch (InvalidOperationException ex) { Assert(ex.Message.Contains("已变化"), "changed process preserved"); }
            Assert(File.ReadAllText(Path.Combine(Portable.State, "state.json")).Contains("更新"), "Unicode environment");
            var second = new Manager();
            second.Connect();
            var attached = second.InspectExit();
            Assert(attached.Session.Length == 0 && attached.Active.Length == 1, "exit dialog counts for reattached session");
            second.StopSession();
            Assert(running.SameRun(Services().Single()), "existing daemon and session isolation");
            if (args.Length == 1)
            {
                int port = 38817;
                if (TcpPorts.Owner(port) != 0) throw new InvalidOperationException("测试端口被占用。");
                File.WriteAllText(Path.Combine(cwd, "isolated.conf"),
                    "bind 127.0.0.1\nport " + port + "\nrequirepass " + Guid.NewGuid().ToString("N") + "\ndir ./\n");
                entry.name = "test-redis";
                entry.program = args[0];
                entry.args = "isolated.conf";
                manager.Save(rev, "", entry);
                rev = Configuration.Read().Revision;
                manager.Action(entry.name, "start", rev);
                manager.Action(entry.name, "restart", rev);
                manager.Action(entry.name, "stop", rev);
                Assert(File.Exists(Path.Combine(cwd, "dump.rdb")) && TcpPorts.Owner(port) == 0, "Redis PING restart SHUTDOWN SAVE");
                manager.Action(entry.name, "start", rev);
                Assert(second.InspectExit().Active.Length == 2, "all services visible across sessions");
            }
            Assert(Directory.GetFiles(Path.Combine(Portable.State, "logs"), "probe*.log").Any(f => new FileInfo(f).Length > 0), "logs");
            second.StopAll(second.InspectExit());
            Assert(TcpPorts.Owner(Portable.ControlPort) == 0 && TcpPorts.Owner(Portable.PanelPort) == 0, "all services and daemon stopped from reattached window");
            if (args.Length == 1) Assert(TcpPorts.Owner(38817) == 0, "stop all released Redis");
            var statePath = Path.Combine(Portable.State, "state.json");
            Assert(!File.ReadAllText(statePath).Contains("\"desired_state\":\"running\""), "stop intent persisted");
            string stale = File.ReadAllText(statePath).Replace("\"desired_state\":\"stopped\"", "\"desired_state\":\"running\"");
            File.WriteAllText(statePath, stale);
            manager = new Manager();
            manager.Connect();
            Assert(Services().All(p => !p.Active && p.desired_state == "stopped"), "no automatic recovery");
            Assert(Directory.GetFiles(Portable.State, "state.json.before-desktop-*").Length == 1, "offline state backup");
            second = new Manager();
            second.Connect();
            second.StopSession();
            Assert(TcpPorts.Owner(Portable.ControlPort) == 0, "reattach idle shutdown");
        }
        finally
        {
            if (TcpPorts.Owner(Portable.ControlPort) != 0) manager.StopSession();
        }
    }
}
