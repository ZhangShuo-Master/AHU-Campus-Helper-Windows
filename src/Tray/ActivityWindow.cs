using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;

namespace AHU.CampusNetwork.Tray
{
    internal sealed class ActivityEntry
    {
        public DateTime Utc { get; private set; }
        public string Time { get { return Utc.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss"); } }
        public string Category { get; private set; }
        public string Source { get; private set; }
        public string Message { get; private set; }

        // Only render known codes. Raw JSON, account information and server text
        // have no place in the user-facing history.
        private static readonly Dictionary<string, string> messages = new Dictionary<string, string>
        {
            { "Service.Started", "后台自动连接服务已启动" },
            { "Service.Stopped", "后台自动连接服务已停止" },
            { "Service.Disabled", "已关闭开机登录，跳过本次检查" },
            { "Policy.Enabled", "已开启自动登录" },
            { "Policy.Disabled", "已关闭自动登录，仅检测网络" },
            { "Policy.ConfigUnreliable", "设置缺失或无法读取，仅检测网络" },
            { "Power.Suspend", "电脑即将进入睡眠" },
            { "Power.Resume", "电脑已唤醒" },
            { "Command.Pause", "请求暂停自动连接" },
            { "Command.Resume", "请求继续自动连接" },
            { "Command.Stop", "请求停止后台自动连接" },
            { "Command.Detect", "立即检测校园网" },
            { "Command.Authenticate", "请求登录校园网" },
            { "Command.ReconnectWifi", "请求重试校园 Wi-Fi" },
            { "CommandResult.Paused", "已暂停自动连接" },
            { "CommandResult.Resumed", "已恢复自动连接" },
            { "Link.Down", "尚无可用的网络连接，等待获取网络地址" },
            { "Link.Ready", "已获取网络地址，可以检测校园网" },
            { "Link.Wireless", "Wi-Fi 已连接并取得网络地址" },
            { "Detection.NoUsableRoute", "暂时无法检测校园网，等待网络就绪" },
            { "Detection.CandidateForRecheck", "检测到校园网未认证，当前无法上网" },
            { "Detection.PortalOffline", "校园网认证页显示尚未登录" },
            { "Login.PageTimeout", "学校认证页加载超时，未提交登录" },
            { "Login.PortalUnavailable", "无法打开学校认证页，请检查网络和 WebView2 运行时" },
            { "Login.RouteChanged", "校园网地址已变化，未提交登录" },
            { "Login.Unsupported", "学校认证页格式不支持，未提交登录" },
            { "Login.Challenge", "学校要求额外验证，请使用浏览器登录" },
            { "Detection.AlreadyOnline", "已确认校园网已认证" },
            { "Detection.OnlineExternalFailure", "校园网已认证，但上网检测未通过，不重复登录" },
            { "Detection.InternetAvailable", "校园网未认证，当前网络可上网，跳过登录" },
            { "Detection.NetworkMismatch", "网络地址与校园网返回的地址不一致，跳过登录" },
            { "Detection.RouteChanged", "检测期间网络发生切换，等待重新检测" },
            { "Detection.Unknown", "无法确认校园网认证状态，跳过登录" },
            { "Radio.On", "检测到 Wi-Fi 开关已打开" },
            { "Radio.SoftwareOff", "检测到 Wi-Fi 开关已关闭" },
            { "Radio.HardwareOff", "检测到无线网卡硬件开关已关闭" },
            { "Radio.NoInterface", "未找到可用的无线网卡" },
            { "Radio.ServiceUnavailable", "Windows 无线网络服务不可用" },
            { "Radio.AccessDenied", "没有权限读取 Wi-Fi 开关状态" },
            { "Radio.Unknown", "无法确认 Wi-Fi 开关状态" },
            { "EnableRadio.Requested", "尝试自动打开 Wi-Fi 开关" },
            { "EnableRadio.RadioEnableRequested", "Windows 已受理开启请求，等待确认开关状态" },
            { "EnableRadio.AlreadyOn", "Wi-Fi 已打开，无需再次开启" },
            { "Connect.Requested", "正在请求连接已保存的校园 Wi-Fi" },
            { "Connect.RequestAccepted", "Windows 已受理连接请求，等待联网并获取网络地址" },
            { "Connect.RateLimited", "刚刚已尝试连接，请稍后重试" },
            { "Connect.NetworkAlreadyConnected", "网络已连接，本次重试未提交登录" },
            { "Connect.OtherNetworkActive", "已有网络连接，不切换 Wi-Fi" },
            { "Connect.InvalidState", "无线网卡尚未就绪，连接失败" },
            { "Connect.ConnectFailed", "校园 Wi-Fi 连接请求失败" },
            { "WifiPolicy.TargetChanged", "已更改优先连接的校园 Wi-Fi" },
            { "WifiTarget.Saved", "已为所选校园 Wi-Fi 保存加密连接配置" },
            { "WifiTarget.Temporary", "Windows 已无此网络配置，使用助手保存的临时配置重连" },
            { "WifiTarget.Unavailable", "暂时无法保存校园 Wi-Fi 配置，请在 Windows 中连接一次后重新保存设置" },
            { "WifiPolicy.Broadband", "检测到有线或拨号宽带连接，跳过 Wi-Fi 重连" },
            { "WifiPolicy.UnknownBroadband", "无法确认宽带状态，暂不切换 Wi-Fi" },
            { "WifiPolicy.OtherNetwork", "已有其他网络连接，不切换 Wi-Fi" },
            { "WifiPolicy.SkippedPaused", "自动连接未运行，跳过 Wi-Fi 重连" },
            { "WifiPolicy.SoftwareRadioOff", "Wi-Fi 已关闭，本次未自动打开" },
            { "WifiPolicy.SoftwareRadioOffAutoEnableDelay", "Wi-Fi 已关闭，按设置延时等待自动开启" },
            { "WifiPolicy.SoftwareRadioOffManualCooldown", "Wi-Fi 刚关闭，稍后再尝试打开" },
            { "WifiPolicy.WaitingRadioOn", "已请求打开 Wi-Fi，等待系统确认开关状态" },
            { "WifiPolicy.RadioEnableTimeout", "等待 Wi-Fi 开关打开超时，稍后重试" },
            { "WifiPolicy.Cooldown", "等待下一次 Wi-Fi 重试" },
            { "WifiPolicy.RadioOnWaitingConnect", "Wi-Fi 已打开，等待下次连接" },
            { "Login.Submitted", "已发起校园网认证请求" },
            { "Login.Accepted", "校园网已接受登录请求" },
            { "Login.AlreadyOnline", "校园网返回已在线，无需再次登录" },
            { "Login.ConfirmedOnline", "复查确认校园网已认证" },
            { "Login.Rejected", "认证未通过，助手已暂停自动登录" },
            { "Login.Paused", "上次登录被拒绝，等待更新账号或手动恢复" },
            { "Login.PausedByUser", "自动连接已暂停，未提交登录" },
            { "Login.Cooldown", "等待下次登录检查，本次未重复提交" },
            { "Login.ClockRollbackClamped", "检测到系统时间变化，短暂等待后重新检查登录状态" },
            { "Login.InternetAvailable", "复查时网络已可用，无需登录" },
            { "Login.LoginResponseUnavailable", "未收到校园网登录服务器的有效响应，稍后复查" },
            { "Login.LoginResponseUnknown", "无法识别校园网登录服务器的回复，稍后复查" },
            { "Login.InternetRestored", "网络已恢复可用，已取消上次登录的自动重试" },
            { "Login.UnconfirmedOfflineBackoff", "复查后仍未登录，等待自动重试，可手动登录" },
            { "Login.UnconfirmedCooldown", "上次登录结果未确认，稍后复查" },
            { "Login.UnconfirmedStatusUnknown", "登录后无法确认状态，等待复查" },
            { "Login.UnconfirmedBackoff", "复查后仍未认证，延后重试" },
            { "Login.CredentialUnavailable", "未保存账号或无法读取，请检查账号管理" },
            { "Login.CredentialChanged", "账号信息已变更，等待下一次检测" },
            { "Login.LockBusy", "已有登录操作正在进行，跳过本次登录" },
            { "Login.RecordCorrupt", "登录记录损坏，为防止重复登录已暂停提交" },
            { "Login.RecordUnavailable", "无法保存登录记录，本次未提交" },
            { "Login.RecordWriteFailedAfterSubmission", "已提交登录，但结果保存失败，等待复查" },
            { "Login.DetectionSkipped", "复查后不满足登录条件，未提交认证" },
            { "Login.ReadOnly", "本次只检测或重连 Wi-Fi，不提交认证" },
            { "Login.Disabled", "自动登录已关闭，未提交认证" },
            { "Login.WorkerDisabled", "自动登录已关闭，未提交认证" },
            { "Login.NetworkReadyTimeout", "开机等待网络超时，结束本次检测" },
            { "Login.BudgetExhausted", "登录等待超时，结束本次操作" },
            { "Login.LocalError", "本机处理登录请求时出错" },
            { "ConfigUnreliable", "设置缺失或无法读取，已跳过本次操作" },
            { "AirplaneModeOn", "飞行模式已开启，跳过 Wi-Fi 操作" },
            { "HardwareRadioOff", "无线网卡硬件开关已关闭，无法连接" },
            { "SoftwareRadioOff", "Wi-Fi 开关已关闭，无法连接" },
            { "AccessDenied", "Windows 未授予所需的 Wi-Fi 权限" },
            { "SystemRejected", "系统未允许自动打开 Wi-Fi" },
            { "RadioEnableFailed", "自动打开 Wi-Fi 失败，稍后再试" },
            { "ProfileNotFound", "没有可用的校园 Wi-Fi 配置，请在 Windows 中连接一次后重新保存设置" },
            { "NoTargetProfile", "尚未选择校园 Wi-Fi" },
            { "NoWirelessInterface", "没有可用的无线网卡" },
            { "WlanServiceUnavailable", "无线网络服务不可用" },
            { "Disabled", "已关闭 Wi-Fi 辅助重连" }
        };

        private static string Field(Dictionary<string, object> data, string key)
        {
            object value;
            return data.TryGetValue(key, out value) ? value as string : null;
        }

        internal static ActivityEntry Parse(JavaScriptSerializer json, string line)
        {
            if (line.Length > 2048) return null;
            var item = json.Deserialize<Dictionary<string, object>>(line);
            DateTime time;
            object fields;
            if (item == null || Field(item, "component") != "Activity" ||
                !DateTime.TryParse(Field(item, "timeUtc"), CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out time) ||
                !item.TryGetValue("fields", out fields)) return null;
            var values = fields as Dictionary<string, object>;
            if (values == null) return null;
            string kind = Field(item, "event"), status = Field(values, "status"), source = Field(values, "result");
            if (String.IsNullOrEmpty(status)) return null;
            string category;
            switch (kind)
            {
                case "Link": case "Detection": category = "网络检测"; break;
                case "Radio": case "EnableRadio": case "Connect": case "WifiPolicy": case "WifiTarget": category = "Wi-Fi"; break;
                case "Login": category = "校园网认证"; break;
                case "Command": case "CommandResult": case "Service": case "Policy": case "Power": category = "助手"; break;
                default: return null;
            }
            string text;
            if (kind == "Service" && source == "Startup" && status == "Started") text = "开始开机联网检查";
            else if (!messages.TryGetValue(kind + "." + status, out text) && !messages.TryGetValue(status, out text))
            {
                if (kind == "CommandResult") text = "操作未执行或未完成";
                else if (kind == "Connect" || kind == "EnableRadio") text = "Wi-Fi 操作未完成";
                else if (kind == "Login") text = "未能确认登录结果";
                else return null;
            }
            int count;
            if (Int32.TryParse(Field(values, "attempts"), out count) && count > 0)
                text += "（连续失败 " + count + " 次）";
            return new ActivityEntry { Utc = time, Message = text, Category = category,
                Source = source == "Startup" ? "开机" : source == "Manual" ? "手动" : "自动" };
        }

        internal static List<ActivityEntry> ReadRecent(string root)
        {
            var entries = new List<ActivityEntry>();
            var json = new JavaScriptSerializer { RecursionLimit = 6 };
            foreach (var file in new DirectoryInfo(root).GetFiles("campus-activity.log*")
                .Where(f => System.Text.RegularExpressions.Regex.IsMatch(f.Name, @"^campus-activity\.log(\.(1|\d{8}))?$"))
                .OrderByDescending(f => f.LastWriteTimeUtc))
            {
                try
                {
                    using (var stream = file.Open(FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                    {
                        // Read a bounded tail, even if the user allows 100 MB log files.
                        if (stream.Length > 256 * 1024) stream.Seek(-256 * 1024, SeekOrigin.End);
                        using (var reader = new StreamReader(stream, Encoding.UTF8))
                        {
                            string[] lines = reader.ReadToEnd().Split('\n');
                            for (int i = lines.Length - 1; i >= 0 && entries.Count < 500; --i)
                            {
                                if (String.IsNullOrWhiteSpace(lines[i])) continue;
                                try
                                {
                                    var row = Parse(json, lines[i]);
                                    if (row != null) entries.Add(row);
                                }
                                catch (ArgumentException) { }
                                catch (InvalidOperationException) { }
                            }
                        }
                    }
                }
                catch (FileNotFoundException) { continue; } // Rotated during enumeration
                if (entries.Count >= 500) break;
            }
            return entries.OrderByDescending(e => e.Utc).ToList();
        }
    }

    internal sealed class ActivityWindow : Window
    {
        private readonly string root;
        private readonly ComboBox filter = new ComboBox { Width = 120, MinHeight = 29 };
        private readonly DataGrid grid = new DataGrid {
            IsReadOnly = true, AutoGenerateColumns = false, CanUserAddRows = false, CanUserSortColumns = false,
            HeadersVisibility = DataGridHeadersVisibility.Column, GridLinesVisibility = DataGridGridLinesVisibility.Horizontal,
            HorizontalGridLinesBrush = UiTheme.DividerBrush, BorderBrush = UiTheme.DividerBrush,
            RowBackground = System.Windows.Media.Brushes.White, AlternatingRowBackground = UiTheme.SubtleBg,
            MinRowHeight = 34, FontSize = 13, ClipboardCopyMode = DataGridClipboardCopyMode.IncludeHeader
        };
        private readonly TextBlock summary = UiTheme.CreateHintText("");
        private List<ActivityEntry> rows = new List<ActivityEntry>();
        private readonly DispatcherTimer timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        private DateTime lastWrite;

        public ActivityWindow(string root)
        {
            this.root = root;
            UiTheme.ApplyWindowDefaults(this, "连接记录 - AHU 校园网助手", 820, 520, 560, 340);
            var panel = new DockPanel { Margin = new Thickness(18) };
            var header = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
            var refresh = UiTheme.CreateCompactButton("刷新");
            refresh.Click += (s, e) => Reload();
            DockPanel.SetDock(refresh, Dock.Right);
            header.Children.Add(refresh);
            filter.ItemsSource = new[] { "全部记录", "网络检测", "Wi-Fi", "校园网认证", "助手" };
            filter.SelectedIndex = 0;
            filter.Margin = new Thickness(8, 0, 8, 0);
            filter.SelectionChanged += (s, e) => ApplyFilter();
            DockPanel.SetDock(filter, Dock.Right);
            header.Children.Add(filter);
            header.Children.Add(UiTheme.CreateSectionTitle("连接记录"));
            DockPanel.SetDock(header, Dock.Top);
            panel.Children.Add(header);
            summary.Margin = new Thickness(0, 10, 0, 0);
            DockPanel.SetDock(summary, Dock.Bottom);
            panel.Children.Add(summary);
            AddColumn("本地时间", "Time", 160);
            AddColumn("类型", "Category", 90);
            AddColumn("来源", "Source", 56);
            AddColumn("事件", "Message", 0);
            panel.Children.Add(grid);
            Content = panel;
            UpdateRefreshIntervalSeconds(Program.GetConfiguredUiRefreshSeconds());
            Loaded += (s, e) => { Reload(); timer.Start(); };
            Closed += (s, e) => timer.Stop();
            timer.Tick += (s, e) => {
                if (grid.SelectedItems.Count == 0 && File.GetLastWriteTimeUtc(Path.Combine(root, "campus-activity.log")) != lastWrite) Reload();
            };
        }

        internal void UpdateRefreshIntervalSeconds(int seconds)
        {
            int clamped = Math.Max(2, Math.Min(60, seconds));
            TimeSpan next = TimeSpan.FromSeconds(clamped);
            if (timer.Interval != next) timer.Interval = next;
        }

        private void AddColumn(string title, string property, int width)
        {
            var style = new Style(typeof(TextBlock));
            style.Setters.Add(new Setter(TextBlock.TextWrappingProperty, TextWrapping.Wrap));
            style.Setters.Add(new Setter(FrameworkElement.MarginProperty, new Thickness(6, 5, 6, 5)));
            grid.Columns.Add(new DataGridTextColumn { Header = title, Binding = new Binding(property), ElementStyle = style,
                Width = width == 0 ? new DataGridLength(1, DataGridLengthUnitType.Star) : new DataGridLength(width) });
        }

        private void Reload()
        {
            try
            {
                lastWrite = File.GetLastWriteTimeUtc(Path.Combine(root, "campus-activity.log"));
                rows = ActivityEntry.ReadRecent(root);
                ApplyFilter();
            }
            catch (Exception) { summary.Text = "暂时无法读取连接记录，请稍后刷新。"; }
        }

        private void ApplyFilter()
        {
            var selected = rows.Where(r => filter.SelectedIndex == 0 || r.Category == (string)filter.SelectedItem).ToList();
            grid.ItemsSource = selected;
            summary.Text = rows.Count == 0 ? "暂无连接记录。助手运行后会自动记录网络变化。" :
                "最近 " + rows.Count + " 条中显示 " + selected.Count + " 条，最新在前。选中记录时暂停刷新，可按 Ctrl+C 复制。";
        }

        internal static void TestHistory(string testRoot, Dictionary<string, object> results)
        {
            string folder = Path.Combine(testRoot, ".activity-test-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(folder);
            string file = Path.Combine(folder, "campus-activity.log");
            string archive = file + ".20251006";
            var window = new ActivityWindow(folder);
            try
            {
                var json = new JavaScriptSerializer();
                DateTime now = DateTime.UtcNow;
                File.WriteAllText(archive, json.Serialize(new { timeUtc = now.AddMinutes(-1).ToString("o"), component = "Activity",
                    @event = "Radio", fields = new { status = "SoftwareOff", result = "Auto" } }));
                File.WriteAllText(file, json.Serialize(new { timeUtc = now.ToString("o"), component = "Activity",
                    @event = "Login", fields = new { status = "Submitted", result = "Manual", reason = "private-value" } }) + "\n{");
                window.Show();
                window.Reload();
                var latest = window.rows.First();
                results["activityTimeline"] = window.grid.Items.Count == 2 && latest.Time == now.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
                    && latest.Message == "已发起校园网认证请求" && latest.Source == "手动";
                window.filter.SelectedIndex = 2;
                results["activityFilter"] = window.grid.Items.Count == 1 &&
                    ((ActivityEntry)window.grid.Items[0]).Message.Contains("开关已关闭");
                var delayEntry = ActivityEntry.Parse(json, json.Serialize(new { timeUtc = now.ToString("o"), component = "Activity",
                    @event = "WifiPolicy", fields = new { status = "SoftwareRadioOffAutoEnableDelay", result = "Auto" } }));
                var waitingEntry = ActivityEntry.Parse(json, json.Serialize(new { timeUtc = now.ToString("o"), component = "Activity",
                    @event = "WifiPolicy", fields = new { status = "WaitingRadioOn", result = "Auto" } }));
                results["activityAutoEnableDelayTraceable"] = delayEntry != null && delayEntry.Message.Contains("延时等待自动开启") &&
                    waitingEntry != null && waitingEntry.Message.Contains("等待系统确认");
            }
            finally
            {
                window.Close();
                File.Delete(file);
                File.Delete(archive);
                Directory.Delete(folder);
            }
        }
    }
}
