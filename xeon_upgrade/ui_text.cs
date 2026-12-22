using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;
using Microsoft.VisualBasic.FileIO;

namespace onestep_upgrade
{
    // The tables of the scripts are the tables of the window: one list for both.
    internal static class embedded_table
    {
        internal static List<Dictionary<string, string>> read(string name)
        {
            var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? throw new IOException("Missing embedded resource: " + name);
            using (var parser = new TextFieldParser(stream, Encoding.UTF8) { TextFieldType = FieldType.Delimited, Delimiters = new[] { "," }, HasFieldsEnclosedInQuotes = true })
            {
                string[] head = parser.ReadFields() ?? throw new InvalidDataException(name + " has no head line.");
                var rows = new List<Dictionary<string, string>>();
                while (!parser.EndOfData)
                {
                    string[] fields = parser.ReadFields()!;
                    if (fields.Length != head.Length) { throw new InvalidDataException(name + " has an incomplete line: " + fields[0]); }
                    rows.Add(head.Select((column, index) => new { column, index }).ToDictionary(x => x.column, x => fields[x.index]));
                }
                return rows;
            }
        }
    }

    // ui_text.csv holds every sentence of the window in every language; it follows the language of Windows.
    internal static class ui_text
    {
        private static readonly Dictionary<string, Dictionary<string, string>> texts = embedded_table.read("ui_text.csv").ToDictionary(x => x["key"], StringComparer.Ordinal);
        internal static string culture = select(CultureInfo.CurrentUICulture);

        internal static string select(CultureInfo value)
        {
            for (var item = value; item.Name.Length > 0; item = item.Parent)
            {
                if (item.Name == "zh-Hant") { return "zh-TW"; }
                if (item.Name == "zh-Hans" || item.Name == "zh") { return "zh-CN"; }
            }
            return "en";
        }

        internal static bool has(string key) => texts.ContainsKey(key);

        internal static string get(string key, params object[] values)
        {
            if (!texts.TryGetValue(key, out var row)) { throw new KeyNotFoundException("Missing interface text: " + key); }
            return values.Length == 0 ? row[culture] : string.Format(CultureInfo.CurrentCulture, row[culture], values);
        }

        internal static Font font(float size, FontStyle style = FontStyle.Regular) =>
            new Font(culture == "zh-TW" ? "Microsoft JhengHei UI" : culture == "zh-CN" ? "Microsoft YaHei UI" : "Segoe UI", size, style);
    }

    internal static class ui_palette
    {
        internal static bool dark = system_is_dark();
        internal static Color background => dark ? Color.FromArgb(32, 32, 32) : Color.FromArgb(250, 250, 250);
        internal static Color surface => dark ? Color.FromArgb(45, 45, 45) : Color.White;
        internal static Color foreground => dark ? Color.FromArgb(242, 242, 242) : Color.FromArgb(27, 27, 27);
        internal static Color muted => dark ? Color.FromArgb(190, 190, 190) : Color.FromArgb(90, 90, 90);
        internal static Color accent => dark ? Color.FromArgb(76, 163, 255) : Color.FromArgb(0, 95, 184);
        internal static Color on_accent => dark ? Color.Black : Color.White;
        internal static Color border => dark ? Color.FromArgb(110, 110, 110) : Color.FromArgb(150, 150, 150);

        private static bool system_is_dark()
        {
            using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
            {
                return key?.GetValue("AppsUseLightTheme") is int light && light == 0;
            }
        }

        internal static Button button(string name, string text, float scale)
        {
            return new Button { Name = name, Text = text, AutoSize = true, FlatStyle = FlatStyle.Flat, UseMnemonic = false,
                MinimumSize = new Size((int)(110 * scale), (int)(38 * scale)), Padding = new Padding((int)(10 * scale), 0, (int)(10 * scale), 0), Margin = new Padding(0, 0, (int)(10 * scale), (int)(10 * scale)) };
        }

        // Tag "primary" marks the one main action and "muted" a supporting sentence.
        internal static void apply(Control root)
        {
            if (SystemInformation.HighContrast) { return; }
            bool input = root is TextBoxBase || root is ComboBox;
            root.BackColor = input || root is Button ? surface : background;
            root.ForeColor = Equals(root.Tag, "muted") ? muted : foreground;
            if (root is Button button)
            {
                button.FlatAppearance.BorderColor = border;
                if (Equals(button.Tag, "primary"))
                {
                    button.BackColor = accent;
                    button.ForeColor = on_accent;
                    button.FlatAppearance.BorderColor = accent;
                }
            }
            if (Equals(root.Tag, "frame")) { root.BackColor = border; }
            if (root is LinkLabel link) { link.LinkColor = accent; link.ActiveLinkColor = accent; link.VisitedLinkColor = accent; }
            if (root is Form form && form.IsHandleCreated)
            {
                int value = dark ? 1 : 0;
                // Windows 10 before 20H1 ignores the attribute; the title bar then stays light.
                DwmSetWindowAttribute(form.Handle, 20, ref value, sizeof(int));
            }
            foreach (Control child in root.Controls) { apply(child); }
        }

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);
    }
}
