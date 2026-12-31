using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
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
    internal enum ReleaseAssetKind
    {
        Zip,
        SetupExe
    }

    internal enum UpgradeStage
    {
        CheckingManifest,
        Downloading,
        VerifyingPackage,
        ExtractingAndValidating,
        HandingOff
    }

    internal sealed class UpgradeProgress
    {
        internal UpgradeStage Stage;
        internal long BytesReceived;
        internal long TotalBytes;
    }

    internal sealed class UpgradeEligibility
    {
        internal bool Allowed;
        internal bool IsDevBuild;
        internal bool IsSourceDirectory;
        internal string Reason;
    }

    internal sealed class StagedRelease
    {
        internal Version Version;
        internal Version BinaryVersion;
        internal string StageBase;
        internal string ZipPath;
        internal string PackageRoot;
        internal string PayloadRoot;
        internal string SetupExePath;
    }

    internal sealed class ReleasePackage
    {
        // GitHub numeric account ID of ZhangShuo-Master. Never trust a display name or a URL from release notes.
        private const long Publisher = 279239150;
        private const string Origin = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/download/";
        internal const long MaxExtractedBytes = 128L * 1024 * 1024;
        internal const int MaxExtractedEntries = 256;
        internal const long MaxSingleEntryBytes = 64L * 1024 * 1024;
        internal const int MaxStageTempRootLength = 120;
        internal const string EmbeddedZipResourceName = "AHU.CampusHelper.ReleasePackage.zip";
        internal const string TempRootTooLongMessage = "当前系统临时目录（%TEMP%）路径过长，超出 Windows 260 字符路径限制；请点击“仅下载安装包”保存到较浅目录（如 D:\\Temp）后直接运行安装程序（或解压运行“安装.cmd”）升级。";
        private static readonly Regex SemVerPattern = new Regex(@"\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z", RegexOptions.Compiled);
        private static readonly Regex StageLeafPattern = new Regex(@"\AAHU-UpdateStage-[0-9a-f]{32}\z", RegexOptions.Compiled);
        private static readonly HashSet<string> ReservedWindowsNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
        };
        private static readonly string[] RequiredUpgradeRelatives = new[]
        {
            "安装.cmd",
            "卸载.cmd",
            "使用说明.txt",
            "scripts\\启动托盘.cmd",
            "scripts\\CampusSetup.exe",
            "scripts\\Install-Release.ps1",
            "scripts\\Uninstall-Release.ps1",
            "payload\\CampusNetwork.psm1",
            "payload\\CampusStorage.psm1",
            "payload\\CampusConfig.psm1",
            "payload\\CampusDetection.psm1",
            "payload\\CampusAuthentication.psm1",
            "payload\\CampusCommands.psm1",
            "payload\\CampusWorker.psm1",
            "payload\\CampusDiagnostics.psm1",
            "payload\\CampusInstall.psm1",
            "payload\\Login.ps1",
            "payload\\Worker.ps1",
            "payload\\Invoke-CampusAuthentication.ps1",
            "payload\\Runtime.ps1",
            "payload\\Set-CampusCredential.ps1",
            "payload\\bin\\CampusPortal.exe",
            "payload\\bin\\Microsoft.Web.WebView2.Core.dll",
            "payload\\bin\\WebView2-LICENSE.txt",
            "payload\\bin\\x86\\WebView2Loader.dll",
            "payload\\bin\\x64\\WebView2Loader.dll",
            "payload\\bin\\arm64\\WebView2Loader.dll",
            "payload\\bin\\CampusNetwork.Core.dll",
            "payload\\Tray\\CampusTray.exe",
            "payload\\Tray\\CampusNetwork.Core.dll"
        };
        internal readonly Version Version;
        internal readonly ReleaseAssetKind Kind;
        internal readonly string Name;
        internal readonly string PackageFolderName;
        internal bool IsSetupExe { get { return Kind == ReleaseAssetKind.SetupExe; } }
        internal long Size { get { return archive.Size; } }
        internal bool Signed { get { return pinnedCertificate != null; } }
        private readonly byte[] pinnedCertificate;
        private Asset archive, checksum, signature;

        private sealed class Asset
        {
            internal string Url, Hash;
            internal long Size;
        }

        private ReleasePackage(Version version, ReleaseAssetKind kind, byte[] certificate)
        {
            Version = version;
            Kind = kind;
            PackageFolderName = "AHU-Campus-Helper-Windows-v" + version;
            Name = kind == ReleaseAssetKind.SetupExe
                ? (PackageFolderName + "-Setup.exe")
                : (PackageFolderName + ".zip");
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

        private static ReleasePackage TryBuildCandidate(IList assets, Version version, ReleaseAssetKind kind, byte[] certificate)
        {
            var package = new ReleasePackage(version, kind, certificate);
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

        // Missing/untrusted assets still allow the user to see the release notes.
        // Prefer standalone Setup.exe (+ .exe.sha256 / optional .sig) when present, and fall back to legacy ZIP.
        internal static ReleasePackage Select(Dictionary<string, object> item, Version version, byte[] certificate)
        {
            return Select(item, version, certificate, null);
        }

        internal static ReleasePackage Select(Dictionary<string, object> item, Version version, byte[] certificate, ReleaseAssetKind? requiredKind)
        {
            var assets = Field(item, "assets") as IList;
            if (assets == null || !Official(Field(item, "author")) || (Field(item, "tag_name") as string) != "v" + version ||
                !false.Equals(Field(item, "draft")) || !false.Equals(Field(item, "prerelease"))) return null;
            if (requiredKind.HasValue)
                return TryBuildCandidate(assets, version, requiredKind.Value, certificate);
            return TryBuildCandidate(assets, version, ReleaseAssetKind.SetupExe, certificate)
                ?? TryBuildCandidate(assets, version, ReleaseAssetKind.Zip, certificate);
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

        private void CheckLayout(Stream zipStream)
        {
            zipStream.Position = 0;
            string prefix = PackageFolderName + "/";
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            using (var zip = new ZipArchive(zipStream, ZipArchiveMode.Read, true))
            {
                foreach (var entry in zip.Entries)
                {
                    string name = entry.FullName.Replace('\\', '/');
                    if (!name.StartsWith(prefix, StringComparison.Ordinal) || name.Contains(":") ||
                        name.Contains("/../") || name.EndsWith("/..", StringComparison.Ordinal) ||
                        name.Contains("/./") || name.EndsWith("/.", StringComparison.Ordinal) ||
                        name.Contains("//") || !names.Add(name))
                        throw new InvalidDataException();
                }
            }
            foreach (var required in new[] { "安装.cmd", "scripts/Install-Release.ps1", "scripts/CampusSetup.exe", "payload/Tray/CampusTray.exe" })
                if (!names.Contains(prefix + required)) throw new InvalidDataException();
        }

        private sealed class BoundedSubStream : Stream
        {
            private readonly Stream inner;
            private readonly long start;
            private readonly long length;
            private long position;

            internal BoundedSubStream(Stream inner, long start, long length)
            {
                this.inner = inner;
                this.start = start;
                this.length = length;
            }

            public override bool CanRead { get { return true; } }
            public override bool CanSeek { get { return true; } }
            public override bool CanWrite { get { return false; } }
            public override long Length { get { return length; } }
            public override long Position
            {
                get { return position; }
                set
                {
                    if (value < 0 || value > length) throw new ArgumentOutOfRangeException("value");
                    position = value;
                }
            }

            public override int Read(byte[] buffer, int offset, int count)
            {
                long remain = length - position;
                if (remain <= 0 || count <= 0) return 0;
                int toRead = (int)Math.Min(count, remain);
                inner.Position = start + position;
                int got = inner.Read(buffer, offset, toRead);
                position += got;
                return got;
            }

            public override long Seek(long offset, SeekOrigin origin)
            {
                long next;
                switch (origin)
                {
                    case SeekOrigin.Begin: next = offset; break;
                    case SeekOrigin.Current: next = position + offset; break;
                    case SeekOrigin.End: next = length + offset; break;
                    default: throw new ArgumentOutOfRangeException("origin");
                }
                if (next < 0 || next > length) throw new IOException("Seek out of bounds.");
                position = next;
                return position;
            }

            public override void Flush() { }
            public override void SetLength(long value) { throw new NotSupportedException(); }
            public override void Write(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
        }

        private struct PeSectionInfo
        {
            internal uint VirtualAddress;
            internal uint SizeOfRawData;
            internal uint PointerToRawData;
        }

        private static bool TryRvaToFileOffset(PeSectionInfo[] sections, long fileLength, uint rva, uint needBytes, out long fileOffset)
        {
            fileOffset = 0;
            for (int i = 0; i < sections.Length; i++)
            {
                uint va = sections[i].VirtualAddress;
                uint rawSize = sections[i].SizeOfRawData;
                if (rva < va) continue;
                ulong delta = (ulong)rva - va;
                if (delta >= rawSize || delta + needBytes > rawSize) continue;
                ulong off = (ulong)sections[i].PointerToRawData + delta;
                if (off + needBytes > (ulong)fileLength) return false;
                fileOffset = (long)off;
                return true;
            }
            return false;
        }

        private static int CodedIndexSize(uint[] rows, int tagBits, params int[] tables)
        {
            uint maxRows = 0;
            for (int i = 0; i < tables.Length; i++)
            {
                int t = tables[i];
                if (t >= 0 && t < rows.Length && rows[t] > maxRows)
                    maxRows = rows[t];
            }
            uint threshold = 1u << (16 - tagBits);
            return maxRows < threshold ? 2 : 4;
        }

        // Pure read-only ECMA-335 PE/CLI parser to locate an embedded manifest resource without loading or executing the binary.
        internal static bool TryLocateEmbeddedResource(Stream peStream, string resourceName, out long dataFileOffset, out long dataLength)
        {
            dataFileOffset = 0;
            dataLength = 0;
            if (peStream == null || !peStream.CanSeek || !peStream.CanRead || String.IsNullOrEmpty(resourceName)) return false;
            long fileLen = peStream.Length;
            if (fileLen < 256 || fileLen > MaxSingleEntryBytes) return false;

            try
            {
                peStream.Position = 0;
                using (var br = new BinaryReader(peStream, Encoding.ASCII, true))
                {
                    if (br.ReadUInt16() != 0x5A4D) return false;
                    peStream.Position = 0x3C;
                    int peOff = br.ReadInt32();
                    if (peOff < 0x40 || peOff > fileLen - 248) return false;
                    peStream.Position = peOff;
                    if (br.ReadUInt32() != 0x00004550) return false;

                    br.ReadUInt16(); // Machine
                    ushort numSections = br.ReadUInt16();
                    if (numSections == 0 || numSections > 96) return false;
                    peStream.Position = peOff + 20;
                    ushort sizeOfOpt = br.ReadUInt16();
                    if (sizeOfOpt < 216) return false;

                    long optStart = peOff + 24L;
                    long secStart = optStart + sizeOfOpt;
                    if (secStart + (long)numSections * 40L > fileLen) return false;

                    peStream.Position = optStart;
                    ushort magic = br.ReadUInt16();
                    long rvaCountOff, clrDirOff;
                    if (magic == 0x010B)
                    {
                        rvaCountOff = optStart + 92;
                        clrDirOff = optStart + 208;
                    }
                    else if (magic == 0x020B)
                    {
                        rvaCountOff = optStart + 108;
                        clrDirOff = optStart + 224;
                    }
                    else return false;
                    if (clrDirOff + 8 > fileLen) return false;

                    peStream.Position = rvaCountOff;
                    if (br.ReadUInt32() <= 14) return false;
                    peStream.Position = clrDirOff;
                    uint clrRva = br.ReadUInt32();
                    uint clrSize = br.ReadUInt32();
                    if (clrRva == 0 || clrSize < 72) return false;

                    var sections = new PeSectionInfo[numSections];
                    for (int i = 0; i < numSections; i++)
                    {
                        peStream.Position = secStart + (long)i * 40L + 12L;
                        sections[i].VirtualAddress = br.ReadUInt32();
                        sections[i].SizeOfRawData = br.ReadUInt32();
                        sections[i].PointerToRawData = br.ReadUInt32();
                    }

                    long clrOff;
                    if (!TryRvaToFileOffset(sections, fileLen, clrRva, 72, out clrOff)) return false;
                    peStream.Position = clrOff;
                    uint cb = br.ReadUInt32();
                    if (cb < 72) return false;
                    peStream.Position = clrOff + 8;
                    uint metaRva = br.ReadUInt32();
                    uint metaSize = br.ReadUInt32();
                    peStream.Position = clrOff + 24;
                    uint resRva = br.ReadUInt32();
                    uint resSize = br.ReadUInt32();
                    if (metaRva == 0 || metaSize < 32 || resRva == 0 || resSize < 8) return false;

                    long metaOff, resOff;
                    if (!TryRvaToFileOffset(sections, fileLen, metaRva, metaSize, out metaOff)) return false;
                    if (!TryRvaToFileOffset(sections, fileLen, resRva, resSize, out resOff)) return false;
                    long metaEnd = metaOff + metaSize;

                    peStream.Position = metaOff;
                    if (br.ReadUInt32() != 0x424A5342) return false; // "BSJB"
                    peStream.Position = metaOff + 12;
                    uint verLen = br.ReadUInt32();
                    if (verLen > 256 || metaOff + 16L + verLen + 4L > metaEnd) return false;
                    peStream.Position = metaOff + 16L + verLen + 2L; // skip Flags
                    ushort streamCount = br.ReadUInt16();
                    if (streamCount < 2 || streamCount > 64) return false;

                    long tablesOff = -1, tablesSize = 0, stringsOff = -1, stringsSize = 0;
                    for (int i = 0; i < streamCount; i++)
                    {
                        if (peStream.Position + 12 > metaEnd) return false;
                        uint sOff = br.ReadUInt32();
                        uint sSize = br.ReadUInt32();
                        long nameStart = peStream.Position;
                        var nameBytes = new List<byte>(16);
                        while (peStream.Position < metaEnd && nameBytes.Count < 32)
                        {
                            byte b = br.ReadByte();
                            if (b == 0) break;
                            nameBytes.Add(b);
                        }
                        int nameRawLen = nameBytes.Count + 1;
                        long aligned = nameStart + ((nameRawLen + 3) & ~3);
                        if (aligned > metaEnd || (ulong)sOff + sSize > metaSize) return false;
                        peStream.Position = aligned;
                        string sName = Encoding.ASCII.GetString(nameBytes.ToArray());
                        if (sName == "#~" || sName == "#-") { tablesOff = metaOff + sOff; tablesSize = sSize; }
                        else if (sName == "#Strings") { stringsOff = metaOff + sOff; stringsSize = sSize; }
                    }
                    if (tablesOff < 0 || tablesSize < 24 || stringsOff < 0 || stringsSize < 2) return false;
                    long tablesEnd = tablesOff + tablesSize;
                    long stringsEnd = stringsOff + stringsSize;

                    peStream.Position = tablesOff + 6;
                    byte heapSizes = br.ReadByte();
                    br.ReadByte(); // Reserved
                    ulong valid = br.ReadUInt64();
                    br.ReadUInt64(); // Sorted
                    if (((valid >> 0x28) & 1UL) == 0) return false; // ManifestResource table missing

                    var rows = new uint[64];
                    for (int t = 0; t < 64; t++)
                    {
                        if (((valid >> t) & 1UL) != 0)
                        {
                            if (peStream.Position + 4 > tablesEnd) return false;
                            rows[t] = br.ReadUInt32();
                        }
                    }
                    if ((heapSizes & 0x40) != 0)
                    {
                        if (peStream.Position + 4 > tablesEnd) return false;
                        br.ReadUInt32();
                    }
                    if (rows[0x28] == 0) return false;

                    int sIdx = (heapSizes & 0x01) != 0 ? 4 : 2;
                    int gIdx = (heapSizes & 0x02) != 0 ? 4 : 2;
                    int bIdx = (heapSizes & 0x04) != 0 ? 4 : 2;
                    Func<int, int> tbl = t => rows[t] < 65536 ? 2 : 4;

                    int typeDefOrRef = CodedIndexSize(rows, 2, 0x02, 0x01, 0x1B);
                    int hasConstant = CodedIndexSize(rows, 2, 0x04, 0x08, 0x17);
                    int hasCustomAttr = CodedIndexSize(rows, 5, 0x06, 0x04, 0x01, 0x02, 0x08, 0x09, 0x0A, 0x00, 0x0E, 0x17, 0x14, 0x11, 0x1A, 0x1B, 0x20, 0x23, 0x26, 0x27, 0x28, 0x2A, 0x2C, 0x2B);
                    int hasFieldMarshal = CodedIndexSize(rows, 1, 0x04, 0x08);
                    int hasDeclSecurity = CodedIndexSize(rows, 2, 0x02, 0x06, 0x20);
                    int memberRefParent = CodedIndexSize(rows, 3, 0x02, 0x01, 0x1A, 0x06, 0x1B);
                    int hasSemantics = CodedIndexSize(rows, 1, 0x14, 0x17);
                    int methodDefOrRef = CodedIndexSize(rows, 1, 0x06, 0x0A);
                    int memberForwarded = CodedIndexSize(rows, 1, 0x04, 0x06);
                    int implementation = CodedIndexSize(rows, 2, 0x26, 0x23, 0x27);
                    int customAttrType = CodedIndexSize(rows, 3, 0x06, 0x0A);
                    int resolutionScope = CodedIndexSize(rows, 2, 0x00, 0x1A, 0x23, 0x01);

                    int[] rowSizes = new int[0x28];
                    rowSizes[0x00] = 2 + sIdx + 3 * gIdx;
                    rowSizes[0x01] = resolutionScope + 2 * sIdx;
                    rowSizes[0x02] = 4 + 2 * sIdx + typeDefOrRef + tbl(0x04) + tbl(0x06);
                    rowSizes[0x03] = tbl(0x04);
                    rowSizes[0x04] = 2 + sIdx + bIdx;
                    rowSizes[0x05] = tbl(0x06);
                    rowSizes[0x06] = 8 + sIdx + bIdx + tbl(0x08);
                    rowSizes[0x07] = tbl(0x08);
                    rowSizes[0x08] = 4 + sIdx;
                    rowSizes[0x09] = tbl(0x02) + typeDefOrRef;
                    rowSizes[0x0A] = memberRefParent + sIdx + bIdx;
                    rowSizes[0x0B] = 2 + hasConstant + bIdx;
                    rowSizes[0x0C] = hasCustomAttr + customAttrType + bIdx;
                    rowSizes[0x0D] = hasFieldMarshal + bIdx;
                    rowSizes[0x0E] = 2 + hasDeclSecurity + bIdx;
                    rowSizes[0x0F] = 6 + tbl(0x02);
                    rowSizes[0x10] = 4 + tbl(0x04);
                    rowSizes[0x11] = bIdx;
                    rowSizes[0x12] = tbl(0x02) + tbl(0x14);
                    rowSizes[0x13] = tbl(0x14);
                    rowSizes[0x14] = 2 + sIdx + typeDefOrRef;
                    rowSizes[0x15] = tbl(0x02) + tbl(0x17);
                    rowSizes[0x16] = tbl(0x17);
                    rowSizes[0x17] = 2 + sIdx + bIdx;
                    rowSizes[0x18] = 2 + tbl(0x06) + hasSemantics;
                    rowSizes[0x19] = tbl(0x02) + 2 * methodDefOrRef;
                    rowSizes[0x1A] = sIdx;
                    rowSizes[0x1B] = bIdx;
                    rowSizes[0x1C] = 2 + memberForwarded + sIdx + tbl(0x1A);
                    rowSizes[0x1D] = 4 + tbl(0x04);
                    rowSizes[0x1E] = 8;
                    rowSizes[0x1F] = 4;
                    rowSizes[0x20] = 16 + bIdx + 2 * sIdx;
                    rowSizes[0x21] = 4;
                    rowSizes[0x22] = 12;
                    rowSizes[0x23] = 12 + 2 * bIdx + 2 * sIdx;
                    rowSizes[0x24] = 4 + tbl(0x23);
                    rowSizes[0x25] = 12 + tbl(0x23);
                    rowSizes[0x26] = 4 + sIdx + bIdx;
                    rowSizes[0x27] = 8 + 2 * sIdx + implementation;

                    ulong skipBytes = 0;
                    for (int t = 0; t < 0x28; t++)
                    {
                        if (((valid >> t) & 1UL) != 0)
                            skipBytes += (ulong)rows[t] * (ulong)rowSizes[t];
                    }
                    int mrRowSize = 8 + sIdx + implementation;
                    ulong mrTotalBytes = (ulong)rows[0x28] * (ulong)mrRowSize;
                    if ((ulong)peStream.Position + skipBytes + mrTotalBytes > (ulong)tablesEnd) return false;
                    peStream.Position += (long)skipBytes;

                    for (uint r = 0; r < rows[0x28]; r++)
                    {
                        uint resEntryOff = br.ReadUInt32();
                        br.ReadUInt32(); // Flags
                        uint nameIdx = sIdx == 4 ? br.ReadUInt32() : br.ReadUInt16();
                        uint impl = implementation == 4 ? br.ReadUInt32() : br.ReadUInt16();
                        long nextRowPos = peStream.Position;

                        if (impl == 0 && nameIdx < stringsSize)
                        {
                            peStream.Position = stringsOff + nameIdx;
                            var strBuf = new List<byte>(64);
                            while (peStream.Position < stringsEnd && strBuf.Count < 256)
                            {
                                byte b = br.ReadByte();
                                if (b == 0) break;
                                strBuf.Add(b);
                            }
                            string foundName = Encoding.UTF8.GetString(strBuf.ToArray());
                            if (String.Equals(foundName, resourceName, StringComparison.Ordinal))
                            {
                                if ((ulong)resEntryOff + 4UL > resSize) return false;
                                peStream.Position = resOff + resEntryOff;
                                uint len = br.ReadUInt32();
                                if (len == 0 || len > MaxSingleEntryBytes || (ulong)resEntryOff + 4UL + len > resSize)
                                    return false;
                                dataFileOffset = resOff + resEntryOff + 4L;
                                dataLength = len;
                                return true;
                            }
                        }
                        peStream.Position = nextRowPos;
                    }
                }
            }
            catch { }
            return false;
        }

        private void CheckSetupExeLayout(FileStream exeStream)
        {
            long zipOff, zipLen;
            if (!TryLocateEmbeddedResource(exeStream, EmbeddedZipResourceName, out zipOff, out zipLen))
                throw new InvalidDataException("单文件安装程序缺少有效的内置程序包资源。");
            using (var bounded = new BoundedSubStream(exeStream, zipOff, zipLen))
            {
                CheckLayout(bounded);
            }
        }

        private void ExtractEmbeddedZipFromSetupExe(string setupExePath, string zipTargetPath, CancellationToken token)
        {
            if (!IsValidDotNetPe(setupExePath))
                throw new InvalidDataException("下载的安装程序不是有效的可执行文件。");
            Version outerVer = ReadBinaryReleaseVersion(setupExePath);
            if (outerVer == null || outerVer != Version)
                throw new InvalidDataException("下载的安装程序版本号与目标正式版不匹配。");

            using (var exeStream = new FileStream(setupExePath, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                long zipOff, zipLen;
                if (!TryLocateEmbeddedResource(exeStream, EmbeddedZipResourceName, out zipOff, out zipLen))
                    throw new InvalidDataException("单文件安装程序缺少有效的内置程序包资源。");

                using (var bounded = new BoundedSubStream(exeStream, zipOff, zipLen))
                {
                    CheckLayout(bounded);
                }

                exeStream.Position = zipOff;
                using (var outFile = new FileStream(zipTargetPath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536))
                {
                    byte[] buffer = new byte[65536];
                    long remaining = zipLen;
                    while (remaining > 0)
                    {
                        token.ThrowIfCancellationRequested();
                        int chunk = (int)Math.Min(buffer.Length, remaining);
                        int read = exeStream.Read(buffer, 0, chunk);
                        if (read <= 0) throw new InvalidDataException("内置程序包读取不完整。");
                        outFile.Write(buffer, 0, read);
                        remaining -= read;
                    }
                }
            }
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
                        if (IsSetupExe) CheckSetupExeLayout(file);
                        else CheckLayout(file);
                    }
                    if (IsSetupExe)
                    {
                        Version outerVer = ReadBinaryReleaseVersion(temp);
                        if (outerVer == null || outerVer != Version)
                            throw new InvalidDataException("安装程序版本号与目标正式版不匹配。");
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

        private static bool IsReparsePoint(string path)
        {
            try
            {
                if (!File.Exists(path) && !Directory.Exists(path)) return false;
                return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0;
            }
            catch { return true; }
        }

        internal static bool HasReparsePointInPath(string path)
        {
            if (String.IsNullOrWhiteSpace(path)) return true;
            try
            {
                string full = Path.GetFullPath(path).TrimEnd('\\', '/');
                string rootPart = Path.GetPathRoot(full);
                if (String.IsNullOrEmpty(rootPart)) return true;
                string rel = full.Substring(rootPart.Length).Trim('\\', '/');
                string current = rootPart.TrimEnd('\\', '/') + "\\";
                if (!String.IsNullOrEmpty(rel))
                {
                    string[] segments = rel.Split(new[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
                    for (int i = 0; i < segments.Length; i++)
                    {
                        current = Path.Combine(current, segments[i]);
                        if (File.Exists(current) || Directory.Exists(current))
                        {
                            if (IsReparsePoint(current)) return true;
                        }
                    }
                }
                return false;
            }
            catch { return true; }
        }

        private static bool HasSourceMarkers(string directory)
        {
            if (String.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory)) return false;
            return File.Exists(Path.Combine(directory, "Build-All.ps1")) ||
                File.Exists(Path.Combine(directory, "Package-Release.ps1")) ||
                Directory.Exists(Path.Combine(directory, ".git")) ||
                File.Exists(Path.Combine(directory, ".git")) ||
                Directory.Exists(Path.Combine(directory, "src\\Tray")) ||
                File.Exists(Path.Combine(directory, "build\\Build-CampusTray.ps1"));
        }

        internal static bool IsSourceDirectory(string installRoot)
        {
            if (String.IsNullOrWhiteSpace(installRoot)) return false;
            try
            {
                string norm = Path.GetFullPath(installRoot).TrimEnd('\\', '/');
                if (HasSourceMarkers(norm)) return true;
                string leaf = Path.GetFileName(norm);
                if (String.Equals(leaf, "src", StringComparison.OrdinalIgnoreCase) ||
                    String.Equals(leaf, "release", StringComparison.OrdinalIgnoreCase))
                {
                    DirectoryInfo parent = Directory.GetParent(norm);
                    if (parent != null && HasSourceMarkers(parent.FullName)) return true;
                }
                return false;
            }
            catch { return false; }
        }

        internal static UpgradeEligibility CheckUpgradeEligibility(string installRoot, Version currentVersion, Version targetVersion = null)
        {
            if (currentVersion == null)
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    IsDevBuild = true,
                    Reason = "当前为开发构建（无正式版本号），已禁用一键升级，不会改动开发或源码目录。"
                };
            }
            if (targetVersion != null && targetVersion <= currentVersion)
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    Reason = "目标版本不高于当前版本，已拦截降级或重复升级。"
                };
            }
            if (String.IsNullOrWhiteSpace(installRoot))
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    Reason = "无法识别当前安装目录，已禁用一键升级。"
                };
            }
            string norm;
            try { norm = Path.GetFullPath(installRoot).TrimEnd('\\', '/'); }
            catch
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    Reason = "当前安装目录路径无效，已禁用一键升级。"
                };
            }
            if (!Directory.Exists(norm))
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    Reason = "当前安装目录不存在，已禁用一键升级。"
                };
            }
            if (HasReparsePointInPath(norm))
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    Reason = "当前安装目录包含符号链接或重解析点，已禁用一键升级。"
                };
            }
            if (IsSourceDirectory(norm))
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    IsSourceDirectory = true,
                    Reason = "检测到当前运行在源码目录，已禁用一键升级以保护源码仓库不被修改。"
                };
            }
            if (!File.Exists(Path.Combine(norm, "Tray\\CampusTray.exe")) ||
                !File.Exists(Path.Combine(norm, "Worker.ps1")) ||
                !File.Exists(Path.Combine(norm, "CampusInstall.psm1")))
            {
                return new UpgradeEligibility
                {
                    Allowed = false,
                    Reason = "当前未运行在完整的已安装目录中，已禁用一键升级；您仍可下载安装包后手动运行“安装.cmd”。"
                };
            }
            return new UpgradeEligibility { Allowed = true, Reason = "" };
        }

        // Read-only PE + CLR header validation without loading untrusted binaries into the AppDomain.
        internal static bool IsValidDotNetPe(string path)
        {
            if (String.IsNullOrWhiteSpace(path) || !File.Exists(path) || IsReparsePoint(path)) return false;
            try
            {
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    if (fs.Length < 256 || fs.Length > MaxSingleEntryBytes) return false;
                    using (var br = new BinaryReader(fs, Encoding.ASCII, true))
                    {
                        if (br.ReadUInt16() != 0x5A4D) return false; // "MZ"
                        fs.Seek(0x3C, SeekOrigin.Begin);
                        int peOffset = br.ReadInt32();
                        if (peOffset < 0x40 || peOffset > fs.Length - 248) return false;
                        fs.Seek(peOffset, SeekOrigin.Begin);
                        if (br.ReadUInt32() != 0x00004550) return false; // "PE\0\0"
                        fs.Seek(peOffset + 24, SeekOrigin.Begin);
                        ushort magic = br.ReadUInt16();
                        int rvaCountOffset;
                        int clrDirOffset;
                        if (magic == 0x010B) // PE32
                        {
                            rvaCountOffset = peOffset + 24 + 92;
                            clrDirOffset = peOffset + 24 + 208;
                        }
                        else if (magic == 0x020B) // PE32+
                        {
                            rvaCountOffset = peOffset + 24 + 108;
                            clrDirOffset = peOffset + 24 + 224;
                        }
                        else return false;
                        if (clrDirOffset + 8 > fs.Length) return false;
                        fs.Seek(rvaCountOffset, SeekOrigin.Begin);
                        uint numberOfRvaAndSizes = br.ReadUInt32();
                        if (numberOfRvaAndSizes <= 14) return false;
                        fs.Seek(clrDirOffset, SeekOrigin.Begin);
                        uint clrRva = br.ReadUInt32();
                        uint clrSize = br.ReadUInt32();
                        return clrRva != 0 && clrSize >= 72;
                    }
                }
            }
            catch { return false; }
        }

        // Pure Win32 resource read (FileVersionInfo) + PE/CLR check: executes no code and keeps no handle open.
        internal static Version ReadBinaryReleaseVersion(string exePath)
        {
            if (!IsValidDotNetPe(exePath)) return null;
            try
            {
                string raw = (FileVersionInfo.GetVersionInfo(exePath).ProductVersion ?? "").Trim();
                if (!SemVerPattern.IsMatch(raw)) return null;
                Version parsed;
                return Version.TryParse(raw, out parsed) ? parsed : null;
            }
            catch { return null; }
        }

        internal static bool IsOwnedStageDirectoryPath(string candidatePath, string expectedTempRoot = null)
        {
            if (String.IsNullOrWhiteSpace(candidatePath)) return false;
            try
            {
                string tempBase = Path.GetFullPath(String.IsNullOrWhiteSpace(expectedTempRoot) ? Path.GetTempPath() : expectedTempRoot).TrimEnd('\\', '/');
                string norm = Path.GetFullPath(candidatePath).TrimEnd('\\', '/');
                if (norm.Length <= tempBase.Length + 1) return false;
                string parentDir = Path.GetDirectoryName(norm);
                if (String.IsNullOrEmpty(parentDir) ||
                    !String.Equals(parentDir.TrimEnd('\\', '/'), tempBase, StringComparison.OrdinalIgnoreCase))
                    return false;
                string leaf = Path.GetFileName(norm);
                if (String.IsNullOrEmpty(leaf) || !StageLeafPattern.IsMatch(leaf)) return false;
                if (File.Exists(norm)) return false;
                if (Directory.Exists(norm) && IsReparsePoint(norm)) return false;
                if (HasReparsePointInPath(norm)) return false;
                return true;
            }
            catch { return false; }
        }

        private static bool DeleteNonReparseTree(string dir)
        {
            if (!Directory.Exists(dir)) return true;
            if (IsReparsePoint(dir)) return false;
            bool allClean = true;
            try
            {
                foreach (string file in Directory.GetFiles(dir))
                {
                    if (IsReparsePoint(file)) { allClean = false; continue; }
                    try
                    {
                        FileAttributes attrs = File.GetAttributes(file);
                        if ((attrs & FileAttributes.ReadOnly) != 0)
                            File.SetAttributes(file, attrs & ~FileAttributes.ReadOnly);
                        File.Delete(file);
                    }
                    catch { allClean = false; }
                }
                foreach (string sub in Directory.GetDirectories(dir))
                {
                    if (IsReparsePoint(sub)) { allClean = false; continue; }
                    if (!DeleteNonReparseTree(sub)) allClean = false;
                }
                if (allClean)
                {
                    try { Directory.Delete(dir, false); }
                    catch { allClean = false; }
                }
            }
            catch { allClean = false; }
            return allClean && !Directory.Exists(dir);
        }

        internal static bool TryCleanupStageDirectory(string stageBase, string expectedTempRoot = null)
        {
            if (!IsOwnedStageDirectoryPath(stageBase, expectedTempRoot)) return false;
            if (!Directory.Exists(stageBase)) return true;
            return DeleteNonReparseTree(Path.GetFullPath(stageBase).TrimEnd('\\', '/'));
        }

        internal static int CleanupStaleStageDirectories(string expectedTempRoot = null, TimeSpan? minAge = null)
        {
            int cleaned = 0;
            try
            {
                string tempBase = Path.GetFullPath(String.IsNullOrWhiteSpace(expectedTempRoot) ? Path.GetTempPath() : expectedTempRoot).TrimEnd('\\', '/');
                if (!Directory.Exists(tempBase) || HasReparsePointInPath(tempBase)) return 0;
                TimeSpan threshold = minAge ?? TimeSpan.FromMinutes(30);
                DateTime nowUtc = DateTime.UtcNow;
                foreach (string dir in Directory.GetDirectories(tempBase, "AHU-UpdateStage-*"))
                {
                    if (!IsOwnedStageDirectoryPath(dir, tempBase)) continue;
                    bool empty = false;
                    try { empty = Directory.GetFileSystemEntries(dir).Length == 0; }
                    catch { continue; }
                    if (!empty)
                    {
                        DateTime lastWrite;
                        try { lastWrite = Directory.GetLastWriteTimeUtc(dir); }
                        catch { continue; }
                        if (nowUtc - lastWrite < threshold) continue;
                    }
                    if (TryCleanupStageDirectory(dir, tempBase)) cleaned++;
                }
            }
            catch { }
            return cleaned;
        }

        private static string ValidateAndNormalizeEntryPath(string rawEntryName, string expectedPrefix, out bool isDirectory)
        {
            isDirectory = false;
            if (String.IsNullOrEmpty(rawEntryName) || rawEntryName.IndexOf('\0') >= 0 || rawEntryName.IndexOf(':') >= 0)
                throw new InvalidDataException("压缩包内包含非法路径字符。");
            string normalized = rawEntryName.Replace('\\', '/');
            if (!normalized.StartsWith(expectedPrefix, StringComparison.Ordinal) ||
                normalized.StartsWith("/", StringComparison.Ordinal) ||
                normalized.Contains("//"))
                throw new InvalidDataException("压缩包路径越界或目录结构不合法。");

            isDirectory = normalized.EndsWith("/", StringComparison.Ordinal);
            string trimmed = isDirectory ? normalized.Substring(0, normalized.Length - 1) : normalized;
            if (String.IsNullOrEmpty(trimmed)) throw new InvalidDataException("压缩包包含空路径项。");

            char[] invalidNameChars = Path.GetInvalidFileNameChars();
            string[] segments = trimmed.Split('/');
            for (int i = 0; i < segments.Length; i++)
            {
                string seg = segments[i];
                if (String.IsNullOrEmpty(seg) || seg == "." || seg == ".." ||
                    seg.EndsWith(".", StringComparison.Ordinal) || seg.EndsWith(" ", StringComparison.Ordinal) ||
                    seg.IndexOfAny(invalidNameChars) >= 0)
                    throw new InvalidDataException("压缩包包含不合法路径段。");
                int dotIdx = seg.IndexOf('.');
                string baseName = dotIdx >= 0 ? seg.Substring(0, dotIdx) : seg;
                if (ReservedWindowsNames.Contains(baseName))
                    throw new InvalidDataException("压缩包包含 Windows 保留设备名路径。");
            }
            return String.Join("\\", segments);
        }

        private static void ExtractVerifiedArchive(string zipPath, string stageBase, string expectedFolderName,
            CancellationToken token, long maxExtractedBytes, int maxExtractedEntries)
        {
            string stageBaseFull = Path.GetFullPath(stageBase).TrimEnd('\\', '/');
            string stageBasePrefix = stageBaseFull + "\\";
            string expectedZipPrefix = expectedFolderName + "/";
            var seenPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            long totalExtracted = 0;
            int entryCount = 0;

            using (var zipStream = new FileStream(zipPath, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (var archive = new ZipArchive(zipStream, ZipArchiveMode.Read, false))
            {
                byte[] buffer = new byte[65536];
                foreach (var entry in archive.Entries)
                {
                    token.ThrowIfCancellationRequested();
                    entryCount++;
                    if (entryCount > maxExtractedEntries)
                        throw new InvalidDataException("安装包内文件数量超出安全上限。");

                    bool isDir;
                    string relWinPath = ValidateAndNormalizeEntryPath(entry.FullName, expectedZipPrefix, out isDir);
                    if (!seenPaths.Add(relWinPath))
                        throw new InvalidDataException("安装包内存在重复或大小写冲突的路径。");

                    string destination = Path.GetFullPath(Path.Combine(stageBaseFull, relWinPath));
                    int maxDestLen = isDir ? 247 : 259;
                    if (!destination.StartsWith(stageBasePrefix, StringComparison.OrdinalIgnoreCase) ||
                        destination.Length > maxDestLen)
                        throw new InvalidDataException("安装包解压目标路径越界或超长。");

                    if (isDir)
                    {
                        if (entry.Length != 0) throw new InvalidDataException("目录项长度异常。");
                        Directory.CreateDirectory(destination);
                        if (HasReparsePointInPath(destination))
                            throw new InvalidDataException("暂存目录出现重解析点，已中止解压。");
                        continue;
                    }

                    if (entry.Length < 0 || entry.Length > MaxSingleEntryBytes)
                        throw new InvalidDataException("安装包单文件大小超出安全上限。");

                    string parentDir = Path.GetDirectoryName(destination);
                    if (String.IsNullOrEmpty(parentDir) ||
                        (!String.Equals(parentDir, stageBaseFull, StringComparison.OrdinalIgnoreCase) &&
                         !parentDir.StartsWith(stageBasePrefix, StringComparison.OrdinalIgnoreCase)))
                        throw new InvalidDataException("解压父目录越界。");
                    Directory.CreateDirectory(parentDir);
                    if (HasReparsePointInPath(parentDir))
                        throw new InvalidDataException("暂存目录出现重解析点，已中止解压。");
                    if (File.Exists(destination) || Directory.Exists(destination))
                        throw new InvalidDataException("暂存目标路径发生冲突。");

                    long entryActual = 0;
                    using (var input = entry.Open())
                    using (var output = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536))
                    {
                        for (;;)
                        {
                            token.ThrowIfCancellationRequested();
                            int read = input.Read(buffer, 0, buffer.Length);
                            if (read == 0) break;
                            entryActual += read;
                            totalExtracted += read;
                            if (entryActual > MaxSingleEntryBytes || totalExtracted > maxExtractedBytes)
                                throw new InvalidDataException("安装包解压总大小超出安全上限。");
                            output.Write(buffer, 0, read);
                        }
                    }
                }
            }
        }

        private sealed class SyncProgress<T> : IProgress<T>
        {
            private readonly Action<T> callback;
            internal SyncProgress(Action<T> callback) { this.callback = callback; }
            public void Report(T value) { callback(value); }
        }

        internal async Task<StagedRelease> DownloadAndStage(
            Version currentVersion,
            IProgress<UpgradeProgress> progress,
            CancellationToken cancel,
            HttpMessageHandler handler = null,
            string tempRoot = null,
            long maxExtractedBytes = MaxExtractedBytes,
            int maxExtractedEntries = MaxExtractedEntries)
        {
            if (currentVersion == null || Version <= currentVersion)
                throw new InvalidDataException("目标版本不高于当前版本，已拦截降级或重复升级。");

            string rawTempRoot = String.IsNullOrWhiteSpace(tempRoot) ? Path.GetTempPath() : tempRoot;
            string effectiveTempRoot;
            try
            {
                effectiveTempRoot = Path.GetFullPath(rawTempRoot).TrimEnd('\\', '/');
            }
            catch (PathTooLongException)
            {
                throw new InvalidDataException(TempRootTooLongMessage);
            }

            string packageFolderName = PackageFolderName;
            int maxRequiredRelLen = 0;
            for (int i = 0; i < RequiredUpgradeRelatives.Length; i++)
            {
                if (RequiredUpgradeRelatives[i].Length > maxRequiredRelLen)
                    maxRequiredRelLen = RequiredUpgradeRelatives[i].Length;
            }
            int projectedStageBaseLen = effectiveTempRoot.Length + 1 + 48; // "\AHU-UpdateStage-" + 32 hex
            int projectedPackageRootLen = projectedStageBaseLen + 1 + packageFolderName.Length;
            int projectedPayloadRootLen = projectedPackageRootLen + 8; // "\payload"
            int projectedMaxFileLen = projectedPackageRootLen + 1 + maxRequiredRelLen;
            if (effectiveTempRoot.Length > MaxStageTempRootLength ||
                projectedStageBaseLen > 247 ||
                projectedPackageRootLen > 229 ||
                projectedPayloadRootLen > 223 ||
                projectedMaxFileLen > 259)
            {
                throw new InvalidDataException(TempRootTooLongMessage);
            }

            if (!Directory.Exists(effectiveTempRoot) || HasReparsePointInPath(effectiveTempRoot))
                throw new InvalidDataException("隔离暂存根目录不可用或包含重解析点。");

            string stageBase = Path.Combine(effectiveTempRoot, "AHU-UpdateStage-" + Guid.NewGuid().ToString("N"));
            if (!IsOwnedStageDirectoryPath(stageBase, effectiveTempRoot))
                throw new InvalidDataException("隔离暂存目录命名校验失败。");

            string tempPart = null;
            bool succeeded = false;
            try
            {
                Directory.CreateDirectory(stageBase);
                if (HasReparsePointInPath(stageBase))
                    throw new InvalidDataException("隔离暂存目录包含重解析点。");

                using (var client = new HttpClient(handler ?? new HttpClientHandler
                {
                    SslProtocols = System.Security.Authentication.SslProtocols.Tls12,
                    AllowAutoRedirect = false,
                    UseDefaultCredentials = false,
                    UseCookies = false
                }))
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel))
                {
                    timeout.CancelAfter(TimeSpan.FromMinutes(3));
                    var token = timeout.Token;
                    client.DefaultRequestHeaders.UserAgent.ParseAdd("AHU-Campus-Helper-Windows");

                    if (progress != null)
                        progress.Report(new UpgradeProgress { Stage = UpgradeStage.CheckingManifest, BytesReceived = 0, TotalBytes = archive.Size });

                    await VerifyManifest(client, token).ConfigureAwait(false);
                    token.ThrowIfCancellationRequested();

                    string zipTarget = Path.Combine(stageBase, packageFolderName + ".zip");
                    string candidate = Path.Combine(stageBase, ".ahu-" + Guid.NewGuid().ToString("N") + ".part");
                    IProgress<long> byteProgress = progress == null ? null : new SyncProgress<long>(count =>
                    {
                        progress.Report(new UpgradeProgress
                        {
                            Stage = count >= archive.Size ? UpgradeStage.VerifyingPackage : UpgradeStage.Downloading,
                            BytesReceived = count,
                            TotalBytes = archive.Size
                        });
                    });

                    try
                    {
                        using (var file = new FileStream(candidate, FileMode.CreateNew, FileAccess.ReadWrite,
                            FileShare.None, 65536, FileOptions.Asynchronous))
                        {
                            tempPart = candidate;
                            await CopyVerified(client, archive, file, byteProgress, token).ConfigureAwait(false);
                            token.ThrowIfCancellationRequested();
                            if (progress != null)
                                progress.Report(new UpgradeProgress { Stage = UpgradeStage.VerifyingPackage, BytesReceived = archive.Size, TotalBytes = archive.Size });
                            if (!IsSetupExe) CheckLayout(file);
                        }
                        token.ThrowIfCancellationRequested();
                        if (IsSetupExe)
                        {
                            ExtractEmbeddedZipFromSetupExe(tempPart, zipTarget, token);
                            try { File.Delete(tempPart); } catch { }
                            tempPart = null;
                        }
                        else
                        {
                            File.Move(tempPart, zipTarget);
                            tempPart = null;
                        }

                        if (progress != null)
                            progress.Report(new UpgradeProgress { Stage = UpgradeStage.ExtractingAndValidating, BytesReceived = archive.Size, TotalBytes = archive.Size });

                        ExtractVerifiedArchive(zipTarget, stageBase, packageFolderName, token, maxExtractedBytes, maxExtractedEntries);
                        token.ThrowIfCancellationRequested();

                        string packageRoot = Path.Combine(stageBase, packageFolderName);
                        string payloadRoot = Path.Combine(packageRoot, "payload");
                        if (packageRoot.Length > 229 || payloadRoot.Length > 223)
                            throw new InvalidDataException("暂存安装包路径超出 Windows 260 字符预算。");

                        foreach (string rel in RequiredUpgradeRelatives)
                        {
                            string reqPath = Path.Combine(packageRoot, rel);
                            if (!File.Exists(reqPath) || IsReparsePoint(reqPath))
                                throw new InvalidDataException("解压后的安装包缺少关键组件：" + rel);
                        }

                        string setupExePath = Path.Combine(packageRoot, "scripts\\CampusSetup.exe");
                        if (!IsValidDotNetPe(setupExePath))
                            throw new InvalidDataException("解压后的升级程序不是有效的可执行文件。");

                        string newTrayPath = Path.Combine(payloadRoot, "Tray\\CampusTray.exe");
                        Version binaryVer = ReadBinaryReleaseVersion(newTrayPath);
                        if (binaryVer == null || binaryVer != Version || binaryVer <= currentVersion)
                            throw new InvalidDataException("新安装包二进制版本号与目标正式版不匹配或存在降级风险。");

                        succeeded = true;
                        return new StagedRelease
                        {
                            Version = Version,
                            BinaryVersion = binaryVer,
                            StageBase = stageBase,
                            ZipPath = zipTarget,
                            PackageRoot = packageRoot,
                            PayloadRoot = payloadRoot,
                            SetupExePath = setupExePath
                        };
                    }
                    catch (Exception)
                    {
                        cancel.ThrowIfCancellationRequested();
                        if (timeout.IsCancellationRequested) throw new TimeoutException();
                        throw;
                    }
                }
            }
            finally
            {
                if (tempPart != null)
                {
                    try { File.Delete(tempPart); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
                if (!succeeded)
                {
                    TryCleanupStageDirectory(stageBase, effectiveTempRoot);
                }
            }
        }
    }
}
