using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using Tomlyn;
using Tomlyn.Model;

namespace OxDesktop
{
    internal sealed class AppEntry
    {
        public string name { get; set; }
        public string program { get; set; }
        public string args { get; set; }
        public string cwd { get; set; }
        public string restart_policy { get; set; }
        public Dictionary<string, string> env { get; set; }

        public static void CheckName(string name)
        {
            if (String.IsNullOrEmpty(name) || !Regex.IsMatch(name, @"\A[A-Za-z0-9_][A-Za-z0-9_-]*\z")
                || name.Equals("all", StringComparison.OrdinalIgnoreCase) || name.All(Char.IsDigit))
                throw new ArgumentException("服务名只能使用英文字母、数字、下划线和短横线，不能以短横线开头，不能是纯数字或 all。");
        }

        public void Validate()
        {
            CheckName(name);
            if (String.IsNullOrWhiteSpace(program) || program.IndexOfAny(new [] {'\r','\n','\0','"'}) >= 0)
                throw new ArgumentException("请输入不含外层引号的程序路径。");
            if (args == null || args.IndexOf('\0') >= 0 || cwd == null || env == null)
                throw new ArgumentException("启动参数、工作目录或环境变量无效。");
            if (!new [] {"never","on_failure","always"}.Contains(restart_policy))
                throw new ArgumentException("无效的重启策略。");
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var pair in env)
            {
                if (String.IsNullOrWhiteSpace(pair.Key) || pair.Key.IndexOfAny(new [] {'=', '\0', '\r', '\n'}) >= 0
                    || !names.Add(pair.Key) || pair.Value == null || pair.Value.Contains("\0"))
                    throw new ArgumentException("环境变量名无效或重复。Windows 不区分变量名的大小写。");
            }
        }

        // OxMgr 的 command 由 shell_words 拆分。只解出首个词，余下参数保持原文。
        public static string FirstWord(string line, out string tail)
        {
            line = line.TrimStart();
            int i = 0;
            char quote = '\0';
            var word = new StringBuilder();
            for (; i < line.Length; i++)
            {
                char c = line[i];
                if (quote == '\0' && Char.IsWhiteSpace(c)) break;
                if (quote == '\0' && (c == '\'' || c == '"')) quote = c;
                else if (c == quote) quote = '\0';
                else if (c == '\\' && quote != '\'' && i + 1 < line.Length
                    && (quote == '\0' || "\"\\$".IndexOf(line[i + 1]) >= 0 || line[i + 1] == 96))
                    word.Append(line[++i]);
                else word.Append(c);
            }
            if (quote != '\0') throw new ArgumentException("程序路径的引号未闭合。");
            tail = line.Substring(i).TrimStart();
            return word.ToString();
        }

