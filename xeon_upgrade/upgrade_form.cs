using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace flyoobe_xeon
{
    internal static class program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new upgrade_form(Array.IndexOf(args, "--start") >= 0));
        }
    }

    internal sealed class upgrade_form : Form
    {
        private readonly Label status_label;
        private readonly Button start_button;
        private readonly ProgressBar progress_bar;
        private bool running;

        public upgrade_form(bool auto_start)
        {
            Text = "Windows 11 一键升级 · Xeon 专版";
            ClientSize = new Size(540, 360);
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Microsoft YaHei UI", 10);
            BackColor = Color.FromArgb(246, 248, 252);
            Controls.Add(new Label { Text = "升级到 Windows 11", Font = new Font(Font.FontFamily, 22, FontStyle.Bold), Location = new Point(30, 28), AutoSize = true });
            Controls.Add(new Label { Text = "简体中文官方最新版 · E5-2680 v4 · 32 GB · x64", Location = new Point(32, 82), AutoSize = true });
            Controls.Add(new Label { Text = "保留文件、应用和现有账户；自动下载、检查并升级。\n点击即同意 Windows 许可条款和自动重启。\n请先保存工作并备份重要文件，升级期间保持通电。\n此 CPU 不受微软官方支持，更新及兼容性不获保证。", Location = new Point(32, 120), Size = new Size(480, 100) });
            start_button = new Button { Text = "一键升级", Location = new Point(32, 228), Size = new Size(476, 44), BackColor = Color.FromArgb(0, 100, 210), ForeColor = Color.White, FlatStyle = FlatStyle.Flat };
            status_label = new Label { Text = "准备就绪", Location = new Point(32, 306), Size = new Size(476, 46) };
            progress_bar = new ProgressBar { Location = new Point(32, 286), Size = new Size(476, 8), Style = ProgressBarStyle.Marquee, Visible = false };
            Controls.Add(start_button);
            Controls.Add(status_label);
            Controls.Add(progress_bar);
            start_button.Click += async (_, __) => await start_upgrade();
            FormClosing += (_, e) => { if (running) { e.Cancel = true; status_label.Text = "升级正在进行，请保持通电，等待自动重启。"; } };
            if (auto_start) { Shown += async (_, __) => await start_upgrade(); }
        }

        private async Task start_upgrade()
        {
            if (running) { return; }
            if (!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator))
            {
                try
                {
                    Process.Start(new ProcessStartInfo(Application.ExecutablePath, "--start") { UseShellExecute = true, Verb = "runas" });
                    Close();
                }
                catch (System.ComponentModel.Win32Exception ex)
                {
                    status_label.Text = ex.NativeErrorCode == 1223 ? "已取消管理员授权，可重新点击升级。" : "无法获取管理员权限：" + ex.NativeErrorCode;
                }
                return;
            }
            using (var mutex = new Mutex(false, @"Global\flyoobe_xeon_upgrade"))
            {
                bool acquired;
                try { acquired = mutex.WaitOne(0); }
                catch (AbandonedMutexException) { acquired = true; }
                if (!acquired) { status_label.Text = "已有升级任务正在运行。"; return; }
                running = true;
                start_button.Enabled = false;
                progress_bar.Visible = true;
                string work_path = "";
                string worker_message = "";
                try
                {
                    var security = new DirectorySecurity();
                    security.SetAccessRuleProtection(true, false);
                    foreach (var sid in new[] { WellKnownSidType.BuiltinAdministratorsSid, WellKnownSidType.LocalSystemSid })
                    {
                        security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid, null), FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
                    }
                    work_path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "flyoobe_xeon_" + Guid.NewGuid().ToString("N"));
                    Directory.CreateDirectory(work_path, security);
                    foreach (var name in new[] { "upgrade_worker.ps1", "Fido.ps1" })
                    {
                        using (var source = Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? throw new IOException("Missing resource " + name))
                        using (var target = File.Create(Path.Combine(work_path, name))) { source.CopyTo(target); }
                    }
                    var info = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe"), "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(work_path, "upgrade_worker.ps1") + "\"")
                    {
                        UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
                        StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
                    };
                    using (var process = new Process { StartInfo = info })
                    {
                        process.OutputDataReceived += (_, e) =>
                        {
                            if (!string.IsNullOrEmpty(e.Data))
                            {
                                Volatile.Write(ref worker_message, e.Data);
                                BeginInvoke(new Action(() => status_label.Text = e.Data));
                            }
                        };
                        process.Start();
                        process.BeginOutputReadLine();
                        var errors = process.StandardError.ReadToEndAsync();
                        await Task.Run(() => process.WaitForExit());
                        var error_text = await errors;
                        if (process.ExitCode != 0)
                        {
                            File.WriteAllText(Path.Combine(work_path, "launcher_error.txt"), error_text, Encoding.UTF8);
                            throw new InvalidOperationException(Volatile.Read(ref worker_message) + "\n诊断位置：" + work_path);
                        }
                        status_label.Text = "安装程序已完成当前阶段；请等待 Windows 完成升级及重启。";
                    }
                }
                catch (Exception ex)
                {
                    status_label.Text = "升级未完成，请查看错误详情。";
                    MessageBox.Show(this, ex.Message + "\n" + work_path, "升级未完成", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                finally
                {
                    running = false;
                    progress_bar.Visible = false;
                    start_button.Visible = false;
                    mutex.ReleaseMutex();
                }
            }
        }
    }
}
