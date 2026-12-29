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
        private readonly string path;
        private readonly Func<ReleaseInfo> fetch;
        private readonly ReleaseCache cache;
        private Task<ReleaseInfo> pending;
        private bool manual;
        private DateTime onlineSince = DateTime.MinValue;

        internal ReleaseUpdates(string root, Func<ReleaseInfo> fetch)
        {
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
            if (!online || Current == null) return false;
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
            return !manual && release != null && Current != null && release.Number > Current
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
        private static UpdateWindow updateWindow;

        private static void ShowStatusBalloon(int duration, string title, string text, WinForms.ToolTipIcon icon)
        {
            balloonRelease = null;
            tray.ShowBalloonTip(duration, title, text, icon);
        }

        private static void OnUpdateClick(object sender, EventArgs e)
        {
            var release = balloonRelease;
            balloonRelease = null;
            if (release != null && !exitRequested && !IsUserInteractionActive) OpenUpdates(null, release);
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

    internal sealed class UpdateWindow : Window
    {
        private readonly ReleaseUpdates updates;
        private readonly TextBlock status = UiTheme.CreateSectionTitle("正在检查更新…");
        private readonly TextBlock notes = new TextBlock { TextWrapping = TextWrapping.Wrap, Foreground = UiTheme.TextSecondary };
        private readonly Button skip = UiTheme.CreateSecondaryButton("跳过此版本");
        private readonly Button later = UiTheme.CreateSecondaryButton("明天提醒");
        private readonly Button page = UiTheme.CreateSecondaryButton("发布页");
        private ReleaseInfo release;

        private readonly Button download = UiTheme.CreatePrimaryButton("下载安装包");
        private readonly TextBlock transfer = UiTheme.CreateHintText("");
        private readonly ProgressBar progress = new ProgressBar { Height = 6, Maximum = 100,
            Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
        private CancellationTokenSource active;
        private string saved;
        private bool closing;
        private bool closed;

        private static string Bytes(long value)
        {
            return value >= 1048576 ? (value / 1048576.0).ToString("0.00") + " MB"
                : (value / 1024.0).ToString("0.0") + " KB";
        }

        private void ConfigureDownload(bool newer)
        {
            if (!newer) return;
            if (release.Package == null)
            {
                transfer.Text = "缺少符合要求的正式安装包或验证信息，无法在助手内下载。";
                return;
            }
            download.Visibility = Visibility.Visible;
            transfer.Text = "安装包  " + Bytes(release.Package.Size) + "    ·    保存前核对发布账号、SHA-256" +
                (release.Package.Signed ? " 和发布签名。" : "。此客户端未配置签名公钥。");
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
            skip.IsEnabled = later.IsEnabled = page.IsEnabled = false;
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
                    "请完整解压后运行“安装.cmd”按向导升级。\n" + saved;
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
            UiTheme.ApplyWindowDefaults(this, "软件更新 - AHU 校园网助手", 590, 456, 480, 360);
            var root = new DockPanel { Margin = new Thickness(20) };
            var bar = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 16, 0, 0) };
            DockPanel.SetDock(bar, Dock.Bottom);
            root.Children.Add(bar);
            var close = UiTheme.CreateSecondaryButton("关闭");
            download.Visibility = Visibility.Collapsed;
            download.Click += DownloadClick;
            Closing += (s, e) => {
                if (active == null) return;
                closing = true;
                e.Cancel = true;
                active.Cancel();
            };
            Closed += (s, e) => { closed = true; if (active != null) active.Cancel(); };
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
            foreach (var button in new[] { skip, later, close, page, download })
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
            var hint = UiTheme.CreateHintText("当前版本  " + ReleaseUpdates.VersionText + "    ·    来自 GitHub 正式发布页，下载后由你决定何时安装。");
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
            bool newer = ReleaseUpdates.Current != null && result.Number > ReleaseUpdates.Current;
            status.Text = newer ? "发现新版本 v" + result.Number :
                (ReleaseUpdates.Current == null ? "最新正式版 v" : "未发现更新 · 最新正式版 v") + result.Number;
            if (newer) skip.Visibility = later.Visibility = Visibility.Visible;
            ConfigureDownload(newer);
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