        public string Command()
        {
            var path = program.Trim().Replace('\\', '/');
            if (!Regex.IsMatch(path, @"\A[a-zA-Z0-9_./:+-]+\z"))
                path = "'" + path.Replace("'", "'\\''") + "'";
            return path + (String.IsNullOrWhiteSpace(args) ? "" : " " + args.Trim());
        }
    }

    internal sealed class Configuration
    {
        private readonly TomlTable document;
        private readonly TomlTableArray tables;
        private readonly string content;
        public readonly string Revision;
        public readonly List<AppEntry> Apps = new List<AppEntry>();

        private static T Get<T>(TomlTable t, string key, T fallback)
        {
            object value;
            if (t == null || !t.TryGetValue(key, out value)) return fallback;
            if (!(value is T)) throw new ArgumentException("oxfile.toml 中 " + key + " 的类型无效。");
            return (T)value;
        }

        public static Configuration Read(string expected = null)
        {
            string text = File.ReadAllText(Portable.Config, Portable.Utf8);
            if (expected != null && Portable.Hash(text) != expected)
                throw new InvalidOperationException("oxfile.toml 已在外部改动，请刷新配置后再操作。");
            return new Configuration(text);
        }

        private Configuration(string text)
        {
            content = text;
            Revision = Portable.Hash(text);
            document = Toml.ToModel(text);
            if (Get(document, "version", 1L) != 1) throw new ArgumentException("仅支持 oxfile.toml version = 1。");
            object apps;
            if (document.TryGetValue("apps", out apps) && apps is TomlArray && ((TomlArray)apps).Count == 0)
                document.Remove("apps");
            tables = Get(document, "apps", new TomlTableArray());
            var defaults = Get<TomlTable>(document, "defaults", null);
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var table in tables)
            {
                if (Get(table, "disabled", false)) continue;
                string tail;
                var entry = new AppEntry {
                    name = Get(table, "name", ""),
                    program = AppEntry.FirstWord(Get(table, "command", ""), out tail),
                    args = tail,
                    cwd = Get(table, "cwd", Get(defaults, "cwd", "")),
                    restart_policy = Get(table, "restart_policy", Get(defaults, "restart_policy", "on_failure")).Replace('-', '_'),
                    env = Get(table, "env", new TomlTable()).ToDictionary(p => p.Key, p => (string)p.Value)
                };
                entry.Validate();
                if (!names.Add(entry.name)) throw new ArgumentException("服务名重复 " + entry.name);
                if (Get(table, "instances", Get(defaults, "instances", 1L)) != 1 ||
                    Get(table, "cluster_mode", Get(defaults, "cluster_mode", false)) ||
                    table.ContainsKey("schedule") || (defaults != null && defaults.ContainsKey("schedule")))
                    throw new ArgumentException(entry.name + " 使用集群、多实例或定时任务，桌面版仅支持单实例常驻服务。");
                Apps.Add(entry);
            }
        }

        public object Result(string message)
        {
            return new { revision = Revision, apps = Apps, message = message };
        }

        public Configuration Save(string original, AppEntry app)
        {
            app.Validate();
            if (tables.Any(t => Get(t,"name","") != original && String.Equals(Get(t,"name",""), app.name, StringComparison.OrdinalIgnoreCase)))
                throw new ArgumentException("服务名已存在，请更换名称。");
            var entry = new TomlTable();
            if (String.IsNullOrEmpty(original))
            {
                if (!document.ContainsKey("apps")) document.Add("apps", tables);
                tables.Add(entry);
            }
            else
            {
                entry = tables.Single(t => Get(t, "name", "") == original && !Get(t, "disabled", false));
            }
            entry["name"] = app.name;
            entry["command"] = app.Command();
            if (String.IsNullOrWhiteSpace(app.cwd)) entry.Remove("cwd");
            else entry["cwd"] = app.cwd.Trim();
            entry["restart_policy"] = app.restart_policy;
            if (app.env.Count == 0) entry.Remove("env");
            else
            {
                var vars = new TomlTable();
                foreach (var pair in app.env) vars.Add(pair.Key, pair.Value);
                entry["env"] = vars;
            }
            var newText = Toml.FromModel(document);
            var next = new Configuration(newText);
            next.Execute(null);
            Read(Revision);
            Portable.Replace(Portable.Config, newText, Portable.Config + ".bak");
            return next;
        }

        // 0.7.0 展开变量时按字节处理非 ASCII 文本。仅替换临时快照，原文件保留可读的中文。
        private static void EncodeValues(TomlTable table, IDictionary<string, string> vars)
        {
            if (table == null) return;
            EncodeField(table, "cwd", vars);
            foreach (var key in new [] {"env", "logs"})
            {
                var child = Get<TomlTable>(table, key, null);
                if (child != null)
                    foreach (var item in child.Keys.ToArray()) EncodeField(child, item, vars);
            }
        }

        private static void EncodeField(TomlTable table, string key, IDictionary<string, string> vars)
        {
            var value = Get(table, key, "");
            if (!value.Any(c => c > 127)) return;
            table[key] = Regex.Replace(value, @"[^\x00-\x7f]+", match =>
            {
                string name = "OXDESKTOP_TEXT_" + Guid.NewGuid().ToString("N");
                vars[name] = match.Value;
                return "$" + "{" + name + "}";
            });
        }

        public string Execute(string target)
        {
            if (Apps.Count == 0 && target == null) return "";
            string temp = Portable.TempName(".toml");
            try
            {
                var variables = new Dictionary<string,string>();
                var model = Toml.ToModel(content);
                EncodeValues(Get<TomlTable>(model, "defaults", null), variables);
                foreach (var app in (TomlTableArray)model["apps"]) EncodeValues(app, variables);
                File.WriteAllText(temp, variables.Count == 0 ? content : Toml.FromModel(model), Portable.Utf8);
                string path = "\"" + temp + "\"";
                if (target == null) return Portable.Run("validate " + path, variables);
                AppEntry.CheckName(target);
                Read(Revision);
                return Portable.Run("apply " + path + " --only " + target, variables);
            }
            finally { File.Delete(temp); }
        }
    }
}
