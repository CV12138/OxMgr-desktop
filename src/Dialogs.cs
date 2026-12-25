using System;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace OxDesktop
{
    internal class DesktopDialog : Form
    {
        protected static readonly Color Accent = Color.FromArgb(202, 71, 27);
        protected static readonly Color Neutral = Color.FromArgb(43, 43, 48);
        protected static readonly Color Danger = Color.FromArgb(115, 38, 41);
        protected static readonly Color Dim = Color.FromArgb(186, 186, 196);

        protected DesktopDialog(string title, int height)
        {
            Text = title;
            ShowInTaskbar = MaximizeBox = MinimizeBox = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            StartPosition = FormStartPosition.CenterParent;
            Font = new Font("Microsoft YaHei UI", 10);
            AutoScaleMode = AutoScaleMode.None;
            ClientSize = new Size(598, height);
            ForeColor = Color.White;
            BackColor = Color.FromArgb(24, 24, 27);
        }

        protected void FitDpi()
        {
            using (var screen = Graphics.FromHwnd(IntPtr.Zero))
                Scale(new SizeF(screen.DpiX / 96f, screen.DpiY / 96f));
        }

        protected void LabelAt(string text, int y, int height, bool heading = false)
        {
            Controls.Add(new Label { Text = text, UseMnemonic = false, Location = new Point(24, y),
                Size = new Size(550, height), ForeColor = heading ? Color.White : Dim,
                Font = heading ? new Font(Font.FontFamily, 13, FontStyle.Bold) : Font });
        }

        protected void Details(string text, int y, int height)
        {
            Controls.Add(new TextBox { Text = text, ReadOnly = true, Multiline = true, WordWrap = true,
                ScrollBars = ScrollBars.Vertical, BorderStyle = BorderStyle.None, TabStop = false,
                ForeColor = Color.Gainsboro, BackColor = Color.FromArgb(17, 17, 20),
                Location = new Point(26, y), Size = new Size(546, height) });
        }

        protected Button Option(string label, DialogResult result, int x, int y, int width, Color color)
        {
            var button = new Button { Text = label, DialogResult = result, Location = new Point(x, y),
                Size = new Size(width, 38), FlatStyle = FlatStyle.Flat, BackColor = color };
            button.FlatAppearance.BorderSize = 0;
            Controls.Add(button);
            return button;
        }
    }

    internal sealed class ExitDialog : DesktopDialog
    {
        public ExitDialog(ExitSnapshot snapshot, string error) : base("关闭 OxMgr Desktop",
            snapshot == null ? 250 : snapshot.Active.Length == 0 ? 170 : 343)
        {
            int row = ClientSize.Height - 61;
            if (snapshot == null)
            {
                LabelAt("无法读取服务状态", 20, 32, true);
                LabelAt("仅关闭窗口会保留后台管理器和正在运行的服务。", 62, 26);
                Details(error, 94, 80);
                CancelButton = Option("取消", DialogResult.Cancel, 376, row, 66, Neutral);
            }
            else if (snapshot.Active.Length == 0)
            {
                LabelAt("当前没有运行中的服务", 20, 32, true);
                LabelAt("仅关闭窗口会保留后台管理器。退出管理器可释放管理端口。", 62, 26);
                CancelButton = Option("取消", DialogResult.Cancel, 244, row, 66, Neutral);
                Option("退出管理器", DialogResult.OK, 320, row, 122, Neutral);
            }
            else
            {
                LabelAt("关闭窗口时要停止哪些服务？", 20, 32, true);
                LabelAt("运行中 " + snapshot.Active.Length + " 项，其中 " + snapshot.Session.Length + " 项由本窗口启动", 62, 26);
                string text = String.Join(Environment.NewLine, snapshot.Active.Select(p =>
                    (snapshot.Session.Any(p.SameRun) ? "【本次启动】" : "【其他服务】") + p.name +
                    (p.pid.HasValue ? "    PID " + p.pid : "    等待运行")));
                Details(text, 94, 80);
                LabelAt("仅关闭窗口，管理器和所有服务继续在后台运行。", 184, 25);
                LabelAt(snapshot.Session.Length == 0
                    ? "本窗口没有启动任何仍在运行的服务。"
                    : "只停止本窗口启动的服务。桌面版启动的管理器空闲时退出。", 212, 25);
                LabelAt("停止列表中的全部服务并退出管理器，释放管理端口。", 240, 25);
                CancelButton = Option("取消", DialogResult.Cancel, 24, row, 66, Neutral);
                Option("停止全部服务并退出", DialogResult.OK, 100, row, 166, Danger);
                Option("停止本次服务并关闭", DialogResult.Yes, 276, row, 166, Neutral).Enabled = snapshot.Session.Length > 0;
            }
            var close = Option("仅关闭窗口", DialogResult.No, 452, row, 122, Accent);
            AcceptButton = close;
            ActiveControl = close;
            FitDpi();
        }
    }

    internal sealed class ConflictDialog : DesktopDialog
    {
        public ConflictDialog(InstanceConflict conflict) : base("OxMgr Desktop · 端口使用情况", 396)
        {
            LabelAt(conflict.CanOpen ? "另一个目录的 OxMgr 正在运行" : "管理端口已被占用", 20, 34, true);
            LabelAt(conflict.Message + " 本窗口没有启动新实例。", 62, 26);
            Details(conflict.EnginePath, 94, 50);
            LabelAt("已有实例的服务", 157, 24);
            Details(conflict.ServiceSummary, 186, 76);
            LabelAt(conflict.CanOpen
                ? "可打开已有管理器继续操作。要切换目录，请在原窗口选择「退出管理器」或「停止全部服务并退出」，再打开当前程序。"
                : "未能核实另一份桌面程序的版本或身份。请检查占用进程，若是其他副本，请先从原目录正常退出。", 274, 52);
            CancelButton = Option("关闭", DialogResult.Cancel, 298, 336, 96, Neutral);
            var open = Option("打开已有管理器", DialogResult.OK, 404, 336, 170, Accent);
            open.Enabled = conflict.CanOpen;
            AcceptButton = conflict.CanOpen ? open : CancelButton;
            ActiveControl = conflict.CanOpen ? open : (Button)CancelButton;
            FitDpi();
        }
    }
}
