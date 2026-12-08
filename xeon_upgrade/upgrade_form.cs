using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace flyoobe_upgrade
{
    internal static class upgrade_program
    {
        internal static string run_directory = "";

        [STAThread]
        private static void Main(string[] args)
        {
            AppDomain.CurrentDomain.UnhandledException += (_, e) =>
            {
                var error = e.ExceptionObject as Exception ?? new InvalidOperationException("Unhandled non-exception failure.");
                launcher_diagnostics.record_failure(error, "unhandled_exception", run_directory);
            };
            try
            {
                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                string user_sid = current_user_sid();
                bool auto_start = false;
                for (int index = 0; index < args.Length; index++)
                {
                    if (args[index] == "--start")
                    {
                        auto_start = true;
                    }
                    else if (args[index] == "--user-sid" && index + 1 < args.Length)
                    {
                        user_sid = validate_user_sid(args[++index]);
                    }
                    else
                    {
                        throw new ArgumentException("Unknown or incomplete launcher argument: " + args[index]);
                    }
                }
                Application.Run(new upgrade_form(auto_start, user_sid));
            }
            catch (Exception error)
            {
                var diagnostic = launcher_diagnostics.record_failure(error, "launcher_startup_or_ui", run_directory);
                MessageBox.Show("升级界面已停止，当前安装状态未确认。\n" + error.Message + "\n" + diagnostic,
                    "升级未完成", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        internal static string current_user_sid()
        {
            using (var identity = WindowsIdentity.GetCurrent())
            {
                return validate_user_sid(identity.User?.Value ?? throw new InvalidOperationException("The initiating user SID is unavailable."));
            }
        }

        internal static string validate_user_sid(string value)
        {
            string sid = new SecurityIdentifier(value).Value;
            if (!Regex.IsMatch(sid, @"\AS-1-(?:5-21|12-1)-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z", RegexOptions.CultureInvariant))
            {
                throw new ArgumentException("A local, domain or Azure AD user SID is required.", nameof(value));
            }
            return sid;
        }
    }

    [DataContract]
    internal sealed class worker_error
    {
        [DataMember(Name = "message")] public string? message { get; set; }
        [DataMember(Name = "type")] public string? type { get; set; }
        [DataMember(Name = "position")] public string? position { get; set; }
        [DataMember(Name = "script_stack")] public string? script_stack { get; set; }
    }

    [DataContract]
    internal sealed class worker_result
    {
        [DataMember(Name = "schema_version", IsRequired = true)] public int schema_version { get; set; }
        [DataMember(Name = "run_id", IsRequired = true)] public string run_id { get; set; } = "";
        [DataMember(Name = "operation", IsRequired = true)] public string operation { get; set; } = "";
        [DataMember(Name = "status", IsRequired = true)] public string status { get; set; } = "";
        [DataMember(Name = "stage", IsRequired = true)] public string stage { get; set; } = "";
        [DataMember(Name = "message", IsRequired = true)] public string message { get; set; } = "";
        [DataMember(Name = "primary_error")] public worker_error? primary_error { get; set; }
        [DataMember(Name = "cleanup_errors")] public worker_error[]? cleanup_errors { get; set; }
        [DataMember(Name = "diagnostic_errors")] public worker_error[]? diagnostic_errors { get; set; }

        internal int attention_count => (cleanup_errors?.Length ?? 0) + (diagnostic_errors?.Length ?? 0);

        internal static worker_result read(string directory, int exit_code)
        {
            string result_path = Path.Combine(directory, "result.json");
            try
            {
                using (var stream = new FileStream(result_path, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    if (stream.Length == 0 || stream.Length > 1024 * 1024)
                    {
                        throw new InvalidDataException("升级结果文件为空或超过大小限制。");
                    }
                    var serializer = new DataContractJsonSerializer(typeof(worker_result),
                        new DataContractJsonSerializerSettings { MaxItemsInObjectGraph = 32768 });
                    var result = serializer.ReadObject(stream) as worker_result
                        ?? throw new InvalidDataException("升级程序没有返回有效结果。");
                    if (result.schema_version != 1 ||
                        !string.Equals(result.run_id, Path.GetFileName(directory), StringComparison.Ordinal) ||
                        !string.Equals(result.operation, "upgrade", StringComparison.Ordinal) ||
                        string.IsNullOrWhiteSpace(result.stage) || string.IsNullOrWhiteSpace(result.message))
                    {
                        throw new InvalidDataException("升级结果的版本、运行标识或操作信息不匹配。");
                    }
                    if (result.status == "failed")
                    {
                        string cause = result.primary_error?.message ?? result.message;
                        throw new InvalidOperationException("升级阶段：" + result.stage + "\n原因：" + cause +
                            "\n工作进程退出码：" + exit_code + "；清理/诊断问题：" + result.attention_count);
                    }
                    if (exit_code != 0 || (result.status != "setup_handoff" && result.status != "restart_required" && result.status != "already_current") ||
                        result.primary_error != null)
                    {
                        throw new InvalidDataException("升级程序未确认操作结果。状态：" + result.status + "；退出码：" + exit_code);
                    }
                    return result;
                }
            }
            catch (Exception error)
            {
                throw new InvalidOperationException("无法确认升级结果（工作进程退出码 " + exit_code + "）：\n" +
                    error.Message + "\n结果文件：" + result_path, error);
            }
        }
    }

    internal sealed class stream_capture
    {
        internal readonly List<Exception> errors = new List<Exception>();
        internal string path = "";
        internal string original_path = "";
    }

    internal static class launcher_diagnostics
    {
        internal static string fallback_directory(string run_directory)
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrWhiteSpace(local))
            {
                throw new IOException("LocalApplicationData is unavailable for fallback diagnostics.");
            }
            string identity = string.IsNullOrWhiteSpace(run_directory)
                ? "launcher_" + Guid.NewGuid().ToString("N") : Path.GetFileName(run_directory);
            string path = Path.Combine(local, "flyoobe_upgrade", "diagnostics", identity);
            Directory.CreateDirectory(path);
            return path;
        }

        internal static string record_failure(Exception error, string stage, string run_directory)
        {
            string detail = "utc=" + DateTime.UtcNow.ToString("o") + "\nrun=" + run_directory +
                "\nstage=" + stage + "\nhresult=0x" + error.HResult.ToString("X8") + "\n" + error + "\n";
            Exception? cause = error;
            int cause_depth = 0;
            while (cause != null)
            {
                detail += "cause[" + cause_depth + "].type=" + cause.GetType().FullName +
                    "; hresult=0x" + cause.HResult.ToString("X8");
                if (cause is Win32Exception native_error)
                {
                    detail += "; native_error_code=" + native_error.NativeErrorCode;
                }
                detail += "\n";
                cause = cause.InnerException;
                cause_depth++;
            }
            try
            {
                if (string.IsNullOrWhiteSpace(run_directory))
                {
                    throw new IOException("The private run directory has not been created.");
                }
                string path = Path.Combine(run_directory, "launcher_error.txt");
                File.AppendAllText(path, detail, new UTF8Encoding(false));
                return "诊断位置：" + run_directory;
            }
            catch (Exception primary_write_error)
            {
                detail += "\nprimary_diagnostic_write_error:\n" + primary_write_error + "\n";
                try
                {
                    string fallback = fallback_directory(run_directory);
                    File.AppendAllText(Path.Combine(fallback, "launcher_error.txt"), detail, new UTF8Encoding(false));
                    return "原诊断位置不可写，已保存到：" + fallback + "\n记录失败原因：" + primary_write_error.Message;
                }
                catch (Exception fallback_write_error)
                {
                    return "诊断未能保存。原位置：" + run_directory + "\n首次记录错误：" +
                        primary_write_error.Message + "\n备用记录错误：" + fallback_write_error.Message +
                        "\n原始错误详情：\n" + error;
                }
            }
        }

        internal static async Task<stream_capture> capture_stream(StreamReader reader, string path,
            string run_directory, Action<string>? progress)
        {
            var result = new stream_capture { path = path, original_path = path };
            StreamWriter? writer = null;
            bool fallback_attempted = false;
            var buffer = new char[4096];
            var line = new StringBuilder(1024);
            try
            {
                try
                {
                    writer = new StreamWriter(new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.Read), new UTF8Encoding(false));
                }
                catch (Exception open_error)
                {
                    result.errors.Add(open_error);
                    fallback_attempted = true;
                    writer = open_fallback_writer(path, run_directory, result);
                }
                while (true)
                {
                    int count;
                    try
                    {
                        count = await reader.ReadAsync(buffer, 0, buffer.Length).ConfigureAwait(false);
                    }
                    catch (Exception read_error)
                    {
                        result.errors.Add(read_error);
                        try
                        {
                            reader.Dispose();
                        }
                        catch (Exception close_error)
                        {
                            result.errors.Add(close_error);
                        }
                        break;
                    }
                    if (count == 0)
                    {
                        break;
                    }
                    // A logging failure must not stop pipe drainage and deadlock the worker.
                    if (writer != null)
                    {
                        try
                        {
                            await writer.WriteAsync(buffer, 0, count).ConfigureAwait(false);
                            await writer.FlushAsync().ConfigureAwait(false);
                        }
                        catch (Exception write_error)
                        {
                            result.errors.Add(write_error);
                            close_writer(writer, result);
                            writer = null;
                            if (!fallback_attempted)
                            {
                                fallback_attempted = true;
                                try
                                {
                                    writer = open_fallback_writer(path, run_directory, result);
                                    if (writer != null)
                                    {
                                        await writer.WriteAsync(buffer, 0, count).ConfigureAwait(false);
                                        await writer.FlushAsync().ConfigureAwait(false);
                                    }
                                }
                                catch (Exception fallback_error)
                                {
                                    result.errors.Add(fallback_error);
                                    close_writer(writer, result);
                                    writer = null;
                                }
                            }
                        }
                    }
                    if (progress != null)
                    {
                        for (int index = 0; index < count; index++)
                        {
                            char value = buffer[index];
                            if (value == '\n')
                            {
                                if (line.Length > 0)
                                {
                                    progress(line.ToString().TrimEnd('\r'));
                                    line.Clear();
                                }
                            }
                            else if (line.Length < 1024)
                            {
                                line.Append(value);
                            }
                        }
                    }
                }
            }
            finally
            {
                close_writer(writer, result);
            }
            return result;
        }

        private static StreamWriter? open_fallback_writer(string path, string run_directory, stream_capture result)
        {
            try
            {
                result.path = Path.Combine(fallback_directory(run_directory), Path.GetFileName(path));
                return new StreamWriter(new FileStream(result.path, FileMode.Create, FileAccess.Write, FileShare.Read), new UTF8Encoding(false));
            }
            catch (Exception fallback_error)
            {
                result.errors.Add(fallback_error);
                return null;
            }
        }

        private static void close_writer(StreamWriter? writer, stream_capture result)
        {
            if (writer == null)
            {
                return;
            }
            try
            {
                writer.Dispose();
            }
            catch (Exception close_error)
            {
                result.errors.Add(close_error);
            }
        }
    }

    internal sealed class upgrade_form : Form
    {
        private readonly Label status_label;
        private readonly Button start_button;
        private readonly ProgressBar progress_bar;
        private readonly System.Windows.Forms.Timer progress_timer;
        private readonly string target_user_sid;
        private string progress_message = "";
        private bool running;
        private bool shutting_down;

        public upgrade_form(bool auto_start) : this(auto_start, upgrade_program.current_user_sid())
        {
        }

        internal upgrade_form(bool auto_start, string initiating_user_sid)
        {
            target_user_sid = upgrade_program.validate_user_sid(initiating_user_sid);
            Text = "Windows 11 26H2 一键升级";
            ClientSize = new Size(620, 420);
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Microsoft YaHei UI", 10);
            BackColor = Color.FromArgb(246, 248, 252);
            Controls.Add(new Label { Text = "Windows 11 26H2", Font = new Font(Font.FontFamily, 22, FontStyle.Bold), Location = new Point(30, 26), AutoSize = true });
            Controls.Add(new Label { Text = "专业工作站版 · 简体中文 · Intel / AMD x64", Location = new Point(32, 80), AutoSize = true });
            Controls.Add(new Label
            {
                Text = "保留文件、应用和现有账户；按硬件检查并调整设置。\n工作站版需要有效授权，程序不提供或绕过 Windows 激活。\n点击即同意 Windows 许可条款和自动重启。\n请先保存工作并备份重要文件，升级期间保持通电。\n绕过硬件政策检查不代表微软正式支持该设备。",
                Location = new Point(32, 116), Size = new Size(556, 130)
            });
            start_button = new Button { Text = "一键升级", Location = new Point(32, 266), Size = new Size(556, 44), BackColor = Color.FromArgb(0, 100, 210), ForeColor = Color.White, FlatStyle = FlatStyle.Flat };
            status_label = new Label { Text = "准备就绪", Location = new Point(32, 344), Size = new Size(556, 66) };
            progress_bar = new ProgressBar { Location = new Point(32, 324), Size = new Size(556, 8), Style = ProgressBarStyle.Marquee, Visible = false };
            Controls.Add(start_button);
            Controls.Add(status_label);
            Controls.Add(progress_bar);
            progress_timer = new System.Windows.Forms.Timer { Interval = 250 };
            progress_timer.Tick += (_, __) =>
            {
                if (running && !shutting_down && !IsDisposed && !Disposing)
                {
                    string message = Volatile.Read(ref progress_message);
                    if (!string.IsNullOrEmpty(message))
                    {
                        status_label.Text = message;
                    }
                }
            };
            start_button.Click += async (_, __) => await start_upgrade();
            FormClosing += (_, e) =>
            {
                if (should_block_close(running, e.CloseReason))
                {
                    e.Cancel = true;
                    status_label.Text = "升级正在进行，请保持通电，等待安装程序完成当前阶段。";
                }
            };
            FormClosed += (_, __) =>
            {
                shutting_down = true;
                progress_timer.Stop();
            };
            if (auto_start)
            {
                Shown += async (_, __) => await start_upgrade();
            }
        }

        internal static bool should_block_close(bool is_running, CloseReason reason)
        {
            return is_running && reason != CloseReason.WindowsShutDown;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                progress_timer.Dispose();
            }
            base.Dispose(disposing);
        }

        private async Task start_upgrade()
        {
            if (running)
            {
                status_label.Text = "已有升级任务正在运行。";
                return;
            }
            running = true;
            start_button.Enabled = false;
            progress_bar.Visible = true;
            string work_path = "";
            string stage = "administrator_check";
            Mutex? mutex = null;
            bool acquired = false;
            bool completed = false;
            var capture_errors = new List<Exception>();
            try
            {
                using (var identity = WindowsIdentity.GetCurrent())
                {
                    if (!new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator))
                    {
                        stage = "administrator_elevation";
                        try
                        {
                            using (var elevated = Process.Start(new ProcessStartInfo(Application.ExecutablePath, "--start --user-sid " + target_user_sid) { UseShellExecute = true, Verb = "runas" }))
                            {
                                if (elevated == null)
                                {
                                    throw new InvalidOperationException("管理员进程未能启动。");
                                }
                            }
                            running = false;
                            Close();
                            return;
                        }
                        catch (Win32Exception error) when (error.NativeErrorCode == 1223)
                        {
                            status_label.Text = "已取消管理员授权；系统未修改，可重新点击升级。";
                            return;
                        }
                    }
                }
                stage = "launcher_lock";
                mutex = new Mutex(false, @"Global\flyoobe_upgrade_launcher");
                bool abandoned = false;
                try
                {
                    acquired = mutex.WaitOne(0);
                }
                catch (AbandonedMutexException)
                {
                    acquired = true;
                    abandoned = true;
                }
                if (!acquired)
                {
                    status_label.Text = "已有升级界面正在运行。请查看该任务的进度。";
                    return;
                }
                stage = "private_run_directory";
                var security = new DirectorySecurity();
                security.SetAccessRuleProtection(true, false);
                foreach (var sid in new[] { WellKnownSidType.BuiltinAdministratorsSid, WellKnownSidType.LocalSystemSid })
                {
                    security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid, null), FileSystemRights.FullControl,
                        InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
                }
                work_path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "flyoobe_upgrade_" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(work_path, security);
                upgrade_program.run_directory = work_path;
                if (abandoned)
                {
                    File.WriteAllText(Path.Combine(work_path, "launcher_recovery.txt"),
                        "utc=" + DateTime.UtcNow.ToString("o") + "\nPrevious launcher abandoned its lock. Worker preflight must determine current Setup state.\n", new UTF8Encoding(false));
                    status_label.Text = "检测到上次界面异常退出，正在重新检查系统安装状态。";
                }
                stage = "extract_resources";
                foreach (var name in new[] { "upgrade_worker.ps1", "upgrade_diagnostics.ps1", "hardware_policy.ps1", "system_settings.ps1", "media_inspection.ps1", "post_upgrade.ps1", "Fido.ps1" })
                {
                    using (var source = Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? throw new IOException("Missing embedded resource: " + name))
                    using (var target = File.Create(Path.Combine(work_path, name)))
                    {
                        source.CopyTo(target);
                    }
                }
                stage = "worker_launch";
                var info = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe"),
                    "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(work_path, "upgrade_worker.ps1") + "\" -RunDirectory \"" + work_path + "\" -TargetUserSid \"" + target_user_sid + "\"")
                {
                    UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
                };
                using (var process = new Process { StartInfo = info })
                {
                    File.WriteAllText(Path.Combine(work_path, "launcher_state.txt"), "utc=" + DateTime.UtcNow.ToString("o") +
                        "\nrun_id=" + Path.GetFileName(work_path) + "\ntarget_user_sid=" + target_user_sid + "\noperation=upgrade\nstate=starting_worker\n", new UTF8Encoding(false));
                    if (!process.Start())
                    {
                        throw new InvalidOperationException("升级工作进程未能启动。");
                    }
                    var stdout = launcher_diagnostics.capture_stream(process.StandardOutput, Path.Combine(work_path, "worker_stdout.txt"),
                        work_path, message => Volatile.Write(ref progress_message, message));
                    var stderr = launcher_diagnostics.capture_stream(process.StandardError, Path.Combine(work_path, "worker_stderr.txt"), work_path, null);
                    progress_timer.Start();
                    stage = "worker_running";
                    try
                    {
                        File.AppendAllText(Path.Combine(work_path, "launcher_state.txt"), "worker_pid=" + process.Id + "\nstate=worker_running\n", new UTF8Encoding(false));
                    }
                    catch (Exception state_error)
                    {
                        capture_errors.Add(new IOException("Worker launch state could not be persisted.", state_error));
                    }
                    await Task.WhenAll(Task.Run(() => process.WaitForExit()), stdout, stderr);
                    progress_timer.Stop();
                    foreach (var capture in new[] { await stdout, await stderr })
                    {
                        foreach (var error in capture.errors)
                        {
                            capture_errors.Add(new IOException("工作进程输出记录失败。原位置：" + capture.original_path + "；最终记录位置：" + capture.path, error));
                        }
                    }
                    try
                    {
                        File.AppendAllText(Path.Combine(work_path, "launcher_state.txt"), "utc=" + DateTime.UtcNow.ToString("o") +
                            "\nstate=worker_exited\nworker_exit_code=" + process.ExitCode + "\n", new UTF8Encoding(false));
                    }
                    catch (Exception state_error)
                    {
                        capture_errors.Add(new IOException("Worker exit state could not be persisted; exit_code=" + process.ExitCode, state_error));
                    }
                    stage = "worker_result";
                    var result = worker_result.read(work_path, process.ExitCode);
                    completed = true;
                    var capture_diagnostics = new List<string>();
                    foreach (var error in capture_errors)
                    {
                        capture_diagnostics.Add(launcher_diagnostics.record_failure(error, "launcher_evidence", work_path));
                    }
                    if (!shutting_down && !IsDisposed && !Disposing)
                    {
                        int attention = result.attention_count + capture_errors.Count;
                        status_label.Text = result.status == "already_current" ? result.message
                            : result.status == "restart_required"
                                ? "安装已交接，需要重新启动；尚未确认升级完成。"
                                : "安装已交接，请等待 Windows 完成升级及重启。";
                        if (attention > 0)
                        {
                            status_label.Text += "\n有 " + attention + " 项清理或诊断问题，请查看记录。";
                            string outcome = result.status == "already_current" ? "当前目标系统已确认，但存在 " : "安装已交接，但存在 ";
                            MessageBox.Show(this, outcome + attention + " 项清理或诊断问题。\n诊断位置：" + work_path + "\n" + string.Join("\n", capture_diagnostics),
                                "升级需要关注", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        }
                    }
                }
            }
            catch (Exception error)
            {
                if (!IsDisposed && !Disposing)
                {
                    progress_timer.Stop();
                }
                string diagnostic = launcher_diagnostics.record_failure(error, stage, work_path);
                foreach (var capture_error in capture_errors)
                {
                    diagnostic += "\n" + launcher_diagnostics.record_failure(capture_error, "launcher_evidence", work_path);
                }
                if (!shutting_down && !IsDisposed && !Disposing)
                {
                    status_label.Text = "升级未完成，请查看错误详情。";
                    MessageBox.Show(this, error.Message + "\n" + diagnostic, "升级未完成", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            }
            finally
            {
                if (acquired && mutex != null)
                {
                    try
                    {
                        mutex.ReleaseMutex();
                    }
                    catch (Exception release_error)
                    {
                        string diagnostic = launcher_diagnostics.record_failure(release_error, "launcher_lock_release", work_path);
                        if (!shutting_down && !IsDisposed && !Disposing)
                        {
                            MessageBox.Show(this, "升级界面锁释放失败：" + release_error.Message + "\n" + diagnostic,
                                "诊断需要关注", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        }
                    }
                }
                if (mutex != null)
                {
                    try
                    {
                        mutex.Dispose();
                    }
                    catch (Exception dispose_error)
                    {
                        string diagnostic = launcher_diagnostics.record_failure(dispose_error, "launcher_lock_dispose", work_path);
                        if (!shutting_down && !IsDisposed && !Disposing)
                        {
                            MessageBox.Show(this, "升级界面锁清理失败：" + dispose_error.Message + "\n" + diagnostic,
                                "诊断需要关注", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        }
                    }
                }
                running = false;
                if (!IsDisposed && !Disposing)
                {
                    progress_timer.Stop();
                    progress_bar.Visible = false;
                    start_button.Enabled = !completed;
                }
            }
        }
    }
}
