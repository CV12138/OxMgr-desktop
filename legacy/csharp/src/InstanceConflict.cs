using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace OxDesktop
{
    internal sealed class InstanceConflict : InvalidOperationException
    {
        private readonly int pid;
        private readonly long started;
        private readonly string directory;

        public string EnginePath { get; private set; }
        public string ServiceSummary { get; private set; }
        public bool CanOpen { get; private set; }

        public InstanceConflict(int port, int owner)
            : base("127.0.0.1:" + port + " 已被 PID " + owner + " 占用。")
        {
            pid = owner;
            EnginePath = "无法读取进程路径";
            ServiceSummary = "无法确认占用进程是本用户的 OxMgr 桌面实例，未读取服务列表。";
            try
            {
                using (var process = Process.GetProcessById(pid))
                {
                    EnginePath = process.MainModule.FileName;
                    directory = Path.GetDirectoryName(EnginePath);
                    started = process.StartTime.ToUniversalTime().Ticks;
                    if (!IsOwner(process) || !SameFile(Portable.Engine, EnginePath)) return;
                }
                ServiceSummary = ReadServices();
                CanOpen = CheckDesktop(false);
            }
            catch (Exception)
            {
                // 进程退出、无权访问或组件不齐时只提供诊断，不执行目标程序。
                CanOpen = false;
            }
        }

        [DllImport("advapi32.dll")]
        private static extern bool OpenProcessToken(IntPtr process, uint access, out SafeAccessTokenHandle token);

        private bool IsOwner(Process process)
        {
            if (!String.Equals(Path.GetFileName(EnginePath), "oxmgr.exe", StringComparison.OrdinalIgnoreCase)
                || String.Equals(EnginePath, Portable.Engine, StringComparison.OrdinalIgnoreCase)
                || EnginePath.StartsWith(@"\\", StringComparison.Ordinal)
                || !String.Equals(process.MainModule.FileName, EnginePath, StringComparison.OrdinalIgnoreCase)
                || process.StartTime.ToUniversalTime().Ticks != started
                || TcpPorts.Owner(Portable.ControlPort) != pid || TcpPorts.Owner(Portable.PanelPort) != pid)
                return false;
            using (var current = Process.GetCurrentProcess())
                if (current.SessionId != process.SessionId) return false;
            SafeAccessTokenHandle token;
            if (!OpenProcessToken(process.Handle, 8, out token)) return false;
            using (token)
            using (var user = new WindowsIdentity(token.DangerousGetHandle()))
            using (var current = WindowsIdentity.GetCurrent())
                if (current.User != user.User) return false;
            string marker = Path.Combine(directory, "state", "desktop-daemon.txt");
            return File.ReadAllText(marker) == pid + "/" + started && !process.HasExited;
        }

        private sealed class Snapshot
        {
            public Service[] processes { get; set; }
        }

        private string ReadServices()
        {
            try
            {
                string path = Path.Combine(directory, "state", "state.json");
                var services = Portable.Json.Deserialize<Snapshot>(File.ReadAllText(path, Portable.Utf8)).processes;
                if (services.Length == 0) return "尚未登记服务。";
                return String.Join(Environment.NewLine, services.OrderByDescending(s => s.Active).Select(s =>
                    s.name + "　" + (s.pid.HasValue ? "运行中（PID " + s.pid + "）" :
                    s.status == "restarting" ? "重启中" : s.status == "scheduled" ? "已计划" :
                    s.status == "stopped" ? "已停止" : "异常")));
            }
            catch (Exception) { return "暂时无法读取已有实例的服务列表。"; }
        }

        private static bool SameFile(string local, string target)
        {
            using (var file = File.OpenRead(target))
                return Matches(local, file);
        }

        private static bool Matches(string local, Stream target)
        {
            using (var file = File.OpenRead(local))
            using (var hash = SHA256.Create())
                return file.Length == target.Length && hash.ComputeHash(file).SequenceEqual(hash.ComputeHash(target));
        }

        // 点击时重新比对进程和发布组件，并将已校验文件保持为只读共享直至启动完成。
        private bool CheckDesktop(bool open)
        {
            string desktop = Path.Combine(directory, "OxMgrDesktop.exe");
            if (File.Exists(desktop + ".config") || File.Exists(desktop + ".local") || Directory.Exists(desktop + ".local"))
                return false;
            var locked = new List<FileStream>();
            try
            {
                foreach (string name in new[] { "OxMgrDesktop.exe", "oxmgr.exe", "Microsoft.Web.WebView2.Core.dll",
                    "Microsoft.Web.WebView2.WinForms.dll", "WebView2Loader.dll", "Tomlyn.dll" })
                {
                    var path = Path.Combine(directory, name);
                    if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) return false;
                    var file = File.OpenRead(path);
                    locked.Add(file);
                    string local = name == "OxMgrDesktop.exe" ? Assembly.GetExecutingAssembly().Location : Path.Combine(Portable.Root, name);
                    if (!Matches(local, file)) return false;
                }
                using (var process = Process.GetProcessById(pid))
                    if (!IsOwner(process)) return false;
                if (!open) return true;
                string key = @"Local\OxDesktop-" + Portable.Hash((directory + Path.DirectorySeparatorChar).ToUpperInvariant());
                EventWaitHandle signal;
                if (EventWaitHandle.TryOpenExisting(key + "-open", out signal))
                    using (signal) return signal.Set();

                var info = new ProcessStartInfo(desktop) { UseShellExecute = false, WorkingDirectory = directory };
                foreach (string keyName in info.EnvironmentVariables.Keys.Cast<string>().ToArray())
                    if (keyName.StartsWith("OXMGR_", StringComparison.OrdinalIgnoreCase)
                        || keyName.StartsWith("WEBVIEW2_", StringComparison.OrdinalIgnoreCase))
                        info.EnvironmentVariables.Remove(keyName);
                info.EnvironmentVariables["TEMP"] = info.EnvironmentVariables["TMP"] = Path.Combine(directory, "state", "tmp");
                using (var child = Process.Start(info)) return child != null;
            }
            finally { foreach (var file in locked) file.Dispose(); }
        }

        public void OpenDesktop()
        {
            try
            {
                if (CanOpen && CheckDesktop(true)) return;
            }
            catch (Exception ex) { throw new InvalidOperationException("无法打开已有管理器，请检查它是否仍在运行。", ex); }
            throw new InvalidOperationException("已有实例或程序文件已变化，已取消打开。请重新检查端口占用。");
        }
    }
}
