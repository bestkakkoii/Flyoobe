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
                string finish_run = "";
                for (int index = 0; index < args.Length; index++)
                {
                    if (args[index] == "--finish" && index + 1 < args.Length)
                    {
                        finish_run = validate_run_id(args[++index]);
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
                Application.Run(new main_window(user_sid, finish_run, false));
            }
            catch (Exception error)
            {
                var diagnostic = launcher_diagnostics.record_failure(error, "launcher_startup_or_ui", run_directory);
                diagnostic_window.show_startup("The window stopped", "The state of the upgrade is not confirmed.\n" + diagnostic,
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

        internal static string validate_run_id(string value)
        {
            if (!Regex.IsMatch(value, @"\Aonestep_upgrade_[a-f0-9]{32}\z", RegexOptions.CultureInvariant)) { throw new ArgumentException("Invalid run identifier.", nameof(value)); }
            return value;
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
    internal sealed class worker_detail
    {
        [DataMember(Name = "programs")] public string[]? programs { get; set; }
    }

    // What assistant.ps1 reports; each job fills only its own fields.
    [DataContract]
    internal sealed class assistant_data
    {
        [DataMember(Name = "windows_11")] public bool windows_11 { get; set; }
        [DataMember(Name = "edition")] public string? edition { get; set; }
        [DataMember(Name = "base_culture")] public string? base_culture { get; set; }
        [DataMember(Name = "activated")] public bool? activated { get; set; }
        [DataMember(Name = "encrypted")] public bool? encrypted { get; set; }
        [DataMember(Name = "support")] public string? support { get; set; }
        [DataMember(Name = "blockers")] public string[]? blockers { get; set; }
        [DataMember(Name = "optimizations")] public optimization_state[]? optimizations { get; set; }
        [DataMember(Name = "can_restore")] public bool can_restore { get; set; }
        [DataMember(Name = "outcome")] public string? outcome { get; set; }
        [DataMember(Name = "release")] public string? release { get; set; }
        [DataMember(Name = "display_culture")] public string? display_culture { get; set; }
        [DataMember(Name = "language_added")] public bool language_added { get; set; }
        [DataMember(Name = "way_back_days")] public int? way_back_days { get; set; }
    }

    [DataContract]
    internal sealed class optimization_state
    {
        [DataMember(Name = "id", IsRequired = true)] public string id { get; set; } = "";
        [DataMember(Name = "state", IsRequired = true)] public string state { get; set; } = "";
    }

    // A stop the scripts explained with a registered code.
    internal sealed class coded_failure : InvalidOperationException
    {
        internal readonly string code;
        internal readonly string[] programs;
        internal coded_failure(string code, string[] programs, string message) : base(message) { this.code = code; this.programs = programs; }

        internal static coded_failure? find(Exception? error)
        {
            for (; error != null; error = error.InnerException) { if (error is coded_failure coded) { return coded; } }
            return null;
        }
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
        [DataMember(Name = "ok")] public bool? ok { get; set; }
        [DataMember(Name = "code")] public string? code { get; set; }
        [DataMember(Name = "detail")] public worker_detail? detail { get; set; }
        [DataMember(Name = "data")] public assistant_data? data { get; set; }
        [DataMember(Name = "steps")] public progress_step[]? steps { get; set; }
        [DataMember(Name = "primary_error")] public worker_error? primary_error { get; set; }
        [DataMember(Name = "cleanup_errors")] public worker_error[]? cleanup_errors { get; set; }
        [DataMember(Name = "diagnostic_errors")] public worker_error[]? diagnostic_errors { get; set; }

        internal int attention_count => (cleanup_errors?.Length ?? 0) + (diagnostic_errors?.Length ?? 0);

        // True when an earlier run compared the image with Microsoft's hash and it matched.
        internal static bool verified_image(string directory)
        {
            using (var stream = new FileStream(Path.Combine(directory, "result.json"), FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                var result = new DataContractJsonSerializer(typeof(worker_result), new DataContractJsonSerializerSettings { MaxItemsInObjectGraph = 262144 }).ReadObject(stream) as worker_result;
                return Array.Exists(result?.steps ?? Array.Empty<progress_step>(), x => x.operation == "verify_hash" && x.status == "succeeded");
            }
        }

        internal static worker_result read(string directory, int exit_code) => read(directory, exit_code, "result.json", "upgrade",
            new[] { "setup_handoff", "restart_required", "already_current" });

        internal static worker_result read(string directory, int exit_code, string file, string operation, string[] good_states)
        {
            string result_path = Path.Combine(directory, file);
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
                        !string.Equals(result.operation, operation, StringComparison.Ordinal) ||
                        string.IsNullOrWhiteSpace(result.stage) || string.IsNullOrWhiteSpace(result.message))
                    {
                        throw new InvalidDataException("升级结果的版本、运行标识或操作信息不匹配。");
                    }
                    if (result.status == "failed")
                    {
                        string cause = result.primary_error?.message ?? result.message;
                        throw new coded_failure(result.code ?? "upgrade.internal.unexpected", result.detail?.programs ?? Array.Empty<string>(),
                            "升级阶段：" + result.stage + "\n原因：" + cause + "\n工作进程退出码：" + exit_code + "；清理/诊断问题：" + result.attention_count);
                    }
                    if (exit_code != 0 || Array.IndexOf(good_states, result.status) < 0 ||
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

    internal sealed class diagnostic_window : Form
    {
        private readonly diagnostic_report report;
        private readonly Label notice;
        private readonly RichTextBox details;
        private readonly Button copy_button;

        internal diagnostic_window(diagnostic_report report)
        {
            this.report = report;
            Text = ui_text.get("details.title");
            float scale = DeviceDpi / 96f;
            ClientSize = new Size((int)(760 * scale), (int)(520 * scale));
            MinimumSize = new Size((int)(520 * scale), (int)(360 * scale));
            StartPosition = FormStartPosition.CenterParent;
            Font = ui_text.font(10);
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding((int)(18 * scale)) };
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            notice = new Label { AutoSize = true, MaximumSize = new Size((int)(720 * scale), 0), Margin = new Padding(0, 0, 0, (int)(10 * scale)) };
            notice.Text = ui_text.get("details.notice") + (report.complete ? "" : " " + ui_text.get("details.incomplete"));
            layout.Controls.Add(notice, 0, 0);
            details = new RichTextBox { Name = "diagnostic_details", Dock = DockStyle.Fill, ReadOnly = true, DetectUrls = false, BorderStyle = BorderStyle.None,
                WordWrap = false, ScrollBars = RichTextBoxScrollBars.Both, Font = new Font("Consolas", 10), Text = report.preview, AccessibleName = Text };
            layout.Controls.Add(details, 0, 1);
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, Margin = new Padding(0, (int)(12 * scale), 0, 0) };
            copy_button = ui_palette.button("copy_diagnosis", ui_text.get("details.copy"), scale);
            copy_button.Enabled = report.clipboard_text != null;
            copy_button.Click += (_, __) => execute_action("clipboard_copy", () => Clipboard.SetText(report.clipboard_text ?? throw new InvalidOperationException("Full diagnosis exceeds the clipboard limit.")));
            var full = ui_palette.button("open_diagnosis", ui_text.get("details.open"), scale);
            full.Enabled = !string.IsNullOrEmpty(report.path);
            full.Click += (_, __) => execute_action("open_diagnostic_export", () => launch(new ProcessStartInfo("notepad.exe", quote(report.path)) { UseShellExecute = true }));
            var folder = ui_palette.button("open_logs", ui_text.get("details.folder"), scale);
            folder.Enabled = !string.IsNullOrEmpty(report.log_directory);
            folder.Click += (_, __) => execute_action("open_logs", () => launch(new ProcessStartInfo("explorer.exe", quote(report.log_directory)) { UseShellExecute = true }));
            var close = ui_palette.button("close_details", ui_text.get("button.close"), scale);
            close.DialogResult = DialogResult.OK;
            actions.Controls.AddRange(new Control[] { copy_button, full, folder, close });
            layout.Controls.Add(actions, 0, 2);
            Controls.Add(layout);
            CancelButton = close;
            ui_palette.apply(this);
        }

        private void execute_action(string stage, Action action)
        {
            try { action(); notice.Text = ui_text.get("details.copied"); }
            catch (Exception error)
            {
                string location = launcher_diagnostics.record_failure(error, stage, report.log_directory);
                string failure = diagnostic_sanitizer.sanitize("\n\n" + stage + " failed:\n" + error + "\n" + location);
                notice.Text = ui_text.get("details.failed", diagnostic_sanitizer.sanitize(error.Message));
                try { report.append_issue(failure); }
                catch (Exception append_error)
                {
                    string fallback = launcher_diagnostics.record_failure(append_error, "append_diagnostic_export", report.log_directory);
                    string export_failure = diagnostic_sanitizer.sanitize("\nExport update failed:\n" + append_error + "\n" + fallback);
                    failure += export_failure;
                    report.append_to_copy(export_failure);
                    report.complete = false;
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

        internal static async Task show_async(Form owner, string title, string detail, string run_directory)
        {
            var report = await Task.Run(() => diagnostic_report.create(run_directory, title, detail));
            if (owner.IsDisposed || owner.Disposing) { return; }
            using (var window = new diagnostic_window(report)) { window.ShowDialog(owner); }
        }

        internal static void show_startup(string title, string detail, Exception error, string run_directory)
        {
            try
            {
                using (var window = new diagnostic_window(diagnostic_report.create(run_directory, title, detail + "\n" + error)))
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
}
