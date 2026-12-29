using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace OxDesktop
{
    internal static class Portable
    {
        public static readonly string Root = AppDomain.CurrentDomain.BaseDirectory;
        public static readonly string Engine = Path.Combine(Root, "oxmgr.exe");
        public static readonly string State = Path.Combine(Root, "state");
        public static readonly string Config = Path.Combine(Root, "oxfile.toml");
        public static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
#if OXDESKTOP_TEST
        public const int ControlPort = 48930;
        public const int PanelPort = 48931;
#else
        public const int ControlPort = 47930;
        public const int PanelPort = 47931;
#endif
        public static readonly string Origin = "http://127.0.0.1:" + PanelPort + "/";

        public static JavaScriptSerializer Json
        {
            get { return new JavaScriptSerializer { MaxJsonLength = 32 * 1024 * 1024 }; }
        }

        public static string Hash(string text)
        {
            using (var sha = SHA256.Create())
                return BitConverter.ToString(sha.ComputeHash(Utf8.GetBytes(text))).Replace("-", "");
        }

        public static void Prepare()
        {
            Directory.SetCurrentDirectory(Root);
            Directory.CreateDirectory(State);
            Directory.CreateDirectory(Path.Combine(State, "logs"));
            var temp = Directory.CreateDirectory(Path.Combine(State, "tmp")).FullName;
            Environment.SetEnvironmentVariable("TEMP", temp);
            Environment.SetEnvironmentVariable("TMP", temp);
            Environment.SetEnvironmentVariable("OXMGR_HOME", State);
            Environment.SetEnvironmentVariable("OXMGR_DAEMON_ADDR", "127.0.0.1:" + ControlPort);
            Environment.SetEnvironmentVariable("OXMGR_API_ADDR", "127.0.0.1:" + PanelPort);
            Environment.SetEnvironmentVariable("OXMGR_DASHBOARD", "1");
            Environment.SetEnvironmentVariable("WEBVIEW2_USER_DATA_FOLDER", Path.Combine(Root, "WebView2"));
            if (!File.Exists(Engine)) throw new FileNotFoundException("请将 OxMgr 0.7.0 的 oxmgr.exe 放在桌面程序旁。", Engine);
            if (!File.Exists(Config))
            {
                using (var file = new StreamWriter(new FileStream(Config, FileMode.CreateNew), Utf8))
                    file.Write("version = 1\r\n");
            }
        }

        public static void Log(string message)
        {
            try
            {
                var path = Path.Combine(State, "logs", "desktop.log");
                lock (LogLock)
                {
                    if (File.Exists(path) && new FileInfo(path).Length > 1024 * 1024)
                    {
                        File.Delete(path + ".1");
                        File.Move(path, path + ".1");
                    }
                    File.AppendAllText(path, DateTime.Now.ToString("s") + "  " + message + Environment.NewLine, Utf8);
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        private static readonly object LogLock = new object();

        public static string TempName(string suffix)
        {
            return Path.Combine(Root, ".oxdesktop-" + Guid.NewGuid().ToString("N") + suffix);
        }

        public static void Replace(string path, string content, string backup)
        {
            var temp = TempName(".tmp");
            try
            {
                File.WriteAllText(temp, content, Utf8);
                File.Replace(temp, path, backup);
            }
            finally { File.Delete(temp); }
        }

        public static ProcessStartInfo Command(string args)
        {
            return new ProcessStartInfo(Engine, args)
            {
                WorkingDirectory = Root, UseShellExecute = false, CreateNoWindow = true
            };
        }

        public static string Run(string args, IDictionary<string, string> variables = null)
        {
            var info = Command(args);
            info.RedirectStandardOutput = info.RedirectStandardError = true;
            info.StandardOutputEncoding = info.StandardErrorEncoding = Encoding.UTF8;
            if (variables != null)
                foreach (var entry in variables) info.EnvironmentVariables[entry.Key] = entry.Value;
            using (var process = Process.Start(info))
            {
                var stdout = process.StandardOutput.ReadToEndAsync();
                var stderr = process.StandardError.ReadToEndAsync();
                if (!process.WaitForExit(60000))
                {
                    process.Kill();
                    throw new TimeoutException("OxMgr 命令等待超时，请检查进程状态及日志。");
                }
                var output = stdout.Result.Trim();
                var error = stderr.Result.Trim();
                if (process.ExitCode != 0)
                    throw new InvalidOperationException("OxMgr 执行失败\n" + (error.Length > 0 ? error : output));
                return output;
            }
        }
    }

    internal static class TcpPorts
    {
        [DllImport("iphlpapi.dll")]
        private static extern uint GetExtendedTcpTable(IntPtr data, ref int size, bool sort, int family, int tableClass, uint reserved);

        // TCP_TABLE_OWNER_PID_LISTENER 的每一项包含六个 DWORD，端口为网络字节序。
        public static int Owner(int port)
        {
            int size = 0;
            GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 3, 0);
            for (var attempt = 0; attempt < 3; attempt++)
            {
                IntPtr table = Marshal.AllocHGlobal(size);
                try
                {
                    uint result = GetExtendedTcpTable(table, ref size, false, 2, 3, 0);
                    if (result == 122) continue;
                    if (result != 0) throw new System.ComponentModel.Win32Exception((int)result);
                    int count = Marshal.ReadInt32(table);
                    for (int i = 0; i < count; i++)
                    {
                        int row = 4 + i * 24;
                        int address = Marshal.ReadInt32(table, row + 4);
                        if (address != 0 && address != 0x0100007f) continue;
                        int local = Marshal.ReadByte(table, row + 8) * 256 + Marshal.ReadByte(table, row + 9);
                        if (local == port) return Marshal.ReadInt32(table, row + 20);
                    }
                    return 0;
                }
                finally { Marshal.FreeHGlobal(table); }
            }
            throw new IOException("无法确定本机监听端口的进程。");
        }
    }
}
