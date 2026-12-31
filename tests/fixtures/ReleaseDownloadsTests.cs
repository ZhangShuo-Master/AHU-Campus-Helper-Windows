using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using AHU.CampusNetwork.Tray;
using Map = System.Collections.Generic.Dictionary<string,object>;

internal static partial class ReleaseUpdatesTests
{
    private const string ZipName = "AHU-Campus-Helper-Windows-v1.2.10.zip";
    private const string ReleasePath = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/download/v1.2.10/";
    private static string Digest(byte[] bytes)
    {
        using (var h = SHA256.Create()) return BitConverter.ToString(h.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
    }

    private static byte[] CreateZip(bool unsafePath, bool omitSetup = false)
    {
        using (var bytes = new MemoryStream())
        {
            using (var archive = new ZipArchive(bytes, ZipArchiveMode.Create, true))
            {
                var files = omitSetup
                    ? new[] { "安装.cmd", "scripts/Install-Release.ps1", "payload/Tray/CampusTray.exe" }
                    : new[] { "安装.cmd", "scripts/Install-Release.ps1", "scripts/CampusSetup.exe", "payload/Tray/CampusTray.exe" };
                foreach (string file in files)
                {
                    string folder = Path.GetFileNameWithoutExtension(ZipName);
                    var entry = archive.CreateEntry(folder + "/" + file, CompressionLevel.NoCompression);
                    entry.LastWriteTime = new DateTimeOffset(2020, 1, 1, 0, 0, 0, TimeSpan.Zero);
                    using (var stream = entry.Open())
                    {
                        var data = new byte[48000];
                        new Random(123).NextBytes(data);
                        stream.Write(data, 0, data.Length);
                    }
                }
                if (unsafePath) archive.CreateEntry(Path.GetFileNameWithoutExtension(ZipName) + "/../bad");
            }
            return bytes.ToArray();
        }
    }

    private sealed class Server : HttpMessageHandler
    {
        public readonly Dictionary<string, byte[]> Files = new Dictionary<string, byte[]>();
        internal readonly List<Map> Assets = new List<Map>();
        internal readonly Map Item = new Map();
        internal int Requests;
        internal string Redirect;
        internal bool Fail, Stall;
        internal readonly TaskCompletionSource<bool> Started = new TaskCompletionSource<bool>();
        internal Server(bool unsafePath = false, bool omitSetup = false)
        {
            Item["tag_name"] = "v1.2.10";
            Item["draft"] = Item["prerelease"] = false;
            Item["author"] = new Map { { "id", 279239150 } };
            Item["assets"] = Assets;
            Set("", CreateZip(unsafePath, omitSetup));
            Set(".sha256", Encoding.ASCII.GetBytes(Digest(Files[ZipName]) + "  " + ZipName + "\r\n"));
        }
        internal void Set(string suffix, byte[] bytes)
        {
            string name = ZipName + suffix;
            Files[name] = bytes;
            Assets.RemoveAll(a => (string)a["name"] == name);
            Assets.Add(new Map { { "name", name }, { "state", "uploaded" }, { "size", bytes.Length },
                { "digest", "sha256:" + Digest(bytes) }, { "browser_download_url", ReleasePath + name },
                { "uploader", new Map { { "id", 279239150 } } } });
        }
        internal ReleasePackage Package(byte[] cert = null)
        {
            return ReleasePackage.Select(Item, new Version("1.2.10"), cert);
        }
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Requests++;
            var uri = request.RequestUri;
            if (uri.Host == "github.com" && Redirect != null)
            {
                var moved = new HttpResponseMessage(HttpStatusCode.Redirect);
                moved.Headers.Location = new Uri(Redirect + Path.GetFileName(uri.AbsolutePath));
                return moved;
            }
            string name = Path.GetFileName(uri.AbsolutePath);
            if (name == ZipName)
            {
                Started.TrySetResult(true);
                if (Stall) await Task.Delay(10000, token);
            }
            if (Fail) return new HttpResponseMessage(HttpStatusCode.ServiceUnavailable);
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(Files[name]) };
        }
    }

    private sealed class Counts : IProgress<long>
    {
        internal long Last;
        internal int Updates;
        internal CancellationTokenSource Abort;
        public void Report(long value)
        {
            if (value <= Last) throw new Exception("Non-monotonic progress");
            Last = value;
            Updates++;
            if (Abort != null) Abort.Cancel();
        }
    }

    private static async Task Reject<T>(string dir, Server server, string name, byte[] cert = null) where T:Exception
    {
        bool rejected = false;
        try { await server.Package(cert).Download(dir, null, CancellationToken.None, server); }
        catch (T) { rejected = true; }
        Expect(rejected && Directory.GetFiles(dir).Length == 0, name);
    }

    private static async Task Downloads(string dir)
    {
        var folder = Directory.CreateDirectory(Path.Combine(dir, "下载 测试")).FullName;
        var server = new Server();
        Expect(server.Package() != null && server.Package().Size == server.Files[ZipName].Length, "official pair");
        Expect(server.Package(new byte[1]) == null, "never downgrade pinned release");
        server.Item["author"] = new Map { { "id", 100 } };
        Expect(server.Package() == null, "author ID");
        server = new Server();
        server.Assets[1]["uploader"] = new Map { { "id", 100 } };
        Expect(server.Package() == null, "checksum uploader");
        server = new Server();
        server.Assets.Add(server.Assets[0]);
        Expect(server.Package() == null, "ambiguous ZIP");
        server = new Server();
        server.Assets.RemoveAt(1);
        Expect(server.Package() == null, "missing checksum");
        foreach (var pair in new Map { { "name", "Source code.zip" }, { "browser_download_url", "https://example.invalid/" },
            { "size", 0 }, { "digest", "md5:bad" }, { "state", "starter" } })
        {
            server = new Server();
            server.Assets[0][pair.Key] = pair.Value;
            Expect(server.Package() == null, "bad " + pair.Key);
        }
        server = new Server();
        server.Assets[0]["size"] = 67108865;
        Expect(server.Package() == null, "size limit");
        foreach (var target in new[] { "http://release-assets.githubusercontent.com/", "https://example.invalid/",
            "https://release-assets.githubusercontent.com.evil.invalid/", "https://objects.githubusercontent.com:9999/",
            "https://evil@objects.githubusercontent.com/" })
        {
            server = new Server { Redirect = target };
            await Reject<InvalidDataException>(folder, server, "redirect " + target);
            Expect(server.Requests == 1, "never contacts foreign host");
        }
        server = new Server();
        server.Files[ZipName][55] ^= 1;
        await Reject<InvalidDataException>(folder, server, "bad ZIP digest");
        server = new Server();
        server.Files[ZipName + ".sha256"][0] ^= 1;
        await Reject<InvalidDataException>(folder, server, "bad checksum digest");
        server = new Server();
        server.Set(".sha256", Encoding.ASCII.GetBytes(Digest(server.Files[ZipName]) + "  other.zip"));
        await Reject<InvalidDataException>(folder, server, "mismatched file name");
        Expect(server.Requests == 1, "check manifest before ZIP");
        server = new Server();
        server.Files[ZipName] = new byte[10];
        await Reject<InvalidDataException>(folder, server, "truncated ZIP");
        await Reject<InvalidDataException>(folder, new Server(true), "traversal");
        await Reject<InvalidDataException>(folder, new Server(false, true), "missing setup wizard");
        await Reject<HttpRequestException>(folder, new Server { Fail = true }, "server failure");

        using (var key = new RSACng(2048))
        {
            var request = new CertificateRequest("CN=AHU unit test only", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            using (var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-1), DateTimeOffset.UtcNow.AddHours(1)))
            {
                server = new Server();
                byte[] signature = key.SignData(server.Files[ZipName + ".sha256"], HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                server.Set(".sha256.sig", signature);
                var signed = server.Package(cert.RawData);
                Expect(signed.Signed, "signature required");
                string saved = await signed.Download(folder, null, CancellationToken.None, server);
                Expect(File.Exists(saved) && server.Requests == 3, "valid detached signature");
                File.Delete(saved);
                server = new Server();
                signature[0] ^= 1;
                server.Set(".sha256.sig", signature);
                await Reject<CryptographicException>(folder, server, "forged signature with matching GitHub digest", cert.RawData);
                Expect(server.Requests == 2, "bad signature stops before ZIP");
            }
        }
        using (var cancel = new CancellationTokenSource())
        {
            server = new Server();
            bool stopped = false;
            try { await server.Package().Download(folder, new Counts { Abort = cancel }, cancel.Token, server); }
            catch (OperationCanceledException) { stopped = true; }
            Expect(stopped && Directory.GetFiles(folder).Length == 0, "cancel while streaming cleans partial");
        }
        server = new Server { Redirect = "https://release-assets.githubusercontent.com/files/" };
        var counts = new Counts();
        string path = await server.Package().Download(folder, counts, CancellationToken.None, server);
        Expect(counts.Updates > 1 && counts.Last == server.Files[ZipName].Length, "progress bytes");
        Expect(File.ReadAllBytes(path).SequenceEqual(server.Files[ZipName]) && server.Requests == 4, "retry with approved redirects");
        File.WriteAllText(path, "personal");
        server = new Server();
        bool collision = false;
        try { await server.Package().Download(folder, null, CancellationToken.None, server); }
        catch (IOException) { collision = true; }
        Expect(collision && File.ReadAllText(path) == "personal" && server.Requests == 0, "never overwrite");
        File.Delete(path);

        var release = Release("v1.2.10");
        release.Package = new Server().Package();
        var window = new UpdateWindow(new ReleaseUpdates(dir, () => release), release);
        var panel = (DockPanel)window.Content;
        var bar = (WrapPanel)panel.Children[0];
        var action = (Button)bar.Children[4];
        Expect(action.Visibility == Visibility.Visible && (string)action.Content == "下载安装包", "install asset offered");
        await window.SavePackage(folder, new Server { Fail = true });
        Expect((string)action.Content == "重试下载" && action.IsEnabled, "failure enables retry");
        server = new Server { Stall = true };
        var running = window.SavePackage(folder, server);
        await Task.WhenAny(server.Started.Task, Task.Delay(3000));
        Expect(server.Started.Task.IsCompleted && (string)action.Content == "取消下载", "cancel button active");
        action.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await running;
        Expect((string)action.Content == "重试下载" && Directory.GetFiles(folder).Length == 0, "cancel button cleanup");
        await window.SavePackage(folder, new Server());
        Expect((string)action.Content == "打开文件位置" && File.Exists(path), "retry success, no install");
        window.Close();
        File.Delete(path);
        var closing = new UpdateWindow(new ReleaseUpdates(dir, () => release), release);
        server = new Server { Stall = true };
        var pending = closing.SavePackage(folder, server);
        await Task.WhenAny(server.Started.Task, Task.Delay(3000));
        closing.Close();
        await pending;
        Expect(Directory.GetFiles(folder).Length == 0, "window close cancels pending download");

        await OneClickStagingAndUiTests(dir);
    }

    private static readonly string[] FullPackageFiles = new[]
    {
        "安装.cmd", "卸载.cmd", "使用说明.txt",
        "scripts/启动托盘.cmd", "scripts/CampusSetup.exe", "scripts/Install-Release.ps1", "scripts/Uninstall-Release.ps1",
        "payload/CampusNetwork.psm1", "payload/CampusStorage.psm1", "payload/CampusConfig.psm1",
        "payload/CampusDetection.psm1", "payload/CampusAuthentication.psm1", "payload/CampusCommands.psm1",
        "payload/CampusWorker.psm1", "payload/CampusDiagnostics.psm1", "payload/CampusInstall.psm1",
        "payload/Login.ps1", "payload/Worker.ps1", "payload/Invoke-CampusAuthentication.ps1",
        "payload/Runtime.ps1", "payload/Set-CampusCredential.ps1",
        "payload/bin/CampusPortal.exe", "payload/bin/Microsoft.Web.WebView2.Core.dll", "payload/bin/WebView2-LICENSE.txt",
        "payload/bin/x86/WebView2Loader.dll", "payload/bin/x64/WebView2Loader.dll", "payload/bin/arm64/WebView2Loader.dll",
        "payload/bin/CampusNetwork.Core.dll", "payload/Tray/CampusTray.exe", "payload/Tray/CampusNetwork.Core.dll"
    };

    private static byte[] CreateFullUpgradeZip(
        string versionTag,
        byte[] trayExeBytes,
        byte[] setupExeBytes,
        string omitRelative = null,
        string extraBadEntry = null,
        long bombZeroBytes = 0,
        int extraEntryCount = 0)
    {
        string folder = "AHU-Campus-Helper-Windows-v" + versionTag;
        using (var ms = new MemoryStream())
        {
            using (var archive = new ZipArchive(ms, ZipArchiveMode.Create, true))
            {
                foreach (string rel in FullPackageFiles)
                {
                    if (omitRelative != null && String.Equals(rel, omitRelative, StringComparison.OrdinalIgnoreCase)) continue;
                    var entry = archive.CreateEntry(folder + "/" + rel, CompressionLevel.Fastest);
                    entry.LastWriteTime = new DateTimeOffset(2025, 1, 1, 0, 0, 0, TimeSpan.Zero);
                    using (var s = entry.Open())
                    {
                        byte[] data;
                        if (rel == "payload/Tray/CampusTray.exe") data = trayExeBytes;
                        else if (rel == "scripts/CampusSetup.exe") data = setupExeBytes;
                        else data = Encoding.UTF8.GetBytes("stub:" + rel);
                        s.Write(data, 0, data.Length);
                    }
                }
                if (extraBadEntry != null)
                {
                    var bad = archive.CreateEntry(extraBadEntry, CompressionLevel.Fastest);
                    using (var s = bad.Open())
                    {
                        byte[] b = Encoding.ASCII.GetBytes("bad");
                        s.Write(b, 0, b.Length);
                    }
                }
                if (bombZeroBytes > 0)
                {
                    var bomb = archive.CreateEntry(folder + "/payload/bomb.dat", CompressionLevel.Optimal);
                    using (var s = bomb.Open())
                    {
                        byte[] zeros = new byte[65536];
                        long written = 0;
                        while (written < bombZeroBytes)
                        {
                            int chunk = (int)Math.Min(zeros.Length, bombZeroBytes - written);
                            s.Write(zeros, 0, chunk);
                            written += chunk;
                        }
                    }
                }
                for (int i = 0; i < extraEntryCount; i++)
                {
                    var e = archive.CreateEntry(folder + "/payload/f" + i + ".txt", CompressionLevel.NoCompression);
                    using (var s = e.Open()) { s.WriteByte(65); }
                }
            }
            return ms.ToArray();
        }
    }

    private static Server CreateUpgradeServer(string versionTag, byte[] zipBytes)
    {
        string name = "AHU-Campus-Helper-Windows-v" + versionTag + ".zip";
        string baseUrl = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/download/v" + versionTag + "/";
        var server = new Server();
        server.Item["tag_name"] = "v" + versionTag;
        server.Files.Clear();
        server.Assets.Clear();
        Action<string, byte[]> addAsset = (suffix, bytes) =>
        {
            string fn = name + suffix;
            server.Files[fn] = bytes;
            server.Assets.Add(new Map { { "name", fn }, { "state", "uploaded" }, { "size", bytes.Length },
                { "digest", "sha256:" + Digest(bytes) }, { "browser_download_url", baseUrl + fn },
                { "uploader", new Map { { "id", 279239150 } } } });
        };
        addAsset("", zipBytes);
        addAsset(".sha256", Encoding.ASCII.GetBytes(Digest(zipBytes) + "  " + name + "\r\n"));
        return server;
    }

    private static void CreateMockInstalledDir(string rootDir, byte[] trayExeBytes)
    {
        Directory.CreateDirectory(Path.Combine(rootDir, "Tray"));
        File.WriteAllBytes(Path.Combine(rootDir, "Tray\\CampusTray.exe"), trayExeBytes);
        File.WriteAllText(Path.Combine(rootDir, "Worker.ps1"), "# stub");
        File.WriteAllText(Path.Combine(rootDir, "CampusInstall.psm1"), "# stub");
    }

    private static async Task RejectStage<T>(ReleasePackage pkg, Version current, Server server, string stageRoot, string name) where T : Exception
    {
        bool rejected = false;
        try { await pkg.DownloadAndStage(current, null, CancellationToken.None, server, stageRoot); }
        catch (T) { rejected = true; }
        Expect(rejected && Directory.GetDirectories(stageRoot, "AHU-UpdateStage-*").Length == 0, name);
    }

    private static async Task OneClickStagingAndUiTests(string dir)
    {
        string stubs = Path.Combine(dir, "pe-stubs");
        byte[] tray1210 = File.ReadAllBytes(Path.Combine(stubs, "tray-1.2.10.exe"));
        byte[] tray129 = File.ReadAllBytes(Path.Combine(stubs, "tray-1.2.9.exe"));
        byte[] tray1211 = File.ReadAllBytes(Path.Combine(stubs, "tray-1.2.11.exe"));
        byte[] trayDev = File.ReadAllBytes(Path.Combine(stubs, "tray-dev.exe"));
        byte[] setupStub = File.ReadAllBytes(Path.Combine(stubs, "setup-stub.exe"));

        // 1. Read-only PE/version detection
        Expect(ReleasePackage.ReadBinaryReleaseVersion(Path.Combine(stubs, "tray-1.2.10.exe")) == new Version("1.2.10"), "read binary release version 1.2.10");
        Expect(ReleasePackage.ReadBinaryReleaseVersion(Path.Combine(stubs, "tray-dev.exe")) == null, "dev binary returns null version");
        string junkPe = Path.Combine(dir, "not-pe.exe");
        File.WriteAllBytes(junkPe, Encoding.ASCII.GetBytes("not a PE binary at all"));
        Expect(!ReleasePackage.IsValidDotNetPe(junkPe) && ReleasePackage.ReadBinaryReleaseVersion(junkPe) == null, "reject non-PE file");

        // 2. Eligibility checks: installed dir, dev build, anti-downgrade, source tree markers
        string installedDir = Path.Combine(dir, "已安装 目录");
        CreateMockInstalledDir(installedDir, tray129);
        Expect(ReleasePackage.CheckUpgradeEligibility(installedDir, new Version("1.2.9"), new Version("1.2.10")).Allowed, "installed dir eligible");
        var devElig = ReleasePackage.CheckUpgradeEligibility(installedDir, null, new Version("1.2.10"));
        Expect(!devElig.Allowed && devElig.IsDevBuild && devElig.Reason.Contains("开发构建"), "dev build ineligible");
        Expect(!ReleasePackage.CheckUpgradeEligibility(installedDir, new Version("1.2.9"), new Version("1.2.9")).Allowed, "same version blocked");
        Expect(!ReleasePackage.CheckUpgradeEligibility(installedDir, new Version("1.2.9"), new Version("1.2.8")).Allowed, "older version blocked");

        foreach (string marker in new[] { "Build-All.ps1", "Package-Release.ps1", ".git" })
        {
            string srcDir = Path.Combine(dir, "src-marker-" + marker.Replace(".", "_"));
            CreateMockInstalledDir(srcDir, tray129);
            if (marker == ".git") Directory.CreateDirectory(Path.Combine(srcDir, marker));
            else File.WriteAllText(Path.Combine(srcDir, marker), "marker");
            var srcElig = ReleasePackage.CheckUpgradeEligibility(srcDir, new Version("1.2.9"), new Version("1.2.10"));
            Expect(!srcElig.Allowed && srcElig.IsSourceDirectory && srcElig.Reason.Contains("源码目录"), "source dir blocked: " + marker);
        }
        // Parent repo layout (<repo>/src with Build-All.ps1 in <repo>)
        string fakeRepo = Path.Combine(dir, "fake-repo");
        string fakeSrc = Path.Combine(fakeRepo, "src");
        CreateMockInstalledDir(fakeSrc, tray129);
        File.WriteAllText(Path.Combine(fakeRepo, "Build-All.ps1"), "# repo root");
        var parentSrcElig = ReleasePackage.CheckUpgradeEligibility(fakeSrc, new Version("1.2.9"), new Version("1.2.10"));
        Expect(!parentSrcElig.Allowed && parentSrcElig.IsSourceDirectory, "repo/src parent source tree blocked");

        // 3. Stage temp root & DownloadAndStage security checks
        string stageTemp = Directory.CreateDirectory(Path.Combine(dir, "st")).FullName;

        // 3a. Valid complete package stages cleanly and reports stages
        byte[] goodZip = CreateFullUpgradeZip("1.2.10", tray1210, setupStub);
        var goodServer = CreateUpgradeServer("1.2.10", goodZip);
        var stagesSeen = new List<UpgradeStage>();
        var stageProgress = new Progress<UpgradeProgress>(p => { if (p != null) stagesSeen.Add(p.Stage); });
        StagedRelease staged = await goodServer.Package().DownloadAndStage(new Version("1.2.9"), stageProgress, CancellationToken.None, goodServer, stageTemp);
        Expect(staged != null && staged.Version == new Version("1.2.10") && staged.BinaryVersion == new Version("1.2.10") &&
            File.Exists(staged.SetupExePath) && Directory.Exists(staged.StageBase), "valid package staged");
        Expect(ReleasePackage.IsOwnedStageDirectoryPath(staged.StageBase, stageTemp), "owned stage dir matches format");
        Expect(ReleasePackage.TryCleanupStageDirectory(staged.StageBase, stageTemp) && !Directory.Exists(staged.StageBase), "cleanup owned stage dir");

        // 3b. Anti-downgrade pre-check before HTTP request
        byte[] sameZip = CreateFullUpgradeZip("1.2.9", tray129, setupStub);
        var sameServer = CreateUpgradeServer("1.2.9", sameZip);
        var samePkg = ReleasePackage.Select(sameServer.Item, new Version("1.2.9"), null);
        await RejectStage<InvalidDataException>(samePkg, new Version("1.2.9"), sameServer, stageTemp, "reject same version before download");
        Expect(sameServer.Requests == 0, "anti-downgrade makes zero HTTP requests");

        // 3c. Binary version mismatch / downgrade / dev / non-PE inside ZIP
        var wrongVerServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", tray129, setupStub));
        await RejectStage<InvalidDataException>(wrongVerServer.Package(), new Version("1.2.9"), wrongVerServer, stageTemp, "reject downgraded binary inside zip");
        var newerMismatchServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", tray1211, setupStub));
        await RejectStage<InvalidDataException>(newerMismatchServer.Package(), new Version("1.2.9"), newerMismatchServer, stageTemp, "reject mismatched binary version inside zip");
        var devBinServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", trayDev, setupStub));
        await RejectStage<InvalidDataException>(devBinServer.Package(), new Version("1.2.9"), devBinServer, stageTemp, "reject dev binary inside zip");
        var junkBinServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", Encoding.ASCII.GetBytes("junk"), setupStub));
        await RejectStage<InvalidDataException>(junkBinServer.Package(), new Version("1.2.9"), junkBinServer, stageTemp, "reject non-PE tray inside zip");
        var junkSetupServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", tray1210, Encoding.ASCII.GetBytes("junk")));
        await RejectStage<InvalidDataException>(junkSetupServer.Package(), new Version("1.2.9"), junkSetupServer, stageTemp, "reject non-PE setup inside zip");

        // 3d. Missing critical payload file
        var missingPsmServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", tray1210, setupStub, "payload/CampusInstall.psm1"));
        await RejectStage<InvalidDataException>(missingPsmServer.Package(), new Version("1.2.9"), missingPsmServer, stageTemp, "reject missing CampusInstall.psm1");

        // 3e. Zip-Slip & reserved Windows name
        var slipServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", tray1210, setupStub, null, "AHU-Campus-Helper-Windows-v1.2.10/scripts/../../evil.txt"));
        await RejectStage<InvalidDataException>(slipServer.Package(), new Version("1.2.9"), slipServer, stageTemp, "reject zip-slip traversal");
        var reservedServer = CreateUpgradeServer("1.2.10", CreateFullUpgradeZip("1.2.10", tray1210, setupStub, null, "AHU-Campus-Helper-Windows-v1.2.10/payload/CON.txt"));
        await RejectStage<InvalidDataException>(reservedServer.Package(), new Version("1.2.9"), reservedServer, stageTemp, "reject windows reserved device name");

        // 3f. Zip Bomb (single entry > 64 MiB, cumulative total > 128 MiB across multiple entries, & entry count > 256)
        byte[] sizeBombZip = CreateFullUpgradeZip("1.2.10", tray1210, setupStub, null, null, 130L * 1024 * 1024, 0);
        Expect(sizeBombZip.Length < 1024 * 1024, "zip bomb compressed payload stays small");
        var sizeBombServer = CreateUpgradeServer("1.2.10", sizeBombZip);
        await RejectStage<InvalidDataException>(sizeBombServer.Package(), new Version("1.2.9"), sizeBombServer, stageTemp, "reject zip bomb > 128 MiB");

        // Multi-entry cumulative zip bomb (3 x 46 MiB = 138 MiB > 128 MiB, each below 64 MiB single-entry cap)
        byte[] multiBombZip;
        using (var ms = new MemoryStream())
        {
            using (var archive = new ZipArchive(ms, ZipArchiveMode.Create, true))
            {
                string folder = "AHU-Campus-Helper-Windows-v1.2.10";
                foreach (string rel in FullPackageFiles)
                {
                    var entry = archive.CreateEntry(folder + "/" + rel, CompressionLevel.Fastest);
                    using (var s = entry.Open())
                    {
                        byte[] data = rel == "payload/Tray/CampusTray.exe" ? tray1210 : (rel == "scripts/CampusSetup.exe" ? setupStub : Encoding.UTF8.GetBytes("stub:" + rel));
                        s.Write(data, 0, data.Length);
                    }
                }
                byte[] zeros = new byte[65536];
                for (int b = 0; b < 3; b++)
                {
                    var be = archive.CreateEntry(folder + "/payload/multi-bomb-" + b + ".dat", CompressionLevel.Optimal);
                    using (var s = be.Open())
                    {
                        long written = 0;
                        while (written < 46L * 1024 * 1024)
                        {
                            s.Write(zeros, 0, zeros.Length);
                            written += zeros.Length;
                        }
                    }
                }
            }
            multiBombZip = ms.ToArray();
        }
        var multiBombServer = CreateUpgradeServer("1.2.10", multiBombZip);
        await RejectStage<InvalidDataException>(multiBombServer.Package(), new Version("1.2.9"), multiBombServer, stageTemp, "reject cumulative multi-entry zip bomb > 128 MiB");

        byte[] countBombZip = CreateFullUpgradeZip("1.2.10", tray1210, setupStub, null, null, 0, 240);
        var countBombServer = CreateUpgradeServer("1.2.10", countBombZip);
        await RejectStage<InvalidDataException>(countBombServer.Package(), new Version("1.2.9"), countBombServer, stageTemp, "reject entry count > 256");

        // 3g. Signed client rejects unsigned / forged signature for upgrade staging, accepts valid signature
        using (var key = new RSACng(2048))
        {
            var req = new CertificateRequest("CN=AHU upgrade test only", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            using (var cert = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-1), DateTimeOffset.UtcNow.AddHours(1)))
            {
                var unsignedServer = CreateUpgradeServer("1.2.10", goodZip);
                Expect(unsignedServer.Package(cert.RawData) == null, "signed client refuses unsigned upgrade");

                var forgedServer = CreateUpgradeServer("1.2.10", goodZip);
                byte[] sig = key.SignData(forgedServer.Files[ZipName + ".sha256"], HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                byte[] badSig = (byte[])sig.Clone();
                badSig[0] ^= 1;
                forgedServer.Set(".sha256.sig", badSig);
                await RejectStage<CryptographicException>(forgedServer.Package(cert.RawData), new Version("1.2.9"), forgedServer, stageTemp, "signed client rejects forged signature upgrade");
                Expect(forgedServer.Requests == 2, "forged signature stops before ZIP download");

                var signedGoodServer = CreateUpgradeServer("1.2.10", goodZip);
                signedGoodServer.Set(".sha256.sig", sig);
                StagedRelease signedStaged = await signedGoodServer.Package(cert.RawData).DownloadAndStage(new Version("1.2.9"), null, CancellationToken.None, signedGoodServer, stageTemp);
                Expect(signedStaged != null && signedStaged.BinaryVersion == new Version("1.2.10"), "signed client accepts valid signed upgrade");
                Expect(ReleasePackage.TryCleanupStageDirectory(signedStaged.StageBase, stageTemp), "cleanup signed stage dir");
            }
        }

        // 3h. Reparse point protection (stage temp junction & non-owned cleanup refusal)
        string personalDir = Directory.CreateDirectory(Path.Combine(stageTemp, "PersonalKeep")).FullName;
        string personalFile = Path.Combine(personalDir, "keep.txt");
        File.WriteAllText(personalFile, "do not delete");
        Expect(!ReleasePackage.TryCleanupStageDirectory(personalDir, stageTemp) && File.Exists(personalFile), "refuse non-owned dir cleanup");
        string badNameDir = Directory.CreateDirectory(Path.Combine(stageTemp, "AHU-UpdateStage-custom")).FullName;
        File.WriteAllText(Path.Combine(badNameDir, "keep2.txt"), "keep");
        Expect(!ReleasePackage.TryCleanupStageDirectory(badNameDir, stageTemp) && Directory.Exists(badNameDir), "refuse malformed stage dir name");

        // Direct-child TEMP enforcement: nested subdirectory %TEMP%\sub\AHU-UpdateStage-<32hex> must be refused
        string nestedParent = Directory.CreateDirectory(Path.Combine(stageTemp, "nested-sub")).FullName;
        string nestedStage = Directory.CreateDirectory(Path.Combine(nestedParent, "AHU-UpdateStage-" + Guid.NewGuid().ToString("N"))).FullName;
        string nestedKeepFile = Path.Combine(nestedStage, "nested-keep.txt");
        File.WriteAllText(nestedKeepFile, "must not delete nested stage");
        Expect(!ReleasePackage.IsOwnedStageDirectoryPath(nestedStage, stageTemp), "refuse nested non-direct child stage dir");
        Expect(!ReleasePackage.TryCleanupStageDirectory(nestedStage, stageTemp) && File.Exists(nestedKeepFile), "never cleanup nested non-direct child stage dir");
        Directory.Delete(nestedParent, true);

        // Program.PsQuote must safely escape ASCII U+0027 and Unicode curly single quotes U+2018..U+201B without AST escape
        foreach (char q in new[] { '\'', '\u2018', '\u2019', '\u201A', '\u201B' })
        {
            string adversarial = "O" + q + "Brien; $injected=777; " + q + "end";
            string quoted = Program.PsQuote(adversarial);
            System.Management.Automation.Language.Token[] psTokens;
            System.Management.Automation.Language.ParseError[] psErrors;
            var ast = System.Management.Automation.Language.Parser.ParseInput(quoted, out psTokens, out psErrors);
            var exprAst = ast.EndBlock.Statements.Count == 1
                ? ((System.Management.Automation.Language.PipelineAst)ast.EndBlock.Statements[0]).PipelineElements[0] as System.Management.Automation.Language.CommandExpressionAst
                : null;
            var strAst = exprAst != null ? exprAst.Expression as System.Management.Automation.Language.StringConstantExpressionAst : null;
            Expect(psErrors.Length == 0 && ast.EndBlock.Statements.Count == 1 && strAst != null && strAst.Value == adversarial,
                "PsQuote blocks AST escape for U+" + ((int)q).ToString("X4"));
        }

        // Deep %TEMP% pre-flight MAX_PATH check (140-char & 220-char temp roots rejected before any HTTP request with actionable copy)
        foreach (int targetTempLen in new[] { 140, 220 })
        {
            string deepTemp = stageTemp;
            int segIdx = 0;
            while (deepTemp.Length < targetTempLen)
            {
                int need = targetTempLen - deepTemp.Length - 1;
                int segLen = Math.Min(24, Math.Max(4, need));
                deepTemp = Path.Combine(deepTemp, "d" + segIdx + new string('a', Math.Max(1, segLen - 2)));
                segIdx++;
            }
            var deepServer = CreateUpgradeServer("1.2.10", goodZip);
            string deepErr = null;
            try { await deepServer.Package().DownloadAndStage(new Version("1.2.9"), null, CancellationToken.None, deepServer, deepTemp); }
            catch (InvalidDataException ex) { deepErr = ex.Message; }
            Expect(deepServer.Requests == 0 && deepErr != null &&
                deepErr.Contains("260") && deepErr.Contains("仅下载安装包") && deepErr.Contains("安装.cmd") &&
                !deepErr.Contains("命名校验失败"),
                "pre-flight deep TEMP length " + targetTempLen + " rejected before download with actionable Chinese guidance");
        }

        string junctionStage = Path.Combine(stageTemp, "AHU-UpdateStage-" + Guid.NewGuid().ToString("N"));
        var mkj = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe", "/c mklink /J \"" + junctionStage + "\" \"" + personalDir + "\"")
        { UseShellExecute = false, CreateNoWindow = true });
        mkj.WaitForExit();
        Expect(mkj.ExitCode == 0 && Directory.Exists(junctionStage), "created test junction");
        try
        {
            Expect(!ReleasePackage.IsOwnedStageDirectoryPath(junctionStage, stageTemp), "junction rejected as stage dir");
            Expect(!ReleasePackage.TryCleanupStageDirectory(junctionStage, stageTemp) && File.Exists(personalFile), "never delete through junction");
            await RejectStage<InvalidDataException>(CreateUpgradeServer("1.2.10", goodZip).Package(), new Version("1.2.9"), CreateUpgradeServer("1.2.10", goodZip), junctionStage, "reject junction as temp root");
        }
        finally
        {
            try { Directory.Delete(junctionStage, false); } catch { }
        }

        // 3i. Stale stage directory cleanup (empty & old cleaned, fresh non-empty & non-owned preserved)
        string emptyStale = Directory.CreateDirectory(Path.Combine(stageTemp, "AHU-UpdateStage-" + Guid.NewGuid().ToString("N"))).FullName;
        string freshActive = Directory.CreateDirectory(Path.Combine(stageTemp, "AHU-UpdateStage-" + Guid.NewGuid().ToString("N"))).FullName;
        File.WriteAllText(Path.Combine(freshActive, "active.txt"), "in use");
        string oldStale = Directory.CreateDirectory(Path.Combine(stageTemp, "AHU-UpdateStage-" + Guid.NewGuid().ToString("N"))).FullName;
        File.WriteAllText(Path.Combine(oldStale, "old.txt"), "stale");
        Directory.SetLastWriteTimeUtc(oldStale, DateTime.UtcNow.AddHours(-2));
        int cleanedCount = ReleasePackage.CleanupStaleStageDirectories(stageTemp, TimeSpan.FromMinutes(30));
        Expect(cleanedCount == 2 && !Directory.Exists(emptyStale) && !Directory.Exists(oldStale) && Directory.Exists(freshActive) && Directory.Exists(personalDir) && Directory.Exists(badNameDir), "stale stage cleanup precision");
        Expect(ReleasePackage.TryCleanupStageDirectory(freshActive, stageTemp), "cleanup fresh stage dir");
        Directory.Delete(badNameDir, true);
        Directory.Delete(personalDir, true);

        // 4. UpdateWindow UI tests for dev build, source dir, confirmation decline, cancel, fail/retry & handoff
        var rel1210 = Release("v1.2.10");
        rel1210.Package = CreateUpgradeServer("1.2.10", goodZip).Package();

        var devWin = new UpdateWindow(new ReleaseUpdates(installedDir, () => rel1210, null, true), rel1210);
        Expect(devWin.UpgradeButton.Visibility == Visibility.Visible && !devWin.UpgradeButton.IsEnabled &&
            devWin.TransferText.Text.Contains("开发构建"), "dev build disables one-click upgrade in UI");
        devWin.Close();

        string srcUiDir = Path.Combine(dir, "src-ui-test");
        CreateMockInstalledDir(srcUiDir, tray129);
        File.WriteAllText(Path.Combine(srcUiDir, "Build-All.ps1"), "# src");
        var srcWin = new UpdateWindow(new ReleaseUpdates(srcUiDir, () => rel1210), rel1210);
        Expect(!srcWin.UpgradeButton.IsEnabled && srcWin.DownloadButton.IsEnabled && srcWin.TransferText.Text.Contains("源码目录"),
            "source dir disables one-click upgrade but keeps manual download");
        srcWin.Close();

        var uiWin = new UpdateWindow(new ReleaseUpdates(installedDir, () => rel1210), rel1210);
        uiWin.StageTempRootOverride = stageTemp;
        uiWin.WorkerRunningOverride = true;
        Expect(uiWin.UpgradeButton.Visibility == Visibility.Visible && uiWin.UpgradeButton.IsEnabled &&
            (string)uiWin.UpgradeButton.Content == "立即更新" &&
            (string)uiWin.DownloadButton.Content == "仅下载安装包", "eligible installed dir offers one-click upgrade and manual download");

        // 4a. Declining confirmation makes zero requests
        string capturedConfirm = null;
        var declineServer = CreateUpgradeServer("1.2.10", goodZip);
        uiWin.ConfirmUpgradeHook = msg => { capturedConfirm = msg; return false; };
        bool declinedResult = await uiWin.StartOneClickUpgrade(declineServer);
        Expect(!declinedResult && declineServer.Requests == 0 && capturedConfirm != null &&
            capturedConfirm.Contains(installedDir) && capturedConfirm.Contains("多账号"), "declining confirmation aborts cleanly");

        // 4b. Failed upgrade cleans temp and switches button to Retry
        uiWin.ConfirmUpgradeHook = msg => true;
        var failUpgradeServer = CreateUpgradeServer("1.2.10", goodZip);
        failUpgradeServer.Fail = true;
        bool failedResult = await uiWin.StartOneClickUpgrade(failUpgradeServer);
        Expect(!failedResult && (string)uiWin.UpgradeButton.Content == "重试升级" && uiWin.UpgradeButton.IsEnabled &&
            Directory.GetDirectories(stageTemp, "AHU-UpdateStage-*").Length == 0, "failed upgrade cleans stage and enables retry");

        // 4c. Cancelling stalled upgrade cleans stage
        var stallUpgradeServer = CreateUpgradeServer("1.2.10", goodZip);
        stallUpgradeServer.Stall = true;
        var cancelTask = uiWin.StartOneClickUpgrade(stallUpgradeServer);
        await Task.WhenAny(stallUpgradeServer.Started.Task, Task.Delay(3000));
        Expect(stallUpgradeServer.Started.Task.IsCompleted && (string)uiWin.UpgradeButton.Content == "取消升级", "cancel upgrade button active");
        uiWin.UpgradeButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        bool cancelledResult = await cancelTask;
        Expect(!cancelledResult && Directory.GetDirectories(stageTemp, "AHU-UpdateStage-*").Length == 0, "cancel upgrade cleans stage");

        // 4d. Launch failure cleans stage
        uiWin.LaunchUpgradeHook = (s, rootPath, workerOn) => { throw new IOException("launch failed"); };
        bool launchFailResult = await uiWin.StartOneClickUpgrade(CreateUpgradeServer("1.2.10", goodZip));
        Expect(!launchFailResult && Directory.GetDirectories(stageTemp, "AHU-UpdateStage-*").Length == 0, "handoff launch failure cleans stage");

        // 4d2. Deep 220-char TEMP in UI surfaces actionable Chinese manual-download hint before any HTTP request
        string uiDeepTemp = stageTemp;
        while (uiDeepTemp.Length < 220) uiDeepTemp = Path.Combine(uiDeepTemp, "deep-temp-segment-01");
        uiWin.StageTempRootOverride = uiDeepTemp;
        var uiDeepServer = CreateUpgradeServer("1.2.10", goodZip);
        bool uiDeepResult = await uiWin.StartOneClickUpgrade(uiDeepServer);
        Expect(!uiDeepResult && uiDeepServer.Requests == 0 &&
            uiWin.TransferText.Text.Contains("仅下载安装包") && uiWin.TransferText.Text.Contains("安装.cmd") &&
            !uiWin.TransferText.Text.Contains("命名校验失败"),
            "UI deep TEMP shows manual download guidance with zero HTTP requests");
        uiWin.StageTempRootOverride = stageTemp;

        // 4e. Successful handoff passes staged release + worker flag + exits tray
        StagedRelease handedStaged = null;
        string handedRoot = null;
        bool handedWorker = false;
        bool exitedTray = false;
        uiWin.LaunchUpgradeHook = (s, rootPath, workerOn) => { handedStaged = s; handedRoot = rootPath; handedWorker = workerOn; };
        uiWin.ExitAfterHandoffHook = () => { exitedTray = true; uiWin.Close(); };
        bool okResult = await uiWin.StartOneClickUpgrade(CreateUpgradeServer("1.2.10", goodZip));
        Expect(okResult && exitedTray && handedStaged != null && handedRoot == installedDir && handedWorker &&
            Directory.Exists(handedStaged.StageBase), "successful handoff transfers stage and exits tray");

        string builtArgs = ReleaseUpgrader.BuildUpgradeArguments(handedStaged, installedDir, 4321, 987654321L, true, true);
        Expect(builtArgs.Contains("-OneClickUpgrade") && builtArgs.Contains("-PreserveExistingSystemEntries") &&
            builtArgs.Contains("-WaitPid 4321") && builtArgs.Contains("-RestoreWorkerRunning true") &&
            builtArgs.Contains(installedDir) && builtArgs.Contains(handedStaged.StageBase), "upgrade CLI arguments formatted");
        Expect(ReleasePackage.TryCleanupStageDirectory(handedStaged.StageBase, stageTemp), "cleanup test handed stage");

        await DualChannelSetupExeTests(dir, stageTemp, installedDir, tray1210, tray129, setupStub, goodZip);
    }

    private static byte[] CompileTestSetupExe(string workDir, string tag, string infoVersion, byte[] embeddedZipBytes)
    {
        string csc = Path.Combine(System.Runtime.InteropServices.RuntimeEnvironment.GetRuntimeDirectory(), "csc.exe");
        string sub = Directory.CreateDirectory(Path.Combine(workDir, "exe-" + tag + "-" + Guid.NewGuid().ToString("N").Substring(0, 6))).FullName;
        string csPath = Path.Combine(sub, "StubSetup.cs");
        string outPath = Path.Combine(sub, "StubSetup.exe");
        string attr = infoVersion != null
            ? ("[assembly: System.Reflection.AssemblyInformationalVersion(\"" + infoVersion + "\")]")
            : "";
        File.WriteAllText(csPath, attr + "\r\nclass StubSetup { static void Main() {} }\r\n", new UTF8Encoding(false));
        var args = new List<string> { "/nologo", "/target:exe", "/out:\"" + outPath + "\"" };
        if (embeddedZipBytes != null)
        {
            string resZip = Path.Combine(sub, "embedded.zip");
            File.WriteAllBytes(resZip, embeddedZipBytes);
            args.Add("/resource:\"" + resZip + "\"," + ReleasePackage.EmbeddedZipResourceName);
        }
        args.Add("\"" + csPath + "\"");
        var psi = new System.Diagnostics.ProcessStartInfo(csc, String.Join(" ", args.ToArray()))
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        using (var proc = System.Diagnostics.Process.Start(psi))
        {
            string so = proc.StandardOutput.ReadToEnd();
            string se = proc.StandardError.ReadToEnd();
            proc.WaitForExit();
            if (proc.ExitCode != 0 || !File.Exists(outPath))
                throw new Exception("CompileTestSetupExe failed: " + so + " " + se);
        }
        return File.ReadAllBytes(outPath);
    }

    private static Server CreateDualChannelServer(string versionTag, byte[] setupExeBytes, byte[] zipBytes, bool includeSetupSha = true, bool includeZipSha = true)
    {
        string baseUrl = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/download/v" + versionTag + "/";
        var server = new Server();
        server.Item["tag_name"] = "v" + versionTag;
        server.Files.Clear();
        server.Assets.Clear();
        Action<string, byte[]> addAsset = (fn, bytes) =>
        {
            server.Files[fn] = bytes;
            server.Assets.Add(new Map { { "name", fn }, { "state", "uploaded" }, { "size", bytes.Length },
                { "digest", "sha256:" + Digest(bytes) }, { "browser_download_url", baseUrl + fn },
                { "uploader", new Map { { "id", 279239150 } } } });
        };
        if (setupExeBytes != null)
        {
            string exeName = "AHU-Campus-Helper-Windows-v" + versionTag + "-Setup.exe";
            addAsset(exeName, setupExeBytes);
            if (includeSetupSha)
                addAsset(exeName + ".sha256", Encoding.ASCII.GetBytes(Digest(setupExeBytes) + "  " + exeName + "\r\n"));
        }
        if (zipBytes != null)
        {
            string zipName = "AHU-Campus-Helper-Windows-v" + versionTag + ".zip";
            addAsset(zipName, zipBytes);
            if (includeZipSha)
                addAsset(zipName + ".sha256", Encoding.ASCII.GetBytes(Digest(zipBytes) + "  " + zipName + "\r\n"));
        }
        return server;
    }

    private static async Task DualChannelSetupExeTests(
        string dir,
        string stageTemp,
        string installedDir,
        byte[] tray1210,
        byte[] tray129,
        byte[] setupStub,
        byte[] goodZip)
    {
        string exeBuildDir = Directory.CreateDirectory(Path.Combine(dir, "dual-build")).FullName;
        byte[] goodSetupExe = CompileTestSetupExe(exeBuildDir, "good", "1.2.10", goodZip);

        // 1. Pure read-only ECMA-335 PE resource extraction matches embedded ZIP byte-for-byte
        using (var ms = new MemoryStream(goodSetupExe, false))
        {
            long off, len;
            bool located = ReleasePackage.TryLocateEmbeddedResource(ms, ReleasePackage.EmbeddedZipResourceName, out off, out len);
            Expect(located && len == goodZip.Length, "read-only PE parser locates embedded ZIP resource");
            byte[] extracted = new byte[len];
            ms.Position = off;
            ms.Read(extracted, 0, extracted.Length);
            Expect(extracted.SequenceEqual(goodZip), "embedded ZIP bytes extracted bit-for-bit identically");
        }

        // 2. Dual Release (Setup.exe + ZIP): prefers Setup.exe, and explicit Zip selector still works
        var dualServer = CreateDualChannelServer("1.2.10", goodSetupExe, goodZip);
        var dualSelected = dualServer.Package();
        Expect(dualSelected != null && dualSelected.IsSetupExe &&
            dualSelected.Name == "AHU-Campus-Helper-Windows-v1.2.10-Setup.exe" &&
            dualSelected.PackageFolderName == "AHU-Campus-Helper-Windows-v1.2.10",
            "dual release prefers Setup.exe");
        var explicitZip = ReleasePackage.Select(dualServer.Item, new Version("1.2.10"), null, ReleaseAssetKind.Zip);
        Expect(explicitZip != null && !explicitZip.IsSetupExe &&
            explicitZip.Name == "AHU-Campus-Helper-Windows-v1.2.10.zip",
            "dual release still supports explicit Zip channel");

        // 3. Fallback when Setup.exe is missing .sha256 while ZIP + .sha256 are complete
        var fallbackServer = CreateDualChannelServer("1.2.10", goodSetupExe, goodZip, includeSetupSha: false, includeZipSha: true);
        var fallbackPkg = fallbackServer.Package();
        Expect(fallbackPkg != null && !fallbackPkg.IsSetupExe &&
            fallbackPkg.Name == "AHU-Campus-Helper-Windows-v1.2.10.zip",
            "missing Setup.exe sha256 gracefully falls back to ZIP");

        // 4. EXE-only Release (NO ZIP at all!): Download + DownloadAndStage + UpdateWindow UI
        var exeOnlyServer = CreateDualChannelServer("1.2.10", goodSetupExe, null);
        var exeOnlyPkg = exeOnlyServer.Package();
        Expect(exeOnlyPkg != null && exeOnlyPkg.IsSetupExe, "EXE-only release selected cleanly");

        string exeDlDir = Directory.CreateDirectory(Path.Combine(dir, "exe-dl")).FullName;
        string savedExe = await exeOnlyPkg.Download(exeDlDir, null, CancellationToken.None, exeOnlyServer);
        Expect(File.Exists(savedExe) && Path.GetFileName(savedExe) == "AHU-Campus-Helper-Windows-v1.2.10-Setup.exe" &&
            File.ReadAllBytes(savedExe).SequenceEqual(goodSetupExe),
            "EXE-only manual download verifies and saves Setup.exe");
        File.Delete(savedExe);

        // UpdateWindow manual download copy mentions double-click setup exe rather than unzip+cmd
        var exeRel = Release("v1.2.10");
        exeRel.Package = CreateDualChannelServer("1.2.10", goodSetupExe, null).Package();
        var exeWin = new UpdateWindow(new ReleaseUpdates(installedDir, () => exeRel), exeRel);
        Expect(exeWin.TransferText.Text.Contains("单文件安装程序"), "UpdateWindow identifies single-file Setup.exe");
        await exeWin.SavePackage(exeDlDir, CreateDualChannelServer("1.2.10", goodSetupExe, null));
        Expect(exeWin.TransferText.Text.Contains("直接双击该安装程序") && !exeWin.TransferText.Text.Contains("安装.cmd"),
            "UpdateWindow Setup.exe download copy guides double-click install");
        exeWin.Close();
        File.Delete(Path.Combine(exeDlDir, "AHU-Campus-Helper-Windows-v1.2.10-Setup.exe"));

        // EXE-only one-click DownloadAndStage extracts embedded ZIP, validates all 30 files + CampusTray version, deletes temp exe
        var exeStageServer = CreateDualChannelServer("1.2.10", goodSetupExe, null);
        StagedRelease exeStaged = await exeStageServer.Package().DownloadAndStage(new Version("1.2.9"), null, CancellationToken.None, exeStageServer, stageTemp);
        Expect(exeStaged != null && exeStaged.Version == new Version("1.2.10") &&
            exeStaged.BinaryVersion == new Version("1.2.10") &&
            File.Exists(exeStaged.SetupExePath) &&
            Directory.GetFiles(exeStaged.StageBase, "*.part").Length == 0,
            "EXE-only one-click DownloadAndStage stages verified release cleanly");
        Expect(ReleasePackage.TryCleanupStageDirectory(exeStaged.StageBase, stageTemp), "cleanup EXE-staged dir");

        // 5. Signed EXE-only Release (unsigned refused, forged signature stops before download, valid signature succeeds)
        using (var key = new RSACng(2048))
        {
            var req = new CertificateRequest("CN=AHU exe sign test", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            using (var cert = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-1), DateTimeOffset.UtcNow.AddHours(1)))
            {
                var unsignedExeSrv = CreateDualChannelServer("1.2.10", goodSetupExe, null);
                Expect(unsignedExeSrv.Package(cert.RawData) == null, "signed client refuses unsigned Setup.exe");

                string exeShaKey = "AHU-Campus-Helper-Windows-v1.2.10-Setup.exe.sha256";
                byte[] exeSig = key.SignData(unsignedExeSrv.Files[exeShaKey], HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);

                var forgedExeSrv = CreateDualChannelServer("1.2.10", goodSetupExe, null);
                byte[] badExeSig = (byte[])exeSig.Clone();
                badExeSig[0] ^= 1;
                string sigName = exeShaKey + ".sig";
                forgedExeSrv.Files[sigName] = badExeSig;
                forgedExeSrv.Assets.Add(new Map { { "name", sigName }, { "state", "uploaded" }, { "size", badExeSig.Length },
                    { "digest", "sha256:" + Digest(badExeSig) }, { "browser_download_url", ReleasePath + sigName },
                    { "uploader", new Map { { "id", 279239150 } } } });
                await RejectStage<CryptographicException>(forgedExeSrv.Package(cert.RawData), new Version("1.2.9"), forgedExeSrv, stageTemp, "signed Setup.exe rejects forged signature");
                Expect(forgedExeSrv.Requests == 2, "forged Setup.exe signature stops before EXE download");

                var signedExeSrv = CreateDualChannelServer("1.2.10", goodSetupExe, null);
                signedExeSrv.Files[sigName] = exeSig;
                signedExeSrv.Assets.Add(new Map { { "name", sigName }, { "state", "uploaded" }, { "size", exeSig.Length },
                    { "digest", "sha256:" + Digest(exeSig) }, { "browser_download_url", ReleasePath + sigName },
                    { "uploader", new Map { { "id", 279239150 } } } });
                StagedRelease signedExeStaged = await signedExeSrv.Package(cert.RawData).DownloadAndStage(new Version("1.2.9"), null, CancellationToken.None, signedExeSrv, stageTemp);
                Expect(signedExeStaged != null && signedExeStaged.BinaryVersion == new Version("1.2.10"), "signed Setup.exe stages cleanly");
                Expect(ReleasePackage.TryCleanupStageDirectory(signedExeStaged.StageBase, stageTemp), "cleanup signed EXE stage");
            }
        }

        // 6. Security rejections on Setup.exe (non-PE, missing resource, wrong outer version, downgraded inner tray, embedded Zip-Slip)
        var junkExeSrv = CreateDualChannelServer("1.2.10", Encoding.ASCII.GetBytes("not an exe at all"), null);
        await RejectStage<InvalidDataException>(junkExeSrv.Package(), new Version("1.2.9"), junkExeSrv, stageTemp, "reject non-PE Setup.exe");

        byte[] noResExe = CompileTestSetupExe(exeBuildDir, "nores", "1.2.10", null);
        var noResSrv = CreateDualChannelServer("1.2.10", noResExe, null);
        await RejectStage<InvalidDataException>(noResSrv.Package(), new Version("1.2.9"), noResSrv, stageTemp, "reject Setup.exe without embedded ZIP resource");

        byte[] wrongOuterVerExe = CompileTestSetupExe(exeBuildDir, "wrongver", "1.2.9", goodZip);
        var wrongOuterSrv = CreateDualChannelServer("1.2.10", wrongOuterVerExe, null);
        await RejectStage<InvalidDataException>(wrongOuterSrv.Package(), new Version("1.2.9"), wrongOuterSrv, stageTemp, "reject Setup.exe with mismatched outer version");

        byte[] innerDowngradeExe = CompileTestSetupExe(exeBuildDir, "innerdown", "1.2.10", CreateFullUpgradeZip("1.2.10", tray129, setupStub));
        var innerDownSrv = CreateDualChannelServer("1.2.10", innerDowngradeExe, null);
        await RejectStage<InvalidDataException>(innerDownSrv.Package(), new Version("1.2.9"), innerDownSrv, stageTemp, "reject Setup.exe with downgraded inner CampusTray.exe");

        byte[] innerSlipExe = CompileTestSetupExe(exeBuildDir, "innerslip", "1.2.10", CreateFullUpgradeZip("1.2.10", tray1210, setupStub, null, "AHU-Campus-Helper-Windows-v1.2.10/scripts/../../evil.txt"));
        var innerSlipSrv = CreateDualChannelServer("1.2.10", innerSlipExe, null);
        await RejectStage<InvalidDataException>(innerSlipSrv.Package(), new Version("1.2.9"), innerSlipSrv, stageTemp, "reject Setup.exe with Zip-Slip embedded archive");
    }
}
