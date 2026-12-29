using System;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using Microsoft.Web.WebView2.Core;

namespace AHU.CampusNetwork {
    // A new private WebView per attempt. Only the portal's own JS implements
    // the form encoding. No credentials, response bodies or URLs on stdout.
    internal sealed class CampusPortal : Form {
        const string Home = "http://172.16.253.3/";
        const string Login = "http://172.16.253.3:803/eportal/portal/login";
        readonly bool inspect, fixture, online, rehearse, pipeTest;
        readonly string folder = ResolveCacheFolder();
        System.Diagnostics.Process browser;

        static string WritePortalSessionMarker(string targetFolder) {
            try {
                Directory.CreateDirectory(targetFolder);
                string markerPath = Path.Combine(targetFolder, ".campus-webview2-session.json");
                string markerJson = "{\"appId\":\"AHU-Campus-Helper-Windows\",\"hostExe\":\"CampusPortal.exe\",\"ownerPid\":" +
                    System.Diagnostics.Process.GetCurrentProcess().Id.ToString(System.Globalization.CultureInfo.InvariantCulture) + "}";
                File.WriteAllText(markerPath, markerJson, new UTF8Encoding(false));
            } catch { }
            return targetFolder;
        }

        static string ResolveCacheFolder() {
            string leaf = "w-" + Guid.NewGuid().ToString("N").Substring(0, 12);
            try {
                string baseDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
                DirectoryInfo binInfo = new DirectoryInfo(baseDir);
                DirectoryInfo rootInfo = binInfo.Parent;
                if (rootInfo != null && rootInfo.Exists && (rootInfo.Attributes & FileAttributes.ReparsePoint) == 0 &&
                    (File.Exists(Path.Combine(rootInfo.FullName, "CampusAuthentication.psm1")) ||
                     File.Exists(Path.Combine(rootInfo.FullName, "CampusInstall.psm1")))) {
                    string coLocatedCache = Path.Combine(rootInfo.FullName, "cache");
                    string candidate = Path.Combine(coLocatedCache, leaf);
                    // Reserve headroom for Chromium WebView2 internal EBWebView profile subpaths under Win32 MAX_PATH
                    if (candidate.Length <= 195) {
                        if (Directory.Exists(coLocatedCache)) {
                            if ((File.GetAttributes(coLocatedCache) & FileAttributes.ReparsePoint) != 0)
                                return WritePortalSessionMarker(Path.Combine(Path.GetTempPath(), leaf));
                        } else {
                            Directory.CreateDirectory(coLocatedCache);
                        }
                        return WritePortalSessionMarker(candidate);
                    }
                }
            } catch { }
            return WritePortalSessionMarker(Path.Combine(Path.GetTempPath(), leaf));
        }
        CoreWebView2Environment env;
        CoreWebView2Controller controller;
        CoreWebView2 web;
        bool armed, sent, done;
        string terminalResult;
        int requests;
        string ip, index;
        readonly Timer timer = new Timer();
        static int exitCode = 1;

