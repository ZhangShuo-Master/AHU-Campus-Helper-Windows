using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using WinForms = System.Windows.Forms;

namespace AHU.CampusNetwork.SetupBootstrapper
{
    internal static class Program
    {
        private const string EmbeddedResourceName = "AHU.CampusHelper.ReleasePackage.zip";
        private const string OfficialReleaseUrl = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest";
        private const long MaxExtractedBytes = 128L * 1024 * 1024;
        private const int MaxExtractedEntries = 256;
        private const long MaxSingleEntryBytes = 64L * 1024 * 1024;
        private static readonly Regex StageLeafPattern = new Regex(@"\Aahu-s-[0-9a-f]{8}\z", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        private static readonly HashSet<string> ReservedWindowsNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
        };
        private static readonly string[] RequiredExtractedRelatives = new[]
        {
            "scripts\\CampusSetup.exe",
            "scripts\\Install-Release.ps1",
            "scripts\\Uninstall-Release.ps1",
            "payload\\CampusInstall.psm1",
            "payload\\Tray\\CampusTray.exe",
            "payload\\Tray\\CampusNetwork.Core.dll"
        };
        private static readonly HashSet<string> PowerShellInstallFlags = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "-Quiet",
            "-NoWizard",
            "-ParentDirectory",
            "-MigrateFrom",
            "-CreateDesktopShortcut",
            "-NoDesktopShortcut",
            "-CreateStartMenuShortcut",
            "-NoStartMenuShortcut",
            "-RegisterUninstallEntry",
            "-MigrateLegacy",
            "-RegisterTask",
            "-StartWithWindows",
            "-Complete",
            "-KeepAccountAndSettings",
            "-KeepLogs",
            "-RemoveLogs",
            "-RemoveTask",
            "-PreserveUnownedSystemEntries"
        };

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int nStdHandle);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern uint GetFileType(IntPtr hFile);

        private static bool HasRealRedirectedStdHandle(int nStdHandle)
        {
            IntPtr h = GetStdHandle(nStdHandle);
            if (h == IntPtr.Zero || h == new IntPtr(-1)) return false;
            uint ft = GetFileType(h);
            return ft == 1u || ft == 3u;
        }

        private static int RunProcessWithStdioForwarding(ProcessStartInfo psi)
        {
            bool redirIn = HasRealRedirectedStdHandle(-10);
            bool redirOut = HasRealRedirectedStdHandle(-11);
            bool redirErr = HasRealRedirectedStdHandle(-12);

            psi.RedirectStandardInput = redirIn;
            psi.RedirectStandardOutput = redirOut;
            psi.RedirectStandardError = redirErr;

            using (Process proc = Process.Start(psi))
            {
                Thread inThread = null;
                Thread outThread = null;
                Thread errThread = null;

                if (redirIn)
                {
                    inThread = new Thread(() =>
                    {
                        try
                        {
                            using (Stream src = Console.OpenStandardInput())
                            {
                                byte[] buf = new byte[4096];
                                int read;
                                while ((read = src.Read(buf, 0, buf.Length)) > 0)
                                {
                                    proc.StandardInput.BaseStream.Write(buf, 0, read);
                                    proc.StandardInput.BaseStream.Flush();
                                }
                            }
                        }
                        catch { }
                        finally
                        {
                            try { proc.StandardInput.Close(); } catch { }
                        }
                    });
                    inThread.IsBackground = true;
                    inThread.Start();
                }

                if (redirOut)
                {
                    outThread = new Thread(() =>
                    {
                        try
                        {
                            using (Stream dst = Console.OpenStandardOutput())
                            {
                                byte[] buf = new byte[4096];
                                int read;
                                while ((read = proc.StandardOutput.BaseStream.Read(buf, 0, buf.Length)) > 0)
                                {
                                    dst.Write(buf, 0, read);
                                    dst.Flush();
                                }
                            }
                        }
                        catch { }
                    });
                    outThread.IsBackground = true;
                    outThread.Start();
                }

                if (redirErr)
                {
                    errThread = new Thread(() =>
                    {
                        try
                        {
                            using (Stream dst = Console.OpenStandardError())
                            {
                                byte[] buf = new byte[4096];
                                int read;
                                while ((read = proc.StandardError.BaseStream.Read(buf, 0, buf.Length)) > 0)
                                {
                                    dst.Write(buf, 0, read);
                                    dst.Flush();
                                }
                            }
                        }
                        catch { }
                    });
                    errThread.IsBackground = true;
                    errThread.Start();
                }

                proc.WaitForExit();
                if (outThread != null) outThread.Join(5000);
                if (errThread != null) errThread.Join(5000);
                return proc.ExitCode;
            }
        }

        [STAThread]
        internal static int Main(string[] args)
        {
            string[] safeArgs = args ?? new string[0];
            bool isBootstrapSelfTest = false;
            string reportPath = "";
            bool hasQuiet = false;
            bool hasNoWizard = false;
            bool hasUninstall = false;
            bool hasOneClick = false;
            bool hasSelfTest = false;
            bool hasAutomate = false;
            bool needsPowerShellScript = false;

            for (int i = 0; i < safeArgs.Length; i++)
            {
                string tok = (safeArgs[i] ?? "").Trim();
                if (String.Equals(tok, "-BootstrapSelfTest", StringComparison.OrdinalIgnoreCase))
                {
                    isBootstrapSelfTest = true;
                }
                else if (String.Equals(tok, "-ReportPath", StringComparison.OrdinalIgnoreCase) && i + 1 < safeArgs.Length)
                {
                    reportPath = (safeArgs[i + 1] ?? "").Trim();
                }
                else if (String.Equals(tok, "-Quiet", StringComparison.OrdinalIgnoreCase))
                {
                    hasQuiet = true;
                    needsPowerShellScript = true;
                }
                else if (String.Equals(tok, "-NoWizard", StringComparison.OrdinalIgnoreCase))
                {
                    hasNoWizard = true;
                    needsPowerShellScript = true;
                }
                else if (String.Equals(tok, "-Uninstall", StringComparison.OrdinalIgnoreCase))
                {
                    hasUninstall = true;
                }
                else if (String.Equals(tok, "-OneClickUpgrade", StringComparison.OrdinalIgnoreCase))
                {
                    hasOneClick = true;
                }
                else if (String.Equals(tok, "-SelfTest", StringComparison.OrdinalIgnoreCase))
                {
                    hasSelfTest = true;
                }
                else if (String.Equals(tok, "-AutomateScript", StringComparison.OrdinalIgnoreCase))
                {
                    hasAutomate = true;
                }
                else if (PowerShellInstallFlags.Contains(tok))
                {
                    needsPowerShellScript = true;
                }
            }

            if (hasOneClick || hasSelfTest || hasAutomate)
            {
                needsPowerShellScript = false;
            }

            bool headless = isBootstrapSelfTest || hasQuiet || hasNoWizard || hasSelfTest || hasAutomate || !Environment.UserInteractive;

            try
            {
                string sysDir = Environment.SystemDirectory;
                if (!String.IsNullOrWhiteSpace(sysDir) && Directory.Exists(sysDir))
                {
                    Environment.CurrentDirectory = sysDir;
                }
            }
            catch { }

            string expectedFolder = ReadAssemblyMetadata("AHU.EmbeddedPackageFolder");
            string expectedSha256 = ReadAssemblyMetadata("AHU.EmbeddedPackageSha256");
            string releaseVersion = ReadAssemblyMetadata("AHU.ReleaseVersion");

            if (String.IsNullOrWhiteSpace(expectedFolder) ||
                String.IsNullOrWhiteSpace(expectedSha256) ||
                !Regex.IsMatch(expectedSha256, @"\A[0-9a-f]{64}\z"))
            {
                return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE",
                    "安装包元数据缺失或已损坏，无法启动安装向导。", headless);
            }

            byte[] zipBytes;
            string actualSha256;
            try
            {
                using (Stream res = Assembly.GetExecutingAssembly().GetManifestResourceStream(EmbeddedResourceName))
                {
                    if (res == null)
                    {
                        return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE",
                            "单文件安装包缺少内置程序包，请重新从官方发布页下载：\r\n" + OfficialReleaseUrl, headless);
                    }
                    using (var ms = new MemoryStream())
                    {
                        res.CopyTo(ms);
                        zipBytes = ms.ToArray();
                    }
                }
                using (var sha = SHA256.Create())
                {
                    actualSha256 = BitConverter.ToString(sha.ComputeHash(zipBytes)).Replace("-", "").ToLowerInvariant();
                }
                if (!String.Equals(actualSha256, expectedSha256, StringComparison.Ordinal))
                {
                    return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE",
                        "单文件安装包完整性校验（SHA-256）未通过，文件可能下载不完整或被篡改，请重新从官方发布页下载：\r\n" + OfficialReleaseUrl, headless);
                }
            }
            catch (Exception ex)
            {
                return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE",
                    "读取内置安装包失败：" + ex.Message, headless);
            }

            string tempRoot;
            try
            {
                tempRoot = ResolveSafeTempRoot();
            }
            catch (Exception ex)
            {
                return ReportFatalError(15, "PREREQUISITE_OR_CREDENTIAL_ERROR", ex.Message, headless);
            }

            CleanupStaleStageDirectories(tempRoot);

            string stageDir = Path.Combine(tempRoot, "ahu-s-" + Guid.NewGuid().ToString("N").Substring(0, 8));
            int extractedFileCount = 0;

            try
            {
                if (File.Exists(stageDir) || Directory.Exists(stageDir))
                {
                    return ReportFatalError(13, "INSTALL_CONCURRENT_BUSY",
                        "临时解压目录命名发生意外冲突，请重新双击运行安装程序。", headless);
                }

                Directory.CreateDirectory(stageDir);
                if (HasReparsePointInPath(stageDir))
                {
                    return ReportFatalError(14, "ACCESS_DENIED_OR_ELEVATED",
                        "临时解压目录包含符号链接或重解析点，已中止安装以保护系统安全。", headless);
                }

                extractedFileCount = ExtractVerifiedEmbeddedZip(zipBytes, stageDir, expectedFolder);

                foreach (string rel in RequiredExtractedRelatives)
                {
                    string reqPath = Path.Combine(stageDir, rel);
                    if (!File.Exists(reqPath) || IsReparsePoint(reqPath))
                    {
                        return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE",
                            "解压后的安装包缺少必需组件：" + rel + "。若被安全软件误拦截，请恢复或核对官方 .sha256 后重试。", headless);
                    }
                }

                string setupExePath = Path.Combine(stageDir, "scripts\\CampusSetup.exe");
                if (!IsValidDotNetPe(setupExePath))
                {
                    return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE",
                        "解压后的图形安装向导（CampusSetup.exe）校验无效，已停止启动。", headless);
                }

                string cleanPsModulePath = BuildCleanPs51ModulePath();

                if (isBootstrapSelfTest)
                {
                    return RunBootstrapSelfTest(
                        stageDir,
                        setupExePath,
                        cleanPsModulePath,
                        releaseVersion,
                        expectedFolder,
                        actualSha256,
                        extractedFileCount,
                        safeArgs,
                        reportPath);
                }

                if (needsPowerShellScript)
                {
                    string ps51 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                        "System32\\WindowsPowerShell\\v1.0\\powershell.exe");
                    string scriptPath = Path.Combine(stageDir,
                        hasUninstall ? "scripts\\Uninstall-Release.ps1" : "scripts\\Install-Release.ps1");

                    var forwarded = new List<string>();
                    forwarded.Add("-NoProfile");
                    forwarded.Add("-ExecutionPolicy");
                    forwarded.Add("Bypass");
                    forwarded.Add("-File");
                    forwarded.Add(scriptPath);
                    for (int i = 0; i < safeArgs.Length; i++)
                    {
                        string tok = safeArgs[i] ?? "";
                        if (hasUninstall && String.Equals(tok.Trim(), "-Uninstall", StringComparison.OrdinalIgnoreCase))
                            continue;
                        forwarded.Add(tok);
                    }

                    var psPsi = new ProcessStartInfo(ps51, JoinWin32Args(forwarded));
                    psPsi.UseShellExecute = false;
                    psPsi.CreateNoWindow = hasQuiet || HasRealRedirectedStdHandle(-10) || HasRealRedirectedStdHandle(-11);
                    psPsi.WorkingDirectory = Environment.SystemDirectory;
                    psPsi.EnvironmentVariables["PSModulePath"] = cleanPsModulePath;
                    return RunProcessWithStdioForwarding(psPsi);
                }

                var wizardArgs = new List<string>();
                for (int i = 0; i < safeArgs.Length; i++)
                {
                    string tok = safeArgs[i] ?? "";
                    if (String.Equals(tok.Trim(), "-Wizard", StringComparison.OrdinalIgnoreCase))
                        continue;
                    wizardArgs.Add(tok);
                }

                var psi = new ProcessStartInfo(setupExePath, JoinWin32Args(wizardArgs));
                psi.UseShellExecute = false;
                psi.WorkingDirectory = Environment.SystemDirectory;
                psi.EnvironmentVariables["PSModulePath"] = cleanPsModulePath;
                using (Process child = Process.Start(psi))
                {
                    child.WaitForExit();
                    return child.ExitCode;
                }
            }
            catch (InvalidDataException ex)
            {
                return ReportFatalError(11, "INCOMPLETE_RELEASE_PACKAGE", ex.Message, headless);
            }
            catch (UnauthorizedAccessException ex)
            {
                return ReportFatalError(14, "ACCESS_DENIED_OR_ELEVATED",
                    "无法访问临时解压目录或启动安装向导：" + ex.Message, headless);
            }
            catch (Exception ex)
            {
                return ReportFatalError(1, "INSTALL_FAILED",
                    "启动安装向导时出现异常：" + ex.Message, headless);
            }
            finally
            {
                TryCleanupStageDirectoryWithRetry(stageDir, tempRoot);
            }
        }

        private static int RunBootstrapSelfTest(
            string stageDir,
            string setupExePath,
            string cleanPsModulePath,
            string releaseVersion,
            string expectedFolder,
            string actualSha256,
            int extractedFileCount,
            string[] originalArgs,
            string reportPath)
        {
            string innerReport = Path.Combine(stageDir, ".inner-selftest.json");
            var childArgs = new List<string>();
            childArgs.Add("-SelfTest");
            childArgs.Add("-ReportPath");
            childArgs.Add(innerReport);
            for (int i = 0; i < originalArgs.Length; i++)
            {
                string tok = (originalArgs[i] ?? "").Trim();
                if ((String.Equals(tok, "-MockStateDirectory", StringComparison.OrdinalIgnoreCase) ||
                     String.Equals(tok, "-DesktopDirectory", StringComparison.OrdinalIgnoreCase) ||
                     String.Equals(tok, "-StartMenuDirectory", StringComparison.OrdinalIgnoreCase)) &&
                    i + 1 < originalArgs.Length)
                {
                    childArgs.Add(tok);
                    childArgs.Add(originalArgs[++i]);
                }
            }

            var psi = new ProcessStartInfo(setupExePath, JoinWin32Args(childArgs));
            psi.UseShellExecute = false;
            psi.WorkingDirectory = Environment.SystemDirectory;
            psi.EnvironmentVariables["PSModulePath"] = cleanPsModulePath;
            int innerExit;
            using (Process child = Process.Start(psi))
            {
                child.WaitForExit();
                innerExit = child.ExitCode;
            }

            var serializer = new JavaScriptSerializer();
            object innerObj = null;
            if (File.Exists(innerReport))
            {
                try { innerObj = serializer.DeserializeObject(File.ReadAllText(innerReport, Encoding.UTF8)); }
                catch { }
            }

            var report = new Dictionary<string, object>();
            report["releaseVersion"] = releaseVersion ?? "";
            report["packageFolder"] = expectedFolder ?? "";
            report["embeddedSha256"] = actualSha256 ?? "";
            report["extractedFileCount"] = extractedFileCount;
            report["stageDir"] = stageDir;
            report["innerExitCode"] = innerExit;
            report["innerReport"] = innerObj;

            if (!String.IsNullOrWhiteSpace(reportPath))
            {
                string parent = Path.GetDirectoryName(Path.GetFullPath(reportPath));
                if (!String.IsNullOrWhiteSpace(parent) && !Directory.Exists(parent))
                    Directory.CreateDirectory(parent);
                File.WriteAllText(reportPath, serializer.Serialize(report), new UTF8Encoding(false));
            }
            return innerExit;
        }

        private static string ReadAssemblyMetadata(string key)
        {
            object[] attrs = Assembly.GetExecutingAssembly().GetCustomAttributes(typeof(AssemblyMetadataAttribute), false);
            for (int i = 0; i < attrs.Length; i++)
            {
                var meta = attrs[i] as AssemblyMetadataAttribute;
                if (meta != null && String.Equals(meta.Key, key, StringComparison.Ordinal))
                    return meta.Value ?? "";
            }
            return "";
        }

        private static string ResolveSafeTempRoot()
        {
            var candidates = new List<string>();
            try
            {
                string p = Path.GetTempPath();
                if (!String.IsNullOrWhiteSpace(p)) candidates.Add(p);
            }
            catch { }

            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (!String.IsNullOrWhiteSpace(localAppData))
            {
                candidates.Add(Path.Combine(localAppData, "Temp"));
            }

            foreach (string raw in candidates)
            {
                string norm;
                try { norm = Path.GetFullPath(raw).TrimEnd('\\', '/'); }
                catch { continue; }
                if (!Directory.Exists(norm) || HasReparsePointInPath(norm)) continue;

                // Stage leaf is "ahu-s-" + 8 hex = 14 chars; max relative file inside payload is ~46 chars.
                int projectedStageLen = norm.Length + 1 + 14;
                int projectedPayloadLen = projectedStageLen + 8; // "\payload"
                int projectedMaxFileLen = projectedStageLen + 1 + 52;
                if (projectedStageLen <= 210 && projectedPayloadLen <= 223 && projectedMaxFileLen <= 259)
                {
                    return norm;
                }
            }

            throw new InvalidOperationException(
                "当前系统临时目录（%TEMP%）路径过长或不可写，超出 Windows 260 字符限制；请尝试设置较短的 TEMP 路径或下载官方离线 ZIP 包解压后安装。");
        }

        private static int ExtractVerifiedEmbeddedZip(byte[] zipBytes, string stageDir, string expectedFolderName)
        {
            string stageFull = Path.GetFullPath(stageDir).TrimEnd('\\', '/');
            string stagePrefix = stageFull + "\\";
            string expectedZipPrefix = expectedFolderName + "/";
            var seenPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            long totalExtracted = 0;
            int entryCount = 0;
            int fileCount = 0;

            using (var ms = new MemoryStream(zipBytes, false))
            using (var archive = new ZipArchive(ms, ZipArchiveMode.Read, false))
            {
                byte[] buffer = new byte[65536];
                foreach (ZipArchiveEntry entry in archive.Entries)
                {
                    entryCount++;
                    if (entryCount > MaxExtractedEntries)
                        throw new InvalidDataException("内置安装包文件数量超出安全上限。");

                    bool isDir;
                    string relWinPath = ValidateAndStripFolderPrefix(entry.FullName, expectedZipPrefix, out isDir);
                    if (String.IsNullOrEmpty(relWinPath))
                    {
                        if (!isDir || entry.Length != 0)
                            throw new InvalidDataException("内置安装包顶层目录项异常。");
                        continue;
                    }

                    if (!seenPaths.Add(relWinPath))
                        throw new InvalidDataException("内置安装包存在重复或大小写冲突的路径。");

                    string destination = Path.GetFullPath(Path.Combine(stageFull, relWinPath));
                    int maxDestLen = isDir ? 247 : 259;
                    if (!destination.StartsWith(stagePrefix, StringComparison.OrdinalIgnoreCase) ||
                        destination.Length > maxDestLen)
                        throw new InvalidDataException("内置安装包解压路径越界或超长。");

                    if (isDir)
                    {
                        if (entry.Length != 0) throw new InvalidDataException("内置安装包目录项长度异常。");
                        Directory.CreateDirectory(destination);
                        if (HasReparsePointInPath(destination))
                            throw new InvalidDataException("临时解压目录出现重解析点，已中止解压。");
                        continue;
                    }

                    if (entry.Length < 0 || entry.Length > MaxSingleEntryBytes)
                        throw new InvalidDataException("内置安装包单文件大小超出安全上限。");

                    string parentDir = Path.GetDirectoryName(destination);
                    if (String.IsNullOrEmpty(parentDir) ||
                        (!String.Equals(parentDir, stageFull, StringComparison.OrdinalIgnoreCase) &&
                         !parentDir.StartsWith(stagePrefix, StringComparison.OrdinalIgnoreCase)))
                        throw new InvalidDataException("解压父目录越界。");

                    Directory.CreateDirectory(parentDir);
                    if (HasReparsePointInPath(parentDir))
                        throw new InvalidDataException("临时解压目录出现重解析点，已中止解压。");
                    if (File.Exists(destination) || Directory.Exists(destination))
                        throw new InvalidDataException("临时解压目标路径发生冲突。");

                    long entryActual = 0;
                    using (Stream input = entry.Open())
                    using (var output = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536))
                    {
                        for (;;)
                        {
                            int read = input.Read(buffer, 0, buffer.Length);
                            if (read == 0) break;
                            entryActual += read;
                            totalExtracted += read;
                            if (entryActual > MaxSingleEntryBytes || totalExtracted > MaxExtractedBytes)
                                throw new InvalidDataException("内置安装包解压总大小超出安全上限。");
                            output.Write(buffer, 0, read);
                        }
                    }
                    fileCount++;
                }
            }
            return fileCount;
        }

        private static string ValidateAndStripFolderPrefix(string rawEntryName, string expectedPrefix, out bool isDirectory)
        {
            isDirectory = false;
            if (String.IsNullOrEmpty(rawEntryName) || rawEntryName.IndexOf('\0') >= 0 || rawEntryName.IndexOf(':') >= 0)
                throw new InvalidDataException("内置安装包包含非法路径字符。");
            string normalized = rawEntryName.Replace('\\', '/');
            if (!normalized.StartsWith(expectedPrefix, StringComparison.Ordinal) ||
                normalized.StartsWith("/", StringComparison.Ordinal) ||
                normalized.Contains("//"))
                throw new InvalidDataException("内置安装包路径越界或目录结构不合法。");

            isDirectory = normalized.EndsWith("/", StringComparison.Ordinal);
            string inner = normalized.Substring(expectedPrefix.Length);
            if (isDirectory && inner.EndsWith("/", StringComparison.Ordinal))
                inner = inner.Substring(0, inner.Length - 1);
            if (String.IsNullOrEmpty(inner))
                return "";

            char[] invalidNameChars = Path.GetInvalidFileNameChars();
            string[] segments = inner.Split('/');
            for (int i = 0; i < segments.Length; i++)
            {
                string seg = segments[i];
                if (String.IsNullOrEmpty(seg) || seg == "." || seg == ".." ||
                    seg.EndsWith(".", StringComparison.Ordinal) || seg.EndsWith(" ", StringComparison.Ordinal) ||
                    seg.IndexOfAny(invalidNameChars) >= 0)
                    throw new InvalidDataException("内置安装包包含不合法路径段。");
                int dotIdx = seg.IndexOf('.');
                string baseName = dotIdx >= 0 ? seg.Substring(0, dotIdx) : seg;
                if (ReservedWindowsNames.Contains(baseName))
                    throw new InvalidDataException("内置安装包包含 Windows 保留设备名路径。");
            }
            return String.Join("\\", segments);
        }

        private static bool IsReparsePoint(string path)
        {
            try
            {
                return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0;
            }
            catch
            {
                return false;
            }
        }

        private static bool HasReparsePointInPath(string path)
        {
            if (String.IsNullOrWhiteSpace(path)) return false;
            try
            {
                string cur = Path.GetFullPath(path).TrimEnd('\\', '/');
                string root = Path.GetPathRoot(cur);
                while (!String.IsNullOrEmpty(cur))
                {
                    if (!String.IsNullOrEmpty(root) && String.Equals(cur + "\\", root, StringComparison.OrdinalIgnoreCase))
                        break;
                    if ((File.Exists(cur) || Directory.Exists(cur)) && IsReparsePoint(cur))
                        return true;
                    string parent = Path.GetDirectoryName(cur);
                    if (String.IsNullOrEmpty(parent) || String.Equals(parent, cur, StringComparison.OrdinalIgnoreCase))
                        break;
                    cur = parent;
                }
            }
            catch
            {
                return true;
            }
            return false;
        }

        private static bool IsValidDotNetPe(string path)
        {
            if (String.IsNullOrWhiteSpace(path) || !File.Exists(path) || IsReparsePoint(path)) return false;
            try
            {
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    if (fs.Length < 256 || fs.Length > MaxSingleEntryBytes) return false;
                    using (var br = new BinaryReader(fs, Encoding.ASCII, true))
                    {
                        if (br.ReadUInt16() != 0x5A4D) return false;
                        fs.Seek(0x3C, SeekOrigin.Begin);
                        int peOffset = br.ReadInt32();
                        if (peOffset < 0x40 || peOffset > fs.Length - 248) return false;
                        fs.Seek(peOffset, SeekOrigin.Begin);
                        if (br.ReadUInt32() != 0x00004550) return false;
                        fs.Seek(peOffset + 24, SeekOrigin.Begin);
                        ushort magic = br.ReadUInt16();
                        int rvaCountOffset;
                        int clrDirOffset;
                        if (magic == 0x010B)
                        {
                            rvaCountOffset = peOffset + 24 + 92;
                            clrDirOffset = peOffset + 24 + 208;
                        }
                        else if (magic == 0x020B)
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
            catch
            {
                return false;
            }
        }

        private static bool IsOwnedStageDirectory(string candidatePath, string expectedTempRoot)
        {
            if (String.IsNullOrWhiteSpace(candidatePath) || String.IsNullOrWhiteSpace(expectedTempRoot)) return false;
            try
            {
                string normTemp = Path.GetFullPath(expectedTempRoot).TrimEnd('\\', '/');
                string normCand = Path.GetFullPath(candidatePath).TrimEnd('\\', '/');
                string parent = Path.GetDirectoryName(normCand);
                if (String.IsNullOrEmpty(parent) || !String.Equals(parent.TrimEnd('\\', '/'), normTemp, StringComparison.OrdinalIgnoreCase))
                    return false;
                string leaf = Path.GetFileName(normCand);
                if (String.IsNullOrEmpty(leaf) || !StageLeafPattern.IsMatch(leaf))
                    return false;
                if (File.Exists(normCand)) return false;
                if (Directory.Exists(normCand) && IsReparsePoint(normCand)) return false;
                if (HasReparsePointInPath(normCand)) return false;
                return true;
            }
            catch
            {
                return false;
            }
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

        private static void TryCleanupStageDirectoryWithRetry(string stageDir, string expectedTempRoot)
        {
            if (!IsOwnedStageDirectory(stageDir, expectedTempRoot)) return;
            for (int attempt = 0; attempt < 6; attempt++)
            {
                if (!Directory.Exists(stageDir)) return;
                if (DeleteNonReparseTree(stageDir)) return;
                Thread.Sleep(150);
            }
        }

        private static void CleanupStaleStageDirectories(string tempRoot)
        {
            try
            {
                if (!Directory.Exists(tempRoot) || HasReparsePointInPath(tempRoot)) return;
                DateTime nowUtc = DateTime.UtcNow;
                foreach (string dir in Directory.GetDirectories(tempRoot, "ahu-s-*"))
                {
                    if (!IsOwnedStageDirectory(dir, tempRoot)) continue;
                    try
                    {
                        DateTime lastWrite = Directory.GetLastWriteTimeUtc(dir);
                        if (nowUtc - lastWrite < TimeSpan.FromMinutes(60)) continue;
                        DeleteNonReparseTree(dir);
                    }
                    catch { }
                }
            }
            catch { }
        }

        private static string BuildCleanPs51ModulePath()
        {
            string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string docs = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
            string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            return String.Join(Path.PathSeparator.ToString(), new[]
            {
                Path.Combine(docs, "WindowsPowerShell\\Modules"),
                Path.Combine(pf, "WindowsPowerShell\\Modules"),
                Path.Combine(winDir, "System32\\WindowsPowerShell\\v1.0\\Modules")
            });
        }

        private static string JoinWin32Args(List<string> args)
        {
            if (args == null || args.Count == 0) return "";
            var sb = new StringBuilder();
            for (int i = 0; i < args.Count; i++)
            {
                if (i > 0) sb.Append(' ');
                sb.Append(QuoteWin32Arg(args[i]));
            }
            return sb.ToString();
        }

        private static string QuoteWin32Arg(string arg)
        {
            string s = arg ?? "";
            var sb = new StringBuilder(s.Length + 8);
            sb.Append('"');
            int bsCount = 0;
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == '\\')
                {
                    bsCount++;
                }
                else if (c == '"')
                {
                    sb.Append('\\', bsCount * 2 + 1);
                    sb.Append('"');
                    bsCount = 0;
                }
                else
                {
                    if (bsCount > 0)
                    {
                        sb.Append('\\', bsCount);
                        bsCount = 0;
                    }
                    sb.Append(c);
                }
            }
            if (bsCount > 0)
            {
                sb.Append('\\', bsCount * 2);
            }
            sb.Append('"');
            return sb.ToString();
        }

        private static int ReportFatalError(int exitCode, string errorCode, string message, bool headless)
        {
            string full = "[ERROR_CODE: " + errorCode + "] (ExitCode=" + exitCode + ")\r\n" + message;
            if (!headless)
            {
                try
                {
                    WinForms.MessageBox.Show(
                        message,
                        "AHU 校园网助手 安装程序",
                        WinForms.MessageBoxButtons.OK,
                        WinForms.MessageBoxIcon.Error);
                }
                catch { }
            }
            else
            {
                try { Console.WriteLine(full); } catch { }
            }
            return exitCode;
        }
    }
}
