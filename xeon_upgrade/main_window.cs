using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace onestep_upgrade
{
    // One page at a time: start, confirm, changes, working, message. The scripts do the work.
    internal sealed class main_window : Form
    {
        private const string official_page = "https://www.microsoft.com/software-download/windows11";
        private const string iso_name = "windows11_official_x64.iso";
        private static readonly string[] scripts = { "assistant.ps1", "continuation.ps1", "upgrade_worker.ps1", "upgrade_diagnostics.ps1", "hardware_policy.ps1", "system_settings.ps1",
            "media_inspection.ps1", "media_source.ps1", "post_upgrade.ps1", "languages.csv", "optimizations.csv", "error_codes.csv", "Fido.ps1" };

        private readonly string user_sid;
        private readonly string finish_run;
        private readonly bool inspection;
        private readonly bool administrator;
        private readonly float scale;
        private readonly TableLayoutPanel page;
        private readonly System.Windows.Forms.Timer progress_timer = new System.Windows.Forms.Timer { Interval = 500 };
        private readonly List<Dictionary<string, string>> languages = embedded_table.read("languages.csv");
        private readonly List<Dictionary<string, string>> optimizations = embedded_table.read("optimizations.csv");

        private assistant_data computer = new assistant_data();
        private string session = "";
        private string last_run = "";
        private string detail = "";
        private bool running;
        private Label? status_label;
        private Label? remaining_label;
        private ProgressBar? progress_bar;
        private long progress_sequence;
        private string progress_error = "";

        // The choices survive page changes and a second try.
        private string display_culture = "";
        private bool optimize = true;
        private HashSet<string> chosen;
        private bool keep_edition;
        private bool more_open;
        private bool accepted;
        private string chosen_iso = "";

        // An inspection window shows pages for a check. It starts nothing and never takes the foreground.
        public main_window(string user_sid, string finish_run, bool inspection)
        {
            this.user_sid = upgrade_program.validate_user_sid(user_sid);
            this.finish_run = finish_run;
            this.inspection = inspection;
            using (var identity = WindowsIdentity.GetCurrent()) { administrator = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator); }
            chosen = new HashSet<string>(optimizations.Where(x => x["default"] == "1").Select(x => x["id"]));
            scale = DeviceDpi / 96f;
            Text = ui_text.get("app.name");
            Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location);
            Font = ui_text.font(11);
            AutoScaleMode = AutoScaleMode.None;
            ClientSize = new Size(px(680), px(640));
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = inspection ? FormStartPosition.Manual : FormStartPosition.CenterScreen;
            if (inspection) { Location = new Point(-20000, -20000); ShowInTaskbar = false; }
            page = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, AutoScroll = true, Padding = new Padding(px(32), px(26), px(32), px(20)) };
            Controls.Add(page);
            progress_timer.Tick += (_, __) => refresh_progress();
            FormClosing += (_, e) => e.Cancel = should_block_close(running, e.CloseReason);
            FormClosed += (_, __) => { progress_timer.Stop(); SetThreadExecutionState(0x80000000); remove_unused_session(); };
            Shown += async (_, __) => { if (!this.inspection) { await begin(); } };
            show_working(ui_text.get("work.check"), false);
        }

        protected override bool ShowWithoutActivation => inspection;
        protected override void Dispose(bool disposing) { if (disposing) { progress_timer.Dispose(); } base.Dispose(disposing); }
        internal static bool should_block_close(bool is_running, CloseReason reason) => is_running && reason != CloseReason.WindowsShutDown;
        private int px(int value) => (int)Math.Round(value * scale);

        // ---- page parts

        private void clear_page()
        {
            progress_timer.Stop();
            status_label = null; remaining_label = null; progress_bar = null;
            page.SuspendLayout();
            var old = page.Controls.Cast<Control>().ToArray();
            page.Controls.Clear();
            page.RowStyles.Clear();
            page.RowCount = 0;
            foreach (var control in old) { control.Dispose(); }
        }

        private void end_page(Control? focus = null)
        {
            // The links of the page sit at its bottom.
            add(new Panel { Height = 0, Dock = DockStyle.Fill, Margin = Padding.Empty }, new RowStyle(SizeType.Percent, 100));
            var details = link("show_details", ui_text.get("link.details"), async () => await diagnostic_window.show_async(this, Text, detail, last_run.Length > 0 ? last_run : session));
            add(details);
            ui_palette.apply(this);
            page.ResumeLayout(true);
            if (focus != null) { AcceptButton = focus as Button; if (focus.CanFocus) { focus.Focus(); } }
        }

        private T add<T>(T control, RowStyle? style = null) where T : Control
        {
            page.RowStyles.Add(style ?? new RowStyle(SizeType.AutoSize));
            page.Controls.Add(control, 0, page.RowCount++);
            return control;
        }

        private Label sentence(string text, bool muted = false, int space = 12) => new Label
        {
            Text = text, AutoSize = true, MaximumSize = new Size(px(600), 0), Margin = new Padding(0, 0, 0, px(space)), UseMnemonic = false, Tag = muted ? "muted" : null
        };

        private Label title(string text)
        {
            var label = sentence(text, false, 14);
            label.Name = "page_title";
            label.Font = ui_text.font(18, FontStyle.Bold);
            return label;
        }

        private Button action(string name, string text, bool primary, Func<Task> run)
        {
            var button = ui_palette.button(name, text, scale);
            if (primary) { button.Tag = "primary"; button.Font = ui_text.font(12, FontStyle.Bold); }
            button.Click += async (_, __) => await guarded(run);
            return button;
        }

        private LinkLabel link(string name, string text, Func<Task> run)
        {
            var label = new LinkLabel { Name = name, Text = text, AutoSize = true, MaximumSize = new Size(px(600), 0), Margin = new Padding(0, px(4), 0, px(6)), UseMnemonic = false };
            label.LinkClicked += async (_, __) => await guarded(run);
            return label;
        }

        private FlowLayoutPanel row(params Control[] controls)
        {
            var panel = new FlowLayoutPanel { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true, Margin = new Padding(0, px(8), 0, px(8)) };
            panel.Controls.AddRange(controls);
            return panel;
        }

        private async Task guarded(Func<Task> run)
        {
            try { await run(); }
            catch (Exception error) { show_failure(error); }
        }

        private static Task done(Action run) { run(); return Task.CompletedTask; }

        // ---- pages

        private void show_working(string text, bool upgrade)
        {
            clear_page();
            add(title(upgrade ? ui_text.get("app.title") : ui_text.get("app.name")));
            status_label = add(sentence(text));
            status_label.Name = "upgrade_status";
            progress_bar = add(new ProgressBar { Name = "progress", Width = px(600), Height = px(14), Style = ProgressBarStyle.Marquee, Margin = new Padding(0, px(6), 0, px(10)), AccessibleName = text });
            remaining_label = add(sentence("", true));
            if (upgrade) { add(sentence(ui_text.get("work.keep_on"))); }
            end_page();
        }

        private void show_start()
        {
            clear_page();
            add(title(ui_text.get("app.title")));
            add(sentence(ui_text.get("start.intro")));
            add(sentence(ui_text.get("start.backup")));
            add(sentence(ui_text.get("start.language"), false, 4));
            var box = new ComboBox { Name = "language", DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Top, FlatStyle = FlatStyle.Flat, DrawMode = DrawMode.OwnerDrawFixed, ItemHeight = px(26), MaxDropDownItems = 14, AccessibleName = ui_text.get("start.language") };
            box.DrawItem += draw_language;
            // A flat list has no edge of its own; the frame gives it one in both themes.
            var frame = add(new Panel { Name = "language_frame", Tag = "frame", Width = px(320), Height = box.PreferredHeight + 2, Padding = new Padding(1), Margin = new Padding(0, 0, 0, px(12)) });
            frame.Controls.Add(box);
            frame.Height = box.Height + 2;
            foreach (var item in languages) { box.Items.Add(item["own_name"]); }
            if (display_culture.Length == 0) { display_culture = present_language(CultureInfo.CurrentUICulture.Name, computer.base_culture ?? "", languages); }
            box.SelectedIndex = languages.FindIndex(x => x["culture"] == display_culture);
            box.SelectedIndexChanged += (_, __) => display_culture = languages[box.SelectedIndex]["culture"];
            var choice = new CheckBox { Name = "optimize", Text = ui_text.get("start.optimize"), Checked = optimize, AutoSize = true, Margin = new Padding(0, px(2), px(12), 0), UseMnemonic = false };
            choice.CheckedChanged += (_, __) => optimize = choice.Checked;
            add(row(choice, link("show_optimizations", ui_text.get("start.optimize_list"), () => done(() => show_optimizations(false)))));
            var start = add(action("start_upgrade", ui_text.get("button.upgrade"), true, confirm_or_start));
            start.MinimumSize = new Size(px(320), px(50));
            start.Margin = new Padding(0, px(6), 0, px(12));
            add(sentence(ui_text.get("start.terms"), true));
            if (more_open)
            {
                var keep = add(new CheckBox { Name = "keep_edition", Text = ui_text.get("start.keep_edition", edition_name(computer.edition ?? "")), Checked = keep_edition, AutoSize = true, MaximumSize = new Size(px(600), 0), Margin = new Padding(0, 0, 0, px(6)), UseMnemonic = false });
                keep.CheckedChanged += (_, __) => keep_edition = keep.Checked;
                add(link("choose_iso", chosen_iso.Length == 0 ? ui_text.get("start.use_file") : ui_text.get("start.file_chosen", Path.GetFileName(chosen_iso)), () => done(() => { if (choose_iso()) { show_start(); } })));
            }
            else { add(link("more_choices", ui_text.get("start.more"), () => done(() => { more_open = true; show_start(); }))); }
            end_page(start);
        }

        private static void draw_language(object sender, DrawItemEventArgs e)
        {
            if (e.Index < 0) { return; }
            var box = (ComboBox)sender;
            bool selected = (e.State & DrawItemState.Selected) != 0 && (e.State & DrawItemState.ComboBoxEdit) == 0;
            bool contrast = SystemInformation.HighContrast;
            Color back = selected ? (contrast ? SystemColors.Highlight : ui_palette.accent) : box.BackColor;
            Color fore = selected ? (contrast ? SystemColors.HighlightText : ui_palette.on_accent) : box.ForeColor;
            using (var brush = new SolidBrush(back)) { e.Graphics.FillRectangle(brush, e.Bounds); }
            TextRenderer.DrawText(e.Graphics, (string)box.Items[e.Index], box.Font, Rectangle.Inflate(e.Bounds, -4, 0), fore, TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.NoPrefix);
            if ((e.State & DrawItemState.Focus) != 0) { e.DrawFocusRectangle(); }
        }

        // Everything the user must know stands on this one page with one confirmation.
        private string[] notices()
        {
            var list = new List<string>();
            if (!keep_edition && computer.edition != "ProfessionalWorkstation") { list.Add(ui_text.get("confirm.activation")); }
            else if (computer.activated == false) { list.Add(ui_text.get("confirm.keep_not_activated")); }
            if (computer.support == "unmet") { list.Add(ui_text.get("confirm.unmet")); }
            if (computer.support == "unknown") { list.Add(ui_text.get("confirm.unknown")); }
            if (computer.encrypted == true) { list.Add(ui_text.get("confirm.encrypted")); }
            if (display_culture != computer.base_culture) { list.Add(ui_text.get("confirm.language", language_name(display_culture))); }
            return list.ToArray();
        }

        private async Task confirm_or_start()
        {
            var list = notices();
            if (list.Length == 0) { await start_upgrade(); return; }
            clear_page();
            add(title(ui_text.get("confirm.title")));
            foreach (string text in list) { add(sentence("•  " + text)); }
            var next = action("confirm_start", ui_text.get("button.continue"), true, start_upgrade);
            add(row(next, action("go_back", ui_text.get("button.back"), false, () => done(show_start))));
            end_page(next);
        }

        private void show_optimizations(bool windows_11)
        {
            clear_page();
            add(title(ui_text.get("app.title11")));
            add(sentence(ui_text.get("optimize.intro")));
            foreach (string id in optimizations.Select(x => x["id"]).Distinct())
            {
                string state = computer.optimizations?.FirstOrDefault(x => x.id == id)?.state ?? "off";
                string name = ui_text.get("optimization." + id + ".name");
                var box = add(new CheckBox { Name = "optimization_" + id, AutoSize = true, MaximumSize = new Size(px(600), 0), Margin = new Padding(0, 0, 0, 0), UseMnemonic = false,
                    Text = state == "on" ? ui_text.get("optimize.on", name) : state == "not_applicable" ? ui_text.get("optimize.not_applicable", name) : name,
                    Checked = state == "on" || (state == "off" && chosen.Contains(id)), Enabled = state == "off" });
                box.CheckedChanged += (_, __) => { if (box.Checked) { chosen.Add(id); } else { chosen.Remove(id); } };
                var loss = add(sentence(ui_text.get("optimization." + id + ".loss"), true, 10));
                loss.Margin = new Padding(px(20), 0, 0, px(10));
                loss.MaximumSize = new Size(px(580), 0);
            }
            Button main;
            if (windows_11)
            {
                main = action("apply_optimizations", ui_text.get("button.apply"), true, apply_optimizations);
                var back = action("restore_all", ui_text.get("button.restore"), false, restore_all);
                back.Enabled = computer.can_restore;
                add(row(main, back));
            }
            else
            {
                main = action("optimizations_done", ui_text.get("button.done"), true, () => done(() => { optimize = chosen.Count > 0; show_start(); }));
                add(row(main));
            }
            end_page(main);
        }

        private void show_message(string heading, string[] texts, params Button[] actions)
        {
            clear_page();
            add(title(heading));
            foreach (string text in texts) { add(sentence(text)); }
            if (actions.Length > 0) { add(row(actions)); }
            end_page(actions.FirstOrDefault());
        }

        private Button close_button(bool primary = false) => action("close_window", ui_text.get("button.close"), primary, () => done(Close));

        // Every stop is one plain sentence and what to do next; the record stays behind the link.
        private void show_stop(string code, string[] programs)
        {
            if (!ui_text.has("stop." + code)) { code = "upgrade.internal.unexpected"; }
            var texts = new List<string>();
            if (programs.Length > 0) { texts.Add(string.Join(", ", programs.Take(5))); }
            texts.Add(ui_text.get("next." + code));
            var again = action("try_again", ui_text.get("button.again"), code != "upgrade.system.disk_space", begin);
            Button[] actions;
            switch (code)
            {
                case "upgrade.system.restart_pending": actions = new[] { action("restart_now", ui_text.get("button.restart"), true, restart), close_button() }; break;
                case "upgrade.system.disk_space": actions = new[] { action("free_space", ui_text.get("button.clean"), true, clean), again, close_button() }; break;
                case "upgrade.setup.confirm_requirements": actions = new[] { action("confirm_start", ui_text.get("button.continue"), true, () => { accepted = true; return start_upgrade(); }), close_button() }; break;
                case "upgrade.language.single_language_edition": actions = new[] { action("go_back", ui_text.get("button.back"), true, () => done(show_start)), close_button() }; break;
                case "upgrade.media.service_refused":
                    actions = new[] { again, action("open_page", ui_text.get("button.page"), false, () => done(() => diagnostic_window.launch(new ProcessStartInfo(official_page) { UseShellExecute = true }))),
                        action("choose_iso", ui_text.get("start.use_file"), false, async () => { if (choose_iso()) { await start_upgrade(); } }), close_button() };
                    break;
                case "upgrade.hardware.architecture": case "upgrade.hardware.cpu_instructions": case "upgrade.hardware.memory": case "upgrade.hardware.processors":
                case "upgrade.system.build_too_old": case "upgrade.system.edition_unsupported": case "upgrade.system.language_unsupported":
                case "upgrade.system.newer_than_target": case "upgrade.system.not_windows_11": case "upgrade.settings.restore_conflict":
                    actions = new[] { close_button(true) }; break;
                default: actions = new[] { again, close_button() }; break;
            }
            show_message(ui_text.get("stop." + code), texts.ToArray(), actions);
        }

        private void show_failure(Exception error)
        {
            string location = launcher_diagnostics.record_failure(error, "window", last_run.Length > 0 ? last_run : session);
            detail = error + "\n" + location;
            if (IsDisposed || Disposing) { return; }
            var coded = coded_failure.find(error);
            show_stop(coded?.code ?? "upgrade.internal.unexpected", coded?.programs ?? Array.Empty<string>());
        }

        // ---- choices

        internal static string present_language(string current, string base_culture, List<Dictionary<string, string>> known)
        {
            if (current == "zh-HK" || current == "zh-MO") { current = "zh-TW"; }
            if (current == "zh-SG") { current = "zh-CN"; }
            return known.Any(x => x["culture"] == current) ? current : base_culture;
        }

        private string language_name(string culture) => languages.FirstOrDefault(x => x["culture"] == culture)?["own_name"] ?? culture;

        internal static string edition_name(string id)
        {
            switch (id)
            {
                case "Core": return "Home";
                case "CoreSingleLanguage": return "Home Single Language";
                case "Professional": return "Pro";
                case "ProfessionalWorkstation": return "Pro for Workstations";
                default: return id;
            }
        }

        private bool choose_iso()
        {
            using (var dialog = new OpenFileDialog { Filter = "ISO (*.iso)|*.iso", CheckFileExists = true, Multiselect = false })
            {
                if (dialog.ShowDialog(this) != DialogResult.OK) { return false; }
                chosen_iso = dialog.FileName;
                return true;
            }
        }

        // ---- jobs

        private async Task begin()
        {
            if (!administrator) { await request_elevation(); return; }
            if (finish_run.Length > 0 && await finish()) { return; }
            show_working(ui_text.get("work.check"), false);
            computer = (await run_assistant("check")).data ?? throw new InvalidDataException("The check gave no result.");
            if (computer.windows_11) { show_optimizations(true); }
            else if (computer.blockers?.Length > 0) { show_stop(computer.blockers[0], Array.Empty<string>()); }
            else { show_start(); }
        }

        private async Task request_elevation()
        {
            try
            {
                string arguments = (finish_run.Length > 0 ? "--finish " + finish_run + " " : "") + "--user-sid " + user_sid;
                using (var elevated = Process.Start(new ProcessStartInfo(Application.ExecutablePath, arguments) { UseShellExecute = true, Verb = "runas" }))
                {
                    if (elevated == null) { throw new InvalidOperationException("The elevated process did not start."); }
                }
                Close();
            }
            catch (Win32Exception error) when (error.NativeErrorCode == 1223)
            {
                detail = error.ToString();
                show_message(ui_text.get("stop.permission"), new[] { ui_text.get("next.permission") }, action("try_again", ui_text.get("button.again"), true, begin), close_button());
            }
            await Task.CompletedTask;
        }

        private async Task<bool> finish()
        {
            show_working(ui_text.get("work.finish"), false);
            var result = (await run_assistant("finish", " -SourceRun " + finish_run)).data ?? throw new InvalidDataException("The finish gave no result.");
            last_run = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), finish_run);
            if (result.outcome == "unfinished") { last_run = ""; return false; }
            remove_installed_copy();
            if (result.outcome == "returned")
            {
                show_message(ui_text.get("done.returned"), new[] { ui_text.get("done.returned_next") }, close_button(true));
                return true;
            }
            var texts = new List<string>();
            if (result.language_added) { texts.Add(ui_text.get("done.language", language_name(result.display_culture ?? ""))); }
            if (result.outcome == "upgraded_settings_open") { texts.Add(ui_text.get("done.settings_open")); }
            if (result.way_back_days > 0) { texts.Add(ui_text.get("done.way_back", result.way_back_days!)); }
            show_message(ui_text.get("done.upgraded", result.release ?? ""), texts.ToArray(), close_button(true));
            return true;
        }

        private async Task clean() { show_working(ui_text.get("work.clean"), false); await run_assistant("clean"); await begin(); }

        private async Task restart()
        {
            show_working(ui_text.get("work.restart"), false);
            install_copy();
            await run_assistant("restart");
        }

        private async Task apply_optimizations()
        {
            string ids = string.Join(",", chosen.OrderBy(x => x));
            show_working(ui_text.get("work.optimize"), false);
            // One directory holds one journal, so every change starts its own.
            session = "";
            await run_assistant("optimize", " -OptimizationIds " + diagnostic_window.quote(ids.Length == 0 ? "," : ids));
            show_message(ui_text.get("done.applied"), Array.Empty<string>(), close_button(true));
        }

        private async Task restore_all()
        {
            show_working(ui_text.get("work.restore"), false);
            await run_assistant("restore");
            show_message(ui_text.get("done.restored"), Array.Empty<string>(), close_button(true));
        }

        private async Task start_upgrade()
        {
            show_working(ui_text.get("work.prepare"), true);
            // Keep the computer awake until this window closes or the work stops.
            if (SetThreadExecutionState(0x80000001) == 0) { launcher_diagnostics.record_failure(new Win32Exception(), "keep_awake", session); }
            string reused = "";
            try
            {
                if (session.Length == 0 || File.Exists(Path.Combine(session, "result.json"))) { session = ""; await prepare_session(); }
                last_run = session;
                try { install_copy(); }
                catch (Exception error) { launcher_diagnostics.record_failure(error, "install_continuation", session); }
                string source = chosen_iso;
                if (source.Length == 0) { source = reused = earlier_download(); }
                string arguments = " -EditionChoice " + (keep_edition ? "keep" : "workstation") +
                    (display_culture == computer.base_culture ? "" : " -DisplayLanguage " + display_culture) +
                    " -OptimizationIds " + diagnostic_window.quote(optimize && chosen.Count > 0 ? string.Join(",", chosen.OrderBy(x => x)) : ",") +
                    (accepted || computer.support != "met" ? " -AcceptUnsupported" : "") +
                    (source.Length == 0 ? "" : " -MediaInputFile " + diagnostic_window.quote(media_input.write(session, "local_iso", source)));
                progress_sequence = 0;
                progress_error = "";
                progress_timer.Start();
                int exit_code = await run_script("upgrade_worker.ps1", arguments);
                var result = worker_result.read(session, exit_code);
                detail = result.message + "\nstage=" + result.stage + "\nattention=" + result.attention_count;
                if (result.status == "already_current") { show_message(ui_text.get("done.current"), Array.Empty<string>(), close_button(true)); }
                else { show_message(ui_text.get("done.handoff"), new[] { ui_text.get("work.keep_on") }, close_button(true)); }
            }
            finally
            {
                progress_timer.Stop();
                SetThreadExecutionState(0x80000000);
                // The run has its own copy now, or the file was no good.
                if (reused.Length > 0) { try { File.Delete(reused); } catch (Exception error) { launcher_diagnostics.record_failure(error, "remove_earlier_download", session); } }
            }
        }

        // A verified image of a stopped run saves the second download; an unverified one only fills the drive.
        private string earlier_download()
        {
            string found = "";
            foreach (string directory in Directory.GetDirectories(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "onestep_upgrade_*"))
            {
                string iso = Path.Combine(directory, iso_name);
                if (string.Equals(directory, session, StringComparison.OrdinalIgnoreCase) || !File.Exists(iso) || (File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0) { continue; }
                try
                {
                    if (found.Length == 0 && worker_result.verified_image(directory)) { found = iso; } else { File.Delete(iso); }
                }
                catch (Exception error) { launcher_diagnostics.record_failure(error, "read_earlier_download", session); }
            }
            return found;
        }

        private async Task<worker_result> run_assistant(string job, string arguments = "")
        {
            await prepare_session();
            string marker = Path.Combine(session, "assistant_result.json");
            if (File.Exists(marker)) { File.Delete(marker); }
            int exit_code = await run_script("assistant.ps1", " -Action " + job + arguments);
            var result = worker_result.read(session, exit_code, "assistant_result.json", job, new[] { "completed" });
            detail = result.message;
            return result;
        }

        private async Task prepare_session()
        {
            if (session.Length > 0) { return; }
            var security = new DirectorySecurity();
            security.SetAccessRuleProtection(true, false);
            foreach (var sid in new[] { WellKnownSidType.BuiltinAdministratorsSid, WellKnownSidType.LocalSystemSid })
            {
                security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid, null), FileSystemRights.FullControl,
                    InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
            }
            string directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "onestep_upgrade_" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory, security);
            foreach (string name in scripts)
            {
                using (var source = Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? throw new IOException("Missing embedded resource: " + name))
                using (var target = new FileStream(Path.Combine(directory, name), FileMode.CreateNew, FileAccess.Write, FileShare.None)) { await source.CopyToAsync(target); }
            }
            session = directory;
            upgrade_program.run_directory = directory;
        }

        private async Task<int> run_script(string script, string arguments)
        {
            running = true;
            try
            {
                using (var process = new Process { StartInfo = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe"),
                    "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + diagnostic_window.quote(Path.Combine(session, script)) +
                    " -RunDirectory " + diagnostic_window.quote(session) + " -TargetUserSid " + user_sid + arguments)
                    { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 } })
                {
                    // Started from PowerShell 7, the inherited value would offer modules that 5.1 cannot load.
                    process.StartInfo.EnvironmentVariables.Remove("PSModulePath");
                    if (!process.Start()) { throw new InvalidOperationException("Windows PowerShell did not start."); }
                    var stdout = launcher_diagnostics.capture_stream(process.StandardOutput, Path.Combine(session, "worker_stdout.txt"), session, null);
                    var stderr = launcher_diagnostics.capture_stream(process.StandardError, Path.Combine(session, "worker_stderr.txt"), session, null);
                    await Task.WhenAll(Task.Run(() => process.WaitForExit()), stdout, stderr);
                    foreach (var error in (await stdout).errors.Concat((await stderr).errors)) { launcher_diagnostics.record_failure(error, "capture_output", session); }
                    return process.ExitCode;
                }
            }
            finally { running = false; }
        }

        // ---- the copy that opens after a restart

        private static string installed_copy => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "OneStep Upgrade", "onestep_upgrade.exe");

        private static void install_copy()
        {
            string own = Application.ExecutablePath;
            if (string.Equals(own, installed_copy, StringComparison.OrdinalIgnoreCase)) { return; }
            Directory.CreateDirectory(Path.GetDirectoryName(installed_copy)!);
            File.Copy(own, installed_copy, true);
        }

        private void remove_installed_copy()
        {
            if (!File.Exists(installed_copy)) { return; }
            // This process may be that file, so Windows removes both at the next start.
            foreach (string path in new[] { installed_copy, Path.GetDirectoryName(installed_copy)! })
            {
                if (!MoveFileEx(path, null, 4)) { launcher_diagnostics.record_failure(new Win32Exception(), "remove_installed_copy", session); }
            }
        }

        // A run that changed nothing leaves nothing behind.
        private void remove_unused_session()
        {
            if (session.Length == 0 || File.Exists(Path.Combine(session, "result.json")) || File.Exists(Path.Combine(session, "registry_backup.json")) || File.Exists(Path.Combine(session, "launcher_error.txt"))) { return; }
            try { if ((File.GetAttributes(session) & FileAttributes.ReparsePoint) == 0) { Directory.Delete(session, true); } }
            catch (Exception error) { launcher_diagnostics.record_failure(error, "remove_unused_session", session); }
        }

        // ---- progress

        internal static string phase(string stage)
        {
            switch (stage)
            {
                case "copy_iso": case "download": return "work.download";
                case "verify_hash": case "mount_iso": case "inspect_image": case "apply_current_settings":
                case "compatibility_scan": case "compatibility_settings": case "compatibility_rescan": return "work.verify";
                case "install": return "work.install";
                default: return "work.prepare";
            }
        }

        internal static string remaining(double seconds)
        {
            if (seconds < 60) { return ui_text.get("work.seconds_left"); }
            int minutes = (int)Math.Ceiling(seconds / 60);
            return minutes < 60 ? ui_text.get("work.minutes_left", minutes) : ui_text.get("work.hours_left", minutes / 60, minutes % 60);
        }

        private void refresh_progress()
        {
            if (status_label == null || progress_bar == null || remaining_label == null || IsDisposed) { return; }
            try
            {
                var snapshot = worker_progress.read(session, progress_sequence);
                if (snapshot == null && progress_sequence == 0) { return; }
                if (snapshot != null) { progress_sequence = snapshot.sequence; show_progress(snapshot.stage, snapshot.measured_percent, snapshot.progress?.eta_seconds); }
                if (snapshot?.stage == "install" && setup_percent() is int percent) { show_progress("install", percent, null); }
            }
            catch (Exception error)
            {
                // The file does not exist for the first moments, and a missing number never stops the upgrade.
                string identity = error.GetType().FullName + error.Message;
                if (error is FileNotFoundException || identity == progress_error) { return; }
                progress_error = identity;
                launcher_diagnostics.record_failure(error, "read_progress", session);
            }
        }

        private void show_progress(string stage, double? percent, double? seconds)
        {
            string text = ui_text.get(phase(stage));
            if (percent.HasValue) { text += "  " + (int)Math.Floor(percent.Value) + "%"; }
            status_label!.Text = text;
            progress_bar!.Style = percent.HasValue ? ProgressBarStyle.Continuous : ProgressBarStyle.Marquee;
            if (percent.HasValue) { progress_bar.Value = (int)Math.Floor(percent.Value); }
            remaining_label!.Text = seconds.HasValue ? remaining(seconds.Value) : stage == "install" ? ui_text.get("work.long") : "";
        }

        // Windows Setup publishes its own percentage here while it runs.
        private static int? setup_percent()
        {
            using (var key = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SYSTEM\Setup\MoSetup\Volatile"))
            {
                return key?.GetValue("SetupProgress") is int value && value >= 0 && value <= 100 ? value : (int?)null;
            }
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern uint SetThreadExecutionState(uint flags);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool MoveFileEx(string existing, string? replacement, int flags);
    }
}