        [STAThread]
        static int Main(string[] args) {
            if (args.Length != 1 || (args[0] != "-CheckPage" && args[0] != "-CheckForm" && args[0] != "-Login" &&
                args[0] != "-SelfTest" && args[0] != "-SelfTestOnline" && args[0] != "-SelfTestPipe")) return 2;
            try {
                foreach (string key in new[] { "WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", "WEBVIEW2_USER_DATA_FOLDER",
                        "WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", "WEBVIEW2_PIPE_FOR_SCRIPT_DEBUGGER" })
                    Environment.SetEnvironmentVariable(key, null);
                string arch = !Environment.Is64BitProcess ? "x86" :
                    Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") == "ARM64" ? "arm64" : "x64";
                CoreWebView2Environment.SetLoaderDllFolderPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, arch));
                using (var window = new CampusPortal(args[0])) {
                    try { Application.Run(window); }
                    finally { window.ReleaseProfile(); }
                }
            } catch { Console.WriteLine("PortalUnavailable"); }
            return exitCode;
        }
        // Edge keeps its files open briefly. The parent already received the result.
        void ReleaseProfile() {
            if (browser!=null) {
                try { browser.WaitForExit(8500); } catch (InvalidOperationException) {}
                browser.Dispose();
            }
            for (int i=0;i<20 && Directory.Exists(folder);i++) {
                try {
                    if (TryCleanOwnedPortalProfile(folder)) break;
                } catch (IOException) {} catch (UnauthorizedAccessException) {}
                System.Threading.Thread.Sleep(100);
            }
            try {
                string parentCache = Path.GetDirectoryName(folder);
                if (!String.IsNullOrEmpty(parentCache) &&
                    String.Equals(Path.GetFileName(parentCache), "cache", StringComparison.OrdinalIgnoreCase) &&
                    Directory.Exists(parentCache) &&
                    (File.GetAttributes(parentCache) & FileAttributes.ReparsePoint) == 0 &&
                    Directory.GetFileSystemEntries(parentCache).Length == 0) {
                    Directory.Delete(parentCache, false);
                }
            } catch { }
        }

        static bool EqualsAnyIgnoreCase(string value, params string[] candidates) {
            if (value == null) return false;
            for (int i = 0; i < candidates.Length; i++) {
                if (String.Equals(value, candidates[i], StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        static bool EqualsAnyOrdinal(string value, params string[] candidates) {
            if (value == null) return false;
            for (int i = 0; i < candidates.Length; i++) {
                if (String.Equals(value, candidates[i], StringComparison.Ordinal)) return true;
            }
            return false;
        }

        static bool IsBackupOrUserCopyName(string name) {
            if (String.IsNullOrEmpty(name)) return true;
            if (name[name.Length - 1] == '~' || name[name.Length - 1] == '#' || name.StartsWith(".#", StringComparison.Ordinal)) return true;
            string ext = Path.GetExtension(name);
            if (!String.IsNullOrEmpty(ext) && EqualsAnyIgnoreCase(ext,
                    ".bak", ".old", ".orig", ".backup", ".bkp", ".copy", ".save", ".sav", ".tmp", ".temp", ".swp", ".swo")) {
                return true;
            }
            return System.Text.RegularExpressions.Regex.IsMatch(name,
                "(?: - Copy(?:$|\\s|\\.)| - \\u526F\\u672C(?:$|\\s|\\.)|[._\\s-]\\u526F\\u672C(?:$|\\s|\\.)|^\\u526F\\u672C\\s|\\s\\(\\d+\\)(?:$|\\.)|[._-](?:bak|old|orig|backup|bkp|copy|save|sav|tmp|temp)(?:$|\\.|[0-9_-]))",
                System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        }

        static bool HasValidOwnedSessionMarker(string markerPath) {
            try {
                if (String.IsNullOrEmpty(markerPath) || !File.Exists(markerPath)) return false;
                if ((File.GetAttributes(markerPath) & FileAttributes.ReparsePoint) != 0) return false;
                FileInfo fi = new FileInfo(markerPath);
                if (fi.Length < 10L || fi.Length > 16384L) return false;
                var dict = new JavaScriptSerializer().Deserialize<System.Collections.Generic.Dictionary<string, object>>(
                    File.ReadAllText(markerPath, Encoding.UTF8));
                if (dict == null) return false;
                foreach (string k in dict.Keys) {
                    if (!String.Equals(k, "appId", StringComparison.Ordinal) &&
                        !String.Equals(k, "hostExe", StringComparison.Ordinal) &&
                        !String.Equals(k, "ownerPid", StringComparison.Ordinal)) {
                        return false;
                    }
                }
                object appIdObj;
                if (!dict.TryGetValue("appId", out appIdObj) ||
                    !String.Equals(Convert.ToString(appIdObj), "AHU-Campus-Helper-Windows", StringComparison.Ordinal)) {
                    return false;
                }
                object hostObj;
                if (dict.TryGetValue("hostExe", out hostObj)) {
                    if (!(hostObj is string) || !String.Equals((string)hostObj, "CampusPortal.exe", StringComparison.OrdinalIgnoreCase)) {
                        return false;
                    }
                }
                object pidObj;
                if (dict.TryGetValue("ownerPid", out pidObj)) {
                    if (pidObj == null || pidObj is bool || pidObj is string) return false;
                    long pidVal = Convert.ToInt64(pidObj, System.Globalization.CultureInfo.InvariantCulture);
                    if (pidVal < 1L || pidVal > Int32.MaxValue) return false;
                }
                return true;
            } catch {
                return false;
            }
        }

        static bool HasValidMinidumpHeader(string filePath) {
            try {
                if (String.IsNullOrEmpty(filePath) || !File.Exists(filePath)) return false;
                if ((File.GetAttributes(filePath) & FileAttributes.ReparsePoint) != 0) return false;
                using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                    if (fs.Length < 32L) return false;
                    byte[] hdr = new byte[6];
                    if (fs.Read(hdr, 0, 6) != 6) return false;
                    return hdr[0] == 0x4D && hdr[1] == 0x44 && hdr[2] == 0x4D && hdr[3] == 0x50 &&
                        hdr[4] == 0x93 && hdr[5] == 0xA7;
                }
            } catch {
                return false;
            }
        }

        static bool HasValidChromiumPmaHeader(string filePath) {
            try {
                if (String.IsNullOrEmpty(filePath) || !File.Exists(filePath)) return false;
                if ((File.GetAttributes(filePath) & FileAttributes.ReparsePoint) != 0) return false;
                using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                    if (fs.Length < 4096L || (fs.Length % 4096L) != 0L) return false;
                    byte[] hdr = new byte[4];
                    if (fs.Read(hdr, 0, 4) != 4) return false;
                    return hdr[0] == 0xDC && hdr[1] == 0x05 && hdr[2] == 0x83 && hdr[3] == 0x40;
                }
            } catch {
                return false;
            }
        }

        static bool HasValidChromiumPreferencesBackupContent(string filePath) {
            try {
                if (String.IsNullOrEmpty(filePath) || !File.Exists(filePath)) return false;
                if ((File.GetAttributes(filePath) & FileAttributes.ReparsePoint) != 0) return false;
                FileInfo fi = new FileInfo(filePath);
                if (fi.Length < 128L || fi.Length > 4194304L) return false;
                var ser = new JavaScriptSerializer();
                ser.MaxJsonLength = 4194304;
                var root = ser.Deserialize<System.Collections.Generic.Dictionary<string, object>>(
                    File.ReadAllText(filePath, Encoding.UTF8));
                if (root == null) return false;
                object profObj;
                if (!root.TryGetValue("profile", out profObj)) return false;
                var prof = profObj as System.Collections.Generic.Dictionary<string, object>;
                if (prof == null) return false;
                object verObj, timeObj, exitObj;
                if (!prof.TryGetValue("created_by_version", out verObj) || !(verObj is string) ||
                    !System.Text.RegularExpressions.Regex.IsMatch((string)verObj, "^\\d+\\.\\d+\\.\\d+\\.\\d+$")) {
                    return false;
                }
                if (!prof.TryGetValue("creation_time", out timeObj) || !(timeObj is string) ||
                    !System.Text.RegularExpressions.Regex.IsMatch((string)timeObj, "^\\d{10,25}$")) {
                    return false;
                }
                if (!prof.TryGetValue("exit_type", out exitObj) || !(exitObj is string) ||
                    !System.Text.RegularExpressions.Regex.IsMatch((string)exitObj, "^[A-Za-z]{3,32}$")) {
                    return false;
                }
                object sessObj;
                if (root.TryGetValue("sessions", out sessObj) &&
                    sessObj is System.Collections.Generic.Dictionary<string, object>) {
                    return true;
                }
                object extObj;
                if (root.TryGetValue("extensions", out extObj)) {
                    var extDict = extObj as System.Collections.Generic.Dictionary<string, object>;
                    object lastVerObj;
                    if (extDict != null && extDict.TryGetValue("last_chrome_version", out lastVerObj) &&
                        (lastVerObj is string) &&
                        System.Text.RegularExpressions.Regex.IsMatch((string)lastVerObj, "^\\d+\\.\\d+\\.\\d+\\.\\d+$")) {
                        return true;
                    }
                }
                return false;
            } catch {
                return false;
            }
        }

        static bool HasValidChromiumSecurePreferencesBackupContent(string filePath) {
            try {
                if (String.IsNullOrEmpty(filePath) || !File.Exists(filePath)) return false;
                if ((File.GetAttributes(filePath) & FileAttributes.ReparsePoint) != 0) return false;
                FileInfo fi = new FileInfo(filePath);
                if (fi.Length < 128L || fi.Length > 4194304L) return false;
                var ser = new JavaScriptSerializer();
                ser.MaxJsonLength = 4194304;
                var root = ser.Deserialize<System.Collections.Generic.Dictionary<string, object>>(
                    File.ReadAllText(filePath, Encoding.UTF8));
                if (root == null) return false;
                object protObj;
                if (!root.TryGetValue("protection", out protObj)) return false;
                var prot = protObj as System.Collections.Generic.Dictionary<string, object>;
                if (prot == null) return false;
                object macsObj, superMacObj;
                if (!prot.TryGetValue("macs", out macsObj) || !prot.TryGetValue("super_mac", out superMacObj)) {
                    return false;
                }
                var macs = macsObj as System.Collections.Generic.Dictionary<string, object>;
                if (macs == null || macs.Count == 0) return false;
                return (superMacObj is string) &&
                    System.Text.RegularExpressions.Regex.IsMatch((string)superMacObj, "^[0-9A-F]{64}$");
            } catch {
                return false;
            }
        }

        static bool IsOwnedEbWebViewRelativeDir(string[] dirSegs) {
            if (dirSegs == null || dirSegs.Length == 0) return true;
            string top = dirSegs[0];

            if (String.Equals(top, "Default", StringComparison.OrdinalIgnoreCase)) {
                if (dirSegs.Length == 1) return true;
                string defSub = dirSegs[1];
                if (EqualsAnyIgnoreCase(defSub, "Network", "Sessions", "Top Sites", "Trust Tokens")) {
                    return dirSegs.Length == 2;
                }
                if (EqualsAnyIgnoreCase(defSub, "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache",
                        "DawnWebGPUCache", "Shared Dictionary", "Service Worker")) {
                    for (int i = 2; i < dirSegs.Length; i++) {
                        string seg = dirSegs[i];
                        if (!EqualsAnyIgnoreCase(seg, "Cache_Data", "No_Vary_Search", "js", "wasm", "webui_js",
                                "index-dir", "cache", "CacheStorage", "ScriptCache", "Database") &&
                            !System.Text.RegularExpressions.Regex.IsMatch(seg,
                                "^(?:[0-9a-f]{16,64}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9]{1,4})$")) {
                            return false;
                        }
                    }
                    return true;
                }
                if (EqualsAnyIgnoreCase(defSub, "Local Storage", "Session Storage", "IndexedDB", "blob_storage",
                        "databases", "File System", "Platform Notifications", "Sync Data", "Web Applications",
                        "AutofillStrikeDatabase", "BudgetDatabase", "ClientCertificates", "commerce_subscription_db",
                        "coupon_db", "discounts_db", "discount_infos_db", "shared_proto_db", "SharedProtoDB",
                        "Download Service", "Extension Rules", "Extension Scripts", "Extension State",
                        "Feature Engagement Tracker", "GCM Store", "optimization_guide_hint_cache_store",
                        "optimization_guide_model_and_features_store", "parcel_tracking_db", "PersistentOriginTrials",
                        "Safe Browsing Network", "Search Logos", "Segmentation Platform",
                        "Site Characteristics Database", "Storage", "VideoDecodeStats", "WebrtcVideoStats")) {
                    for (int i = 2; i < dirSegs.Length; i++) {
                        string seg = dirSegs[i];
                        if (!EqualsAnyIgnoreCase(seg, "leveldb", "LevelDB", "metadata", "EntryDB", "Files",
                                "AvailabilityDB", "EventDB", "Encryption", "SegmentInfoDB", "SignalDB",
                                "SignalStorageConfigDB", "ext", "000") &&
                            !System.Text.RegularExpressions.Regex.IsMatch(seg,
                                "^(?:[a-zA-Z0-9_.-]+@[0-9]+|[a-zA-Z]+_[a-zA-Z0-9_.-]+_[0-9]+)\\.indexeddb\\.(?:leveldb|blob)$",
                                System.Text.RegularExpressions.RegexOptions.IgnoreCase) &&
                            !System.Text.RegularExpressions.Regex.IsMatch(seg,
                                "^(?:[0-9a-f]{16,64}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$")) {
                            return false;
                        }
                    }
                    return true;
                }
                return false;
            }

            if (String.Equals(top, "BrowserMetrics", StringComparison.OrdinalIgnoreCase)) {
                return dirSegs.Length == 1;
            }
            if (String.Equals(top, "Crashpad", StringComparison.OrdinalIgnoreCase)) {
                return dirSegs.Length == 1 || (dirSegs.Length == 2 && EqualsAnyIgnoreCase(dirSegs[1], "reports", "attachments"));
            }
            if (String.Equals(top, "GPUPersistentCache", StringComparison.OrdinalIgnoreCase)) {
                if (dirSegs.Length == 1) return true;
                if (!EqualsAnyIgnoreCase(dirSegs[1], "DawnGraphiteCache", "DawnWebGPUCache", "ShaderCache")) return false;
                if (dirSegs.Length == 2) return true;
                return dirSegs.Length == 3 && System.Text.RegularExpressions.Regex.IsMatch(dirSegs[2], "^[A-Z0-9]{16,64}$");
            }
            if (EqualsAnyIgnoreCase(top, "ShaderCache", "GrShaderCache", "GraphiteDawnCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache")) {
                return dirSegs.Length == 1 || (dirSegs.Length == 2 && EqualsAnyIgnoreCase(dirSegs[1], "Cache_Data", "index-dir"));
            }
            if (String.Equals(top, "SmartScreen", StringComparison.OrdinalIgnoreCase)) {
                return dirSegs.Length == 1 || (dirSegs.Length == 2 && String.Equals(dirSegs[1], "RemoteData", StringComparison.OrdinalIgnoreCase));
            }
            if (EqualsAnyIgnoreCase(top, "component_crx_cache", "Component CRX Cache", "extensions_crx_cache")) {
                return dirSegs.Length == 1;
            }
            if (String.Equals(top, "Subresource Filter", StringComparison.OrdinalIgnoreCase)) {
                if (dirSegs.Length == 1) return true;
                if (EqualsAnyIgnoreCase(dirSegs[1], "Unindexed Rules", "Indexed Rules")) {
                    if (dirSegs.Length == 2) return true;
                    if (dirSegs.Length == 3) return System.Text.RegularExpressions.Regex.IsMatch(dirSegs[2], "^\\d+(?:\\.\\d+){0,4}$");
                    return dirSegs.Length == 4 &&
                        System.Text.RegularExpressions.Regex.IsMatch(dirSegs[2], "^\\d+$") &&
                        System.Text.RegularExpressions.Regex.IsMatch(dirSegs[3], "^\\d+(?:\\.\\d+){1,4}$");
                }
                return dirSegs.Length == 2 && System.Text.RegularExpressions.Regex.IsMatch(dirSegs[1], "^\\d+(?:\\.\\d+){1,4}$");
            }
            if (EqualsAnyIgnoreCase(top, "Speech Recognition", "TrustTokenKeyCommitments",
                    "CertificateRevocation", "OriginTrials", "PKIMetadata", "Safe Browsing", "Trust Protection Lists",
                    "ZxcvbnData", "MEIPreload", "FirstPartySetsPreloaded", "hyphen-data", "WidevineCdm",
                    "SwReporter", "Snapshots", "AutoLaunchProtocolsComponent", "ClientSidePhishing", "Crowd Deny",
                    "DesktopSharingHub", "FileTypePolicies", "InterventionPolicyDatabase", "OptimizationHints",
                    "SafetyTips", "SSLErrorAssistant", "TLSDeprecationConfig", "TpcdMetadata", "WebStore")) {
                return dirSegs.Length == 1 || (dirSegs.Length == 2 && System.Text.RegularExpressions.Regex.IsMatch(dirSegs[1], "^\\d+(?:\\.\\d+){1,4}$"));
            }
            return false;
        }

        // Positive item-by-item Chromium WebView2 artifact predicate (1-to-1 consistent with CampusInstall.psm1).
        static bool IsOwnedEbWebViewRelativeFile(string fullFilePath, string[] segs, bool hasOwnedSessionMarker) {
            if (!hasOwnedSessionMarker || segs == null || segs.Length == 0) return false;
            for (int sIdx = 0; sIdx < segs.Length - 1; sIdx++) {
                if (IsBackupOrUserCopyName(segs[sIdx])) return false;
            }
            if (segs.Length > 1) {
                string[] parentSegs = new string[segs.Length - 1];
                Array.Copy(segs, 0, parentSegs, 0, segs.Length - 1);
                if (!IsOwnedEbWebViewRelativeDir(parentSegs)) return false;
            }
            string fn = segs[segs.Length - 1];
            if (segs.Length == 2 && String.Equals(segs[0], "Default", StringComparison.OrdinalIgnoreCase)) {
                if (String.Equals(fn, "Preferences.bak", StringComparison.Ordinal)) {
                    return HasValidChromiumPreferencesBackupContent(fullFilePath);
                }
                if (String.Equals(fn, "Secure Preferences.bak", StringComparison.Ordinal)) {
                    return HasValidChromiumSecurePreferencesBackupContent(fullFilePath);
                }
            }
            if (IsBackupOrUserCopyName(fn)) return false;

            if (segs.Length == 1) {
                return EqualsAnyOrdinal(fn, "Local State", "First Run", "Last Version",
                    "Last Browser", "LOCK", "lockfile", "LOG", "Variations", "VariationsSeed",
                    "VariationsSeedV1", "VariationsSeedV2", "VariationsSafeSeed", "VariationsSafeSeedV1",
                    "VariationsSafeSeedV2", "VariationsRuntimeSeed", "VariationsRuntimeSeedV1",
                    "VariationsRuntimeSeedV2", "DevToolsActivePort",
                    "CrashpadMetrics.pma", "CrashpadMetrics-active.pma",
                    "BrowserMetrics-spare.pma", "DeferredBrowserMetrics-spare.pma");
            }

            string topDir = segs[0];
            if (String.Equals(topDir, "Default", StringComparison.OrdinalIgnoreCase)) {
                if (segs.Length == 2) {
                    if (String.Equals(fn, "README", StringComparison.Ordinal)) {
                        return hasOwnedSessionMarker;
                    }
                    if (EqualsAnyOrdinal(fn,
                            "Preferences", "Secure Preferences",
                            "Cookies", "Cookies-journal", "Cookies-wal", "Cookies-shm",
                            "History", "History-journal", "History-wal", "History-shm",
                            "Favicons", "Favicons-journal", "Favicons-wal", "Favicons-shm",
                            "Web Data", "Web Data-journal", "Web Data-wal", "Web Data-shm",
                            "Top Sites", "Top Sites-journal", "Top Sites-wal", "Top Sites-shm",
                            "Shortcuts", "Shortcuts-journal",
                            "Login Data", "Login Data-journal", "Login Data For Account", "Login Data For Account-journal",
                            "Visited Links", "Network Persistent State", "TransportSecurity",
                            "Reporting and NEL", "Reporting and NEL-journal",
                            "Trust Tokens", "Trust Tokens-journal",
                            "DIPS", "DIPS-journal", "DIPS-wal", "DIPS-shm",
                            "Shared Dictionary", "QuotaManager", "QuotaManager-journal",
                            "ServerCertificate", "ServerCertificate-journal",
                            "Vpn Tokens", "Vpn Tokens-journal",
                            "BookmarkMergedSurfaceOrdering", "Bookmarks",
                            "heavy_ad_intervention_opt_out.db", "heavy_ad_intervention_opt_out.db-journal",
                            "declarative_performance_observer.db", "declarative_performance_observer.db-journal",
                            "Network Action Predictor", "Network Action Predictor-journal",
                            "DownloadMetadata", "Affiliation Database", "Affiliation Database-journal",
                            "BrowsingTopicsSiteData", "BrowsingTopicsSiteData-journal", "BrowsingTopicsState",
                            "MediaDeviceSalts", "MediaDeviceSalts-journal",
                            "LOCK", "LOG", "CURRENT")) {
                        return true;
                    }
                    return System.Text.RegularExpressions.Regex.IsMatch(fn, "^(?:MANIFEST-\\d{6}|[0-9]{6}\\.(?:log|ldb))$");
                }

                string defSub = segs[1];
                if (String.Equals(defSub, "Network", StringComparison.OrdinalIgnoreCase)) {
                    return segs.Length == 3 && EqualsAnyOrdinal(fn,
                        "Cookies", "Cookies-journal", "Cookies-wal", "Cookies-shm",
                        "Network Persistent State", "NetworkDataMigrated",
                        "Reporting and NEL", "Reporting and NEL-journal",
                        "Trust Tokens", "Trust Tokens-journal",
                        "TransportSecurity", "ServerCertificate", "ServerCertificate-journal",
                        "Device Bound Sessions", "Device Bound Sessions-journal",
                        "SCT Auditing Pending Reports", "Sdch Dictionaries",
                        "FirstPartySets.db", "FirstPartySets.db-journal", "LOCK", "LOG");
                }
                if (String.Equals(defSub, "Sessions", StringComparison.OrdinalIgnoreCase)) {
                    return segs.Length == 3 && (EqualsAnyOrdinal(fn, "LOCK", "LOG", "CURRENT") ||
                        System.Text.RegularExpressions.Regex.IsMatch(fn, "^(?:Session_[0-9]+|Tabs_[0-9]+)$"));
                }
                if (EqualsAnyIgnoreCase(defSub, "Top Sites", "Trust Tokens")) {
                    return segs.Length == 3 && EqualsAnyOrdinal(fn, "Top Sites", "Top Sites-journal", "Trust Tokens", "Trust Tokens-journal", "LOCK", "LOG");
                }
                if (EqualsAnyIgnoreCase(defSub, "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache",
                        "DawnWebGPUCache", "Shared Dictionary", "Service Worker")) {
                    if (EqualsAnyOrdinal(fn, "index", "the-real-index", "data_0", "data_1", "data_2", "data_3",
                            "data_4", "data_5", "journal", "db", "db-journal", "LOCK", "LOG", "CURRENT")) {
                        return true;
                    }
                    return System.Text.RegularExpressions.Regex.IsMatch(fn,
                        "^(?:f_[0-9a-f]{6,8}|[0-9a-f]{16}_[0-9s]|MANIFEST-\\d{6}|[0-9]{6}\\.(?:log|ldb))$");
                }
                if (EqualsAnyOrdinal(fn, "LOCK", "LOG", "CURRENT", "Version")) {
                    return true;
                }
                return System.Text.RegularExpressions.Regex.IsMatch(fn,
                    "^(?:MANIFEST-\\d{6}|[0-9]{6}\\.(?:log|ldb|sst))$");
            }

            if (String.Equals(topDir, "BrowserMetrics", StringComparison.OrdinalIgnoreCase)) {
                return segs.Length == 2 &&
                    System.Text.RegularExpressions.Regex.IsMatch(fn, "^BrowserMetrics-[0-9A-F]{8}-[0-9A-F]{1,8}\\.pma$") &&
                    HasValidChromiumPmaHeader(fullFilePath);
            }
            if (String.Equals(topDir, "Crashpad", StringComparison.OrdinalIgnoreCase)) {
                if (segs.Length == 2) return EqualsAnyOrdinal(fn, "metadata", "settings.dat", "throttle_store.dat");
                return segs.Length == 3 &&
                    String.Equals(segs[1], "reports", StringComparison.OrdinalIgnoreCase) &&
                    System.Text.RegularExpressions.Regex.IsMatch(fn,
                        "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\\.dmp$") &&
                    HasValidMinidumpHeader(fullFilePath);
            }
            if (String.Equals(topDir, "GPUPersistentCache", StringComparison.OrdinalIgnoreCase)) {
                return EqualsAnyOrdinal(fn, "cache.db", "cache.db-wal", "cache.db-shm", "cache.journal", "index", "data_0", "data_1", "data_2", "data_3");
            }
            if (EqualsAnyIgnoreCase(topDir, "ShaderCache", "GrShaderCache", "GraphiteDawnCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache")) {
                if (EqualsAnyOrdinal(fn, "index", "the-real-index", "data_0", "data_1", "data_2", "data_3", "data_4", "data_5")) {
                    return true;
                }
                return System.Text.RegularExpressions.Regex.IsMatch(fn, "^(?:f_[0-9a-f]{6,8}|[0-9a-f]{16}_[0-9s])$");
            }
            if (String.Equals(topDir, "SmartScreen", StringComparison.OrdinalIgnoreCase)) {
                return segs.Length == 3 && String.Equals(segs[1], "RemoteData", StringComparison.OrdinalIgnoreCase) &&
                    System.Text.RegularExpressions.Regex.IsMatch(fn,
                        "^(?:customSettings(?:_[0-9A-F]{32})?|edgeSettings(?:_[0-9]+(?:\\.[0-9]+)*-[0-9]+)?|topTraffic(?:_[0-9]{10,24})?|warnList(?:_[0-9]+(?:\\.[0-9]+)*-[0-9]+)?)$");
            }
            if (EqualsAnyIgnoreCase(topDir, "component_crx_cache", "Component CRX Cache", "extensions_crx_cache")) {
                return segs.Length == 2 && (String.Equals(fn, "metadata.json", StringComparison.Ordinal) ||
                    System.Text.RegularExpressions.Regex.IsMatch(fn, "^(?:[a-p]{32}_[0-9]+\\.[0-9a-f]{64}|[0-9a-f]{64})$"));
            }
            return false;
        }

        static bool CleanOwnedDirectoryBottomUp(string dirPath, string ebRootPrefix, bool hasOwnedSessionMarker) {
            if (!Directory.Exists(dirPath)) return true;
            if ((File.GetAttributes(dirPath) & FileAttributes.ReparsePoint) != 0) return false;

            string fullDir = Path.GetFullPath(dirPath).TrimEnd('\\', '/');
            string ebRoot = ebRootPrefix.TrimEnd('\\', '/');
            string[] dirSegs;
            if (String.Equals(fullDir, ebRoot, StringComparison.OrdinalIgnoreCase)) {
                dirSegs = new string[0];
            } else if (fullDir.StartsWith(ebRootPrefix, StringComparison.OrdinalIgnoreCase)) {
                dirSegs = fullDir.Substring(ebRootPrefix.Length).Split('\\');
            } else {
                return false;
            }

            if (!IsOwnedEbWebViewRelativeDir(dirSegs)) {
                return false;
            }

            bool hadPersonal = false;
            foreach (string subDir in Directory.GetDirectories(dirPath)) {
                if ((File.GetAttributes(subDir) & FileAttributes.ReparsePoint) != 0) {
                    hadPersonal = true;
                    continue;
                }
                if (!CleanOwnedDirectoryBottomUp(subDir, ebRootPrefix, hasOwnedSessionMarker)) {
                    hadPersonal = true;
                }
            }

            foreach (string file in Directory.GetFiles(dirPath)) {
                if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0) {
                    hadPersonal = true;
                    continue;
                }
                string fullFile = Path.GetFullPath(file);
                if (!fullFile.StartsWith(ebRootPrefix, StringComparison.OrdinalIgnoreCase)) {
                    hadPersonal = true;
                    continue;
                }
                string[] fileSegs = fullFile.Substring(ebRootPrefix.Length).Split('\\');
                if (!IsOwnedEbWebViewRelativeFile(fullFile, fileSegs, hasOwnedSessionMarker)) {
                    hadPersonal = true;
                    continue;
                }
                File.Delete(file);
            }

            if (Directory.GetFileSystemEntries(dirPath).Length == 0) {
                Directory.Delete(dirPath, false);
            }
            return !hadPersonal;
        }

        static bool TryCleanOwnedPortalProfile(string profileFolder) {
            if (String.IsNullOrEmpty(profileFolder) || !Directory.Exists(profileFolder)) return true;
            if ((File.GetAttributes(profileFolder) & FileAttributes.ReparsePoint) != 0) return true;

            // Reliable session provenance (.campus-webview2-session.json) is required for deleting any files; keep marker until EBWebView cleanup completes
            string markerPath = Path.Combine(profileFolder, ".campus-webview2-session.json");
            bool hasOwnedMarker = HasValidOwnedSessionMarker(markerPath);
            if (!hasOwnedMarker) {
                if (Directory.GetFileSystemEntries(profileFolder).Length == 0) {
                    Directory.Delete(profileFolder, false);
                }
                return true;
            }

            bool hadProtected = false;
            string ebDir = Path.Combine(profileFolder, "EBWebView");
            if (Directory.Exists(ebDir)) {
                if ((File.GetAttributes(ebDir) & FileAttributes.ReparsePoint) != 0) return true;
                string ebRootPrefix = Path.GetFullPath(ebDir).TrimEnd('\\', '/') + "\\";
                if (!CleanOwnedDirectoryBottomUp(ebDir, ebRootPrefix, hasOwnedMarker)) {
                    hadProtected = true;
                }
                if (Directory.Exists(ebDir) && !hadProtected) {
                    return false;
                }
            }

            foreach (string rootFile in Directory.GetFiles(profileFolder)) {
                if ((File.GetAttributes(rootFile) & FileAttributes.ReparsePoint) != 0) {
                    hadProtected = true;
                    continue;
                }
                string rfn = Path.GetFileName(rootFile);
                if (String.Equals(rfn, ".campus-webview2-session.json", StringComparison.OrdinalIgnoreCase) && hasOwnedMarker) {
                    if (!Directory.Exists(ebDir) || hadProtected) {
                        File.Delete(rootFile);
                    }
                } else if (String.Equals(rfn, "LOCK", StringComparison.Ordinal) && new FileInfo(rootFile).Length == 0L) {
                    File.Delete(rootFile);
                } else {
                    hadProtected = true;
                }
            }

            if (Directory.GetFileSystemEntries(profileFolder).Length == 0) {
                Directory.Delete(profileFolder, false);
                return true;
            }
            return hadProtected;
        }
        CampusPortal(string mode) {
            fixture = mode.StartsWith("-SelfTest", StringComparison.Ordinal);
            pipeTest = mode == "-SelfTestPipe";
            inspect = mode == "-CheckPage";
            rehearse = mode == "-CheckForm";
            online = mode == "-SelfTestOnline";
            ShowInTaskbar = false;
            FormBorderStyle = FormBorderStyle.None;
            Opacity = 0;
            Width = 1060;
            Height = 780;
            timer.Tick += (s,e) => Finish(terminalResult ?? (sent ? "NoReply" : "PageTimeout"));
            Shown += Start;
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        bool SameRoute() {
            if (fixture || inspect) return true;
            try {
                var route = new WindowsCampusRouteProvider().GetRoute();
                return route.IsPhysicalAdapter && route.OperationalStatus == 1 &&
                    route.SourceIPv4 == ip && route.InterfaceIndex.ToString() == index;
            } catch { return false; }
        }
        void Finish(string result) {
            if (done) return;
            done = true;
            timer.Stop();
            Console.WriteLine(result);
            Console.Out.Flush();
            exitCode = 0;
            BeginInvoke(new Action(Close));
        }
        protected override void OnFormClosed(FormClosedEventArgs e) {
            timer.Dispose();
            if (controller != null) controller.Close();
            base.OnFormClosed(e);
        }
        static bool IsResource(Uri u) {
            return u.Scheme == "http" && u.Host == "172.16.253.3" && u.UserInfo.Length == 0 &&
                (u.Port == 80 || u.Port == 803);
        }
        void Respond(CoreWebView2WebResourceRequestedEventArgs e, int status, string body, string type) {
            e.Response = env.CreateWebResourceResponse(new MemoryStream(Encoding.UTF8.GetBytes(body)),
                status, status == 200 ? "OK" : "Blocked", "Content-Type: " + type + "\r\nCache-Control: no-store");
        }
        void Resource(object sender, CoreWebView2WebResourceRequestedEventArgs e) {
            Uri u;
            if (!Uri.TryCreate(e.Request.Uri, UriKind.Absolute, out u) || !IsResource(u) || e.Request.Method != "GET") {
                Respond(e,403,"","text/plain"); return;
            }
            bool login = u.GetLeftPart(UriPartial.Path) == Login;
            if (login) {
                if (rehearse) {
                    // Dry run: always terminate this request here, even if the page initiates it itself.
                    Respond(e,403,"","text/plain");
                    if (armed && !done) Finish(u.Query.Length > 20 ? "FormIntercepted" : "Unsupported");
                    return;
                }
                if (!armed || inspect || sent || done || web.Source != Home) {
                    Respond(e,403,"","text/plain"); return;
                }
                sent = true; requests++;
                Console.WriteLine("Submitted");
                Console.Out.Flush();
                if (fixture) {
                    bool correct = u.Query == "?fixture=ok";
                    Respond(e,200,correct ? "window.testOk();" : "window.testBad();","application/javascript");
                }
                return;
            }
            // No redirects, alternate login, automatic logout or third-party targets.
            if (sent && !done && !fixture && !rehearse && u.Port==803 &&
                (System.Text.RegularExpressions.Regex.IsMatch(u.AbsolutePath,
                    @"^/eportal/extern/[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+/pc_[23]\.js$") ||
                    u.AbsolutePath=="/eportal/portal/err_code")) return;
            if (armed || u.AbsolutePath.IndexOf("login",StringComparison.OrdinalIgnoreCase)>=0 ||
                u.AbsolutePath.IndexOf("logout",StringComparison.OrdinalIgnoreCase)>=0) {
                Respond(e,403,"","text/plain"); return;
            }
            if (fixture) {
                if (u.AbsoluteUri == Home) Respond(e,200,FixturePage(),"text/html");
                else Respond(e,403,"","text/plain");
            }
        }

        string FixturePage() {
            return (online ? "" : "<form><input name=DDDDD><input type=password name=upass></form>") +
                @"<script>var page={login_method:1,portal_api:'http://172.16.253.3:803/eportal/portal/'},
                  term={ip:'127.0.0.1',online:" + (online ? "{result:1}" : "null") + @",accountPrefix:0},
                  jsVersion='fixture',login={login_portal:function(ok,bad){
                    window.testOk=function(){ok({result:1,msg:'  \u6821\u65b9 OK+&\nLine 2.  '})};
                    window.testBad=function(){bad({result:0,ret_code:1,msg:'\u8ba4\u8bc1\u5931\u8d25 [E-12]'})};
                    let tag=document.createElement('script');
                    let valid=this.prefixAccount==='sample+id@example.com' && this.form.upass.value==='p&\\\'!\u5bc6\u7801';
                    tag.src=page.portal_api+'login?fixture='+(valid?'ok':'bad'); document.head.appendChild(tag);
                  }};</script>";
        }

        const string Ready = @"(()=>{
            if(location.href!=='http://172.16.253.3/' || typeof page==='undefined' || typeof term==='undefined' ||
                typeof login==='undefined' || typeof login.login_portal!=='function' || typeof jsVersion==='undefined') return 'Loading';
            if(page.portal_api!=='http://172.16.253.3:803/eportal/portal/' || Number(page.login_method)!==1) return 'Unsupported';
            if(document.querySelector('input[name=captcha]') || Number(page.enable_login_verify)>0) return 'Challenge';
            if(document.querySelector('input[name=DDDDD]') && document.querySelector('input[name=upass]')) return 'Ready';
            if(term.online && Number(term.online.result)===1) return 'Online';
            return 'Loading';
        })()";
        const string Submit = @"(x=>{
            if(location.href!=='http://172.16.253.3/' || term.ip!==x.ip || window.__ahuStarted) return 'Unsafe';
            window.__ahuStarted=true;
            let user=document.querySelector('input[name=DDDDD]'), pass=document.querySelector('input[name=upass]');
            if(!user || !pass) {
                if(!term.online || Number(term.online.result)!==1) return 'Unsupported';
                user=document.createElement('input'); pass=document.createElement('input'); pass.type='password';
            }
            user.value=x.user; pass.value=x.password;
            login.form={DDDDD:user,upass:pass};
            login.account=user.value;
            login.prefixAccount=(Number(term.accountPrefix)===1?',0,':'')+user.value;
            window.__ahuResult='Pending';
            const report=r=>{
                if(window.__ahuResult!=='Pending')return;
                window.__ahuResult=(!r || ![0,1,'0','1','ok'].includes(r.result))?'NoReply':
                String(r.ret_code)==='2'?'AlreadyOnline':
                ((r.result===1 || r.result==='1' || r.result==='ok')?'Accepted':
                ((r.result===0 || r.result==='0') && /^\d{1,4}$/.test(String(r.ret_code))?'Rejected':'NoReply'));
                window.__ahuRaw=r && typeof r.msg==='string'?r.msg:'';
                if(!r || typeof page.render!=='function')return;
                const ok=[1,'1','ok'].includes(r.result);
                // Follow the portal's own desktop result template and localization.
                // In alert mode the page prints msg directly, including ret_code=2.
                if(!ok && (term.auth_failed_prompt==1 || r.self_auth_url || r.self_auth_url2 ||
                           r.apg_data || (r.over_mac_list && r.over_mac_list.length)))return;
                if(!ok && (typeof error==='undefined' || typeof error.showMsg!=='function'))return;
                const selector=ok?'[data-localize$="".common.successlogin""]':'#message';
                const before=document.querySelector(selector);
                window.__ahuRead=()=>{
                    const node=document.querySelector(selector);
                    return node && node!==before ? node.innerText : '';
                };
                page.kind=ok?'pc_3':'pc_2';
                page.render(()=>{if(!ok){error.portalErr=r;error.showMsg();}});
            };
            try{login.login_portal(report, report);}finally{user.value='';pass.value='';}
            return 'Started';
        })";
        async Task<string> ReadMessage() {
            // Use a JSON decoder, not Trim, for quotes, whitespace, newlines and non-ASCII text.
            var json = new JavaScriptSerializer();
            for(int i=0;i<20 && !done;i++){
                string encoded=await web.ExecuteScriptAsync("window.__ahuRead ? window.__ahuRead() : window.__ahuRaw");
                string message=json.Deserialize<string>(encoded);
                if (!String.IsNullOrWhiteSpace(message)) return message;
                if(await Run("typeof window.__ahuRead")!="function") break;
                await Task.Delay(80);
            }
            if (done) return "";
            return json.Deserialize<string>(await web.ExecuteScriptAsync("window.__ahuRaw"));
        }
        async Task<string> Run(string js) {
            string value = await web.ExecuteScriptAsync(js);
            return value.Trim('"');
        }
        async void Start(object sender, EventArgs args) {
            try {
                int timeout = 15;
                if (pipeTest || (!inspect && !fixture && !rehearse)) {
                    string[] init = Console.ReadLine().Split('|');
                    if (init.Length != 3 || !Int32.TryParse(init[2],out timeout)) { Finish("InvalidInput");return; }
                    ip=init[0];index=init[1];
                    if(!SameRoute()){Finish("RouteChanged");return;}
                }
                timer.Interval = Math.Min(60,Math.Max(1,timeout))*1000;
                timer.Start();
                var options = new CoreWebView2EnvironmentOptions("--no-proxy-server --disable-background-networking --disable-sync");
                env = await CoreWebView2Environment.CreateAsync(null,folder,options);
                if(done)return;
                var settings = env.CreateCoreWebView2ControllerOptions();
                settings.IsInPrivateModeEnabled = true;
                controller = await env.CreateCoreWebView2ControllerAsync(Handle,settings);
                if(done)return;
                controller.Bounds=ClientRectangle;
                web=controller.CoreWebView2;
                browser=System.Diagnostics.Process.GetProcessById((int)web.BrowserProcessId);
                web.Settings.AreDevToolsEnabled=false;
                web.Settings.IsPasswordAutosaveEnabled=false;
                web.Settings.IsGeneralAutofillEnabled=false;
                web.Settings.AreDefaultScriptDialogsEnabled=false;
                web.Settings.IsWebMessageEnabled=false;
                web.Settings.AreHostObjectsAllowed=false;
                web.PermissionRequested += (s,e)=> e.State=CoreWebView2PermissionState.Deny;
                web.DownloadStarting += (s,e)=> e.Cancel=true;
                web.NewWindowRequested += (s,e)=> e.Handled=true;
                web.NavigationStarting += (s,e)=> {if(e.Uri!=Home || armed || e.IsRedirected)e.Cancel=true;};
                web.FrameNavigationStarting += (s,e)=> e.Cancel=true;
                web.AddWebResourceRequestedFilter("*",CoreWebView2WebResourceContext.All);
                web.WebResourceRequested += Resource;
                web.Navigate(Home);
                while(!done) {
                    await Task.Delay(120);
                    if(done)return;
                    if(web.Source!=Home)continue;
                    string state=await Run(Ready);
                    if(state=="Loading" || state=="null")continue;
                    if(state!="Ready" && state!="Online"){Finish(state=="Challenge"?"Challenge":"Unsupported");return;}
                    if(inspect || rehearse){
                        var route=new WindowsCampusRouteProvider().GetRoute();
                        ip=route.SourceIPv4; index=route.InterfaceIndex.ToString();
                    }
                    if(!fixture){
                        string pageIp=await Run("term.ip");
                        if(pageIp=="" || pageIp=="null") continue;
                        if(pageIp!=ip){Finish("RouteChanged");return;}
                    }
                    if(inspect){Finish(state);return;}
                    if(!SameRoute()){Finish("RouteChanged");return;}
                    string user, password;
                    if(fixture && !pipeTest){user="sample+id@example.com";password="p&\\'!\u5bc6\u7801";ip="127.0.0.1";}
                    else if(rehearse){user="sample@example.invalid"; password="sample-only";}
                    else {
                        Console.WriteLine("Ready");
                        Console.Out.Flush();
                        user=Encoding.UTF8.GetString(Convert.FromBase64String(Console.ReadLine()));
                        password=Encoding.UTF8.GetString(Convert.FromBase64String(Console.ReadLine()));
                    }
                    if(done || web.Source!=Home || user.Length==0 || password.Length==0){Finish("InvalidInput");return;}
                    armed=true;
                    string input = new JavaScriptSerializer().Serialize(new {user,password,ip});
                    user=password=null;
                    string started=await Run(Submit+"("+input+")");
                    input=null;
                    if(started!="Started"){Finish(started=="Unsafe"?"RouteChanged":"Unsupported");return;}
                    while(!done){
                        await Task.Delay(90);
                        if(done)return;
                        string result=await Run("window.__ahuResult");
                        if(!sent || result=="Pending")continue;
                        terminalResult=requests==1 && (result=="Accepted" || result=="AlreadyOnline" || result=="Rejected")
                            ? result : "NoReply";
                        if(!fixture || pipeTest) {
                            try {
                                string reply=PortalReply.Seal(await ReadMessage());
                                if(!done && reply.Length>0) Console.WriteLine("Reply:"+reply);
                            } catch { /* Classification remains valid if the text cannot be retrieved. */ }
                        }
                        Finish(terminalResult);
                    }
                }
            } catch {Finish(sent?"NoReply":"PortalUnavailable");}
        }
    }
}
