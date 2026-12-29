using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace OxDesktop
{
    internal static class Program
    {
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [STAThread]
        private static void Main()
        {
            SetProcessDPIAware();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            string key = @"Local\OxDesktop-" + Portable.Hash(Portable.Root.ToUpperInvariant());
            bool first;
            using (var mutex = new Mutex(true, key, out first))
            using (var signal = new EventWaitHandle(false, EventResetMode.AutoReset, key + "-open"))
            {
                if (!first)
                {
                    signal.Set();
                    return;
                }
                try
                {
                    Portable.Prepare();
                    using (var window = new Desktop(signal)) Application.Run(window);
                }
                catch (Exception ex)
                {
                    MessageBox.Show(ex.GetBaseException().Message, "OxMgr Desktop · 无法启动", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                finally { mutex.ReleaseMutex(); }
            }
        }
    }

    internal sealed class Request
    {
        public int id { get; set; }
        public string method { get; set; }
        public Payload payload { get; set; }
    }

    internal sealed class Payload
    {
        public string revision { get; set; }
        public string original { get; set; }
        public AppEntry app { get; set; }
        public string name { get; set; }
        public string action { get; set; }
    }

    internal sealed class Desktop : Form
    {
        private readonly Manager manager = new Manager();
        private readonly Updates updates = new Updates();
        private readonly WebView2 view = new WebView2();
        private readonly Label status = new Label();
        private readonly SemaphoreSlim work = new SemaphoreSlim(1, 1);
        private readonly EventWaitHandle activate;
        private RegisteredWaitHandle waiting;
        private bool ready, closing, allowExit;

        public Desktop(EventWaitHandle signal)
        {
            activate = signal;
            Text = "OxMgr Desktop " + Application.ProductVersion;
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(10, 10, 10);
            Font = new Font("Microsoft YaHei UI", 10);
            AutoScaleMode = AutoScaleMode.None;
            using (var screen = Graphics.FromHwnd(IntPtr.Zero))
            {
                double scale = screen.DpiX / 96.0;
                var area = Screen.PrimaryScreen.WorkingArea;
                MinimumSize = new Size(Math.Min(area.Width, (int)(940 * scale)), Math.Min(area.Height, (int)(600 * scale)));
                Size = new Size(Math.Min((int)(area.Width * 0.92), (int)(1350 * scale)),
                    Math.Min((int)(area.Height * 0.92), (int)(860 * scale)));
            }
            status.Text = "正在连接本机 OxMgr…";
            status.Dock = DockStyle.Fill;
            status.TextAlign = ContentAlignment.MiddleCenter;
            status.ForeColor = Color.Gainsboro;
            view.Dock = DockStyle.Fill;
            view.DefaultBackgroundColor = BackColor;
            Controls.Add(view);
            Controls.Add(status);
            FormClosing += OnClosing;
            FormClosed += delegate { if (waiting != null) waiting.Unregister(null); };
            Shown += OnShown;
        }

        private void ActivateWindow()
        {
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            Show();
            Activate();
            BringToFront();
        }

        private async void OnShown(object sender, EventArgs e)
        {
            waiting = ThreadPool.RegisterWaitForSingleObject(activate, delegate
            {
                try { BeginInvoke(new Action(ActivateWindow)); }
                catch (InvalidOperationException) { }
            }, null, Timeout.Infinite, false);
            try
            {
                await Task.Run(() => Manager.CheckPorts());
                var runtime = Path.Combine(Portable.Root, "WebView2Runtime");
                var env = await CoreWebView2Environment.CreateAsync(Directory.Exists(runtime) ? runtime : null,
                    Path.Combine(Portable.Root, "WebView2"));
                await view.EnsureCoreWebView2Async(env);
                var core = view.CoreWebView2;
                core.Settings.AreDefaultContextMenusEnabled = false;
                core.Settings.AreDevToolsEnabled = false;
                core.Settings.AreHostObjectsAllowed = false;
                core.Settings.IsPasswordAutosaveEnabled = false;
                core.Settings.IsGeneralAutofillEnabled = false;
                core.Settings.IsStatusBarEnabled = false;
                core.NewWindowRequested += (s, a) => a.Handled = true;
                core.NavigationStarting += (s, a) => a.Cancel = !String.Equals(a.Uri, Portable.Origin, StringComparison.Ordinal);
                core.FrameNavigationStarting += (s, a) => a.Cancel = true;
                core.PermissionRequested += (s, a) => a.State = CoreWebView2PermissionState.Deny;
                core.DownloadStarting += (s, a) => a.Cancel = true;
                core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
                core.WebResourceRequested += Serve;
                core.WebMessageReceived += Receive;
                core.NavigationCompleted += (s, a) =>
                {
                    if (!a.IsSuccess)
                    {
                        status.Text = "无法加载面板 · " + a.WebErrorStatus;
                        status.BringToFront();
                    }
                    else view.BringToFront();
                };
                await Task.Run(() => manager.Connect());
                ready = true;
                core.Navigate(Portable.Origin);
            }
            catch (InstanceConflict conflict)
            {
                Portable.Log(conflict.Message + " " + conflict.EnginePath);
                using (var dialog = new ConflictDialog(conflict))
                {
                    if (dialog.ShowDialog(this) == DialogResult.OK)
                    {
                        try { conflict.OpenDesktop(); }
                        catch (Exception error)
                        {
                            MessageBox.Show(this, error.Message, "无法打开已有管理器", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        }
                    }
                }
                allowExit = true;
                Close();
            }
            catch (Exception ex)
            {
                string message = ex.Message;
                if (ex is WebView2RuntimeNotFoundException)
                    message = "未检测到 WebView2。请安装 WebView2 运行库，或将 x64 固定版本解压到程序旁的 WebView2Runtime 文件夹。";
                else if (ex is NotImplementedException)
                    message = "当前 WebView2 版本不支持所需功能。请更新系统运行库或程序旁的 WebView2Runtime 文件夹。";
                Portable.Log("启动失败 " + message);
                MessageBox.Show(this, message, "OxMgr Desktop · 启动失败", MessageBoxButtons.OK, MessageBoxIcon.Error);
                allowExit = true;
                Close();
            }
        }

        // 原面板使用同源 API 和 WebSocket，桌面构建只在本窗口内替换静态资源。
        private void Serve(object sender, CoreWebView2WebResourceRequestedEventArgs e)
        {
            var environment = view.CoreWebView2.Environment;
            var uri = new Uri(e.Request.Uri);
            if (uri.Host == "127.0.0.1" && uri.Port == Portable.PanelPort && (uri.Scheme == "http" || uri.Scheme == "ws"))
            {
                string path = uri.AbsolutePath;
                if (path.StartsWith("/api/", StringComparison.Ordinal) && e.Request.Method == "GET") return;
                string type = null;
                if (path == "/") { path = "/index.html"; type = "text/html"; }
                if (path == "/assets/app.js") type = "text/javascript";
                if (path == "/assets/app.css") type = "text/css";
                if (path == "/favicon.svg") type = "image/svg+xml";
                if (type != null)
                {
                    Stream body = Assembly.GetExecutingAssembly().GetManifestResourceStream(path.Substring(1));
                    e.Response = environment.CreateWebResourceResponse(body, 200, "OK",
                        "Content-Type: " + type + "; charset=utf-8\r\nCache-Control: no-store\r\n" +
                        "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
                        "font-src 'self' data:; img-src 'self' data:; connect-src 'self' ws://127.0.0.1:" +
                        Portable.PanelPort + "; base-uri 'none'; frame-ancestors 'none'");
                    return;
                }
            }
            e.Response = environment.CreateWebResourceResponse(null, 403, "Forbidden", "");
        }

        private async void Receive(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            if (e.Source != Portable.Origin || closing) return;
            var core = view.CoreWebView2;
            int id = 0;
            bool acquired = false;
            try
            {
                var request = Portable.Json.Deserialize<Request>(e.WebMessageAsJson);
                id = request.id;
                object data;
                if (request.method == "checkUpdates" || request.method == "checkUpdatesNow")
                {
                    data = await Task.Run(() => updates.Check(request.method == "checkUpdatesNow"));
                }
                else if (request.method == "openRelease")
                {
                    data = await Task.Run(() => updates.OpenRelease());
                }
                else
                {
                    await work.WaitAsync();
                    acquired = true;
                    if (closing || IsDisposed) return;
                    if (request.method == "program" || request.method == "directory")
                    {
                        await Task.Yield();
                        data = Browse(request.method);
                    }
                    else data = await Task.Run(() => Dispatch(request));
                }
                if (!IsDisposed) core.PostWebMessageAsJson(Portable.Json.Serialize(new { id, ok = true, data }));
            }
            catch (Exception ex)
            {
                Portable.Log("请求失败 " + ex.GetType().Name);
                if (!IsDisposed) core.PostWebMessageAsJson(Portable.Json.Serialize(new { id, ok = false, error = ex.Message }));
            }
            finally { if (acquired) work.Release(); }
        }

        private object Dispatch(Request request)
        {
            var p = request.payload;
            if (request.method == "load")
            {
                var config = Configuration.Read();
                config.Execute(null);
                return config.Result("已读取 oxfile.toml。");
            }
            if (p == null || p.revision == null && !(request.method == "action" && p.action == "stop"))
                throw new ArgumentException("请刷新配置后再操作。");
            if (request.method == "save") return manager.Save(p.revision, p.original, p.app);
            if (request.method == "action") return manager.Action(p.name, p.action, p.revision);
            throw new InvalidOperationException("未知的桌面请求。");
        }

        private string Browse(string kind)
        {
            if (kind == "program")
            {
                using (var dialog = new OpenFileDialog { Filter = "程序和脚本|*.exe;*.cmd;*.bat;*.ps1|所有文件|*.*", RestoreDirectory = true })
                    return dialog.ShowDialog(this) == DialogResult.OK ? dialog.FileName : "";
            }
            using (var folder = new FolderBrowserDialog { Description = "选择工作目录" })
                return folder.ShowDialog(this) == DialogResult.OK ? folder.SelectedPath : "";
        }

        private async void OnClosing(object sender, FormClosingEventArgs e)
        {
            if (allowExit || e.CloseReason == CloseReason.WindowsShutDown) return;
            e.Cancel = true;
            if (closing || !ready) return;
            closing = true;
            await Task.Yield();
            await work.WaitAsync();
            try
            {
                ExitSnapshot snapshot = null;
                string error = null;
                try { snapshot = await Task.Run(() => manager.InspectExit()); }
                catch (Exception ex) { error = ex.Message; }
                using (var dialog = new ExitDialog(snapshot, error))
                {
                    var choice = dialog.ShowDialog(this);
                    if (choice == DialogResult.OK || choice == DialogResult.Yes)
                    {
                        bool all = choice == DialogResult.OK;
                        status.Text = !all ? "正在停止本次启动的服务…" : snapshot.Active.Length == 0
                            ? "正在退出 OxMgr…" : "正在停止全部服务并退出 OxMgr…";
                        status.BringToFront();
                        await Task.Run(() =>
                        {
                            if (all) manager.StopAll(snapshot);
                            else manager.StopSession(snapshot);
                        });
                    }
                    else if (choice != DialogResult.No) return;
                }
                allowExit = true;
                Close();
            }
            catch (Exception ex)
            {
                view.BringToFront();
                MessageBox.Show(this, ex.Message, "未能完成停止", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally { closing = false; work.Release(); }
        }
    }
}
