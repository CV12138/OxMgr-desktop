using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

namespace OxDesktop
{
    internal static class RedisControl
    {
        sealed class Settings
        {
            public int Port = 6379;
            public string Password = "";
        }

        static Settings ReadSettings(string path)
        {
            if (!File.Exists(path))
                throw new InvalidOperationException("找不到 Redis 配置文件，请检查工作目录和启动参数。");

            var settings = new Settings();
            string bind = null;
            foreach (var raw in File.ReadLines(path, new UTF8Encoding(false, false)))
            {
                var line = raw.Trim();
                if (line.Length == 0 || line[0] == '#') continue;
                var parts = line.Split(new[] { ' ', '\t' }, 2, StringSplitOptions.RemoveEmptyEntries);
                var key = parts[0].ToLowerInvariant();
                if (key == "include" || key == "rename-command")
                    throw new InvalidOperationException("暂不支持带 include 或 rename-command 的 Redis 配置。");
                if (key != "bind" && key != "port" && key != "requirepass") continue;
                if (parts.Length != 2)
                    throw new InvalidOperationException("Redis 配置缺少 " + key + " 的值。");

                var value = parts[1].Trim();
                if (value.Contains("\uFFFD"))
                    throw new InvalidOperationException("请将 Redis 配置文件保存为 UTF-8 编码。");
                if (value.StartsWith("\"") || value.StartsWith("'"))
                {
                    if (value.Length < 2 || value[value.Length - 1] != value[0] || value.Contains("\\"))
                        throw new InvalidOperationException("Redis 配置中的 " + key + " 含未闭合引号或转义符，请使用简单值。");
                    value = value.Substring(1, value.Length - 2);
                }
                if (key == "bind") bind = value;
                if (key == "requirepass") settings.Password = value;
                if (key == "port" && (!int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out settings.Port)
                    || settings.Port < 1 || settings.Port > 65535))
                    throw new InvalidOperationException("Redis 端口无效。");
            }
            if (bind != "127.0.0.1")
                throw new InvalidOperationException("请将 Redis 的 bind 显式设为 127.0.0.1。");
            return settings;
        }

        public static int CheckStart(string configPath, int? existingPid = null)
        {
            int port = ReadSettings(configPath).Port;
            int owner = TcpPorts.Owner(port);
            if (owner != 0 && owner != existingPid)
                throw new InvalidOperationException("Redis 端口 " + port + " 已被 PID " + owner + " 占用，已取消启动。");
            return port;
        }

        public static void WaitReady(string configPath, int pid)
        {
            Connect(ReadSettings(configPath), pid, false);
        }

        public static void Shutdown(string configPath, int pid)
        {
            Connect(ReadSettings(configPath), pid, true);
        }

        static void Connect(Settings settings, int pid, bool shutdown)
        {
            Process process;
            try { process = Process.GetProcessById(pid); }
            catch (ArgumentException) { throw new InvalidOperationException("Redis 进程已退出，请检查日志。"); }

            using (process)
            {
                if (pid <= 0 || process.Handle == IntPtr.Zero || !string.Equals(process.ProcessName, "redis-server", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("登记的 PID 与 Redis 进程不符，已取消操作。");
                var timer = Stopwatch.StartNew();
                while (!shutdown && !process.HasExited && TcpPorts.Owner(settings.Port) == 0 && timer.ElapsedMilliseconds < 10000)
                    Thread.Sleep(100);

                CheckOwner(settings.Port, process);
                try
                {
                    using (var client = new TcpClient())
                    {
                        client.ReceiveTimeout = 3000;
                        client.SendTimeout = 3000;
                        client.Connect(IPAddress.Loopback, settings.Port);
                        CheckOwner(settings.Port, process);
                        AuthenticateAndPing(client.GetStream(), settings.Password, timer);
                        if (!shutdown) return;
                        CheckOwner(settings.Port, process);
                        client.ReceiveTimeout = 30000;
                        SaveAndExit(client.GetStream());
                    }
                }
                catch (SocketException)
                {
                    throw new InvalidOperationException("无法连接本机 Redis，请检查端口和日志。");
                }
                catch (IOException)
                {
                    throw new InvalidOperationException("与 Redis 通信超时或中断，请检查服务状态和日志。");
                }
                if (!process.WaitForExit(5000) || process.ExitCode != 0)
                    throw new InvalidOperationException("未确认 Redis 正常退出，请检查日志。");
            }
        }

        static void AuthenticateAndPing(Stream stream, string password, Stopwatch timer)
        {
            using (var reader = new StreamReader(stream, Encoding.UTF8, false, 1024, true))
            {
                if (password.Length > 0)
                {
                    Send(stream, "AUTH", password);
                    if (reader.ReadLine() != "+OK")
                        throw new InvalidOperationException("Redis 认证失败，请核对配置文件中的 requirepass。");
                }
                while (true)
                {
                    Send(stream, "PING");
                    string reply = reader.ReadLine();
                    if (reply == "+PONG") return;
                    if (reply == null || !reply.StartsWith("-LOADING") || timer.ElapsedMilliseconds > 15000)
                        throw new InvalidOperationException("Redis 未返回 PONG，请检查认证、加载状态和日志。");
                    Thread.Sleep(200);
                }
            }
        }

        static void SaveAndExit(Stream stream)
        {
            Send(stream, "SHUTDOWN", "SAVE");
            try
            {
                if (stream.ReadByte() >= 0)
                    throw new InvalidOperationException("Redis 拒绝 SHUTDOWN SAVE，请检查数据目录写权限和日志。");
            }
            catch (IOException ex)
            {
                // Windows 版 Redis 5 正常退出时也可能重置连接，调用方仍须核验退出码。
                var socketError = ex.InnerException as SocketException;
                if (socketError == null || socketError.SocketErrorCode != SocketError.ConnectionReset) throw;
            }
        }

        static void CheckOwner(int port, Process process)
        {
            if (process.HasExited || TcpPorts.Owner(port) != process.Id)
                throw new InvalidOperationException("无法确认 Redis 端口 " + port + " 属于登记的进程，请检查配置和日志。");
        }

        static void Send(Stream stream, params string[] args)
        {
            var payload = new StringBuilder("*").Append(args.Length).Append("\r\n");
            foreach (var arg in args)
                payload.Append('$').Append(Encoding.UTF8.GetByteCount(arg)).Append("\r\n").Append(arg).Append("\r\n");
            var bytes = Encoding.UTF8.GetBytes(payload.ToString());
            stream.Write(bytes, 0, bytes.Length);
        }
    }
}
