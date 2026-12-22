using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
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

namespace onestep_upgrade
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
                Application.Run(new upgrade_form(auto_start, user_sid, true));
            }
            catch (Exception error)
            {
                var diagnostic = launcher_diagnostics.record_failure(error, "launcher_startup_or_ui", run_directory);
                diagnostic_window.show_startup("升级界面已停止", "当前安装状态未确认。\n" + diagnostic,
                    error, run_directory);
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
        [DataMember(Name = "hresult")] public string? hresult { get; set; }
        [DataMember(Name = "inner")] public worker_error[]? inner { get; set; }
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
                    if (stream.Length == 0 || stream.Length > 16 * 1024 * 1024)
                    {
                        throw new InvalidDataException("升级结果文件为空或超过大小限制。");
                    }
                    var serializer = new DataContractJsonSerializer(typeof(worker_result),
                        new DataContractJsonSerializerSettings { MaxItemsInObjectGraph = 262144 });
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

    [DataContract]
    internal sealed class progress_target
    {
        [DataMember(Name = "release")] public string? release { get; set; }
        [DataMember(Name = "edition")] public string? edition { get; set; }
        [DataMember(Name = "version")] public string? version { get; set; }
        [DataMember(Name = "culture")] public string? culture { get; set; }
    }

    [DataContract]
    internal sealed class progress_measurement
    {
        [DataMember(Name = "kind", IsRequired = true)] public string kind { get; set; } = "";
        [DataMember(Name = "completed_bytes")] public long? completed_bytes { get; set; }
        [DataMember(Name = "total_bytes")] public long? total_bytes { get; set; }
        [DataMember(Name = "percent")] public double? percent { get; set; }
        [DataMember(Name = "bytes_per_second")] public double? bytes_per_second { get; set; }
        [DataMember(Name = "eta_seconds")] public double? eta_seconds { get; set; }
        [DataMember(Name = "attempt")] public int? attempt { get; set; }
        [DataMember(Name = "max_attempts")] public int? max_attempts { get; set; }
    }

    [DataContract]
    internal sealed class progress_step
    {
        [DataMember(Name = "operation", IsRequired = true)] public string operation { get; set; } = "";
        [DataMember(Name = "status", IsRequired = true)] public string status { get; set; } = "";
        [DataMember(Name = "started_utc", IsRequired = true)] public string started_utc { get; set; } = "";
        [DataMember(Name = "ended_utc")] public string? ended_utc { get; set; }
    }

    [DataContract]
    internal sealed class worker_progress
    {
        [DataMember(Name = "schema_version", IsRequired = true)] public int schema_version { get; set; }
        [DataMember(Name = "run_id", IsRequired = true)] public string run_id { get; set; } = "";
        [DataMember(Name = "operation", IsRequired = true)] public string operation { get; set; } = "";
        [DataMember(Name = "sequence", IsRequired = true)] public long sequence { get; set; }
        [DataMember(Name = "updated_utc", IsRequired = true)] public string updated_utc { get; set; } = "";
        [DataMember(Name = "stage", IsRequired = true)] public string stage { get; set; } = "";
        [DataMember(Name = "message", IsRequired = true)] public string message { get; set; } = "";
        [DataMember(Name = "status", IsRequired = true)] public string status { get; set; } = "";
        [DataMember(Name = "elapsed_seconds", IsRequired = true)] public double elapsed_seconds { get; set; }
        [DataMember(Name = "activity")] public string? activity { get; set; }
        [DataMember(Name = "target")] public progress_target? target { get; set; }
        [DataMember(Name = "progress", IsRequired = true)] public progress_measurement? progress { get; set; }
        [DataMember(Name = "steps", IsRequired = true)] public progress_step[]? steps { get; set; }

        internal static worker_progress? read(string directory, long previous_sequence)
        {
            string path = Path.Combine(directory, "progress.json");
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                if (stream.Length == 0 || stream.Length > 1024 * 1024)
                {
                    throw new InvalidDataException("Progress snapshot is empty or exceeds the size limit.");
                }
                var serializer = new DataContractJsonSerializer(typeof(worker_progress),
                    new DataContractJsonSerializerSettings { MaxItemsInObjectGraph = 32768 });
                var snapshot = serializer.ReadObject(stream) as worker_progress
                    ?? throw new InvalidDataException("Progress snapshot is missing.");
                snapshot.validate(Path.GetFileName(directory));
                if (snapshot.sequence < previous_sequence)
                {
                    throw new InvalidDataException("Progress sequence moved backwards.");
                }
                return snapshot.sequence == previous_sequence ? null : snapshot;
            }
        }

        private void validate(string expected_run_id)
        {
            if (schema_version != 1 || run_id != expected_run_id || operation != "upgrade" || sequence <= 0 ||
                string.IsNullOrWhiteSpace(stage) || stage.Length > 256 || string.IsNullOrWhiteSpace(message) || message.Length > 16384 ||
                string.IsNullOrWhiteSpace(status) || !valid_number(elapsed_seconds) || progress == null || steps == null || steps.Length > 512)
            {
                throw new InvalidDataException("Progress schema, run identity or required fields are invalid.");
            }
            parse_time(updated_utc);
            var measurement = progress;
            if ((measurement.percent.HasValue && (!valid_number(measurement.percent.Value) || measurement.percent.Value > 100)) ||
                (measurement.bytes_per_second.HasValue && !valid_number(measurement.bytes_per_second.Value)) ||
                (measurement.eta_seconds.HasValue && !valid_number(measurement.eta_seconds.Value)) ||
                (measurement.completed_bytes.HasValue && measurement.completed_bytes.Value < 0) ||
                (measurement.total_bytes.HasValue && measurement.total_bytes.Value <= 0) ||
                measurement.attempt.HasValue != measurement.max_attempts.HasValue ||
                (measurement.attempt.HasValue && (measurement.attempt.Value < 1 || measurement.max_attempts!.Value < measurement.attempt.Value)))
            {
                throw new InvalidDataException("Progress measurements are outside their valid range.");
            }
            if (measurement.kind == "bytes")
            {
                if (!measurement.completed_bytes.HasValue || !measurement.total_bytes.HasValue ||
                    measurement.completed_bytes.Value > measurement.total_bytes.Value)
                {
                    throw new InvalidDataException("Byte progress requires completed and total byte counts.");
                }
                double calculated = 100.0 * measurement.completed_bytes.Value / measurement.total_bytes.Value;
                if (measurement.percent.HasValue && Math.Abs(calculated - measurement.percent.Value) > 0.02)
                {
                    throw new InvalidDataException("Progress percentage contradicts its byte counts.");
                }
            }
            else if (measurement.kind == "percent")
            {
                if (!measurement.percent.HasValue || measurement.completed_bytes.HasValue || measurement.total_bytes.HasValue)
                {
                    throw new InvalidDataException("Percentage progress requires an observed percentage and no invented byte counts.");
                }
            }
            else if (measurement.kind != "indeterminate" || measurement.percent.HasValue || measurement.completed_bytes.HasValue ||
                measurement.total_bytes.HasValue || measurement.bytes_per_second.HasValue || measurement.eta_seconds.HasValue)
            {
                throw new InvalidDataException("Unknown or contradictory progress kind.");
            }
            foreach (var step in steps)
            {
                if (step == null || string.IsNullOrWhiteSpace(step.operation) || step.operation.Length > 256 ||
                    string.IsNullOrWhiteSpace(step.status) || step.status.Length > 64)
                {
                    throw new InvalidDataException("Progress step identity is invalid.");
                }
                var started = parse_time(step.started_utc);
                if (!string.IsNullOrEmpty(step.ended_utc) && parse_time(step.ended_utc!) < started)
                {
                    throw new InvalidDataException("Progress step ends before it starts.");
                }
            }
            if (target != null && ((target.release?.Length ?? 0) > 128 || (target.edition?.Length ?? 0) > 128 ||
                (target.version?.Length ?? 0) > 128 || (target.culture?.Length ?? 0) > 128))
            {
                throw new InvalidDataException("Progress target metadata exceeds its size limit.");
            }
        }

        private static bool valid_number(double value) => !double.IsNaN(value) && !double.IsInfinity(value) && value >= 0;

        internal static DateTimeOffset parse_time(string value)
        {
            if (!DateTimeOffset.TryParse(value, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var parsed))
            {
                throw new InvalidDataException("Progress timestamp is invalid.");
            }
            return parsed;
        }

        internal double? measured_percent => progress?.kind == "bytes"
            ? 100.0 * progress.completed_bytes!.Value / progress.total_bytes!.Value : progress?.percent;

        internal string measurement_text()
        {
            var value = progress ?? throw new InvalidDataException("Progress measurement is unavailable.");
            var text = new StringBuilder();
            if (value.kind == "bytes")
            {
                text.AppendFormat(CultureInfo.InvariantCulture, "当前阶段 {0:0.00}%  ·  {1:N0} / {2:N0} 字节", measured_percent,
                    value.completed_bytes, value.total_bytes);
                text.Append("  (" + format_bytes(value.completed_bytes!.Value) + " / " + format_bytes(value.total_bytes!.Value) + ")");
            }
            else if (value.kind == "percent")
            {
                text.AppendFormat(CultureInfo.InvariantCulture, "当前阶段 {0:0.00}%", value.percent);
            }
            else
            {
                text.Append("此阶段未提供可计算的百分比");
            }
            if (value.kind == "bytes")
            {
                text.Append(value.bytes_per_second.HasValue ? "\n速度 " + format_bytes(value.bytes_per_second.Value) + "/秒" : "\n速度：等待测量");
                text.Append(value.eta_seconds.HasValue ? "  ·  当前阶段预计剩余 " + format_duration(value.eta_seconds.Value) : "  ·  当前阶段剩余时间：未知");
            }
            if (value.attempt.HasValue)
            {
                text.Append("  ·  尝试 " + value.attempt.Value + "/" + value.max_attempts!.Value);
            }
            return text.ToString();
        }

        internal static string format_bytes(double value)
        {
            string[] units = { "B", "KiB", "MiB", "GiB", "TiB", "PiB" };
            int unit = 0;
            while (value >= 1024 && unit < units.Length - 1)
            {
                value /= 1024;
                unit++;
            }
            return value.ToString(unit == 0 ? "0" : "0.00", CultureInfo.InvariantCulture) + " " + units[unit];
        }

        internal static string format_duration(double seconds)
        {
            if (seconds < 60) { return Math.Floor(seconds).ToString(CultureInfo.InvariantCulture) + " 秒"; }
            if (seconds < 3600) { return Math.Floor(seconds / 60).ToString(CultureInfo.InvariantCulture) + " 分 " + Math.Floor(seconds % 60).ToString(CultureInfo.InvariantCulture) + " 秒"; }
            return Math.Floor(seconds / 3600).ToString(CultureInfo.InvariantCulture) + " 小时 " + Math.Floor(seconds % 3600 / 60).ToString(CultureInfo.InvariantCulture) + " 分";
        }

        internal static string stage_label(string operation)
        {
            switch (operation)
            {
                case "extract_resources": return "准备升级组件";
                case "media_input": return "确认媒体来源";
                case "preflight": return "检查硬件与系统";
                case "resolve_catalog": return "查询微软官方最新版本";
                case "resolve_media": return "解析系统映像来源";
                case "copy_iso": return "复制本地 ISO";
                case "download": return "下载官方 ISO";
                case "verify_hash": return "计算与核对 SHA256";
                case "mount_iso": return "挂载官方 ISO";
                case "inspect_image": return "验证映像版本、签名及语言";
                case "image_inventory": return "读取映像索引";
                case "image_export": return "导出安装映像";
                case "image_mount": return "挂载安装映像";
                case "image_unmount": return "清理映像挂载";
                case "load_image_registry": return "读取映像系统信息";
                case "unload_image_registry": return "释放映像系统信息";
                case "apply_current_settings": return "应用并验证系统设置";
                case "compatibility_scan": case "native_scan": return "检查升级兼容条件";
                case "compatibility_settings": return "准备可还原的兼容设置";
                case "compatibility_rescan": return "重新检查升级兼容条件";
                case "install": return "交接 Windows 安装";
                case "initialize_download_session": return "建立微软下载会话";
                case "read_server_session_data": return "读取微软下载会话资料";
                case "confirm_server_session_data": return "确认微软下载会话";
                case "resolve_language_sku": return "读取官方系统语言选项";
                case "resolve_download_link": return "获取官方系统下载链接";
                default: return operation;
            }
        }
    }

    [DataContract]
    internal sealed class media_input
    {
        [DataMember(Name = "schema_version")] public int schema_version { get; set; } = 1;
        [DataMember(Name = "run_id")] public string run_id { get; set; } = "";
        [DataMember(Name = "mode")] public string mode { get; set; } = "";
        [DataMember(Name = "value")] public string value { get; set; } = "";

        internal static string write(string directory, string mode, string value)
        {
            value = value.Trim();
            if (mode == "official_url")
            {
                if (value.Length > 16384 || value.IndexOfAny(new[] { '\r', '\n' }) >= 0 ||
                    !Uri.TryCreate(value, UriKind.Absolute, out var url) || url.Scheme != Uri.UriSchemeHttps ||
                    !string.IsNullOrEmpty(url.UserInfo) || !string.IsNullOrEmpty(url.Fragment))
                {
                    throw new ArgumentException("请输入微软官网下载页面生成的完整 HTTPS 链接。来源及签名将由工作进程再次验证。");
                }
            }
            else if (mode == "local_iso")
            {
                if (!Path.IsPathRooted(value) || !string.Equals(Path.GetExtension(value), ".iso", StringComparison.OrdinalIgnoreCase) || !File.Exists(value))
                {
                    throw new ArgumentException("请选择存在的本地 ISO 文件，官方哈希及系统版本仍须通过验证。");
                }
                value = Path.GetFullPath(value);
            }
            else
            {
                throw new ArgumentException("Unknown media source mode.", nameof(mode));
            }
            string path = Path.Combine(directory, "media_input.json");
            using (var stream = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                new DataContractJsonSerializer(typeof(media_input)).WriteObject(stream,
                    new media_input { run_id = Path.GetFileName(directory), mode = mode, value = value });
                stream.Flush(true);
            }
            return path;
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
        private static readonly object directory_gate = new object();
        private static readonly HashSet<string> diagnostic_directories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        internal static string[] directories(string run_directory)
        {
            lock (directory_gate)
            {
                var result = new List<string>();
                if (!string.IsNullOrEmpty(run_directory)) { result.Add(run_directory); }
                foreach (string path in diagnostic_directories)
                {
                    if (string.IsNullOrEmpty(run_directory) || string.Equals(Path.GetFileName(path), Path.GetFileName(run_directory), StringComparison.OrdinalIgnoreCase))
                    {
                        if (!result.Contains(path)) { result.Add(path); }
                    }
                }
                return result.ToArray();
            }
        }

        internal static string fallback_directory(string run_directory)
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrWhiteSpace(local))
            {
                throw new IOException("LocalApplicationData is unavailable for fallback diagnostics.");
            }
            string identity = string.IsNullOrWhiteSpace(run_directory)
                ? "launcher_" + Guid.NewGuid().ToString("N") : Path.GetFileName(run_directory);
            string path = Path.Combine(local, "onestep_upgrade", "diagnostics", identity);
            Directory.CreateDirectory(path);
            lock (directory_gate) { diagnostic_directories.Add(path); }
            return path;
        }

        internal static string record_failure(Exception error, string stage, string run_directory)
        {
            string detail = "utc=" + DateTime.UtcNow.ToString("o") + "\nrun=" + run_directory +
                "\nstage=" + stage + "\nhresult=0x" + error.HResult.ToString("X8") + "\n" + error + "\n";
            var pending = new Stack<Exception>();
            var visited = new HashSet<Exception>();
            pending.Push(error);
            int cause_depth = 0;
            while (pending.Count > 0)
            {
                Exception cause = pending.Pop();
                if (!visited.Add(cause)) { continue; }
                detail += "cause[" + cause_depth + "].type=" + cause.GetType().FullName +
                    "; hresult=0x" + cause.HResult.ToString("X8");
                if (cause is Win32Exception native_error)
                {
                    detail += "; native_error_code=" + native_error.NativeErrorCode;
                }
                detail += "\n";
                if (cause is AggregateException aggregate)
                {
                    for (int index = aggregate.InnerExceptions.Count - 1; index >= 0; index--) { pending.Push(aggregate.InnerExceptions[index]); }
                }
                else if (cause.InnerException != null) { pending.Push(cause.InnerException); }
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
                        primary_write_error + "\n备用记录错误：" + fallback_write_error +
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

    internal sealed class limited_read_stream : Stream
    {
        private readonly Stream source;
        private long remaining;
        internal limited_read_stream(Stream source, long length) { this.source = source; remaining = length; }
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override int Read(byte[] buffer, int offset, int count)
        {
            int read = source.Read(buffer, offset, (int)Math.Min(remaining, count));
            remaining -= read;
            return read;
        }
        public override void Flush() => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        protected override void Dispose(bool disposing) { if (disposing) { source.Dispose(); } base.Dispose(disposing); }
    }

    internal static class diagnostic_sanitizer
    {
        // Token limits bound memory even if a native process emits a multi-megabyte line.
        // A token too large to inspect is redacted in full, never partially exposed.
        private const int token_limit = 64 * 1024;
        private static readonly Regex urls = new Regex(@"https?://[^\s<>""']+", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));
        private static readonly Regex product_keys = new Regex(@"\b[A-Z0-9]{5}(?:-[A-Z0-9]{5}){4}\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));
        private static readonly Regex sensitive_header = new Regex(@"\A(?:(?:Proxy-)?Authorization|(?:Set-)?Cookie):", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));

        internal static string sanitize(string value)
        {
            using (var reader = new StringReader(value))
            using (var writer = new StringWriter(CultureInfo.InvariantCulture))
            {
                copy(reader, writer);
                return writer.ToString();
            }
        }

        internal static void copy(TextReader reader, TextWriter writer)
        {
            var buffer = new char[4096];
            var token = new StringBuilder();
            bool oversized = false;
            bool redact_line = false;
            bool token_after_quote = false;
            int sensitive_property_phase = 0;
            bool escaped_value_character = false;
            int read;
            while ((read = reader.Read(buffer, 0, buffer.Length)) != 0)
            {
                for (int index = 0; index < read; index++)
                {
                    char value = buffer[index];
                    if (sensitive_property_phase == 3)
                    {
                        if (!escaped_value_character && value == '"')
                        {
                            writer.Write(value);
                            sensitive_property_phase = 0;
                            token_after_quote = true;
                        }
                        else if (!escaped_value_character && value == '\\') { escaped_value_character = true; }
                        else { escaped_value_character = false; }
                        continue;
                    }
                    if (sensitive_property_phase == 1 || sensitive_property_phase == 2)
                    {
                        if (char.IsWhiteSpace(value)) { writer.Write(value); continue; }
                        if (sensitive_property_phase == 1 && value == ':') { writer.Write(value); sensitive_property_phase = 2; continue; }
                        if (sensitive_property_phase == 2 && value == '"')
                        {
                            writer.Write("\"[redacted]");
                            sensitive_property_phase = 3;
                            escaped_value_character = false;
                            continue;
                        }
                        sensitive_property_phase = 0;
                    }
                    bool boundary = char.IsWhiteSpace(value) || value == '"' || value == '\'' || value == '<' || value == '>';
                    if (boundary)
                    {
                        bool sensitive_property = token_after_quote && value == '"' && is_sensitive_property(token.ToString());
                        if (!redact_line) { redact_line = write_token(writer, token, oversized); }
                        token.Clear();
                        oversized = false;
                        if (!redact_line || value == '\r' || value == '\n') { writer.Write(value); }
                        if (value == '\r' || value == '\n') { redact_line = false; }
                        sensitive_property_phase = sensitive_property ? 1 : 0;
                        token_after_quote = value == '"';
                    }
                    else if (!redact_line && !oversized)
                    {
                        if (token.Length == token_limit) { token.Clear(); oversized = true; }
                        else { token.Append(value); }
                    }
                }
            }
            if (!redact_line) { write_token(writer, token, oversized); }
        }

        private static bool is_sensitive_property(string value)
        {
            return value.Equals("Authorization", StringComparison.OrdinalIgnoreCase) || value.Equals("Proxy-Authorization", StringComparison.OrdinalIgnoreCase) ||
                value.Equals("Cookie", StringComparison.OrdinalIgnoreCase) || value.Equals("Set-Cookie", StringComparison.OrdinalIgnoreCase);
        }

        private static bool write_token(TextWriter writer, StringBuilder token, bool oversized)
        {
            if (oversized) { writer.Write("[oversized-token-redacted; original retained in private log]"); return false; }
            if (token.Length == 0) { return false; }
            string text = token.ToString().Replace("\\/", "/");
            var header = sensitive_header.Match(text);
            if (header.Success) { writer.Write(header.Value + "[redacted]"); return true; }
            text = urls.Replace(text, match =>
            {
                string url = match.Value;
                int query = url.IndexOf('?');
                if (query >= 0) { url = url.Substring(0, query) + "?[redacted]"; }
                int authority = url.IndexOf("://", StringComparison.Ordinal) + 3;
                int end = url.IndexOf('/', authority);
                if (end < 0) { end = url.Length; }
                int userinfo = url.IndexOf('@', authority);
                if (userinfo >= 0 && userinfo < end) { url = url.Substring(0, authority) + "[redacted]@" + url.Substring(userinfo + 1); }
                return url;
            });
            writer.Write(product_keys.Replace(text, "[product-key-redacted]"));
            return false;
        }
    }

    internal sealed class diagnostic_report
    {
        internal string path = "";
        internal string log_directory = "";
        internal string preview = "";
        internal string? clipboard_text;
        internal bool preview_truncated;
        internal bool complete = true;
        private const int preview_limit = 128 * 1024;
        private const int clipboard_limit = 1024 * 1024;

        internal void append_issue(string detail)
        {
            append_to_copy(detail);
            if (!string.IsNullOrEmpty(path)) { File.AppendAllText(path, detail, new UTF8Encoding(false)); }
        }

        internal void append_to_copy(string detail)
        {
            if (clipboard_text != null)
            {
                clipboard_text = clipboard_text.Length + detail.Length <= clipboard_limit ? clipboard_text + detail : null;
            }
        }

        internal static diagnostic_report create(string run_directory, string title, string detail)
        {
            Exception? first_error = null;
            for (int attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    string directory = attempt == 0 && !string.IsNullOrEmpty(run_directory)
                        ? run_directory : launcher_diagnostics.fallback_directory(run_directory);
                    string path = Path.Combine(directory, "diagnostic_report_" + DateTime.UtcNow.ToString("yyyyMMdd_HHmmss", CultureInfo.InvariantCulture) + "_" + Guid.NewGuid().ToString("N") + ".txt");
                    var result = new diagnostic_report { path = path, log_directory = string.IsNullOrEmpty(run_directory) ? directory : run_directory };
                    using (var writer = new StreamWriter(new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read), new UTF8Encoding(false)))
                    {
                        writer.WriteLine("Upgrade diagnostic snapshot | UTC " + DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture));
                        writer.WriteLine("run_id=" + (string.IsNullOrEmpty(run_directory) ? "launcher" : Path.GetFileName(run_directory)));
                        writer.WriteLine("This report includes available text diagnostics at snapshot time. Media, source files and media_input.json are excluded.");
                        writer.WriteLine("URL queries, URL credentials, recognizable product keys and authorization/cookie headers are redacted. Review personal file paths before sharing.");
                        writer.WriteLine(diagnostic_sanitizer.sanitize("\n" + title + "\n" + detail));
                        if (first_error != null)
                        {
                            writer.WriteLine(diagnostic_sanitizer.sanitize("\nPrimary export failed; this is the fallback export:\n" + first_error));
                        }
                        foreach (string source_directory in launcher_diagnostics.directories(run_directory))
                        {
                            append_directory(source_directory, writer, result, 0);
                        }
                        writer.WriteLine(result.complete ? "\nEnd of available diagnostic snapshot." : "\nSnapshot contains collection failures reported above; missing evidence must be recovered from the original locations.");
                    }
                    using (var reader = new StreamReader(path, Encoding.UTF8, true))
                    {
                        var buffer = new char[clipboard_limit + 1];
                        int count = reader.ReadBlock(buffer, 0, buffer.Length);
                        result.clipboard_text = count <= clipboard_limit ? new string(buffer, 0, count) : null;
                        result.preview_truncated = count > preview_limit;
                        result.preview = new string(buffer, 0, Math.Min(count, preview_limit));
                    }
                    if (result.preview_truncated)
                    {
                        result.preview += "\n\n[显示预览已截断；完整脱敏诊断保存在：" + result.path + "]";
                    }
                    return result;
                }
                catch (Exception error)
                {
                    if (first_error == null) { first_error = error; }
                    else
                    {
                        string text = diagnostic_sanitizer.sanitize(title + "\n" + detail + "\n诊断导出失败：\n" + first_error + "\n备用导出失败：\n" + error);
                        return new diagnostic_report
                        {
                            complete = false, log_directory = run_directory,
                            preview = text.Length > preview_limit ? text.Substring(0, preview_limit) + "\n[预览已截断；完整导出失败]" : text,
                            clipboard_text = text.Length <= clipboard_limit ? text : null,
                            preview_truncated = text.Length > preview_limit
                        };
                    }
                }
            }
            throw new InvalidOperationException("Diagnostic export did not return an outcome.");
        }

        private static void append_directory(string directory, TextWriter writer, diagnostic_report result, int depth)
        {
            writer.WriteLine("\n=== " + diagnostic_sanitizer.sanitize(directory) + " ===");
            try
            {
                if (depth > 16 || (File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0)
                {
                    throw new IOException("Diagnostic traversal refused a reparse point or excessive directory depth.");
                }
                foreach (string path in Directory.EnumerateFiles(directory))
                {
                    string name = Path.GetFileName(path);
                    string extension = Path.GetExtension(name);
                    if (string.Equals(name, "media_input.json", StringComparison.OrdinalIgnoreCase) ||
                        name.StartsWith("diagnostic_report_", StringComparison.OrdinalIgnoreCase) ||
                        !(extension.Equals(".txt", StringComparison.OrdinalIgnoreCase) || extension.Equals(".json", StringComparison.OrdinalIgnoreCase) ||
                          extension.Equals(".log", StringComparison.OrdinalIgnoreCase) || extension.Equals(".xml", StringComparison.OrdinalIgnoreCase)))
                    {
                        continue;
                    }
                    writer.WriteLine("\n--- " + diagnostic_sanitizer.sanitize(path) + " ---");
                    try
                    {
                        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) { throw new IOException("Diagnostic log is a reparse point."); }
                        using (var source = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                        using (var limited = new limited_read_stream(source, source.Length))
                        using (var reader = new StreamReader(limited, Encoding.UTF8, true))
                        {
                            diagnostic_sanitizer.copy(reader, writer);
                        }
                        writer.WriteLine();
                    }
                    catch (Exception error)
                    {
                        result.complete = false;
                        writer.WriteLine(diagnostic_sanitizer.sanitize("[Log collection failed]\n" + error));
                    }
                }
                foreach (string child in Directory.EnumerateDirectories(directory))
                {
                    string name = Path.GetFileName(child);
                    if (name.Equals("image_mount", StringComparison.OrdinalIgnoreCase) || name.Equals("dism_scratch", StringComparison.OrdinalIgnoreCase))
                    {
                        writer.WriteLine("\n[Excluded Windows image/scratch payload: " + diagnostic_sanitizer.sanitize(child) + "]");
                        continue;
                    }
                    append_directory(child, writer, result, depth + 1);
                }
            }
            catch (Exception error)
            {
                result.complete = false;
                writer.WriteLine(diagnostic_sanitizer.sanitize("[Directory collection failed]\n" + error));
            }
        }
    }

    internal static class ui_palette
    {
        internal static bool dark;
        internal static void apply(Control root)
        {
            Color background = dark ? Color.FromArgb(25, 29, 36) : Color.FromArgb(246, 248, 252);
            Color surface = dark ? Color.FromArgb(35, 41, 50) : Color.White;
            Color foreground = dark ? Color.FromArgb(234, 239, 246) : Color.FromArgb(30, 40, 55);
            root.BackColor = root is TextBoxBase || root is ListView || root is ComboBox || root is Button ? surface : background;
            root.ForeColor = foreground;
            if (root is Button button)
            {
                button.FlatStyle = FlatStyle.Flat;
                button.FlatAppearance.BorderColor = dark ? Color.FromArgb(85, 98, 118) : Color.FromArgb(195, 205, 220);
                if (button.Name == "start_upgrade") { button.BackColor = Color.FromArgb(0, 100, 210); button.ForeColor = Color.White; }
            }
            foreach (Control child in root.Controls) { apply(child); }
        }
    }

    internal sealed class diagnostic_window : Form
    {
        internal const string official_page = "https://www.microsoft.com/software-download/windows11";
        private readonly diagnostic_report report;
        private readonly Label notice;
        private readonly RichTextBox details;
        private readonly Button copy_button;

        internal diagnostic_window(string title, string severity, diagnostic_report report)
        {
            this.report = report;
            Text = title;
            ClientSize = new Size(930, 660);
            MinimumSize = new Size(760, 500);
            StartPosition = FormStartPosition.CenterParent;
            Font = new Font("Microsoft YaHei UI", 10);
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4, Padding = new Padding(18) };
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 78));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 86));
            layout.Controls.Add(new Label { Text = severity + " · " + title, Font = new Font(Font.FontFamily, 16, FontStyle.Bold), Dock = DockStyle.Fill, AutoEllipsis = true }, 0, 0);
            notice = new Label { Dock = DockStyle.Fill, AutoEllipsis = true };
            notice.Text = report.clipboard_text == null
                ? "诊断较大，已限制界面预览和剪贴板内存。请打开完整脱敏导出。\n" + report.path
                : report.preview_truncated ? "界面仅显示前 128 Ki 字符；复制按钮包含完整脱敏诊断。\n" + report.path
                : "可选择文字，或复制完整脱敏诊断。\n" + report.path;
            if (!report.complete) { notice.Text = "诊断收集存在失败，详情包含原始错误及读取失败原因。\n" + notice.Text; }
            layout.Controls.Add(notice, 0, 1);
            details = new RichTextBox { Name = "diagnostic_details", Dock = DockStyle.Fill, ReadOnly = true, DetectUrls = false,
                WordWrap = false, ScrollBars = RichTextBoxScrollBars.Both, Font = new Font("Consolas", 10), Text = report.preview };
            layout.Controls.Add(details, 0, 2);
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(0, 10, 0, 0), AutoScroll = true };
            copy_button = new Button { Name = "copy_diagnosis", Text = report.complete ? "复制完整诊断" : "复制诊断及收集错误", AutoSize = true, Height = 32, Enabled = report.clipboard_text != null };
            copy_button.Click += (_, __) => execute_action("clipboard_copy", () => Clipboard.SetText(report.clipboard_text ?? throw new InvalidOperationException("Full diagnosis exceeds the clipboard limit.")));
            var full = new Button { Text = "打开完整诊断", AutoSize = true, Height = 32, Enabled = !string.IsNullOrEmpty(report.path) };
            full.Click += (_, __) => execute_action("open_diagnostic_export", () => launch(new ProcessStartInfo("notepad.exe", quote(report.path)) { UseShellExecute = true }));
            var folder = new Button { Text = "打开日志文件夹", AutoSize = true, Height = 32, Enabled = !string.IsNullOrEmpty(report.log_directory) };
            folder.Click += (_, __) => execute_action("open_logs", () => launch(new ProcessStartInfo("explorer.exe", quote(report.log_directory)) { UseShellExecute = true }));
            var official = new Button { Text = "微软官方下载页", AutoSize = true, Height = 32 };
            official.Click += (_, __) => execute_action("open_official_page", open_official_page);
            var theme = new Button { Name = "toggle_theme", Text = "切换明暗", AutoSize = true, Height = 32 };
            theme.Click += (_, __) => { ui_palette.dark = !ui_palette.dark; ui_palette.apply(this); };
            var close = new Button { Text = "关闭", AutoSize = true, Height = 32, DialogResult = DialogResult.OK };
            actions.Controls.AddRange(new Control[] { copy_button, full, folder, official, theme, close });
            layout.Controls.Add(actions, 0, 3);
            Controls.Add(layout);
            CancelButton = close;
            ui_palette.apply(this);
        }

        private void execute_action(string stage, Action action)
        {
            try { action(); notice.Text = "已完成复制或发出打开请求。完整脱敏诊断：" + report.path; }
            catch (Exception error)
            {
                string location = launcher_diagnostics.record_failure(error, stage, report.log_directory);
                string failure = diagnostic_sanitizer.sanitize("\n\n" + stage + " failed:\n" + error + "\n" + location);
                notice.Text = "操作失败：" + diagnostic_sanitizer.sanitize(error.Message) + "。可重试；原诊断保持可读。";
                try { report.append_issue(failure); }
                catch (Exception append_error)
                {
                    string fallback = launcher_diagnostics.record_failure(append_error, "append_diagnostic_export", report.log_directory);
                    string export_failure = diagnostic_sanitizer.sanitize("\nExport update failed:\n" + append_error + "\n" + fallback);
                    failure += export_failure;
                    report.append_to_copy(export_failure);
                    report.complete = false;
                    copy_button.Text = "复制诊断及收集错误";
                    notice.Text += " 完整导出更新失败，补充记录位置见下方。";
                }
                copy_button.Enabled = report.clipboard_text != null;
                // Keep the panel bounded even if the user repeatedly retries a failing shell/clipboard operation.
                if (details.TextLength + failure.Length <= 160 * 1024) { details.AppendText(failure); }
            }
        }

        internal static void launch(ProcessStartInfo info)
        {
            using (var process = Process.Start(info))
            {
                // Shell activation may reuse an existing Explorer/browser process and return null.
                if (process == null && !info.UseShellExecute) { throw new InvalidOperationException("The requested application did not start."); }
            }
        }

        internal static string quote(string value)
        {
            if (value.IndexOf('"') >= 0) { throw new ArgumentException("A command argument contains an invalid quote.", nameof(value)); }
            return "\"" + value + "\"";
        }
        internal static void open_official_page() => launch(new ProcessStartInfo(official_page) { UseShellExecute = true });

        internal static async Task show_async(Form owner, string title, string severity, string detail, string run_directory)
        {
            var report = await Task.Run(() => diagnostic_report.create(run_directory, title, detail));
            if (owner.IsDisposed || owner.Disposing) { return; }
            using (var window = new diagnostic_window(title, severity, report)) { window.ShowDialog(owner); }
            if (!owner.IsDisposed && !owner.Disposing) { ui_palette.apply(owner); }
        }

        internal static void show_startup(string title, string detail, Exception error, string run_directory)
        {
            try
            {
                using (var window = new diagnostic_window(title, "错误", diagnostic_report.create(run_directory, title, detail + "\n" + error)))
                {
                    window.ShowDialog();
                }
            }
            catch (Exception display_error)
            {
                string failure = launcher_diagnostics.record_failure(new AggregateException("The diagnostic window could not open.", error, display_error), "diagnostic_window_startup", run_directory);
                Console.Error.WriteLine(diagnostic_sanitizer.sanitize(failure + "\n" + error + "\n" + display_error));
            }
        }
    }

    internal sealed class upgrade_form : Form
    {
        private readonly Label heading_label;
        private readonly Label target_label;
        private readonly Label status_label;
        private readonly Label measurement_label;
        private readonly Label elapsed_label;
        private readonly Label progress_notice;
        private readonly Button start_button;
        private readonly ComboBox source_mode;
        private readonly TextBox source_value;
        private readonly Button browse_button;
        private readonly ProgressBar progress_bar;
        private readonly ListView stage_history;
        private readonly System.Windows.Forms.Timer progress_timer;
        private readonly string target_user_sid;
        private readonly bool administrator_available;
        private readonly Stopwatch elapsed = new Stopwatch();
        private string progress_message = "";
        private string active_directory = "";
        private string current_stage = "准备";
        private string last_progress_error = "";
        private string diagnostic_context = "尚未开始升级。";
        private worker_progress? latest_progress;
        private long progress_sequence;
        private int progress_issue_count;
        private double worker_started_at;
        private double extraction_seconds;
        private bool progress_unavailable;
        private bool running;
        private bool shutting_down;

        // The public inspection constructor never triggers UAC merely because a verification host calls Show().
        public upgrade_form(bool auto_start) : this(auto_start, upgrade_program.current_user_sid(), false)
        {
        }

        internal upgrade_form(bool auto_start, string initiating_user_sid, bool elevate_on_show)
        {
            target_user_sid = upgrade_program.validate_user_sid(initiating_user_sid);
            using (var identity = WindowsIdentity.GetCurrent()) { administrator_available = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator); }
            Text = "Windows 11 官方最新版 · 专业工作站版";
            ClientSize = new Size(920, 850);
            MinimumSize = new Size(800, 740);
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Microsoft YaHei UI", 10);
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 14, Padding = new Padding(22, 16, 22, 14) };
            foreach (float height in new float[] { 48, 26, 105, 36, 38, 40, 48, 52, 16, 56, 24, 36 })
            {
                layout.RowStyles.Add(new RowStyle(SizeType.Absolute, height));
            }
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            heading_label = new Label { Text = "Windows 11 官方最新版", Dock = DockStyle.Fill, Font = new Font(Font.FontFamily, 22, FontStyle.Bold), AutoEllipsis = true };
            target_label = new Label { Text = "专业工作站版 · 自动匹配系统语言 · Intel / AMD x64", Dock = DockStyle.Fill, AutoEllipsis = true };
            layout.Controls.Add(heading_label, 0, 0);
            layout.Controls.Add(target_label, 0, 1);
            layout.Controls.Add(new Label
            {
                Text = "保留文件、应用和现有账户；按硬件检查并调整设置。\n工作站版需要有效授权，程序不提供或绕过 Windows 激活。\n点击升级即同意 Windows 许可条款和自动重启。请先保存工作、备份重要文件并保持通电。\n以运行时微软官方目录和映像验证结果确认目标版本；硬件政策绕过不代表微软正式支持。",
                Dock = DockStyle.Fill
            }, 0, 2);
            source_mode = new ComboBox { Name = "media_source", DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill, Enabled = administrator_available };
            source_mode.Items.AddRange(new object[] { "自动获取微软官方最新版（默认）", "使用微软官网下载页面提供的 ISO 链接", "使用已下载的本地 ISO" });
            source_mode.SelectedIndex = 0;
            layout.Controls.Add(source_mode, 0, 3);
            var source_row = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Margin = new Padding(0) };
            source_row.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            source_row.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 108));
            source_value = new TextBox { Name = "media_source_value", Dock = DockStyle.Fill, Enabled = false, MaxLength = 16384 };
            browse_button = new Button { Text = "选择 ISO…", Dock = DockStyle.Fill, Enabled = false };
            source_row.Controls.Add(source_value, 0, 0);
            source_row.Controls.Add(browse_button, 1, 0);
            layout.Controls.Add(source_row, 0, 4);
            layout.Controls.Add(new Label { Text = "自动解析受阻时，可打开微软官方下载页，选择链接或本地 ISO 后重试。\n所有来源都须通过官方哈希、签名、版本、工作站版及语言验证。", Dock = DockStyle.Fill }, 0, 5);
            start_button = new Button { Name = "start_upgrade", Text = administrator_available ? "一键升级" : "授权管理员权限", Dock = DockStyle.Fill };
            layout.Controls.Add(start_button, 0, 6);
            status_label = new Label { Name = "upgrade_status", Text = administrator_available ? "准备就绪" : "需要管理员授权后选择来源并开始。", Dock = DockStyle.Fill, AutoEllipsis = true };
            layout.Controls.Add(status_label, 0, 7);
            progress_bar = new ProgressBar { Dock = DockStyle.Fill, Style = ProgressBarStyle.Marquee, Visible = false };
            layout.Controls.Add(progress_bar, 0, 8);
            measurement_label = new Label { Name = "stage_measurement", Text = "按阶段显示实测进度；尚无可计算数据。", Dock = DockStyle.Fill, AutoEllipsis = true };
            elapsed_label = new Label { Text = "总用时 0 秒", Dock = DockStyle.Fill };
            progress_notice = new Label { Dock = DockStyle.Fill, AutoEllipsis = true };
            layout.Controls.Add(measurement_label, 0, 9);
            layout.Controls.Add(elapsed_label, 0, 10);
            layout.Controls.Add(progress_notice, 0, 11);
            stage_history = new ListView { Name = "stage_history", Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, GridLines = false, HideSelection = false };
            stage_history.Columns.Add("阶段 / 操作", 470);
            stage_history.Columns.Add("状态", 130);
            stage_history.Columns.Add("用时", 190);
            layout.Controls.Add(stage_history, 0, 12);
            var footer = new FlowLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(0, 6, 0, 0) };
            var diagnosis = new Button { Name = "show_diagnostics", Text = "查看 / 复制诊断", AutoSize = true };
            diagnosis.Click += async (_, __) =>
            {
                diagnosis.Enabled = false;
                try { await show_diagnostics("运行诊断", "信息", diagnostic_context); }
                finally { if (!diagnosis.IsDisposed) { diagnosis.Enabled = true; } }
            };
            var official = new Button { Text = "微软官方下载页", AutoSize = true };
            official.Click += async (_, __) =>
            {
                try { diagnostic_window.open_official_page(); }
                catch (Exception error)
                {
                    string location = launcher_diagnostics.record_failure(error, "open_official_page", active_directory);
                    await show_diagnostics("无法打开官方下载页", "警告", error + "\n" + location);
                }
            };
            var theme = new Button { Name = "toggle_theme", Text = "切换明暗", AutoSize = true };
            theme.Click += (_, __) => { ui_palette.dark = !ui_palette.dark; ui_palette.apply(this); };
            footer.Controls.AddRange(new Control[] { diagnosis, official, theme });
            layout.Controls.Add(footer, 0, 13);
            Controls.Add(layout);
            source_mode.SelectedIndexChanged += (_, __) => { source_value.Clear(); update_source_controls(); };
            browse_button.Click += async (_, __) =>
            {
                try
                {
                    using (var dialog = new OpenFileDialog { Title = "选择微软官方 ISO", Filter = "Windows ISO (*.iso)|*.iso", CheckFileExists = true, Multiselect = false })
                    {
                        if (dialog.ShowDialog(this) == DialogResult.OK) { source_value.Text = dialog.FileName; }
                    }
                }
                catch (Exception error)
                {
                    string location = launcher_diagnostics.record_failure(error, "select_local_iso", active_directory);
                    await show_diagnostics("无法选择本地 ISO", "警告", error + "\n" + location);
                }
            };
            start_button.Click += async (_, __) => await start_upgrade();
            progress_timer = new System.Windows.Forms.Timer { Interval = 250 };
            progress_timer.Tick += (_, __) => refresh_progress();
            FormClosing += (_, e) =>
            {
                if (should_block_close(running, e.CloseReason))
                {
                    e.Cancel = true;
                    status_label.Text = "升级正在进行，请保持通电，等待安装程序完成当前阶段。";
                }
            };
            FormClosed += (_, __) => { shutting_down = true; progress_timer.Stop(); };
            Shown += async (_, __) =>
            {
                if (elevate_on_show && !administrator_available) { await request_elevation(auto_start); }
                else if (auto_start) { await start_upgrade(); }
            };
            ui_palette.apply(this);
        }

        internal static bool should_block_close(bool is_running, CloseReason reason) => is_running && reason != CloseReason.WindowsShutDown;

        protected override void Dispose(bool disposing)
        {
            if (disposing) { progress_timer.Dispose(); }
            base.Dispose(disposing);
        }

        private void update_source_controls()
        {
            source_mode.Enabled = administrator_available && !running;
            source_value.Enabled = source_mode.Enabled && source_mode.SelectedIndex != 0;
            browse_button.Enabled = source_mode.Enabled && source_mode.SelectedIndex == 2;
        }

        private async Task request_elevation(bool auto_start)
        {
            start_button.Enabled = false;
            try
            {
                string arguments = (auto_start ? "--start " : "") + "--user-sid " + target_user_sid;
                using (var elevated = Process.Start(new ProcessStartInfo(Application.ExecutablePath, arguments) { UseShellExecute = true, Verb = "runas" }))
                {
                    if (elevated == null) { throw new InvalidOperationException("管理员进程未能启动。"); }
                }
                Close();
            }
            catch (Win32Exception error) when (error.NativeErrorCode == 1223)
            {
                status_label.Text = "已取消管理员授权；系统未修改，可点击授权按钮重试。";
                string diagnostic = launcher_diagnostics.record_failure(error, "administrator_elevation_cancelled", active_directory);
                await show_diagnostics("管理员授权已取消", "信息", status_label.Text + "\n" + error + "\n" + diagnostic);
            }
            catch (Exception error)
            {
                status_label.Text = "无法取得管理员权限。";
                string diagnostic = launcher_diagnostics.record_failure(error, "administrator_elevation", active_directory);
                await show_diagnostics("无法启动管理员界面", "错误", error + "\n" + diagnostic);
            }
            finally
            {
                if (!IsDisposed && !Disposing) { start_button.Enabled = true; }
            }
        }

        private async Task show_diagnostics(string title, string severity, string detail)
        {
            diagnostic_context = detail;
            if (!shutting_down && !IsDisposed && !Disposing)
            {
                await diagnostic_window.show_async(this, title, severity, detail, active_directory);
            }
        }

        private void refresh_progress()
        {
            if (!running || shutting_down || IsDisposed || Disposing) { return; }
            elapsed_label.Text = "总用时 " + worker_progress.format_duration(elapsed.Elapsed.TotalSeconds);
            try
            {
                var snapshot = worker_progress.read(active_directory, progress_sequence) ?? (progress_unavailable ? latest_progress : null);
                progress_unavailable = false;
                if (snapshot != null)
                {
                    latest_progress = snapshot;
                    progress_sequence = snapshot.sequence;
                    last_progress_error = "";
                    current_stage = snapshot.stage;
                    status_label.Text = diagnostic_sanitizer.sanitize(snapshot.message) + "\n阶段：" + worker_progress.stage_label(snapshot.stage) +
                        (string.IsNullOrEmpty(snapshot.activity) ? "" : " / " + worker_progress.stage_label(snapshot.activity!));
                    measurement_label.Text = snapshot.measurement_text();
                    if (snapshot.measured_percent.HasValue)
                    {
                        progress_bar.Style = ProgressBarStyle.Continuous;
                        progress_bar.Value = (int)Math.Floor(snapshot.measured_percent.Value);
                    }
                    else { progress_bar.Style = ProgressBarStyle.Marquee; }
                    if (!string.IsNullOrEmpty(snapshot.target?.release))
                    {
                        heading_label.Text = "Windows 11 " + diagnostic_sanitizer.sanitize(snapshot.target!.release!);
                        target_label.Text = "专业工作站版 · " + snapshot.target.culture +
                            (string.IsNullOrEmpty(snapshot.target.version) ? " · 映像版本待验证" : " · " + snapshot.target.version);
                        Text = heading_label.Text + " · 专业工作站版";
                    }
                    render_history(snapshot);
                }
                if (latest_progress != null)
                {
                    double age = Math.Max(0, (DateTimeOffset.UtcNow - worker_progress.parse_time(latest_progress.updated_utc)).TotalSeconds);
                    progress_notice.Text = age >= 10
                        ? "等待新的阶段数据（最近更新 " + worker_progress.format_duration(age) + "前）；工作进程尚未退出。"
                        : "显示当前阶段实测值；安装后的重启过程由 Windows 接管。";
                    update_history_durations();
                }
            }
            catch (FileNotFoundException error)
            {
                show_progress_fallback();
                if (elapsed.Elapsed.TotalSeconds - worker_started_at >= 15) { record_progress_failure(error); }
            }
            catch (Exception error)
            {
                show_progress_fallback();
                record_progress_failure(error);
            }
        }

        private void show_progress_fallback()
        {
            progress_unavailable = true;
            string message = Volatile.Read(ref progress_message);
            if (!string.IsNullOrEmpty(message)) { status_label.Text = diagnostic_sanitizer.sanitize(message); }
            progress_bar.Style = ProgressBarStyle.Marquee;
            measurement_label.Text = "结构化进度暂不可用，无法确认当前百分比、速度或剩余时间。";
            progress_notice.Text = "正在等待可验证的阶段数据；文本输出仅供参考，最终状态以结果记录为准。";
        }

        private void record_progress_failure(Exception error)
        {
            string identity = error.GetType().FullName + ":" + error.Message;
            if (identity == last_progress_error) { return; }
            last_progress_error = identity;
            progress_issue_count++;
            launcher_diagnostics.record_failure(error, "read_progress", active_directory);
        }

        private void render_history(worker_progress snapshot)
        {
            stage_history.BeginUpdate();
            try
            {
                stage_history.Items.Clear();
                stage_history.Items.Add(new ListViewItem(new[] { worker_progress.stage_label("extract_resources"), "完成", worker_progress.format_duration(extraction_seconds) }));
                foreach (var step in snapshot.steps ?? Array.Empty<progress_step>())
                {
                    string state = step.status == "succeeded" ? "完成" : step.status == "running" ? "进行中" : step.status == "failed" ? "失败" : step.status;
                    var item = new ListViewItem(new[] { worker_progress.stage_label(step.operation), state, "" }) { Tag = step };
                    stage_history.Items.Add(item);
                }
                update_history_durations();
                if (stage_history.Items.Count > 0) { stage_history.Items[stage_history.Items.Count - 1].EnsureVisible(); }
            }
            finally { stage_history.EndUpdate(); }
        }

        private void update_history_durations()
        {
            foreach (ListViewItem item in stage_history.Items)
            {
                if (item.Tag is progress_step step)
                {
                    var end = string.IsNullOrEmpty(step.ended_utc) ? DateTimeOffset.UtcNow : worker_progress.parse_time(step.ended_utc!);
                    item.SubItems[2].Text = worker_progress.format_duration(Math.Max(0, (end - worker_progress.parse_time(step.started_utc)).TotalSeconds));
                }
            }
        }

        private async Task extract_resources(string directory)
        {
            string[] names = { "upgrade_worker.ps1", "upgrade_diagnostics.ps1", "hardware_policy.ps1", "system_settings.ps1", "media_inspection.ps1", "media_source.ps1", "post_upgrade.ps1", "languages.csv", "optimizations.csv", "error_codes.csv", "Fido.ps1" };
            long total = 0;
            foreach (string name in names)
            {
                using (var resource = Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? throw new IOException("Missing embedded resource: " + name))
                {
                    total = checked(total + resource.Length);
                }
            }
            long copied = 0;
            var buffer = new byte[64 * 1024];
            var clock = Stopwatch.StartNew();
            progress_bar.Style = ProgressBarStyle.Continuous;
            for (int index = 0; index < names.Length; index++)
            {
                using (var source = Assembly.GetExecutingAssembly().GetManifestResourceStream(names[index]) ?? throw new IOException("Missing embedded resource: " + names[index]))
                using (var target = new FileStream(Path.Combine(directory, names[index]), FileMode.CreateNew, FileAccess.Write, FileShare.None, buffer.Length, true))
                {
                    int count;
                    while ((count = await source.ReadAsync(buffer, 0, buffer.Length)) != 0)
                    {
                        await target.WriteAsync(buffer, 0, count);
                        copied += count;
                        if (!shutting_down && !IsDisposed && !Disposing)
                        {
                            progress_bar.Value = total == 0 ? 0 : (int)(100.0 * copied / total);
                            measurement_label.Text = "准备文件 " + (index + 1) + "/" + names.Length + " · " +
                                (total == 0 ? "" : (100.0 * copied / total).ToString("0.00", CultureInfo.InvariantCulture) + "% · ") +
                                copied.ToString("N0", CultureInfo.InvariantCulture) + " / " + total.ToString("N0", CultureInfo.InvariantCulture) + " 字节";
                            if (copied > 0 && clock.Elapsed.TotalSeconds > 0)
                            {
                                double rate = copied / clock.Elapsed.TotalSeconds;
                                measurement_label.Text += "\n当前阶段平均速度 " + worker_progress.format_bytes(rate) + "/秒 · 预计剩余 " + worker_progress.format_duration((total - copied) / rate);
                            }
                            status_label.Text = "正在准备升级组件：" + names[index];
                        }
                    }
                    await target.FlushAsync();
                }
                await Task.Yield();
            }
            extraction_seconds = clock.Elapsed.TotalSeconds;
        }

        private async Task start_upgrade()
        {
            if (running) { status_label.Text = "已有升级任务正在运行。"; return; }
            if (!administrator_available) { await request_elevation(false); return; }
            running = true;
            start_button.Enabled = false;
            update_source_controls();
            progress_bar.Visible = true;
            progress_bar.Style = ProgressBarStyle.Marquee;
            elapsed.Restart();
            progress_sequence = 0;
            progress_issue_count = 0;
            active_directory = "";
            upgrade_program.run_directory = "";
            current_stage = "launcher_lock";
            diagnostic_context = "正在创建本次升级任务。";
            latest_progress = null;
            progress_unavailable = false;
            last_progress_error = "";
            progress_message = "";
            stage_history.Items.Clear();
            heading_label.Text = "Windows 11 官方最新版";
            target_label.Text = "专业工作站版 · 正在解析和验证目标";
            Text = "Windows 11 官方最新版 · 专业工作站版";
            string work_path = "";
            string stage = "launcher_lock";
            Mutex? mutex = null;
            bool acquired = false;
            bool completed = false;
            var capture_errors = new List<Exception>();
            var cleanup_errors = new List<Exception>();
            try
            {
                mutex = new Mutex(false, @"Global\onestep_upgrade_launcher");
                bool abandoned = false;
                try { acquired = mutex.WaitOne(0); }
                catch (AbandonedMutexException) { acquired = true; abandoned = true; }
                if (!acquired)
                {
                    status_label.Text = "已有升级界面正在运行。请查看该任务的进度。";
                    await show_diagnostics("已有升级任务", "信息", status_label.Text);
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
                work_path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "onestep_upgrade_" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(work_path, security);
                active_directory = work_path;
                upgrade_program.run_directory = work_path;
                if (abandoned)
                {
                    File.WriteAllText(Path.Combine(work_path, "launcher_recovery.txt"),
                        "utc=" + DateTime.UtcNow.ToString("o") + "\nPrevious launcher abandoned its lock. Worker preflight must determine current Setup state.\n", new UTF8Encoding(false));
                    status_label.Text = "检测到上次界面异常退出，正在重新检查系统安装状态。";
                }
                stage = "media_input";
                string? input_path = source_mode.SelectedIndex == 0 ? null : media_input.write(work_path,
                    source_mode.SelectedIndex == 1 ? "official_url" : "local_iso", source_value.Text);
                stage = "extract_resources";
                await extract_resources(work_path);
                stage = "worker_launch";
                string arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + diagnostic_window.quote(Path.Combine(work_path, "upgrade_worker.ps1")) +
                    " -RunDirectory " + diagnostic_window.quote(work_path) + " -TargetUserSid " + diagnostic_window.quote(target_user_sid) +
                    (input_path == null ? "" : " -MediaInputFile " + diagnostic_window.quote(input_path));
                var info = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe"), arguments)
                {
                    UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
                };
                using (var process = new Process { StartInfo = info })
                {
                    File.WriteAllText(Path.Combine(work_path, "launcher_state.txt"), "utc=" + DateTime.UtcNow.ToString("o") +
                        "\nrun_id=" + Path.GetFileName(work_path) + "\ntarget_user_sid=" + target_user_sid + "\noperation=upgrade\nstate=starting_worker\n", new UTF8Encoding(false));
                    if (!process.Start()) { throw new InvalidOperationException("升级工作进程未能启动。"); }
                    var stdout = launcher_diagnostics.capture_stream(process.StandardOutput, Path.Combine(work_path, "worker_stdout.txt"),
                        work_path, message => Volatile.Write(ref progress_message, message));
                    var stderr = launcher_diagnostics.capture_stream(process.StandardError, Path.Combine(work_path, "worker_stderr.txt"), work_path, null);
                    worker_started_at = elapsed.Elapsed.TotalSeconds;
                    progress_timer.Start();
                    stage = "worker_running";
                    current_stage = stage;
                    try { File.AppendAllText(Path.Combine(work_path, "launcher_state.txt"), "worker_pid=" + process.Id + "\nstate=worker_running\n", new UTF8Encoding(false)); }
                    catch (Exception state_error) { capture_errors.Add(new IOException("Worker launch state could not be persisted.", state_error)); }
                    await Task.WhenAll(Task.Run(() => process.WaitForExit()), stdout, stderr);
                    refresh_progress();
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
                    catch (Exception state_error) { capture_errors.Add(new IOException("Worker exit state could not be persisted; exit_code=" + process.ExitCode, state_error)); }
                    stage = "worker_result";
                    var result = worker_result.read(work_path, process.ExitCode);
                    completed = true;
                    foreach (var error in capture_errors) { launcher_diagnostics.record_failure(error, "launcher_evidence", work_path); }
                    if (!shutting_down && !IsDisposed && !Disposing)
                    {
                        int attention = result.attention_count + capture_errors.Count + progress_issue_count;
                        status_label.Text = result.status == "already_current" ? result.message
                            : result.status == "restart_required" ? "安装已交接，需要重新启动；尚未确认升级完成。"
                            : "安装已交接，请等待 Windows 完成升级及重启。";
                        diagnostic_context = status_label.Text + "\n" + result.message + "\n阶段：" + result.stage + "\n诊断位置：" + work_path;
                        if (attention > 0)
                        {
                            status_label.Text += "\n有 " + attention + " 项清理或诊断问题，请查看记录。";
                            await show_diagnostics("升级需要关注", "警告", diagnostic_context + "\n清理/诊断问题：" + attention);
                        }
                    }
                }
            }
            catch (Exception error)
            {
                if (!IsDisposed && !Disposing) { progress_timer.Stop(); }
                string diagnostic = launcher_diagnostics.record_failure(error, stage, work_path);
                foreach (var capture_error in capture_errors) { diagnostic += "\n" + launcher_diagnostics.record_failure(capture_error, "launcher_evidence", work_path); }
                if (!shutting_down && !IsDisposed && !Disposing)
                {
                    status_label.Text = "升级未完成，请查看可复制的错误详情。";
                    await show_diagnostics("升级未完成", "错误", "阶段：" + stage + " / " + current_stage + "\n" + error + "\n" + diagnostic +
                        "\n若自动来源解析受阻：打开微软官方下载页，改选官方链接或本地 ISO 后重试。验证要求保持有效。");
                }
            }
            finally
            {
                if (acquired && mutex != null)
                {
                    try { mutex.ReleaseMutex(); }
                    catch (Exception error) { cleanup_errors.Add(new InvalidOperationException("Launcher mutex release failed.", error)); }
                }
                if (mutex != null)
                {
                    try { mutex.Dispose(); }
                    catch (Exception error) { cleanup_errors.Add(new InvalidOperationException("Launcher mutex disposal failed.", error)); }
                }
                foreach (var error in cleanup_errors) { launcher_diagnostics.record_failure(error, "launcher_lock_cleanup", work_path); }
                running = false;
                elapsed.Stop();
                if (!IsDisposed && !Disposing)
                {
                    progress_timer.Stop();
                    progress_bar.Visible = false;
                    elapsed_label.Text = "总用时 " + worker_progress.format_duration(elapsed.Elapsed.TotalSeconds);
                    start_button.Enabled = !completed;
                    update_source_controls();
                    if (cleanup_errors.Count > 0)
                    {
                        await show_diagnostics("诊断需要关注", "警告", diagnostic_context + "\n" + new AggregateException("Launcher cleanup failed.", cleanup_errors));
                    }
                }
            }
        }
    }
}
