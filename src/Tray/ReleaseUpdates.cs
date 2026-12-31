using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using WinForms = System.Windows.Forms;

namespace AHU.CampusNetwork.Tray
{
    internal sealed class ReleaseInfo
    {
        public Version Number;
        public string Notes;
        public ReleasePackage Package;
    }

    // This cache must never cause a config hot reload or overwrite an unrelated file.
    internal sealed class ReleaseCache
    {
        internal const string Marker = "AHU.CampusHelper.ReleaseCheck.1";
        public string Format { get; set; }
        public long LastSuccess { get; set; }
        public long LastFailure { get; set; }
        public string Notified { get; set; }
        public string Skipped { get; set; }

        internal static ReleaseCache Load(string path)
        {
            if (!File.Exists(path)) return new ReleaseCache { Format = Marker };
            var file = new FileInfo(path);
            if ((file.Attributes & FileAttributes.ReparsePoint) != 0 || file.Length > 4096)
                throw new InvalidDataException();
            var data = new JavaScriptSerializer().Deserialize<ReleaseCache>(File.ReadAllText(path));
            if (data == null || data.Format != Marker) throw new InvalidDataException();
            return data;
        }

        internal bool Store(string path)
        {
            string temp = null;
            try
            {
                bool exists = File.Exists(path);
                if (exists) Load(path);
                string candidate = Path.Combine(Path.GetDirectoryName(path), ".campus-" + Guid.NewGuid().ToString("N") + ".tmp");
                using (var stream = new FileStream(candidate, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                using (var writer = new StreamWriter(stream, new UTF8Encoding(false)))
                {
                    temp = candidate;
                    writer.Write(new JavaScriptSerializer().Serialize(this));
                }
                if (exists) File.Replace(temp, path, null);
                else File.Move(temp, path);
                return true;
            }
            catch { return false; }
            finally { if (temp != null) try { File.Delete(temp); } catch { } }
        }

        internal bool Due(DateTime now)
        {
            return (LastSuccess > now.Ticks || now.Ticks - LastSuccess >= TimeSpan.TicksPerDay)
                && (LastFailure > now.Ticks || now.Ticks - LastFailure >= TimeSpan.TicksPerHour * 6);
        }
    }

    // Mutations run on the WPF dispatcher. Manual and automatic checks share one HTTP request.
    internal sealed class ReleaseUpdates
    {
        internal const string Page = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest";
        private const string Api = "https://api.github.com/repos/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest";
        internal static readonly Version Current = ReadVersion();
        internal static string VersionText { get { return Current == null ? "开发版" : "v" + Current; } }
        internal readonly string Root;
        internal readonly Version InstalledVersion;
        internal string InstalledVersionText { get { return InstalledVersion == null ? "开发版" : "v" + InstalledVersion; } }
        private readonly string path;
        private readonly Func<ReleaseInfo> fetch;
        private readonly ReleaseCache cache;
        private Task<ReleaseInfo> pending;
        private bool manual;
        private DateTime onlineSince = DateTime.MinValue;

        internal ReleaseUpdates(string root, Func<ReleaseInfo> fetch, Version currentVersion = null, bool useExplicitCurrent = false)
        {
            Root = root;
            InstalledVersion = useExplicitCurrent ? currentVersion : Current;
            path = Path.Combine(root, "release-check.json");
            this.fetch = fetch;
            try { cache = ReleaseCache.Load(path); }
            catch { cache = new ReleaseCache { Format = ReleaseCache.Marker }; }
        }

        private static Version ReadVersion()
        {
            var attr = (AssemblyInformationalVersionAttribute)Attribute.GetCustomAttribute(
                typeof(ReleaseUpdates).Assembly, typeof(AssemblyInformationalVersionAttribute));
            Version value;
            return attr != null && Version.TryParse(attr.InformationalVersion, out value) ? value : null;
        }

        internal static ReleaseInfo Parse(string json)
        {
            var item = new JavaScriptSerializer { MaxJsonLength = 524288, RecursionLimit = 32 }
                .Deserialize<Dictionary<string, object>>(json);
            object draft, preview, name, body;
            if (item == null || !item.TryGetValue("draft", out draft) || !false.Equals(draft) ||
                !item.TryGetValue("prerelease", out preview) || !false.Equals(preview) ||
                !item.TryGetValue("tag_name", out name)) throw new InvalidDataException();
            string tag = name as string;
            if (tag == null || !Regex.IsMatch(tag, @"\Av(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z"))
                throw new InvalidDataException();
            item.TryGetValue("body", out body);
            string notes = (body as string ?? "").Trim();
            var version = new Version(tag.Substring(1));
            return new ReleaseInfo { Number = version,
                Package = ReleasePackage.Select(item, version, ReleasePackage.PublisherCertificate()),
                Notes = notes.Length > 4000 ? notes.Substring(0, 4000) + "…" : notes };
        }

        internal static ReleaseInfo Fetch()
        {
            using (var http = new HttpClient(new HttpClientHandler {
                SslProtocols = System.Security.Authentication.SslProtocols.Tls12,
                UseCookies = false, AllowAutoRedirect = false, UseDefaultCredentials = false }))
            {
                http.Timeout = TimeSpan.FromSeconds(12);
                http.MaxResponseContentBufferSize = 524288;
                http.DefaultRequestHeaders.UserAgent.ParseAdd("AHU-Campus-Helper-Windows");
                http.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
                http.DefaultRequestHeaders.CacheControl = new System.Net.Http.Headers.CacheControlHeaderValue { NoCache = true };
                return Parse(http.GetStringAsync(Api).GetAwaiter().GetResult());
            }
        }

        // Match settings defaults for older installations. Read both flags from the
        // same snapshot after the request, so a change while waiting takes effect.
        internal static bool Enabled(Dictionary<string, object> config, bool requireNotifications = false)
        {
            object raw, flag;
            if (config == null || !config.TryGetValue("schemaVersion", out raw) || !1.Equals(raw) ||
                !config.TryGetValue("worker", out raw) || !(raw is Dictionary<string, object>)) return false;
            if (!config.TryGetValue("app", out raw)) return true;
            var app = raw as Dictionary<string, object>;
            if (app == null || (app.TryGetValue("checkForUpdates", out flag) && !true.Equals(flag))) return false;
            return !requireNotifications || !app.TryGetValue("showNotifications", out flag) || true.Equals(flag);
        }

        internal bool Ready(bool online, DateTime now)
        {
            if (!online || now < onlineSince) onlineSince = DateTime.MinValue;
            if (!online || InstalledVersion == null) return false;
            if (onlineSince == DateTime.MinValue) onlineSince = now;
            return pending == null && now - onlineSince >= TimeSpan.FromMinutes(2) && cache.Due(now);
        }

        internal Task<ReleaseInfo> Check(bool userInitiated)
        {
            if (pending == null) manual = userInitiated;
            else if (userInitiated) manual = true;
            if (pending == null) pending = CheckOnce();
            return pending;
        }

        private async Task<ReleaseInfo> CheckOnce()
        {
            // Force continuation after Check has assigned pending, including instant fixture responses.
            await Task.Yield();
            ReleaseInfo result = null;
            try { result = await Task.Run(fetch); }
            catch { /* Offline, rate limited, timeout or invalid release. */ }
            if (result == null) cache.LastFailure = DateTime.UtcNow.Ticks;
            else
            {
                cache.LastSuccess = DateTime.UtcNow.Ticks;
                cache.LastFailure = 0;
            }
            cache.Store(path);
            pending = null;
            return result;
        }

        internal bool ShouldNotify(ReleaseInfo release)
        {
            return !manual && release != null && InstalledVersion != null && release.Number > InstalledVersion
                && release.Number.ToString() != cache.Skipped && release.Number.ToString() != cache.Notified;
        }

        internal bool Remember(ReleaseInfo release, bool skip, bool later)
        {
            string number = release.Number.ToString();
            cache.Notified = later ? null : number;
            if (skip) cache.Skipped = number;
            else if (later && cache.Skipped == number) cache.Skipped = null;
            return cache.Store(path);
        }
    }

    internal static partial class Program
    {
        private static ReleaseUpdates updates;
        private static ReleaseInfo balloonRelease;
        private static ReleaseInfo latestDiscoveredRelease;
        private static UpdateWindow updateWindow;

        internal static ReleaseUpdates UpdatesService { get { return updates; } }
        internal static ReleaseInfo LatestDiscoveredRelease { get { return latestDiscoveredRelease; } }

        private static void ShowStatusBalloon(int duration, string title, string text, WinForms.ToolTipIcon icon)
        {
            balloonRelease = null;
            tray.ShowBalloonTip(duration, title, text, icon);
        }

        private static void OnUpdateClick(object sender, EventArgs e)
        {
            var release = balloonRelease;
            balloonRelease = null;
            if (release != null && !exitRequested && !IsUserInteractionActive)
                ShowStatusPage("updates", release);
        }

        // Reuse the tray's existing refresh and live worker snapshot. Never start a worker or a probe here.
        private static async void ConsiderUpdates(Dictionary<string, object> state, Dictionary<string, object> config)
        {
            if (updates == null || exitRequested) return;
            try
            {
                var now = DateTime.UtcNow;
                string stage = GetString(state, "networkStage");
                bool online = ReleaseUpdates.Enabled(config) && GetBool(state, "configReliable", true) &&
                    GetBool(state, "running") && !GetBool(state, "paused") &&
                    (stage == "Online" || stage == "ExternalAvailable") && !InWakeGrace(state, now, config);
                if (!updates.Ready(online, now)) return;
                var age = (now - ReadLatestHeartbeatUtc(state)).TotalSeconds;
                if (age < 0 || age > GetHeartbeatStaleThresholdSeconds(state, config) || !ProcessIdentityMatches(state))
                {
                    updates.Ready(false, now);
                    return;
                }
                var result = await updates.Check(false);
                if (result != null && updates.InstalledVersion != null && result.Number > updates.InstalledVersion)
                {
                    latestDiscoveredRelease = result;
                    NotifyMainWindowUpdateAvailable(result);
                }
                if (exitRequested || tray == null || !updates.ShouldNotify(result) ||
                    !ReleaseUpdates.Enabled(TryReadConfigDictionary(), requireNotifications: true)) return;
                balloonRelease = result;
                tray.ShowBalloonTip(6000, "校园网助手 · 发现新版本 v" + result.Number,
                    "点击查看更新内容，或右键托盘图标选择“检查更新”。", WinForms.ToolTipIcon.Info);
                updates.Remember(result, false, false);
            }
            catch { /* A failed update check must never interrupt tray monitoring. */ }
        }

        internal static void FinishPendingExit()
        {
            if (exitRequested && Application.Current != null) Application.Current.Shutdown(0);
        }

        internal static void OpenUpdates(Window owner, ReleaseInfo cached = null)
        {
            if (updates == null || exitRequested) return;
            if (updateWindow != null) { updateWindow.Activate(); return; }
            balloonRelease = null;
            EnterUserInteraction();
            try
            {
                updateWindow = new UpdateWindow(updates, cached);
                if (owner != null && owner.IsVisible) updateWindow.Owner = owner;
                updateWindow.ShowDialog();
            }
            finally
            {
                updateWindow = null;
                LeaveUserInteraction();
            }
        }
    }

    internal static class ReleaseUpgrader
    {
        internal static string QuoteWin32Arg(string arg)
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

        internal static string BuildUpgradeArguments(
            StagedRelease staged,
            string installRoot,
            int waitPid,
            long waitStartTicks,
            bool restoreWorkerRunning,
            bool showWindowAfterUpgrade)
        {
            var parts = new List<string>
            {
                "-OneClickUpgrade",
                "-PackageRoot", QuoteWin32Arg(staged.PackageRoot),
                "-UpgradeTarget", QuoteWin32Arg(installRoot),
                "-ExpectedVersion", QuoteWin32Arg(staged.Version.ToString()),
                "-WaitPid", waitPid.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "-WaitProcessStartTicks", waitStartTicks.ToString(System.Globalization.CultureInfo.InvariantCulture),
                "-RestoreWorkerRunning", restoreWorkerRunning ? "true" : "false",
                "-PreserveExistingSystemEntries",
                "-CleanupStageDir", QuoteWin32Arg(staged.StageBase)
            };
            if (showWindowAfterUpgrade)
            {
                parts.Add("-ShowWindowAfterUpgrade");
            }
            return String.Join(" ", parts.ToArray());
        }

        internal static Process LaunchExternalUpgrade(
            StagedRelease staged,
            string installRoot,
            bool restoreWorkerRunning,
            bool showWindowAfterUpgrade)
        {
            if (staged == null || String.IsNullOrWhiteSpace(staged.SetupExePath) ||
                !File.Exists(staged.SetupExePath) || !ReleasePackage.IsValidDotNetPe(staged.SetupExePath))
                throw new InvalidDataException("无法找到有效的外部升级程序 CampusSetup.exe。");

            int pid = 0;
            long startTicks = 0;
            using (Process current = Process.GetCurrentProcess())
            {
                pid = current.Id;
                try { startTicks = current.StartTime.ToUniversalTime().Ticks; }
                catch { startTicks = 0; }
            }

            string args = BuildUpgradeArguments(staged, installRoot, pid, startTicks, restoreWorkerRunning, showWindowAfterUpgrade);
            var psi = new ProcessStartInfo(staged.SetupExePath, args)
            {
                UseShellExecute = false,
                WorkingDirectory = Environment.SystemDirectory
            };
            if (!String.IsNullOrWhiteSpace(Program.CleanPsModulePath))
            {
                psi.EnvironmentVariables["PSModulePath"] = Program.CleanPsModulePath;
            }
            Process started = Process.Start(psi);
            if (started == null) throw new IOException("无法启动外部升级程序。");
            return started;
        }
    }

    internal sealed class UpdateWindow : Window
    {
        private readonly ReleaseUpdates updates;
        private readonly TextBlock status = UiTheme.CreateSectionTitle("正在检查更新…");
        private readonly TextBlock notes = new TextBlock { TextWrapping = TextWrapping.Wrap, LineHeight = 20 };
        private readonly Button skip = UiTheme.CreateSecondaryButton("跳过此版本");
        private readonly Button later = UiTheme.CreateSecondaryButton("明天提醒");
        private readonly Button page = UiTheme.CreateSecondaryButton("发布页");
        private ReleaseInfo release;

        private readonly Button download = UiTheme.CreatePrimaryButton("下载安装包");
        private readonly Button upgrade = UiTheme.CreatePrimaryButton("立即更新");
        private readonly TextBlock transfer = UiTheme.CreateHintText("");
        private readonly ProgressBar progress = new ProgressBar { Style = ThemeSystem.FluentProgressBarStyle, Height = 8, Maximum = 100,
            Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
        private CancellationTokenSource active;
        private UpgradeEligibility upgradeEligibility;
        private string saved;
        private bool handoffStarted;
        private bool handoffCompleted;
        private bool closing;
        private bool closed;

        internal Func<string, bool> ConfirmUpgradeHook { get; set; }
        internal Action<StagedRelease, string, bool> LaunchUpgradeHook { get; set; }
        internal Action ExitAfterHandoffHook { get; set; }
        internal string StageTempRootOverride { get; set; }
        internal bool? WorkerRunningOverride { get; set; }
        internal Button UpgradeButton { get { return upgrade; } }
        internal Button DownloadButton { get { return download; } }
        internal TextBlock TransferText { get { return transfer; } }
        internal TextBlock StatusText { get { return status; } }

        private static string Bytes(long value)
        {
            return value >= 1048576 ? (value / 1048576.0).ToString("0.00") + " MB"
                : (value / 1024.0).ToString("0.0") + " KB";
        }

        private void ConfigureActions(bool newer)
        {
            if (updates.InstalledVersion == null)
            {
                upgradeEligibility = ReleasePackage.CheckUpgradeEligibility(updates.Root, null, release != null ? release.Number : null);
                upgrade.Visibility = Visibility.Visible;
                upgrade.IsEnabled = false;
                upgrade.Content = "立即更新";
                download.Visibility = Visibility.Collapsed;
                transfer.Text = upgradeEligibility.Reason + " 如需正式安装，请打开 GitHub 发布页。";
                return;
            }
            if (!newer) return;
            if (release.Package == null)
            {
                upgrade.Visibility = Visibility.Collapsed;
                download.Visibility = Visibility.Collapsed;
                transfer.Text = "缺少符合要求的正式安装包或验证信息，无法在助手内下载或一键升级。";
                return;
            }
            upgradeEligibility = ReleasePackage.CheckUpgradeEligibility(updates.Root, updates.InstalledVersion, release.Number);
            if (upgradeEligibility.Allowed)
            {
                upgrade.Visibility = Visibility.Visible;
                upgrade.IsEnabled = true;
                upgrade.Style = UiTheme.PrimaryButtonStyle;
                upgrade.Content = "立即更新";
                download.Visibility = Visibility.Visible;
                download.IsEnabled = true;
                download.Style = UiTheme.SecondaryButtonStyle;
                download.Content = "仅下载安装包";
                transfer.Text = (release.Package.IsSetupExe ? "单文件安装程序  " : "安装包  ") + Bytes(release.Package.Size) + "    ·    升级前核对发布账号、SHA-256" +
                    (release.Package.Signed ? "、发布签名与新包版本。" : "与新包版本（此客户端未配置签名公钥）。");
            }
            else
            {
                upgrade.Visibility = Visibility.Visible;
                upgrade.IsEnabled = false;
                upgrade.Style = UiTheme.SecondaryButtonStyle;
                upgrade.Content = "立即更新";
                download.Visibility = Visibility.Visible;
                download.IsEnabled = true;
                download.Style = UiTheme.PrimaryButtonStyle;
                download.Content = "下载安装包";
                transfer.Text = upgradeEligibility.Reason + "  （安装包 " + Bytes(release.Package.Size) + "）";
            }
        }

        private async void UpgradeClick(object sender, RoutedEventArgs e)
        {
            if (active != null)
            {
                if (!handoffStarted)
                {
                    upgrade.IsEnabled = false;
                    transfer.Text = "正在取消升级并清理临时文件…";
                    active.Cancel();
                }
                return;
            }
            await StartOneClickUpgrade();
        }

        internal async Task<bool> StartOneClickUpgrade(HttpMessageHandler handler = null)
        {
            if (active != null || closed || release == null || release.Package == null) return false;
            var package = release.Package;
            var elig = ReleasePackage.CheckUpgradeEligibility(updates.Root, updates.InstalledVersion, release.Number);
            upgradeEligibility = elig;
            if (!elig.Allowed)
            {
                upgrade.IsEnabled = false;
                transfer.Text = elig.Reason;
                return false;
            }

            string verifyDetail = package.Signed ? "、发布签名" : "";
            string confirmMessage =
                "即将从 " + updates.InstalledVersionText + " 一键升级到官方正式版 v" + release.Number + "。\n\n" +
                "• 安装位置保持不变：" + updates.Root + "\n" +
                "• 将核验官方发布账号、SHA-256" + verifyDetail + "、安装包结构与新包版本\n" +
                "• 移交外部升级程序时会暂时退出托盘与后台服务，完整保留已保存的多账号、加密 Wi-Fi 配置、个人设置、日志与现有系统入口\n" +
                "• 升级完成后将自动清理临时文件、启动新版托盘并恢复升级前的后台运行状态；若失败会自动无损回滚\n\n" +
                "是否立即开始下载并升级？";

            bool confirmed = ConfirmUpgradeHook != null
                ? ConfirmUpgradeHook(confirmMessage)
                : MessageBox.Show(this, confirmMessage, "确认一键升级", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes;
            if (!confirmed || closed) return false;

            var attempt = new CancellationTokenSource();
            active = attempt;
            handoffStarted = false;
            handoffCompleted = false;
            skip.IsEnabled = later.IsEnabled = page.IsEnabled = download.IsEnabled = false;
            upgrade.Content = "取消升级";
            upgrade.IsEnabled = true;
            progress.Value = 0;
            progress.Visibility = Visibility.Visible;
            progress.IsIndeterminate = true;
            transfer.Text = "步骤 1/5：正在检查发布信息与校验清单…";

            var report = new Progress<UpgradeProgress>(p =>
            {
                if (active != attempt || closed || attempt.IsCancellationRequested || p == null) return;
                switch (p.Stage)
                {
                    case UpgradeStage.CheckingManifest:
                        progress.IsIndeterminate = true;
                        transfer.Text = "步骤 1/5：正在检查发布信息与校验清单…";
                        break;
                    case UpgradeStage.Downloading:
                        progress.IsIndeterminate = false;
                        double pct = p.TotalBytes > 0 ? (100.0 * p.BytesReceived / p.TotalBytes) : 0.0;
                        progress.Value = Math.Max(0.0, Math.Min(100.0, pct));
                        transfer.Text = String.Format("步骤 2/5：正在下载安装包  {0} / {1}    {2:0}%",
                            Bytes(p.BytesReceived), Bytes(p.TotalBytes), progress.Value);
                        break;
                    case UpgradeStage.VerifyingPackage:
                        progress.IsIndeterminate = true;
                        transfer.Text = "步骤 3/5：正在核验发布账号、SHA-256" + verifyDetail + "与安装包结构…";
                        break;
                    case UpgradeStage.ExtractingAndValidating:
                        progress.IsIndeterminate = true;
                        transfer.Text = "步骤 4/5：正在解压至隔离暂存目录并核验新包完整性与防降级…";
                        break;
                    case UpgradeStage.HandingOff:
                        progress.IsIndeterminate = true;
                        transfer.Text = "步骤 5/5：正在移交外部升级程序并安全退出当前托盘…";
                        break;
                }
            });

            StagedRelease staged = null;
            string tempRoot = StageTempRootOverride;
            try
            {
                await Task.Run(() => ReleasePackage.CleanupStaleStageDirectories(tempRoot));
                attempt.Token.ThrowIfCancellationRequested();

                staged = await Task.Run(() => package.DownloadAndStage(
                    updates.InstalledVersion, report, attempt.Token, handler, tempRoot));

                if (attempt.IsCancellationRequested || closed || closing)
                {
                    throw new OperationCanceledException();
                }

                handoffStarted = true;
                upgrade.IsEnabled = false;
                progress.IsIndeterminate = true;
                transfer.Text = "步骤 5/5：正在移交外部升级程序并安全退出当前托盘…";

                bool workerWasRunning = WorkerRunningOverride.HasValue
                    ? WorkerRunningOverride.Value
                    : Program.IsWorkerCurrentlyRunning();

                if (LaunchUpgradeHook != null)
                {
                    LaunchUpgradeHook(staged, updates.Root, workerWasRunning);
                }
                else
                {
                    ReleaseUpgrader.LaunchExternalUpgrade(staged, updates.Root, workerWasRunning, true);
                }

                staged = null;
                handoffCompleted = true;
                active = null;
                attempt.Dispose();

                if (ExitAfterHandoffHook != null)
                {
                    ExitAfterHandoffHook();
                }
                else
                {
                    Program.exitRequested = true;
                    if (!closed) Close();
                    Program.FinishPendingExit();
                }
                return true;
            }
            catch (OperationCanceledException) { transfer.Text = "已取消一键升级，并已清理临时暂存文件。"; }
            catch (TimeoutException) { transfer.Text = "下载或校验超时，已清理临时文件，请检查网络后重试。"; }
            catch (HttpRequestException) { transfer.Text = "无法从 GitHub 下载安装包，已清理临时文件，请检查网络或稍后重试。"; }
            catch (System.Security.Cryptography.CryptographicException) { transfer.Text = "发布签名校验失败，已中止升级并清理临时文件。"; }
            catch (InvalidDataException ex)
            {
                string detail = !String.IsNullOrWhiteSpace(ex.Message) && ex.Message.IndexOf("Found invalid data", StringComparison.OrdinalIgnoreCase) < 0
                    ? ex.Message : "安装包、校验信息、结构或版本不符合要求";
                transfer.Text = "升级校验未通过（" + detail + "），已中止升级并清理临时文件。";
            }
            catch (UnauthorizedAccessException) { transfer.Text = "没有临时目录写入权限或无法启动升级程序，已中止升级。"; }
            catch (IOException) { transfer.Text = "下载、解压或启动升级程序失败，已清理临时文件，请检查磁盘空间后重试。"; }
            catch (Exception) { transfer.Text = "一键升级准备失败，已清理临时文件；您可以重试或选择“仅下载安装包”手动升级。"; }
            finally
            {
                if (staged != null)
                {
                    ReleasePackage.TryCleanupStageDirectory(staged.StageBase, tempRoot);
                }
                if (!handoffCompleted)
                {
                    active = null;
                    handoffStarted = false;
                    attempt.Dispose();
                    progress.IsIndeterminate = false;
                    progress.Visibility = Visibility.Collapsed;
                    upgrade.Content = "重试升级";
                    upgrade.IsEnabled = upgradeEligibility != null && upgradeEligibility.Allowed;
                    download.IsEnabled = true;
                    skip.IsEnabled = later.IsEnabled = page.IsEnabled = true;
                    if (closing && !closed)
                    {
                        Close();
                        Program.FinishPendingExit();
                    }
                }
            }
            return false;
        }

        private async void DownloadClick(object sender, RoutedEventArgs e)
        {
            if (active != null)
            {
                download.IsEnabled = false;
                transfer.Text = "正在取消下载…";
                active.Cancel();
                return;
            }
            if (saved != null)
            {
                try
                {
                    if (!File.Exists(saved)) throw new FileNotFoundException();
                    Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                        "explorer.exe"), "/select,\"" + saved + "\"") { UseShellExecute = false });
                }
                catch
                {
                    transfer.Text = "无法定位已保存的安装包，请检查文件是否已移动。";
                    saved = null;
                    download.Content = "重新下载";
                }
                return;
            }
            string folder;
            using (var dialog = new WinForms.FolderBrowserDialog {
                Description = "选择安装包保存文件夹（不会覆盖同名文件）",
                ShowNewFolderButton = true, SelectedPath = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments) })
            {
                if (dialog.ShowDialog() != WinForms.DialogResult.OK || closed) return;
                folder = dialog.SelectedPath;
            }
            await SavePackage(folder);
        }

