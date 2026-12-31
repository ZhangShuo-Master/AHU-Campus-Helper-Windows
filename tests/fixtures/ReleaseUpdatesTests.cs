using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using AHU.CampusNetwork.Tray;

[assembly: System.Reflection.AssemblyInformationalVersion("1.2.9")]

internal static partial class ReleaseUpdatesTests
{
    private static int count;
    private static void Expect(bool ok, string name)
    {
        if (!ok) throw new Exception(name);
        count++;
    }

    private static ReleaseInfo Release(string tag)
    {
        return ReleaseUpdates.Parse("{\"draft\":false,\"prerelease\":false,\"tag_name\":\"" + tag +
            "\",\"html_url\":\"https://example.invalid/\",\"body\":\"plain text\"}");
    }

    [STAThread]
    private static int Main(string[] args)
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        int result = 1;
        app.Dispatcher.BeginInvoke(new Action(async () => {
            try
            {
                await Run(args[0]);
                await Downloads(args[0]);
                Console.WriteLine("Release update checks passed: " + count);
                if (args[1] == "True")
                {
                    var release = await Task.Run(() => ReleaseUpdates.Fetch());
                    if (release.Package == null) throw new Exception("Live release has no trusted package");
                    var path = await release.Package.Download(args[0], null, CancellationToken.None);
                    Console.WriteLine("GitHub verified [{0}]: {1} ({2} bytes)", release.Package.Kind, Path.GetFileName(path), new FileInfo(path).Length);
                    if (release.Package.IsSetupExe)
                    {
                        string liveStageRoot = Directory.CreateDirectory(Path.Combine(args[0], "live-stage")).FullName;
                        var staged = await release.Package.DownloadAndStage(new Version(0, 0, 1), null, CancellationToken.None, null, liveStageRoot);
                        if (staged == null || staged.BinaryVersion != release.Number || !File.Exists(staged.SetupExePath))
                            throw new Exception("Live Setup.exe DownloadAndStage failed");
                        ReleasePackage.TryCleanupStageDirectory(staged.StageBase, liveStageRoot);
                        Console.WriteLine("GitHub Setup.exe staging verified: v{0}", staged.BinaryVersion);
                    }
                }
                result = 0;
            }
            catch (Exception error) { Console.Error.WriteLine(error); }
            finally { app.Shutdown(); }
        }));
        app.Run();
        return result;
    }

    private static async Task Run(string dir)
    {
        string path = Path.Combine(dir, "release-check.json");
        var next = Release("v1.2.10");
        Expect(next.Notes == "plain text" && next.Number > ReleaseUpdates.Current, "numeric ordering");
        Expect(ReleaseUpdates.Page == "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest", "fixed link");
        foreach (string bad in new[] { "v1", "1.2.3", "v1.02.9", "v0.1.2-beta", "v1.2.3.4", "v1.2.3\\n", "v1.2.3+build", "v1.2.３" })
        {
            bool rejected = false;
            try { Release(bad); } catch (InvalidDataException) { rejected = true; }
            Expect(rejected, bad);
        }
        foreach (string flags in new[] { "\"draft\":true,\"prerelease\":false", "\"draft\":false,\"prerelease\":true",
            "\"draft\":false", "\"draft\":0,\"prerelease\":false", "\"draft\":\"false\",\"prerelease\":false" })
        {
            bool rejected = false;
            try { ReleaseUpdates.Parse("{\"tag_name\":\"v1.2.10\"," + flags + "}"); }
            catch (InvalidDataException) { rejected = true; }
            Expect(rejected, flags);
        }
        var prefs = new Dictionary<string, object>();
        var cfg = new Dictionary<string, object> { { "schemaVersion", 1 }, { "worker", new Dictionary<string,object>() } };
        Expect(ReleaseUpdates.Enabled(cfg, true), "legacy without app uses notification defaults");
        cfg["app"] = prefs;
        Expect(ReleaseUpdates.Enabled(cfg) && ReleaseUpdates.Enabled(cfg, true), "legacy settings defaults");
        prefs["showNotifications"] = false;
        Expect(ReleaseUpdates.Enabled(cfg) && !ReleaseUpdates.Enabled(cfg, true), "mute only the notification");
        prefs["showNotifications"] = "false";
        Expect(!ReleaseUpdates.Enabled(cfg, true), "malformed notification preference");
        prefs["showNotifications"] = true;
        Expect(ReleaseUpdates.Enabled(cfg, true), "unmute notifications");
        cfg["schemaVersion"] = 2;
        Expect(!ReleaseUpdates.Enabled(cfg), "unknown schema");
        cfg["schemaVersion"] = 1;
        cfg["worker"] = null;
        Expect(!ReleaseUpdates.Enabled(cfg), "invalid worker section");
        cfg["worker"] = new Dictionary<string, object>();
        prefs["checkForUpdates"] = false;
        Expect(!ReleaseUpdates.Enabled(cfg) && !ReleaseUpdates.Enabled(cfg, true), "opt out");
        prefs["checkForUpdates"] = "true";
        Expect(!ReleaseUpdates.Enabled(cfg) && !ReleaseUpdates.Enabled(null), "invalid config");
        int calls = 0;
        int ui = Thread.CurrentThread.ManagedThreadId;
        int fetchThread = ui;
        Func<ReleaseInfo> fetch = () => { calls++; fetchThread = Thread.CurrentThread.ManagedThreadId; return next; };
        var service = new ReleaseUpdates(dir, fetch);
        DateTime now = DateTime.UtcNow;
        Expect(!service.Ready(false, now) && !service.Ready(true, now), "initial delay");
        Expect(!service.Ready(true, now.AddSeconds(119)), "wait");
        Expect(service.Ready(true, now.AddMinutes(2)), "ready");
        Expect(!service.Ready(false, now.AddMinutes(3)) && !service.Ready(true, now.AddMinutes(4)), "reconnect");
        var automatic = service.Check(false);
        var manual = service.Check(true);
        Expect(automatic == manual, "single flight");
        Expect(await manual == next && fetchThread != ui && calls == 1, "background");
        Expect(!service.ShouldNotify(next), "manual suppresses duplicate");
        var cache = ReleaseCache.Load(path);
        now = new DateTime(cache.LastSuccess, DateTimeKind.Utc);
        Expect(!cache.Due(now.AddHours(23)) && cache.Due(now.AddDays(1)), "daily interval");
        Expect(await service.Check(false) == next && service.ShouldNotify(next), "new release");
        Expect(!service.ShouldNotify(Release("v1.2.9")) && !service.ShouldNotify(Release("v1.2.8")), "same and older");
        Expect(service.Remember(next, false, false) && !service.ShouldNotify(next), "one notification");
        service = new ReleaseUpdates(dir, fetch);
        Expect(!service.ShouldNotify(next), "restart");
        Expect(service.Remember(next, true, false) && !service.ShouldNotify(next), "skip");
        Expect(service.ShouldNotify(Release("v1.3.0")), "skip scoped");
        Expect(await service.Check(true) == next, "manual ignores skip");
        Expect(service.Remember(next, false, true) && new ReleaseUpdates(dir, fetch).ShouldNotify(next), "later");
        var window = new UpdateWindow(service, next);
        var panel = (DockPanel)window.Content;
        panel.Measure(new Size(440, 300));
        panel.Arrange(new Rect(0, 0, 440, 300));
        var buttons = (WrapPanel)((DockPanel)window.Content).Children[0];
        Expect(buttons.Children[0].RenderSize.Width > 0 && buttons.Children[0].Visibility == Visibility.Visible, "actions visible");
        // Click the actual WPF buttons, then reload the on-disk cache and advance the clock.
        ((Button)buttons.Children[0]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        service = new ReleaseUpdates(dir, fetch);
        Expect(!service.ShouldNotify(next), "skip button persists across restarts");
        Expect(service.ShouldNotify(Release("v1.2.11")), "skip does not hide a later version");
        var reminder = new UpdateWindow(service, next);
        var actions = (WrapPanel)((DockPanel)reminder.Content).Children[0];
        ((Button)actions.Children[1]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        var restarted = new ReleaseUpdates(dir, fetch);
        now = new DateTime(ReleaseCache.Load(path).LastSuccess, DateTimeKind.Utc);
        Expect(!restarted.Ready(true, now), "later waits after restart");
        Expect(!restarted.Ready(true, now.AddDays(1).AddTicks(-1)), "no early reminder");
        Expect(restarted.Ready(true, now.AddDays(1)), "reminder due after a day");
        Expect(restarted.ShouldNotify(await restarted.Check(false)), "later cancels prior skip");
        Expect(restarted.Remember(next, false, false) && !new ReleaseUpdates(dir, fetch).ShouldNotify(next),
            "reminder only once after restart");
        service = new ReleaseUpdates(dir, () => { throw new IOException(); });
        Expect(await service.Check(false) == null, "offline");
        cache = ReleaseCache.Load(path);
        cache.LastSuccess = 0;
        now = new DateTime(cache.LastFailure, DateTimeKind.Utc);
        Expect(!cache.Due(now.AddHours(5)) && cache.Due(now.AddHours(6)), "failure backoff");
        File.WriteAllText(path, "{\"personal\":true}");
        Expect(!service.Remember(next, true, false) && File.ReadAllText(path) == "{\"personal\":true}", "protect unrelated file");
        Expect(!File.Exists(Path.Combine(dir, "config.json")), "no config writes");
    }
}
