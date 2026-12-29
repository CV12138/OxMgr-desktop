using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Security.Authentication;
using System.Text.RegularExpressions;

namespace OxDesktop
{
    internal sealed class UpdateResult
    {
        public string status { get; set; }
        public string version { get; set; }
    }

    internal sealed class Updates
    {
        private const string Repository = "CV12138/OxMgr-desktop";
        private const string Latest = "https://api.github.com/repos/" + Repository + "/releases/latest";
        private const string Number = "(0|[1-9][0-9]*)";
        private const string Identifier = "(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)";
        private static readonly Regex VersionPattern = new Regex(
            @"\Av?" + Number + @"\." + Number + @"\." + Number +
            "(-" + Identifier + @"(?:\." + Identifier + @")*)?" +
            @"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\z", RegexOptions.CultureInvariant);
        private readonly object gate = new object();
        private readonly string current;
        private readonly string timestamp;
        private readonly Func<DateTime> utcNow;
        private readonly Func<string> fetch;
        private readonly Action<string> open;
        private volatile string offered;

        public Updates() : this(
            Assembly.GetExecutingAssembly().GetCustomAttribute<AssemblyInformationalVersionAttribute>().InformationalVersion,
            Path.Combine(Portable.State, "last-update-check.utc"),
            () => DateTime.UtcNow, FetchLatest,
            url => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })) { }

        internal Updates(string version, string path, Func<DateTime> clock, Func<string> download, Action<string> browse)
        {
            current = version;
            timestamp = path;
            utcNow = clock;
            fetch = download;
            open = browse;
        }

        internal static string FetchLatest()
        {
            using (var handler = new HttpClientHandler {
                AllowAutoRedirect = false, UseCookies = false, SslProtocols = SslProtocols.Tls12
            })
            using (var client = new HttpClient(handler))
            {
                client.Timeout = TimeSpan.FromSeconds(8);
                client.MaxResponseContentBufferSize = 1024 * 1024;
                client.DefaultRequestHeaders.UserAgent.ParseAdd("OxMgr-Desktop");
                client.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
                return client.GetStringAsync(Latest).GetAwaiter().GetResult();
            }
        }

        // 远端只接受正式版本，主次补丁号相同时，正式版高于本机预发布版。
        internal static bool IsNewStable(string installed, string tag)
        {
            if (installed == null || tag == null || tag.Length > 256 || installed.Length > 256) return false;
            var local = VersionPattern.Match(installed);
            var remote = VersionPattern.Match(tag);
            if (!local.Success || !remote.Success || remote.Groups[4].Success) return false;
            for (int i = 1; i <= 3; i++)
            {
                var left = remote.Groups[i].Value;
                var right = local.Groups[i].Value;
                if (left.Length != right.Length) return left.Length > right.Length;
                int order = String.CompareOrdinal(left, right);
                if (order != 0) return order > 0;
            }
            return local.Groups[4].Success;
        }

        private bool BeginAttempt(bool manual)
        {
            var now = utcNow();
            long last;
            if (!manual && File.Exists(timestamp) &&
                Int64.TryParse(File.ReadAllText(timestamp), NumberStyles.None, CultureInfo.InvariantCulture, out last) &&
                last <= DateTime.MaxValue.Ticks && now.Ticks - last < TimeSpan.TicksPerDay)
                return false;

            var temp = timestamp + ".tmp";
            try
            {
                File.WriteAllText(temp, now.Ticks.ToString(CultureInfo.InvariantCulture), Portable.Utf8);
                if (File.Exists(timestamp)) File.Replace(temp, timestamp, null);
                else File.Move(temp, timestamp);
            }
            catch (IOException) { return manual; }
            catch (UnauthorizedAccessException) { return manual; }
            return true;
        }

        public UpdateResult Check(bool manual)
        {
            lock (gate)
            {
                try
                {
                    if (!BeginAttempt(manual)) return new UpdateResult { status = "skipped" };
                    var payload = Portable.Json.Deserialize<Dictionary<string, object>>(fetch());
                    if (!Object.Equals(payload["draft"], false) || !Object.Equals(payload["prerelease"], false))
                        return new UpdateResult { status = "skipped" };
                    var tag = payload["tag_name"] as string;
                    if (tag == null || tag.Length > 256 || !VersionPattern.IsMatch(tag))
                        return new UpdateResult { status = "unavailable" };
                    if (!IsNewStable(current, tag)) return new UpdateResult { status = "current" };
                    offered = tag;
                    return new UpdateResult { status = "available", version = tag };
                }
                catch (Exception)
                {
                    return new UpdateResult { status = "unavailable" };
                }
            }
        }

        public bool OpenRelease()
        {
            var tag = offered;
            if (tag == null) return false;
            try
            {
                open("https://github.com/" + Repository + "/releases/tag/" + Uri.EscapeDataString(tag));
                return true;
            }
            catch (Exception) { return false; }
        }
    }
}