        internal async Task SavePackage(string folder, HttpMessageHandler handler = null)
        {
            var package = release.Package;
            if (active != null || closed || saved != null || package == null) return;
            var attempt = new CancellationTokenSource();
            active = attempt;
            skip.IsEnabled = later.IsEnabled = page.IsEnabled = upgrade.IsEnabled = false;
            download.Content = "取消下载";
            progress.Value = 0;
            progress.Visibility = Visibility.Visible;
            progress.IsIndeterminate = true;
            transfer.Text = "正在检查发布信息…";
            var report = new Progress<long>(count => {
                if (active != attempt || closed || attempt.IsCancellationRequested) return;
                progress.IsIndeterminate = false;
                progress.Value = 100.0 * count / package.Size;
                transfer.Text = count == package.Size ? "正在校验安装包…" :
                    String.Format("正在下载  {0} / {1}    {2:0}%", Bytes(count), Bytes(package.Size), progress.Value);
            });
            try
            {
                saved = await Task.Run(() => package.Download(folder, report, attempt.Token, handler));
                status.Text = "安装包已保存 · v" + release.Number;
                transfer.Text = (package.Signed ? "发布账号、签名和 SHA-256 已核验。" : "已核对 GitHub 账号和 SHA-256，未验证独立签名。") +
                    (package.IsSetupExe ? "请直接双击该安装程序按向导升级。\n" : "请完整解压后运行“安装.cmd”按向导升级。\n") + saved;
                skip.Visibility = later.Visibility = Visibility.Collapsed;
            }
            catch (OperationCanceledException) { transfer.Text = "已取消下载。"; }
            catch (TimeoutException) { transfer.Text = "下载超时，请检查网络后重试。"; }
            catch (HttpRequestException) { transfer.Text = "无法从 GitHub 下载，请检查网络或稍后重试。"; }
            catch (InvalidDataException) { transfer.Text = "安装包、校验信息或下载来源不符合要求，已中止保存。"; }
            catch (System.Security.Cryptography.CryptographicException) { transfer.Text = "发布签名校验失败，已中止保存。"; }
            catch (UnauthorizedAccessException) { transfer.Text = "没有写入权限，请选择其他文件夹。"; }
            catch (IOException)
            {
                transfer.Text = File.Exists(Path.Combine(folder, package.Name)) ?
                    "已有同名文件，未覆盖。请重试并选择其他文件夹。" : "下载中断或文件写入失败，请检查网络和磁盘空间。";
            }
            catch (Exception) { transfer.Text = "下载失败，请更换保存位置或稍后重试。"; }
            finally
            {
                active = null;
                attempt.Dispose();
                progress.IsIndeterminate = false;
                progress.Visibility = Visibility.Collapsed;
                download.Content = saved == null ? "重试下载" : "打开文件位置";
                download.IsEnabled = skip.IsEnabled = later.IsEnabled = page.IsEnabled = true;
                upgrade.IsEnabled = upgradeEligibility != null && upgradeEligibility.Allowed;
                if (closing && !closed)
                {
                    Close();
                    Program.FinishPendingExit();
                }
            }
        }

