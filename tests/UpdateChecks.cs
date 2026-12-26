using System;
using System.IO;
using System.Threading.Tasks;
using OxDesktop;

internal static class UpdateChecks
{
    private static void Require(bool value, string message)
    {
        if (!value) throw new Exception(message);
    }

    public static void Run()
    {
        foreach (string tag in new[] { "v0.10.0", "0.9.10", "1.0.0", "v1.2.3+win.x64", "100000000000000000.0.0" })
            Require(Updates.IsNewStable("0.9.9", tag), "expected newer " + tag);
        foreach (string tag in new[] { null, "", "v0.9.9", "v0.9.9+build", "v0.9.8", "0.8.123", "v0.10.0-rc.1",
            "v1.0.0-dev+23", "v1.2", "v1.2.3.4", "v01.2.3", "v1.2.3-", "v1.2.3+win..x64", "v1.2.3\n", "v1.2.3/path" })
            Require(!Updates.IsNewStable("0.9.9", tag), "unexpected candidate " + tag);
        Require(Updates.IsNewStable("1.2.3-beta.5+12", "v1.2.3"), "stable takes priority");
        Require(!Updates.IsNewStable("1.2.3-01", "v1.2.3"), "invalid local prerelease");
        Console.WriteLine("OK stable SemVer order and invalid tags");

        string file = Path.Combine(Portable.State, "test-update.utc");
        string opened = null;
        int calls = 0;
        DateTime now = new DateTime(2026, 12, 26, 0, 0, 0, DateTimeKind.Utc);
        string response = "{\"tag_name\":\"v0.2.0\",\"draft\":false,\"prerelease\":false,\"html_url\":\"https://example.invalid/\"}";
        Func<Updates> create = () => new Updates("0.1.0", file, () => now, () => {
            calls++;
            if (response == null) throw new IOException("offline");
            return response;
        }, url => opened = url);
        var updates = create();
        Require(!updates.OpenRelease(), "no link before a valid offer");
        var offer = updates.Check(false);
        Require(offer.status == "available" && offer.version == "v0.2.0" && opened == null, "no automatic browser");
        Require(updates.OpenRelease() && opened == "https://github.com/CV12138/OxMgr-desktop/releases/tag/v0.2.0",
            "only open the fixed release repository");
        now = now.AddDays(1).AddTicks(-1);
        Require(create().Check(false).status == "skipped" && calls == 1, "24h throttle across restarts");
        now = now.AddTicks(1);
        response = null;
        Require(updates.Check(false).status == "unavailable" && calls == 2, "network errors silent");
        Require(create().Check(false).status == "skipped" && calls == 2, "throttle failures");
        response = "{\"tag_name\":\"v1.0.0\",\"draft\":true,\"prerelease\":false}";
        Require(create().Check(true).status == "skipped" && calls == 3, "manual check ignores draft");
        response = "{\"tag_name\":\"v1.0.0\",\"draft\":false,\"prerelease\":true}";
        Require(create().Check(true).status == "skipped", "skip prereleases");
        response = "{\"tag_name\":\"v0.1.0\",\"draft\":false,\"prerelease\":false}";
        Require(create().Check(true).status == "current", "same desktop version");
        response = "{\"tag_name\":\"v1.0.0\"}";
        Require(create().Check(true).status == "unavailable", "reject incomplete response");
        response = "not json";
        Require(create().Check(true).status == "unavailable", "handle malformed response");
        now = now.AddDays(1);
        int before = calls;
        Parallel.For(0, 8, i => updates.Check(false));
        Require(calls == before + 1, "coalesce startup requests");
        Console.WriteLine("OK release filtering, fixed URL, manual check, cooldown and offline handling");
    }
}
