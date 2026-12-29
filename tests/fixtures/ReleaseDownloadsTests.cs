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
    }
}