        internal UpdateWindow(ReleaseUpdates service, ReleaseInfo cached)
        {
            updates = service;
            UiTheme.ApplyWindowDefaults(this, "软件更新 - AHU 校园网助手", 620, 470, 500, 380);
            notes.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            var root = new DockPanel { Margin = new Thickness(20) };
            var bar = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 16, 0, 0) };
            DockPanel.SetDock(bar, Dock.Bottom);
            root.Children.Add(bar);
            var close = UiTheme.CreateSecondaryButton("关闭");
            download.Visibility = Visibility.Collapsed;
            download.Click += DownloadClick;
            upgrade.Visibility = Visibility.Collapsed;
            upgrade.Click += UpgradeClick;
            Closing += (s, e) => {
                if (active == null) return;
                if (handoffStarted)
                {
                    e.Cancel = true;
                    return;
                }
                closing = true;
                e.Cancel = true;
                active.Cancel();
            };
            Closed += (s, e) => { closed = true; if (active != null && !handoffStarted) active.Cancel(); };
            close.IsCancel = true;
            close.Click += (s, e) => Close();
            skip.Click += (s, e) => Decide(true);
            later.Click += (s, e) => Decide(false);
            page.Click += (s, e) => {
                try
                {
                    Process.Start(new ProcessStartInfo(ReleaseUpdates.Page) { UseShellExecute = true });
                    Close();
                }
                catch { MessageBox.Show(this, "无法启动浏览器，请手动访问\n" + ReleaseUpdates.Page, "软件更新"); }
            };
            skip.Visibility = later.Visibility = Visibility.Collapsed;
            foreach (var button in new[] { skip, later, close, page, download, upgrade })
            {
                button.Margin = new Thickness(4, 0, 0, 4);
                bar.Children.Add(button);
            }
            var details = new StackPanel { Margin = new Thickness(0, 10, 0, 0) };
            details.Children.Add(transfer);
            details.Children.Add(progress);
            DockPanel.SetDock(details, Dock.Bottom);
            root.Children.Add(details);
            var heading = new StackPanel();
            DockPanel.SetDock(heading, Dock.Top);
            heading.Children.Add(status);
            var hint = UiTheme.CreateHintText("当前版本  " + updates.InstalledVersionText + "    ·    来自 GitHub 正式发布页，仅在您确认后才会下载或一键升级。");
            hint.Margin = new Thickness(0, 0, 0, 14);
            heading.Children.Add(hint);
            root.Children.Add(heading);
            var scroll = new ScrollViewer { Content = notes, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            root.Children.Add(UiTheme.CreateCard(scroll, new Thickness(14), new Thickness(0)));
            Content = root;
            if (cached != null) Display(cached);
            else Loaded += CheckNow;
        }

