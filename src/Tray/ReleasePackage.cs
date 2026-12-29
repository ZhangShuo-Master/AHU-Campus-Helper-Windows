using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace AHU.CampusNetwork.Tray
{
    internal sealed class ReleasePackage
    {
        // GitHub numeric account ID of ZhangShuo-Master. Never trust a display name or a URL from release notes.
        private const long Publisher = 279239150;
        private const string Origin = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/download/";
        internal readonly Version Version;
        internal readonly string Name;
        internal long Size { get { return archive.Size; } }
        internal bool Signed { get { return pinnedCertificate != null; } }
        private readonly byte[] pinnedCertificate;
        private Asset archive, checksum, signature;

        private sealed class Asset
        {
            internal string Url, Hash;
            internal long Size;
        }

        private ReleasePackage(Version version, byte[] certificate)
        {
            Version = version;
            Name = "AHU-Campus-Helper-Windows-v" + version + ".zip";
            pinnedCertificate = certificate;
        }

        internal static byte[] PublisherCertificate()
        {
            foreach (AssemblyMetadataAttribute field in typeof(ReleasePackage).Assembly.GetCustomAttributes(
                typeof(AssemblyMetadataAttribute), false))
                if (field.Key == "AHU.PublisherCertificate") return Convert.FromBase64String(field.Value);
            return null;
        }

        private static object Field(Dictionary<string, object> data, string key)
        {
            object value;
            return data != null && data.TryGetValue(key, out value) ? value : null;
        }

        private static long Number(object value)
        {
            return value is int || value is long ? Convert.ToInt64(value) : -1;
        }

        private static bool Official(object account)
        {
            return Number(Field(account as Dictionary<string, object>, "id")) == Publisher;
        }

        private Asset Find(IEnumerable assets, string name, int limit)
        {
            string expected = Origin + "v" + Version + "/" + name;
            Asset match = null;
            foreach (object entry in assets)
            {
                var item = entry as Dictionary<string, object>;
                if (!String.Equals(Field(item, "name") as string, name, StringComparison.OrdinalIgnoreCase)) continue;
                string digest = Field(item, "digest") as string;
                long size = Number(Field(item, "size"));
                if (match != null || (Field(item, "name") as string) != name ||
                    (Field(item, "state") as string) != "uploaded" || !Official(Field(item, "uploader")) ||
                    (Field(item, "browser_download_url") as string) != expected ||
                    size <= 0 || size > limit || digest == null || !Regex.IsMatch(digest, @"\Asha256:[0-9a-f]{64}\z"))
                    return null;
                match = new Asset { Url = expected, Size = size, Hash = digest.Substring(7) };
            }
            return match;
        }

        // Missing/untrusted assets still allow the user to see the release notes.
        internal static ReleasePackage Select(Dictionary<string, object> item, Version version, byte[] certificate)
        {
            var assets = Field(item, "assets") as IList;
            if (assets == null || !Official(Field(item, "author")) || (Field(item, "tag_name") as string) != "v" + version ||
                !false.Equals(Field(item, "draft")) || !false.Equals(Field(item, "prerelease"))) return null;
            var package = new ReleasePackage(version, certificate);
            package.archive = package.Find(assets, package.Name, 64 * 1024 * 1024);
            package.checksum = package.Find(assets, package.Name + ".sha256", 512);
            if (package.archive == null || package.checksum == null) return null;
            if (certificate != null)
            {
                package.signature = package.Find(assets, package.Name + ".sha256.sig", 1024);
                if (package.signature == null) return null;
            }
            return package;
        }

        private static bool TrustedRedirect(Uri target)
        {
            return target != null && target.IsAbsoluteUri && target.Scheme == Uri.UriSchemeHttps &&
                target.IsDefaultPort && target.UserInfo.Length == 0 && target.Fragment.Length == 0 &&
                (target.IdnHost == "release-assets.githubusercontent.com" || target.IdnHost == "objects.githubusercontent.com");
        }

        private static async Task<HttpResponseMessage> Open(HttpClient client, Asset asset, CancellationToken token)
        {
            var url = new Uri(asset.Url);
            for (int i = 0; i <= 3; i++)
            {
                var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token).ConfigureAwait(false);
                if (response.StatusCode == HttpStatusCode.OK) return response;
                using (response)
                {
                    int code = (int)response.StatusCode;
                    if (code != 301 && code != 302 && code != 303 && code != 307 && code != 308)
                        throw new HttpRequestException("Release asset unavailable.");
                    url = response.Headers.Location;
                    if (!TrustedRedirect(url)) throw new InvalidDataException();
                }
            }
            throw new InvalidDataException();
        }

        private static async Task CopyVerified(HttpClient client, Asset asset, Stream output,
            IProgress<long> progress, CancellationToken token)
        {
            using (var response = await Open(client, asset, token).ConfigureAwait(false))
            using (token.Register(response.Dispose))
            using (var hash = SHA256.Create())
            {
                long? length = response.Content.Headers.ContentLength;
                if ((length.HasValue && length.Value != asset.Size) || response.Content.Headers.ContentEncoding.Count != 0)
                    throw new InvalidDataException();
                using (var input = await response.Content.ReadAsStreamAsync().ConfigureAwait(false))
                {
                    byte[] buffer = new byte[65536];
                    long count = 0, reported = 0;
                    for (;;)
                    {
                        token.ThrowIfCancellationRequested();
                        int read = await input.ReadAsync(buffer, 0, buffer.Length, token).ConfigureAwait(false);
                        if (read == 0) break;
                        count += read;
                        if (count > asset.Size) throw new InvalidDataException();
                        hash.TransformBlock(buffer, 0, read, null, 0);
                        await output.WriteAsync(buffer, 0, read, token).ConfigureAwait(false);
                        if (progress != null && (count == asset.Size || count - reported >= Math.Max(8192, asset.Size / 200)))
                        {
                            progress.Report(count);
                            reported = count;
                        }
                    }
                    hash.TransformFinalBlock(new byte[0], 0, 0);
                    string actual = BitConverter.ToString(hash.Hash).Replace("-", "").ToLowerInvariant();
                    if (count != asset.Size || actual != asset.Hash) throw new InvalidDataException();
                }
            }
        }

        private async Task VerifyManifest(HttpClient client, CancellationToken token)
        {
            using (var manifest = new MemoryStream())
            {
                await CopyVerified(client, checksum, manifest, null, token).ConfigureAwait(false);
                var bytes = manifest.ToArray();
                string line = Encoding.ASCII.GetString(bytes);
                string expected = archive.Hash + "  " + Name;
                if (line != expected + "\r\n" && line != expected + "\n" && line != expected)
                    throw new InvalidDataException();
                if (!Signed) return;
                using (var sig = new MemoryStream())
                using (var cert = new X509Certificate2(pinnedCertificate))
                using (var key = cert.GetRSAPublicKey())
                {
                    await CopyVerified(client, signature, sig, null, token).ConfigureAwait(false);
                    if (key == null || key.KeySize < 2048 ||
                        !key.VerifyData(bytes, sig.ToArray(), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1))
                        throw new CryptographicException();
                }
            }
        }

        private void CheckLayout(FileStream file)
        {
            file.Position = 0;
            string prefix = Path.GetFileNameWithoutExtension(Name) + "/";
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            using (var zip = new ZipArchive(file, ZipArchiveMode.Read, true))
            {
                foreach (var entry in zip.Entries)
                {
                    string name = entry.FullName.Replace('\\', '/');
                    if (!name.StartsWith(prefix, StringComparison.Ordinal) || name.Contains(":") ||
                        name.Contains("/../") || name.Contains("/./") || name.Contains("//") || !names.Add(name))
                        throw new InvalidDataException();
                }
            }
            foreach (var required in new[] { "安装.cmd", "scripts/Install-Release.ps1", "scripts/CampusSetup.exe", "payload/Tray/CampusTray.exe" })
                if (!names.Contains(prefix + required)) throw new InvalidDataException();
        }

        // Preserve the Windows Internet-zone mark on file systems with alternate streams.
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security,
            uint creation, uint attributes, IntPtr template);

        private static void MarkInternetFile(string path)
        {
            const uint genericWrite = 0x40000000, createNew = 1;
            using (var handle = CreateFile(path + ":Zone.Identifier", genericWrite, 0, IntPtr.Zero,
                createNew, 0, IntPtr.Zero))
            {
                if (handle.IsInvalid)
                {
                    int error = Marshal.GetLastWin32Error();
                    // FAT/exFAT cannot store named streams.
                    if (error == 1 || error == 50 || error == 123) return;
                    throw new IOException("Cannot mark downloaded file.");
                }
                using (var zone = new FileStream(handle, FileAccess.Write))
                {
                    var data = Encoding.ASCII.GetBytes("[ZoneTransfer]\r\nZoneId=3\r\n");
                    zone.Write(data, 0, data.Length);
                }
            }
        }

        // Own the handler and temporary file for this attempt only. No extraction or execution.
        internal async Task<string> Download(string directory, IProgress<long> progress, CancellationToken cancel,
            HttpMessageHandler handler = null)
        {
            using (var client = new HttpClient(handler ?? new HttpClientHandler {
                SslProtocols = System.Security.Authentication.SslProtocols.Tls12,
                AllowAutoRedirect = false, UseDefaultCredentials = false, UseCookies = false
            }))
            using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel))
            {
                timeout.CancelAfter(TimeSpan.FromMinutes(3));
                var token = timeout.Token;
                client.DefaultRequestHeaders.UserAgent.ParseAdd("AHU-Campus-Helper-Windows");
                directory = Path.GetFullPath(directory);
                string target = Path.Combine(directory, Name);
                string temp = null;
                try
                {
                    if (File.Exists(target) || Directory.Exists(target)) throw new IOException();
                    await VerifyManifest(client, token).ConfigureAwait(false);
                    token.ThrowIfCancellationRequested();
                    string candidate = Path.Combine(directory, ".ahu-" + Guid.NewGuid().ToString("N") + ".part");
                    using (var file = new FileStream(candidate, FileMode.CreateNew, FileAccess.ReadWrite,
                        FileShare.None, 65536, FileOptions.Asynchronous))
                    {
                        temp = candidate;
                        await CopyVerified(client, archive, file, progress, token).ConfigureAwait(false);
                        token.ThrowIfCancellationRequested();
                        CheckLayout(file);
                    }
                    token.ThrowIfCancellationRequested();
                    MarkInternetFile(temp);
                    token.ThrowIfCancellationRequested();
                    File.Move(temp, target);
                    temp = null;
                    return target;
                }
                catch (Exception)
                {
                    cancel.ThrowIfCancellationRequested();
                    if (timeout.IsCancellationRequested) throw new TimeoutException();
                    throw;
                }
                finally
                {
                    if (temp != null) try { File.Delete(temp); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
            }
        }
    }
}