        private async void CheckNow(object sender, RoutedEventArgs e)
        {
            Loaded -= CheckNow;
            var result = await updates.Check(true);
            if (IsVisible) Display(result);
        }

        private void Display(ReleaseInfo result)
        {
            release = result;
            if (result == null)
            {
                status.Text = "暂时无法获取最新版本";
                notes.Text = "请检查网络连接或稍后重试。也可以直接打开 GitHub 发布页。";
                return;
            }
            bool newer = updates.InstalledVersion != null && result.Number > updates.InstalledVersion;
            bool ahead = updates.InstalledVersion != null && updates.InstalledVersion > result.Number;
            status.Text = newer
                ? ("发现新版本 v" + result.Number)
                : (updates.InstalledVersion == null
                    ? ("最新正式版 v" + result.Number)
                    : (ahead
                        ? ("当前版本高于最新正式版（v" + result.Number + "）")
                        : ("当前已是最新版本（v" + result.Number + "）")));
            if (newer) skip.Visibility = later.Visibility = Visibility.Visible;
            ConfigureActions(newer);
            notes.Text = String.IsNullOrEmpty(result.Notes) ? "本次发布没有附带更新说明。" : result.Notes;
        }

        private void Decide(bool skipVersion)
        {
            if (!updates.Remember(release, skipVersion, !skipVersion))
                MessageBox.Show(this, "提醒设置仅在本次运行期间有效，请检查安装目录写入权限。", "软件更新");
            Close();
        }
    }
}
