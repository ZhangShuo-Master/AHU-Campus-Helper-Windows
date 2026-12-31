using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using WinForms = System.Windows.Forms;

namespace AHU.CampusNetwork.Tray
{
    internal enum StatusTone
    {
        Success,
        Info,
        Warning,
        Danger,
        Neutral
    }

    internal enum CredentialReadStatus
    {
        Missing,
        Saved,
        Unreadable
    }

    internal sealed class CredentialSummary
    {
        public CredentialReadStatus Status { get; set; }
        public string UserName { get; set; }
    }

    internal sealed class StatusViewModel
    {
        public StatusTone Tone { get; set; }
        public string Headline { get; set; }
        public string BadgeText { get; set; }
        public string SummaryGuidance { get; set; }
        public bool HighlightLoginPrimary { get; set; }
        public string AutoConnectText { get; set; }
        public StatusTone AutoConnectTone { get; set; }
        public string AutoConnectActionLabel { get; set; }
        public string AutoConnectActionKind { get; set; }
        public string AccountStatusText { get; set; }
        public StatusTone AccountTone { get; set; }
        public string LastCheckLocalText { get; set; }
        public string WifiStatusText { get; set; }
        public string TrayTooltipText { get; set; }
        public string TechnicalDetailsText { get; set; }

        // Extended metadata for Fluent 4-node pipeline, Bento cards, Diagnostics KV & Tray Flyout
        public bool WorkerRunning { get; set; }
        public string RawNetworkStage { get; set; }
        public string RawDetectionKind { get; set; }
        public string RawAuthOutcome { get; set; }
        public string RawWlanStatus { get; set; }
        public string RawWlanRadioState { get; set; }
        public string AccessMedium { get; set; }
        public string CampusWifiKind { get; set; }
        public string HeartbeatLocalText { get; set; }
        public string NextCheckLocalText { get; set; }
        public string DefaultUserName { get; set; }
        public string TargetWifiName { get; set; }
        public bool AutoEnableWifi { get; set; }
        public bool CheckAfterResume { get; set; }
        public int EffectiveHeartbeatSeconds { get; set; }
        public string PresetLabel { get; set; }
        public string PresetDetailText { get; set; }
        public int SavedAccountCount { get; set; }
    }

    internal static class UiTheme
    {
        internal static FontFamily UiFont { get { return ThemeSystem.UiFont; } }
        internal static FontFamily MonoFont { get { return ThemeSystem.MonoFont; } }

        internal static SolidColorBrush WindowBg { get { return ThemeSystem.GetBrush("Brush.WindowBg"); } }
        internal static SolidColorBrush CardBg { get { return ThemeSystem.GetBrush("Brush.CardBg"); } }
        internal static SolidColorBrush CardBorder { get { return ThemeSystem.GetBrush("Brush.Border"); } }
        internal static SolidColorBrush SubtleBg { get { return ThemeSystem.GetBrush("Brush.CardSubtle"); } }
        internal static SolidColorBrush DividerBrush { get { return ThemeSystem.GetBrush("Brush.Divider"); } }

        internal static SolidColorBrush TextPrimary { get { return ThemeSystem.GetBrush("Brush.TextPrimary"); } }
        internal static SolidColorBrush TextSecondary { get { return ThemeSystem.GetBrush("Brush.TextSecondary"); } }
        internal static SolidColorBrush TextMuted { get { return ThemeSystem.GetBrush("Brush.TextMuted"); } }

        internal static SolidColorBrush Accent { get { return ThemeSystem.GetBrush("Brush.Accent"); } }
        internal static SolidColorBrush AccentHover { get { return ThemeSystem.GetBrush("Brush.AccentHover"); } }
        internal static SolidColorBrush AccentPressed { get { return ThemeSystem.GetBrush("Brush.AccentPressed"); } }
        internal static SolidColorBrush AccentDisabled { get { return ThemeSystem.GetBrush("Brush.AccentDisabled"); } }

        internal static SolidColorBrush SecondaryBorder { get { return ThemeSystem.GetBrush("Brush.BorderStrong"); } }
        internal static SolidColorBrush SecondaryHoverBg { get { return ThemeSystem.GetBrush("Brush.SecondaryHover"); } }
        internal static SolidColorBrush SecondaryPressedBg { get { return ThemeSystem.GetBrush("Brush.SecondaryPressed"); } }

        internal static SolidColorBrush BrushFromHex(string hex)
        {
            return ThemeSystem.FreezeBrush(hex);
        }

        internal static void GetToneBrushes(StatusTone tone, out SolidColorBrush accent, out SolidColorBrush softBg, out SolidColorBrush border, out SolidColorBrush text)
        {
            ThemeSystem.GetToneBrushes(tone, out accent, out softBg, out border, out text);
        }

        internal static void ApplyWindowDefaults(Window window, string title, double width, double height, double minWidth, double minHeight)
        {
            window.Title = title;
            window.Width = width;
            window.Height = height;
            window.MinWidth = minWidth;
            window.MinHeight = minHeight;
            window.WindowStartupLocation = WindowStartupLocation.CenterScreen;
            ThemeSystem.RegisterWindow(window);
        }

        internal static Border CreateCard(UIElement child, Thickness padding, Thickness margin)
        {
            return ThemeSystem.CreateCard(child, padding, margin, 10);
        }

        internal static Style CreateButtonStyle(bool primary, bool compact)
        {
            return ThemeSystem.CreateButtonStyle(primary ? "primary" : "secondary", compact);
        }

        internal static Style PrimaryButtonStyle { get { return ThemeSystem.PrimaryButtonStyle; } }
        internal static Style SecondaryButtonStyle { get { return ThemeSystem.SecondaryButtonStyle; } }
        internal static Style CompactSecondaryButtonStyle { get { return ThemeSystem.CompactSecondaryButtonStyle; } }

        internal static Button CreatePrimaryButton(string text)
        {
            return new Button { Content = text, Style = PrimaryButtonStyle, MinHeight = 32 };
        }

        internal static Button CreateSecondaryButton(string text)
        {
            return new Button { Content = text, Style = SecondaryButtonStyle, MinHeight = 32 };
        }

        internal static Button CreateCompactButton(string text)
        {
            return new Button { Content = text, Style = CompactSecondaryButtonStyle, MinHeight = 28 };
        }

        internal static void StyleInputControl(Control control)
        {
            ThemeSystem.StyleInputControl(control);
        }

        internal static TextBlock CreateSectionTitle(string text)
        {
            return ThemeSystem.CreateSectionTitle(text);
        }

        internal static TextBlock CreateHintText(string text)
        {
            return ThemeSystem.CreateHintText(text);
        }
    }

    internal static partial class Program
    {
        internal const string PublicInternetProbeNote = "用于判断当前是否已经可以访问普通互联网，不代表校园网认证状态";
        private static string root;
        private static string statePath;
        private static string heartbeatPath;
        private static string commandPath;
        private static string configPath;
        private static string credentialPath;
        private static string cleanPsModulePath;
        private static WinForms.NotifyIcon tray;
        private static StatusWindow statusWindow;
        private static TrayFlyoutWindow trayFlyout;
        private static ActivityWindow activityWindow;
        private static DispatcherTimer refreshTimer;
        private static DispatcherTimer testCmdTimer;
        internal static bool exitRequested;
        private static bool workerAutoRestartSuppressed;
        internal static string InstallRoot { get { return root; } }
        internal static string CleanPsModulePath { get { return cleanPsModulePath; } }
        private static int userInteractionDepth;
        private static int externalShowPending;
        private static int diagShowCount;
        private static int diagExternalWakeCount;
        private static bool currentShowOnStartup;
        private static string diagOutputPath;
        private static string diagTestCmdPath;
        private static readonly object diagWriteLock = new object();
        private static readonly List<DateTime> restartHistory = new List<DateTime>();
        private static string lastAuthOutcome;
        private static string lastMonitorAlert;
        private static string lastWlanAlert;
        private static DateTime localLastWakeUtc = DateTime.MinValue;

        private const int AsfwAny = -1;
        private const int SwShowNormal = 1;
        private const int SwRestore = 9;

        [DllImport("user32.dll")]
        private static extern bool AllowSetForegroundWindow(int dwProcessId);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        private static readonly object credCacheLock = new object();
        private static string cachedCredPath = "";
        private static bool cachedCredExists;
        private static long cachedCredWriteTicks;
        private static long cachedCredLength;
        private static CredentialSummary cachedCredSummary;

        internal static bool IsUserInteractionActive
        {
            get { return Interlocked.CompareExchange(ref userInteractionDepth, 0, 0) > 0; }
        }

        internal static void EnterUserInteraction() { Interlocked.Increment(ref userInteractionDepth); }
        internal static void LeaveUserInteraction() { Interlocked.Decrement(ref userInteractionDepth); }

        [STAThread]
        private static void Main(string[] args)
        {
            // Sanitize process-only PSModulePath before any in-process Runspace or child PS5.1
            // process runs, preventing Store WindowsApps / PS7 module pollution without touching
            // user or machine environment variables.
            cleanPsModulePath = BuildCleanWinPs51ModulePath();
            Environment.SetEnvironmentVariable("PSModulePath", cleanPsModulePath, EnvironmentVariableTarget.Process);
            // Allow this app's in-process PowerShell 5.1 runspace to import its own signed/local
            // modules when launched directly from Explorer on stock Windows (default Restricted policy),
            // without modifying any user or machine execution policy.
            Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass", EnvironmentVariableTarget.Process);

            root = Directory.GetParent(AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\')).FullName;
            statePath = Path.Combine(root, "worker-state.json");
            heartbeatPath = statePath + ".heartbeat.json";
            commandPath = Path.Combine(root, "command.json");
            configPath = Path.Combine(root, "config.json");
            credentialPath = Path.Combine(root, "credential.xml");

            if (HasSwitch(args, "-DetectCommandTest"))
            {
                RunDetectCommandTest(args);
                return;
            }
            if (HasSwitch(args, "-WlanRetryCommandTest"))
            {
                RunWlanRetryCommandTest(args);
                return;
            }
            if (HasSwitch(args, "-UISelfTest"))
            {
                RunUISelfTest(args);
                return;
            }
            if (HasSwitch(args, "-SelfTest"))
            {
                var application = new Application();
                var status = new StatusWindow(root);
                var intervals = new IntervalsWindow(root);
                var settings = new SettingsWindow(root, false);
                var credentials = new CredentialWindow(root);
                string selfBadKey;
                intervals.Controls["checkIntervalSeconds"].Text = "14";
                string selfCampusLowErr = IntervalsWindow.Save(root, intervals.SelectedPreset, intervals.Controls, null, out selfBadKey);
                bool selfCampusLowOk = selfCampusLowErr != null && selfCampusLowErr.Contains("15 到 3600") && selfBadKey == "checkIntervalSeconds";
                intervals.Controls["checkIntervalSeconds"].Text = "3601";
                string selfCampusHighErr = IntervalsWindow.Save(root, intervals.SelectedPreset, intervals.Controls, null, out selfBadKey);
                bool selfCampusHighOk = selfCampusHighErr != null && selfCampusHighErr.Contains("15 到 3600") && selfBadKey == "checkIntervalSeconds";
                intervals.Controls["checkIntervalSeconds"].Text = "3600";
                bool selfCampusCustomOk = intervals.SelectedPreset == "custom" && intervals.PresetButtons["custom"].IsChecked == true;
                intervals.Controls["internetCheckSeconds"].Text = "29";
                string selfNetBadKey;
                string selfNetLowErr = IntervalsWindow.Save(root, intervals.SelectedPreset, intervals.Controls, null, out selfNetBadKey);
                bool selfPublicInternetCopyOk =
                    intervals.FieldLabels.ContainsKey("internetCheckSeconds") &&
                    intervals.FieldLabels["internetCheckSeconds"].Text == "公共互联网连通性检测间隔" &&
                    intervals.FieldHints.ContainsKey("internetCheckSeconds") &&
                    intervals.FieldHints["internetCheckSeconds"].Text.Contains(PublicInternetProbeNote) &&
                    !intervals.FieldHints["internetCheckSeconds"].Text.Contains("外网") &&
                    !intervals.FieldHints["internetCheckSeconds"].Text.Contains("外部网络") &&
                    settings.IntervalsSummaryText.Text.Contains("公共互联网") &&
                    settings.IntervalsSummaryText.Text.Contains(PublicInternetProbeNote) &&
                    !settings.IntervalsSummaryText.Text.Contains("外网") &&
                    !settings.IntervalsSummaryText.Text.Contains("外部网络") &&
                    selfNetLowErr != null && selfNetLowErr.Contains("公共互联网连通性检测间隔") &&
                    selfNetLowErr.Contains("30 到 3600") && selfNetBadKey == "internetCheckSeconds";
                bool valid = File.Exists(Path.Combine(root, "Worker.ps1")) && File.Exists(Path.Combine(root, "CampusConfig.psm1")) &&
                    intervals.Controls.Count == 17 && selfCampusLowOk && selfCampusHighOk && selfCampusCustomOk && selfPublicInternetCopyOk;
                int reportIndex = FindArgIndex(args, "-ReportPath");
                if (reportIndex >= 0 && reportIndex + 1 < args.Length)
                    File.WriteAllText(args[reportIndex + 1], new JavaScriptSerializer().Serialize(new Dictionary<string, object>
                    {
                        { "root", root }, { "config", configPath },
                        { "credential", credentialPath }, { "state", statePath },
                        { "worker", Path.Combine(root, "Worker.ps1") }, { "wpf", true }, { "valid", valid },
                        { "publicInternetCopyOk", selfPublicInternetCopyOk },
                        { "psModulePathClean", !cleanPsModulePath.ToLowerInvariant().Contains("windowsapps") && !cleanPsModulePath.ToLowerInvariant().Contains("\\powershell\\7") },
                        { "trayMutex", BuildUserRootScopedName("Tray", root) },
                        { "trayShowEvent", BuildUserRootScopedName("TrayShow", root) },
                        { "trayExitEvent", BuildUserRootScopedName("TrayExit", root) }
                    }));
                Console.WriteLine("CampusTray WPF self-test: " + (valid ? "OK" : "FAILED") + "; Root=" + root);
                application.Shutdown(valid ? 0 : 1);
                return;
            }

            bool showRequested = ShouldShowMainWindowOnLaunch(args);
            bool noAutoStartWorker = HasSwitch(args, "-NoAutoStartWorker", "/NoAutoStartWorker");
            bool forceStartWorker = !noAutoStartWorker && HasSwitch(args, "-StartWorker", "/StartWorker");
            string mutexName = BuildUserRootScopedName("Tray", root);
            string showEventName = BuildUserRootScopedName("TrayShow", root);
            string ackEventName = BuildUserRootScopedName("TrayShowAck", root);
            string exitEventName = BuildUserRootScopedName("TrayExit", root);
            using (EventWaitHandle showEvent = CreateCurrentUserAutoResetEvent(showEventName))
            using (EventWaitHandle ackEvent = CreateCurrentUserAutoResetEvent(ackEventName))
            using (EventWaitHandle exitEvent = CreateCurrentUserAutoResetEvent(exitEventName))
            using (Mutex single = CreateCurrentUserMutex(mutexName))
            {
                bool acquired = TryAcquireMutexZero(single);
                if (!acquired)
                {
                    if (!showRequested) return;
                    TryAllowAnySetForegroundWindow();
                    try { showEvent.Set(); } catch { }
                    int signaled = WaitForAckOrMutex(ackEvent, single, 2000);
                    if (signaled != 1) return;
                    acquired = true;
                    showRequested = true;
                }
                try { exitEvent.WaitOne(0); } catch { }
                try
                {
                    var wpf = new Application();
                    wpf.ShutdownMode = ShutdownMode.OnExplicitShutdown;
                    Run(showRequested, showEvent, ackEvent, exitEvent, forceStartWorker, noAutoStartWorker);
                }
                finally
                {
                    if (acquired)
                    {
                        try { single.ReleaseMutex(); } catch { }
                    }
                }
            }
        }

        private static void RunDetectCommandTest(string[] args)
        {
            int reportIndex = Array.IndexOf(args, "-ReportPath");
            int timeoutMs = 10000;
            int timeoutIndex = Array.IndexOf(args, "-TimeoutMs");
            if (timeoutIndex >= 0 && timeoutIndex + 1 < args.Length)
                Int32.TryParse(args[timeoutIndex + 1], out timeoutMs);
            try
            {
                CommandFeedback feedback = ExecuteCommandForFeedback("Detect", timeoutMs);
                var payload = new Dictionary<string, object>
                {
                    { "title", feedback.Title },
                    { "message", feedback.Message },
                    { "outcome", feedback.WaitResult != null ? feedback.WaitResult.Outcome : "" },
                    { "commandId", feedback.WaitResult != null ? feedback.WaitResult.CommandId : "" },
                    { "targetInstanceId", feedback.WaitResult != null ? feedback.WaitResult.TargetInstanceId : "" },
                    { "snapshotMatched", feedback.WaitResult != null && feedback.WaitResult.SnapshotMatched },
                    { "detectionKind", feedback.WaitResult != null ? feedback.WaitResult.DetectionKind : "" },
                    { "networkStage", feedback.WaitResult != null ? feedback.WaitResult.NetworkStage : "" },
                    { "reason", feedback.WaitResult != null ? feedback.WaitResult.Reason : "" }
                };
                if (reportIndex >= 0 && reportIndex + 1 < args.Length)
                    File.WriteAllText(args[reportIndex + 1], new JavaScriptSerializer().Serialize(payload), new UTF8Encoding(false));
                Environment.ExitCode = 0;
            }
            catch (Exception ex)
            {
                if (reportIndex >= 0 && reportIndex + 1 < args.Length)
                    File.WriteAllText(args[reportIndex + 1], new JavaScriptSerializer().Serialize(new Dictionary<string, object> { { "error", ex.ToString() } }), new UTF8Encoding(false));
                Environment.ExitCode = 1;
            }
        }

        private static void RunWlanRetryCommandTest(string[] args)
        {
            int reportIndex = Array.IndexOf(args, "-ReportPath");
            int timeoutMs = 10000;
            int timeoutIndex = Array.IndexOf(args, "-TimeoutMs");
            if (timeoutIndex >= 0 && timeoutIndex + 1 < args.Length)
                Int32.TryParse(args[timeoutIndex + 1], out timeoutMs);
            try
            {
                CommandFeedback feedback = ExecuteCommandForFeedback("ReconnectWifi", timeoutMs);
                var payload = new Dictionary<string, object>
                {
                    { "title", feedback.Title },
                    { "message", feedback.Message },
                    { "outcome", feedback.WaitResult != null ? feedback.WaitResult.Outcome : "" },
                    { "commandId", feedback.WaitResult != null ? feedback.WaitResult.CommandId : "" },
                    { "targetInstanceId", feedback.WaitResult != null ? feedback.WaitResult.TargetInstanceId : "" },
                    { "snapshotMatched", feedback.WaitResult != null && feedback.WaitResult.SnapshotMatched },
                    { "reason", feedback.WaitResult != null ? feedback.WaitResult.Reason : "" },
                    { "radioState", feedback.WaitResult != null ? feedback.WaitResult.RadioState : "" },
                    { "nextAttemptUtc", feedback.WaitResult != null ? feedback.WaitResult.NextAttemptUtc : "" },
                    { "wlanFailures", feedback.WaitResult != null ? feedback.WaitResult.WlanFailures : 0 },
                    { "win32Error", feedback.WaitResult != null ? feedback.WaitResult.Win32Error : 0 }
                };
                if (reportIndex >= 0 && reportIndex + 1 < args.Length)
                    File.WriteAllText(args[reportIndex + 1], new JavaScriptSerializer().Serialize(payload), new UTF8Encoding(false));
                Environment.ExitCode = 0;
            }
            catch (Exception ex)
            {
                if (reportIndex >= 0 && reportIndex + 1 < args.Length)
                    File.WriteAllText(args[reportIndex + 1], new JavaScriptSerializer().Serialize(new Dictionary<string, object> { { "error", ex.ToString() } }), new UTF8Encoding(false));
                Environment.ExitCode = 1;
            }
        }

        private static void RunUISelfTest(string[] args)
        {
            string credBackup = null;
            bool hadCred = File.Exists(credentialPath);
            if (hadCred) credBackup = Path.Combine(root, ".uic-" + Guid.NewGuid().ToString("N").Substring(0, 12));
            try
            {
                if (hadCred) File.Copy(credentialPath, credBackup, true);

                var application = new Application();
                var results = new Dictionary<string, object>();

                // 1. Tray menu structure, order, grouping, and jargon-free labels
                using (WinForms.ContextMenuStrip trayMenu = BuildTrayMenu())
                {
                    var topLabels = new List<string>();
                    var autoLabels = new List<string>();
                    foreach (WinForms.ToolStripItem item in trayMenu.Items)
                    {
                        if (item is WinForms.ToolStripSeparator) continue;
                        topLabels.Add(item.Text);
                        var mi = item as WinForms.ToolStripMenuItem;
                        if (mi != null && mi.DropDownItems.Count > 0)
                        {
                            foreach (WinForms.ToolStripItem sub in mi.DropDownItems)
                            {
                                if (sub is WinForms.ToolStripSeparator) continue;
                                autoLabels.Add(sub.Text);
                            }
                        }
                    }
                    bool menuOrderOk = topLabels.Count == 11 &&
                        topLabels[0] == "打开主界面" &&
                        topLabels[1] == "检测校园网" &&
                        topLabels[2] == "登录校园网" &&
                        topLabels[3] == "重试校园 Wi-Fi" &&
                        (topLabels[4] == "暂停自动连接" || topLabels[4] == "继续自动连接" || topLabels[4] == "启动自动连接") &&
                        topLabels[5] == "账号管理" &&
                        topLabels[6] == "连接记录" &&
                        topLabels[7] == "检测频率" &&
                        topLabels[8] == "应用设置" &&
                        topLabels[9] == "检查更新" &&
                        topLabels[10] == "退出" &&
                        !topLabels.Any(t => t.Contains("仅关闭界面")) &&
                        !topLabels.Any(t => t.Contains("退出并停止"));
                    bool autoSubmenuOk = autoLabels.Count == 0;
                    bool menuNoWorkerJargon = !topLabels.Concat(autoLabels).Any(t => t.IndexOf("Worker", StringComparison.OrdinalIgnoreCase) >= 0);
                    results["trayMenuOrderAndGrouping"] = menuOrderOk && autoSubmenuOk;
                    results["trayMenuNoWorkerJargon"] = menuNoWorkerJargon;
                }

                // 2. Command feedback translations (Authenticate / Pause / Resume / Timeout / Unavailable / Exception)
                const string schoolText = "  学校回复 [E-007] \"a+b\" & 校园网\n第二行。  ";
                var sampleState = new Dictionary<string, object> {
                    {"instanceId","sample"}, {"lastLoginReply",new Dictionary<string,object> {
                        {"instanceId","sample"}, {"commandId","click"}, {"protectedText",PortalReply.Seal(schoolText)}
                    }}
                };
                string schoolReply = ReadLoginReply(sampleState, "sample", "click");
                CommandFeedback fbAuthAccepted = FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome = "Accepted", PortalMessage=schoolReply });
                CommandFeedback fbAuthRejected = FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome = "Rejected", PortalMessage=schoolReply });
                results["schoolReplyExact"] = schoolReply == schoolText && fbAuthAccepted.Message == schoolText &&
                    fbAuthRejected.Message == schoolText && fbAuthRejected.Title == "学校认证页" &&
                    ReadLoginReply(sampleState,"sample","other") == "" && ReadLoginReply(sampleState,"old","click") == "" &&
                    FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome="AlreadyOnline", PortalMessage=schoolReply }).Message == schoolText &&
                    FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome="Unconfirmed", PortalMessage=schoolReply }).Message == schoolText &&
                    FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome="Rejected" }).Title == "校园网助手提示";
                CommandFeedback fbAuthDetectOnlyExt = FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome = "DetectionOnly", NetworkStage = "ExternalAvailable" });
                CommandFeedback fbAuthTimeout = FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome = "Timeout" });
                CommandFeedback fbPause = FormatCommandFeedback("Pause", new CommandWaitResult { Outcome = "Paused" });
                CommandFeedback fbResume = FormatCommandFeedback("Resume", new CommandWaitResult { Outcome = "Resumed" });
                CommandFeedback fbResumeNotPaused = FormatCommandFeedback("Resume", new CommandWaitResult { Outcome = "NotPaused" });
                CommandFeedback fbUnavail = FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome = "WorkerUnavailable" });
                string friendlyBusy = FormatFriendlyException(new InvalidOperationException("A command is already in flight."), "检测");
                results["commandFeedbackTranslated"] =
                    fbAuthAccepted.Message == schoolText && fbAuthRejected.Message == schoolText &&
                    fbAuthDetectOnlyExt.Message.Contains("暂无需校园网登录") && !fbAuthDetectOnlyExt.Message.Contains("DetectionOnly") &&
                    fbAuthTimeout.Message.Contains("超时") && !fbAuthTimeout.Message.Contains("Timeout") &&
                    fbPause.Message.Contains("已暂停自动连接") && !fbPause.Message.Contains("Paused") &&
                    fbResume.Message.Contains("已恢复自动连接") && !fbResume.Message.Contains("Resumed") &&
                    fbResumeNotPaused.Message.Contains("未处于暂停状态") && !fbResumeNotPaused.Message.Contains("NotPaused") &&
                    fbUnavail.Message.Contains("未运行") && !fbUnavail.Message.Contains("Worker") &&
                    friendlyBusy.Contains("正在执行") && !friendlyBusy.Contains("in flight");

                // 3. SettingsWindow layout, migrated links, validation, preservation, cancel
                var settings = new SettingsWindow(root, false);
                results["scrollable"] = settings.MainScrollViewer != null;
                results["updateDefault"] = ((CheckBox)settings.Controls["checkForUpdates"]).IsChecked == true;
                ((CheckBox)settings.Controls["checkForUpdates"]).IsChecked = false;
                results["controlCount"] = settings.Controls.Count + 6; // controls + profiles + interval links + save + cancel
                results["settingsAdvancedCollapsedByDefault"] = settings.AdvancedExpander != null && !settings.AdvancedExpander.IsExpanded;
                results["settingsGroupsPresent"] = settings.GroupTitles.Contains("自动登录") &&
                    settings.GroupTitles.Contains("校园 Wi-Fi") &&
                    settings.GroupTitles.Contains("启动与通知") &&
                    settings.GroupTitles.Contains("高级选项");
                results["settingsMigratedTimingLinksPresent"] =
                    !settings.Controls.ContainsKey("checkIntervalSeconds") &&
                    !settings.Controls.ContainsKey("autoEnableWifiDelaySeconds") &&
                    !settings.Controls.ContainsKey("retryBaseSeconds") &&
                    !settings.Controls.ContainsKey("retryMaxSeconds") &&
                    !settings.Controls.ContainsKey("requestTimeoutSeconds") &&
                    !settings.Controls.ContainsKey("networkReadyTimeoutSeconds") &&
                    settings.OpenIntervalsButton != null &&
                    settings.WifiIntervalsLinkButton != null &&
                    settings.AdvancedIntervalsLinkButton != null;
                results["settingsDistinguishesStartupModes"] =
                    ((CheckBox)settings.Controls["loginScriptEnabled"]).Content.ToString().Contains("运行一次") &&
                    ((CheckBox)settings.Controls["startWorkerOnLaunch"]).Content.ToString().Contains("后台持续自动连接");
                results["settingsKeyboardBindings"] = settings.SaveButton.IsDefault && settings.CancelButton.IsCancel;

                string oldConfig = ReadTextShared(configPath);
                ((TextBox)settings.Controls["retentionDays"]).Text = "366";
                string invalidError = SettingsWindow.Save(root, settings.ConfigValues, settings.Controls, settings.Profiles, false);
                results["invalidSaveRejected"] = invalidError != null;
                results["invalidSaveChineseMessage"] = invalidError != null && invalidError.Contains("1 到 365") && !invalidError.Contains("Invalid");
                results["invalidSavePreservedFile"] = oldConfig == ReadTextShared(configPath);

                ((TextBox)settings.Controls["retentionDays"]).Text = "14";
                ((CheckBox)settings.Controls["loginScriptEnabled"]).IsChecked = true;
                string validError = SettingsWindow.Save(root, settings.ConfigValues, settings.Controls, settings.Profiles, false);
                results["updateOptOut"] = !ReleaseUpdates.Enabled(TryReadConfigDictionary()) &&
                    ((CheckBox)new SettingsWindow(root, false).Controls["checkForUpdates"]).IsChecked == false;
                results["validSave"] = validError == null;
                results["validSaveError"] = validError;
                var saved = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                results["loginScriptInApp"] = ((Dictionary<string, object>)saved["app"]).ContainsKey("loginScriptEnabled");
                results["autoEnableControlExists"] = settings.Controls.ContainsKey("autoEnableWifiWhenNoBroadband");
                results["autoEnableSavedDefaultFalse"] = ((Dictionary<string, object>)saved["worker"]).ContainsKey("autoEnableWifiWhenNoBroadband") &&
                    !Convert.ToBoolean(((Dictionary<string, object>)saved["worker"])["autoEnableWifiWhenNoBroadband"]);
                results["unknownFieldPreserved"] = saved.ContainsKey("unknownTop");
                var savedWorker = saved.ContainsKey("worker") ? saved["worker"] as Dictionary<string, object> : null;
                results["unknownNestedFieldPreserved"] = savedWorker != null && savedWorker.ContainsKey("unknownNested");

                // 3b. IntervalsWindow: presets, exact order, edit-to-custom, validation, restore defaults, cancel, cross-page non-overwrite, legacy compatibility
                string savedAfterValid = ReadTextShared(configPath);
                var ivWin = new IntervalsWindow(root);
                results["intervalsWindowStructure"] =
                    ivWin.MainScrollViewer != null &&
                    ivWin.AdvancedExpander != null && !ivWin.AdvancedExpander.IsExpanded &&
                    ivWin.GroupTitles.SequenceEqual(new[] { "网络检测", "校园网检测", "自动恢复", "高级设置" }) &&
                    ivWin.BasicFieldOrder.SequenceEqual(new[] {
                        "wifiRadioCheckSeconds", "wifiConnectCheckSeconds", "wiredBroadbandCheckSeconds",
                        "checkIntervalSeconds", "internetCheckSeconds",
                        "networkChangeDebounceSeconds", "autoEnableWifiDelaySeconds", "wifiRetryBaseSeconds", "retryBaseSeconds"
                    }) &&
                    ivWin.Controls.Count == 17 &&
                    ivWin.SaveButton.IsDefault && ivWin.CancelButton.IsCancel && ivWin.RestoreDefaultsButton != null;

                Func<IntervalsWindow, string[]> readBasicTexts = (w) => new[] {
                    w.Controls["wifiRadioCheckSeconds"].Text, w.Controls["wifiConnectCheckSeconds"].Text, w.Controls["wiredBroadbandCheckSeconds"].Text,
                    w.Controls["checkIntervalSeconds"].Text, w.Controls["internetCheckSeconds"].Text,
                    w.Controls["networkChangeDebounceSeconds"].Text, w.Controls["autoEnableWifiDelaySeconds"].Text,
                    w.Controls["wifiRetryBaseSeconds"].Text, w.Controls["retryBaseSeconds"].Text
                };

                bool balancedDefaultOk = ivWin.SelectedPreset == "balanced" &&
                    readBasicTexts(ivWin).SequenceEqual(new[] { "10", "15", "30", "30", "180", "2.5", "0", "60", "60" }) &&
                    ivWin.Controls["wifiEnablePollSeconds"].Text == "2" &&
                    ivWin.Controls["wifiEnableTimeoutSeconds"].Text == "15" &&
                    ivWin.Controls["wifiRetryMaxSeconds"].Text == "240" &&
                    ivWin.Controls["retryMaxSeconds"].Text == "900" &&
                    ivWin.Controls["requestTimeoutSeconds"].Text == "10" &&
                    ivWin.Controls["networkReadyTimeoutSeconds"].Text == "120" &&
                    ivWin.Controls["heartbeatIntervalSeconds"].Text == "15" &&
                    ivWin.Controls["uiRefreshIntervalSeconds"].Text == "5";

                ivWin.SelectPreset("powerSaving");
                bool powerSavingOk = ivWin.SelectedPreset == "powerSaving" &&
                    readBasicTexts(ivWin).SequenceEqual(new[] { "30", "30", "60", "120", "600", "3", "0", "120", "120" });

                ivWin.SelectPreset("fast");
                bool fastOk = ivWin.SelectedPreset == "fast" &&
                    readBasicTexts(ivWin).SequenceEqual(new[] { "5", "5", "15", "15", "60", "1", "0", "30", "30" });

                ivWin.Controls["checkIntervalSeconds"].Text = "22";
                bool editTurnsCustomOk = ivWin.SelectedPreset == "custom" && ivWin.PresetButtons["custom"].IsChecked == true;

                ivWin.Controls["heartbeatIntervalSeconds"].Text = "40";
                ivWin.RestoreDefaults();
                bool restoreDefaultsOk = ivWin.SelectedPreset == "balanced" &&
                    readBasicTexts(ivWin).SequenceEqual(new[] { "10", "15", "30", "30", "180", "2.5", "0", "60", "60" }) &&
                    ivWin.Controls["heartbeatIntervalSeconds"].Text == "15" &&
                    ivWin.Controls["uiRefreshIntervalSeconds"].Text == "5";
                results["intervalsPresetsAndRestoreDefaults"] = balancedDefaultOk && powerSavingOk && fastOk && editTurnsCustomOk && restoreDefaultsOk;

                // Validation checks (out-of-range + ordering + bad debounce + invalid delay) preserve disk file
                string cfgBeforeIvErr = ReadTextShared(configPath);
                string badIvKey;
                ivWin.Controls["checkIntervalSeconds"].Text = "14";
                string campusLowBadKey;
                string campusLowErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out campusLowBadKey);
                ivWin.Controls["checkIntervalSeconds"].Text = "3601";
                string campusHighBadKey;
                string campusHighErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out campusHighBadKey);
                ivWin.Controls["checkIntervalSeconds"].Text = "30";
                ivWin.Controls["requestTimeoutSeconds"].Text = "2";
                string reqLowErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["requestTimeoutSeconds"].Text = "10";
                ivWin.Controls["wifiEnablePollSeconds"].Text = "11";
                string pollHighErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["wifiEnablePollSeconds"].Text = "2";
                ivWin.Controls["wifiRetryBaseSeconds"].Text = "300";
                ivWin.Controls["wifiRetryMaxSeconds"].Text = "240";
                string wifiOrderErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["wifiRetryBaseSeconds"].Text = "60";
                ivWin.Controls["retryBaseSeconds"].Text = "300";
                ivWin.Controls["retryMaxSeconds"].Text = "120";
                string authOrderErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["retryBaseSeconds"].Text = "60";
                ivWin.Controls["retryMaxSeconds"].Text = "900";
                ivWin.Controls["networkChangeDebounceSeconds"].Text = "0.2";
                string debounceErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["networkChangeDebounceSeconds"].Text = "2.5";
                ivWin.Controls["autoEnableWifiDelaySeconds"].Text = "3601";
                string delayErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["autoEnableWifiDelaySeconds"].Text = "0";
                ivWin.Controls["heartbeatIntervalSeconds"].Text = "4";
                string hbLowErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["heartbeatIntervalSeconds"].Text = "15";
                ivWin.Controls["uiRefreshIntervalSeconds"].Text = "1";
                string uiLowErr = IntervalsWindow.Save(root, ivWin.SelectedPreset, ivWin.Controls, null, out badIvKey);
                ivWin.Controls["uiRefreshIntervalSeconds"].Text = "5";

                results["retryOrderRejectedChinese"] = authOrderErr != null && authOrderErr.Contains("不能小于");
                results["intervalsValidationChinese"] =
                    campusLowErr != null && campusLowErr.Contains("15 到 3600") && campusLowBadKey == "checkIntervalSeconds" &&
                    campusHighErr != null && campusHighErr.Contains("15 到 3600") && campusHighBadKey == "checkIntervalSeconds" &&
                    reqLowErr != null && reqLowErr.Contains("3 到 60") &&
                    pollHighErr != null && pollHighErr.Contains("1 到 10") &&
                    wifiOrderErr != null && wifiOrderErr.Contains("不能小于") &&
                    authOrderErr != null && authOrderErr.Contains("不能小于") &&
                    debounceErr != null && debounceErr.Contains("0.5 到 30") &&
                    delayErr != null && delayErr.Contains("0 到 3600") &&
                    hbLowErr != null && hbLowErr.Contains("5 到 60") &&
                    uiLowErr != null && uiLowErr.Contains("2 到 60") &&
                    cfgBeforeIvErr == ReadTextShared(configPath);

                // Custom checkIntervalSeconds = 3600 switches to custom, saves cleanly, and reloads accurately
                var iv3600 = new IntervalsWindow(root);
                iv3600.SelectPreset("balanced");
                iv3600.Controls["checkIntervalSeconds"].Text = "3600";
                bool iv3600SwitchedCustom = iv3600.SelectedPreset == "custom" && iv3600.PresetButtons["custom"].IsChecked == true;
                string iv3600BadKey;
                string iv3600SaveErr = IntervalsWindow.Save(root, iv3600.SelectedPreset, iv3600.Controls, null, out iv3600BadKey);
                var iv3600SavedDict = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                var iv3600SavedWorker = iv3600SavedDict["worker"] as Dictionary<string, object>;
                var iv3600Reloaded = new IntervalsWindow(root);
                var st3600 = new SettingsWindow(root, false);
                results["intervalsCheckInterval3600"] =
                    iv3600SwitchedCustom &&
                    iv3600SaveErr == null &&
                    iv3600SavedWorker != null &&
                    Convert.ToInt32(iv3600SavedWorker["checkIntervalSeconds"]) == 3600 &&
                    Convert.ToString(iv3600SavedWorker["intervalPreset"]) == "custom" &&
                    iv3600Reloaded.SelectedPreset == "custom" &&
                    iv3600Reloaded.Controls["checkIntervalSeconds"].Text == "3600" &&
                    st3600.IntervalsSummaryText.Text.Contains("校园网 3600 秒");
                File.WriteAllText(configPath, cfgBeforeIvErr, new UTF8Encoding(false));

                // Cross-page non-overwrite: open both windows, save Intervals, then save Settings, then save Intervals again
                var concurrentSettings = new SettingsWindow(root, false);
                var concurrentIntervals = new IntervalsWindow(root);
                concurrentIntervals.SelectPreset("fast");
                concurrentIntervals.Controls["autoEnableWifiDelaySeconds"].Text = "45";
                concurrentIntervals.Controls["heartbeatIntervalSeconds"].Text = "25";
                concurrentIntervals.Controls["uiRefreshIntervalSeconds"].Text = "8";
                string ivSaveErr = IntervalsWindow.Save(root, concurrentIntervals.SelectedPreset, concurrentIntervals.Controls, null, out badIvKey);

                ((CheckBox)concurrentSettings.Controls["showNotifications"]).IsChecked = false;
                ((TextBox)concurrentSettings.Controls["retentionDays"]).Text = "21";
                string stSaveErr = SettingsWindow.Save(root, concurrentSettings.ConfigValues, concurrentSettings.Controls, concurrentSettings.Profiles, false);

                var afterCross = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                var crossW = afterCross["worker"] as Dictionary<string, object>;
                var crossA = afterCross["app"] as Dictionary<string, object>;
                var crossL = afterCross["logging"] as Dictionary<string, object>;
                bool settingsPreservedIntervals = ivSaveErr == null && stSaveErr == null &&
                    Convert.ToInt32(crossW["wifiRadioCheckSeconds"]) == 5 &&
                    Convert.ToInt32(crossW["checkIntervalSeconds"]) == 15 &&
                    Convert.ToInt32(crossW["autoEnableWifiDelaySeconds"]) == 45 &&
                    Convert.ToInt32(crossW["heartbeatIntervalSeconds"]) == 25 &&
                    Convert.ToInt32(crossA["uiRefreshIntervalSeconds"]) == 8 &&
                    !Convert.ToBoolean(crossA["showNotifications"]) &&
                    Convert.ToInt32(crossL["retentionDays"]) == 21 &&
                    afterCross.ContainsKey("unknownTop") && crossW.ContainsKey("unknownNested");

                concurrentIntervals.SelectPreset("powerSaving");
                string ivSaveErr2 = IntervalsWindow.Save(root, concurrentIntervals.SelectedPreset, concurrentIntervals.Controls, null, out badIvKey);
                var afterCross2 = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                var crossW2 = afterCross2["worker"] as Dictionary<string, object>;
                var crossA2 = afterCross2["app"] as Dictionary<string, object>;
                var crossL2 = afterCross2["logging"] as Dictionary<string, object>;
                bool intervalsPreservedSettings = ivSaveErr2 == null &&
                    Convert.ToString(crossW2["intervalPreset"]) == "powerSaving" &&
                    Convert.ToInt32(crossW2["checkIntervalSeconds"]) == 120 &&
                    Convert.ToInt32(crossW2["internetCheckSeconds"]) == 600 &&
                    !Convert.ToBoolean(crossA2["showNotifications"]) &&
                    Convert.ToInt32(crossL2["retentionDays"]) == 21 &&
                    afterCross2.ContainsKey("unknownTop") && crossW2.ContainsKey("unknownNested");
                results["crossPageNonOverwrite"] = settingsPreservedIntervals && intervalsPreservedSettings;

                // Cancel on IntervalsWindow leaves file untouched
                string beforeIvCancel = ReadTextShared(configPath);
                var cancelIv = new IntervalsWindow(root);
                cancelIv.SelectPreset("fast");
                cancelIv.Show();
                cancelIv.CancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["intervalsCancelPreservesFile"] = beforeIvCancel == ReadTextShared(configPath);

                // Legacy config compatibility: historical custom values outside new UI range + unknown fields
                File.WriteAllText(configPath, "{\"schemaVersion\":1,\"unknownLegacy\":\"keep\",\"worker\":{\"enabled\":true,\"checkIntervalSeconds\":45,\"retryBaseSeconds\":5,\"retryMaxSeconds\":5000,\"requestTimeoutSeconds\":2,\"networkReadyTimeoutSeconds\":1000,\"reconnectWifi\":true,\"autoEnableWifiWhenNoBroadband\":false},\"app\":{\"closeToTray\":true}}", new UTF8Encoding(false));
                var legacySettings = new SettingsWindow(root, false);
                var legacyIntervals = new IntervalsWindow(root);
                bool legacyLoadedOk = legacyIntervals.SelectedPreset == "custom" &&
                    legacyIntervals.Controls["checkIntervalSeconds"].Text == "45" &&
                    legacyIntervals.Controls["retryBaseSeconds"].Text == "5" &&
                    legacyIntervals.Controls["retryMaxSeconds"].Text == "5000" &&
                    legacyIntervals.Controls["requestTimeoutSeconds"].Text == "2" &&
                    legacyIntervals.Controls["networkReadyTimeoutSeconds"].Text == "1000" &&
                    legacyIntervals.Controls["wifiRadioCheckSeconds"].Text == "10" &&
                    legacyIntervals.Controls["autoEnableWifiDelaySeconds"].Text == "0" &&
                    ((CheckBox)legacySettings.Controls["reconnectWifi"]).IsChecked == true &&
                    ((TextBox)legacySettings.Controls["retentionDays"]).Text == "14";
                legacyIntervals.Controls["wifiRadioCheckSeconds"].Text = "12";
                string legacyIvErr = legacyIntervals.TrySaveForTest(out badIvKey);
                string legacySaveErr = SettingsWindow.Save(root, legacySettings.ConfigValues, legacySettings.Controls, legacySettings.Profiles, false);
                var legacySaved = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                var legacySavedWorker = legacySaved["worker"] as Dictionary<string, object>;
                results["legacyConfigCompatible"] = legacyLoadedOk && legacyIvErr == null && legacySaveErr == null &&
                    legacySaved.ContainsKey("unknownLegacy") &&
                    legacySavedWorker != null &&
                    Convert.ToBoolean(legacySavedWorker["reconnectWifi"]) &&
                    Convert.ToInt32(legacySavedWorker["wifiRadioCheckSeconds"]) == 12 &&
                    Convert.ToInt32(legacySavedWorker["checkIntervalSeconds"]) == 45 &&
                    Convert.ToInt32(legacySavedWorker["retryBaseSeconds"]) == 5 &&
                    Convert.ToInt32(legacySavedWorker["retryMaxSeconds"]) == 5000 &&
                    Convert.ToInt32(legacySavedWorker["requestTimeoutSeconds"]) == 2 &&
                    Convert.ToInt32(legacySavedWorker["networkReadyTimeoutSeconds"]) == 1000;

                // Restore previous valid config and verify Settings Cancel leaves config.json untouched
                File.WriteAllText(configPath, savedAfterValid, new UTF8Encoding(false));
                var cancelSettings = new SettingsWindow(root, false);
                ((TextBox)cancelSettings.Controls["retentionDays"]).Text = "99";
                cancelSettings.Show();
                cancelSettings.CancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["settingsCancelPreservesFile"] = savedAfterValid == ReadTextShared(configPath);

                // P1-A / P1-3 / P2 fail-closed verification: locked-on-save, locked-on-open (unlocked before save), corrupt JSON, and decimal schemaVersion (1.2)
                string failClosedOriginal = "{\"schemaVersion\":1,\"worker\":{\"enabled\":false,\"checkIntervalSeconds\":76,\"wifiRadioCheckSeconds\":55,\"reconnectWifi\":false,\"targetWifiProfile\":\"Fake\"},\"app\":{\"startWithWindows\":false,\"loginScriptEnabled\":true,\"startWorkerOnLaunch\":false,\"closeToTray\":true,\"showNotifications\":false,\"uiRefreshIntervalSeconds\":5},\"logging\":{\"retentionDays\":21,\"maxFileSizeMb\":5},\"unknownKeep\":\"preserve\"}";
                File.WriteAllText(configPath, failClosedOriginal, new UTF8Encoding(false));
                byte[] failClosedBytes = File.ReadAllBytes(configPath);
                var ivForLock = new IntervalsWindow(root);
                ivForLock.SelectPreset("fast");
                var setForLock = new SettingsWindow(root, false);
                ((CheckBox)setForLock.Controls["showNotifications"]).IsChecked = true;
                string ivLockErr;
                string setLockErr;
                using (FileStream lockStream = new FileStream(configPath, FileMode.Open, FileAccess.ReadWrite, FileShare.Delete))
                {
                    ivLockErr = ivForLock.TrySaveForTest(out badIvKey);
                    setLockErr = SettingsWindow.Save(root, setForLock.ConfigValues, setForLock.Controls, setForLock.Profiles, false);
                }
                bool lockPreserved = !String.IsNullOrEmpty(ivLockErr) && !String.IsNullOrEmpty(setLockErr) &&
                    File.ReadAllBytes(configPath).SequenceEqual(failClosedBytes);

                // P1-3: locked-on-open, unlocked before save MUST NOT overwrite with default values or flip enabled=false to true
                IntervalsWindow ivLockedOpen;
                SettingsWindow setLockedOpen;
                using (FileStream openLockStream = new FileStream(configPath, FileMode.Open, FileAccess.ReadWrite, FileShare.Delete))
                {
                    ivLockedOpen = new IntervalsWindow(root);
                    setLockedOpen = new SettingsWindow(root, false);
                }
                ivLockedOpen.Controls["wifiConnectCheckSeconds"].Text = "23";
                ((TextBox)setLockedOpen.Controls["retentionDays"]).Text = "28";
                string ivLockedOpenErr = ivLockedOpen.TrySaveForTest(out badIvKey);
                string setLockedOpenErr = SettingsWindow.Save(root, setLockedOpen.ConfigValues, setLockedOpen.Controls, setLockedOpen.Profiles, false);
                bool lockedOnOpenPreserved = !ivLockedOpen.SaveButton.IsEnabled && !setLockedOpen.SaveButton.IsEnabled &&
                    ivLockedOpen.ErrorText.Visibility == Visibility.Visible && setLockedOpen.ErrorText.Visibility == Visibility.Visible &&
                    !String.IsNullOrEmpty(ivLockedOpenErr) && !String.IsNullOrEmpty(setLockedOpenErr) &&
                    File.ReadAllBytes(configPath).SequenceEqual(failClosedBytes);

                // P2: decimal schemaVersion (1.2) MUST be rejected and preserved verbatim
                string decimalVerRaw = failClosedOriginal.Replace("\"schemaVersion\":1", "\"schemaVersion\":1.2");
                File.WriteAllText(configPath, decimalVerRaw, new UTF8Encoding(false));
                byte[] decimalVerBytes = File.ReadAllBytes(configPath);
                string ivDecErr = ivForLock.TrySaveForTest(out badIvKey);
                string setDecErr = SettingsWindow.Save(root, setForLock.ConfigValues, setForLock.Controls, setForLock.Profiles, false);
                bool decimalVerPreserved = !String.IsNullOrEmpty(ivDecErr) && !String.IsNullOrEmpty(setDecErr) &&
                    File.ReadAllBytes(configPath).SequenceEqual(decimalVerBytes);

                string corruptRaw = "{\"schemaVersion\":1,\"worker\":{\"enabled\":false";
                File.WriteAllText(configPath, corruptRaw, new UTF8Encoding(false));
                byte[] corruptBytes = File.ReadAllBytes(configPath);
                var ivCorrupt = new IntervalsWindow(root);
                var setCorrupt = new SettingsWindow(root, false);
                string ivCorruptErr = ivCorrupt.TrySaveForTest(out badIvKey);
                string setCorruptErr = SettingsWindow.Save(root, setCorrupt.ConfigValues, setCorrupt.Controls, setCorrupt.Profiles, false);
                bool corruptPreserved = !ivCorrupt.SaveButton.IsEnabled && !setCorrupt.SaveButton.IsEnabled &&
                    !String.IsNullOrEmpty(ivCorruptErr) && !String.IsNullOrEmpty(setCorruptErr) &&
                    !String.IsNullOrEmpty(ivCorrupt.ErrorText.Text) && !String.IsNullOrEmpty(setCorrupt.ErrorText.Text) &&
                    File.ReadAllBytes(configPath).SequenceEqual(corruptBytes);
                results["configSaveFailClosed"] = lockPreserved && lockedOnOpenPreserved && decimalVerPreserved && corruptPreserved;
                File.WriteAllText(configPath, savedAfterValid, new UTF8Encoding(false));

                // UI refresh timer hot-reload check
                refreshTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
                ApplyUiRefreshInterval(new Dictionary<string, object> { { "app", new Dictionary<string, object> { { "uiRefreshIntervalSeconds", 12 } } } });
                bool refreshHotReloadOk = refreshTimer.Interval == TimeSpan.FromSeconds(12);
                refreshTimer = null;
                results["uiRefreshHotReload"] = refreshHotReloadOk;

                // Adaptive heartbeat stale threshold check (5s -> 30s, 15s -> 55s, 60s -> 190s)
                var hbState5 = new Dictionary<string, object> { { "running", true }, { "pid", 0 }, { "heartbeatIntervalSeconds", 5 } };
                var hbCfg5 = new Dictionary<string, object> { { "worker", new Dictionary<string, object> { { "enabled", true }, { "heartbeatIntervalSeconds", 5 } } } };
                var hbState60 = new Dictionary<string, object> { { "running", true }, { "pid", 0 }, { "heartbeatIntervalSeconds", 60 } };
                var hbCfg60 = new Dictionary<string, object> { { "worker", new Dictionary<string, object> { { "enabled", true }, { "heartbeatIntervalSeconds", 60 } } } };
                DateTime nowCheck = DateTime.UtcNow;
                results["adaptiveHeartbeatStale"] =
                    Math.Abs(GetHeartbeatStaleThresholdSeconds(hbState5, hbCfg5) - 30.0) < 0.01 &&
                    Math.Abs(GetHeartbeatStaleThresholdSeconds(null, null) - 55.0) < 0.01 &&
                    Math.Abs(GetHeartbeatStaleThresholdSeconds(hbState60, hbCfg60) - 190.0) < 0.01 &&
                    !ShouldRestartWorker(hbState60, nowCheck.AddSeconds(-120), nowCheck, hbCfg60) &&
                    ShouldRestartWorker(hbState60, nowCheck.AddSeconds(-200), nowCheck, hbCfg60);

                // Verify WLAN status Chinese formatters
                results["statusEnablingRadio"] = FormatWlanStatusLine(new Dictionary<string, object> { { "wlanStatus", "EnablingRadio" }, { "wlanReason", "RadioEnableRequested" } }).Contains("正在开启 Wi-Fi");
                results["statusWaitingConnect"] = FormatWlanStatusLine(new Dictionary<string, object> { { "wlanStatus", "RadioOnWaitingConnect" }, { "wlanReason", "RadioOnWaitingConnectCooldown" } }).Contains("已开启");
                results["statusDeferredBroadband"] = FormatWlanStatusLine(new Dictionary<string, object> { { "wlanStatus", "SkippedBroadband" }, { "wlanReason", "PppoeBroadbandActive" } }).Contains("暂缓（正在使用宽带");
                results["statusAccessDenied"] = FormatWlanStatusLine(new Dictionary<string, object> { { "wlanStatus", "RadioEnableFailed" }, { "wlanReason", "AccessDenied" } }).Contains("权限失败");
                results["statusSystemRejected"] = FormatWlanStatusLine(new Dictionary<string, object> { { "wlanStatus", "RadioEnableFailed" }, { "wlanReason", "SystemRejected" } }).Contains("系统拒绝");
                results["statusAirplaneMode"] = FormatWlanStatusLine(new Dictionary<string, object> { { "wlanStatus", "RadioOff" }, { "wlanReason", "AirplaneModeOn" } }).Contains("飞行模式");
                string delayStatusText = FormatWlanStatusLine(new Dictionary<string, object> {
                    { "wlanStatus", "RadioOff" }, { "wlanReason", "SoftwareRadioOffAutoEnableDelay" },
                    { "wlanRadioEnableNextAttemptUtc", DateTime.UtcNow.AddSeconds(15).ToString("o") }
                });
                string recoveredRadioOnText = FormatWlanStatusLine(new Dictionary<string, object> {
                    { "wlanStatus", "Idle" }, { "wlanReason", "NetworkRecovered" }, { "wlanRadioState", "On" }
                });
                string recoveredRadioOffText = FormatWlanStatusLine(new Dictionary<string, object> {
                    { "wlanStatus", "Idle" }, { "wlanReason", "NetworkRecovered" }, { "wlanRadioState", "SoftwareOff" }
                });
                results["statusAutoEnableDelayAndRecovery"] = delayStatusText.Contains("按设置延时等待自动开启") && delayStatusText.Contains("预计开启时间") &&
                    recoveredRadioOnText == "空闲（网络已恢复）" && recoveredRadioOffText.Contains("网络已恢复") && recoveredRadioOffText.Contains("开关已关闭");

                // 4. CredentialWindow: missing, masked, revealed, replaced and unreadable
                string syntheticUser1 = "synthetic-ui-user1";
                string syntheticPass1 = "SyntheticPass#101";
                string syntheticUser2 = "synthetic-ui-user2";
                string syntheticPass2 = "SyntheticPass#202";

                if (File.Exists(credentialPath)) File.Delete(credentialPath);
                InvalidateCredentialSummaryCache();
                var credMissingWin = new CredentialWindow(root);
                results["credMissingState"] = credMissingWin.CurrentState == CredentialReadStatus.Missing &&
                    credMissingWin.FormPanel.Visibility == Visibility.Visible;

                // First-time save
                credMissingWin.UserNameBox.Text = syntheticUser1;
                credMissingWin.PasswordInput.Password = syntheticPass1;
                credMissingWin.NewPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                bool newShown = credMissingWin.NewPassword.VisibleText.Text == syntheticPass1;
                credMissingWin.NewPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["credInputToggle"] = newShown && credMissingWin.NewPassword.VisibleText.Text.Length == 0 &&
                    credMissingWin.PasswordInput.Password == syntheticPass1;
                string firstSaveErr = credMissingWin.TrySave(false);
                results["credFirstSaveOk"] = firstSaveErr == null &&
                    credMissingWin.CurrentState == CredentialReadStatus.Saved &&
                    credMissingWin.DisplayedUserName == syntheticUser1 &&
                    credMissingWin.PasswordInput.Password.Length == 0 &&
                    credMissingWin.FormPanel.Visibility == Visibility.Collapsed;

                byte[] credBytesAfterFirstSave = File.ReadAllBytes(credentialPath);

                results["credEncrypted"] = !File.ReadAllText(credentialPath).Contains(syntheticPass1);
                InvalidateCredentialSummaryCache();
                var credSavedWin = new CredentialWindow(root);
                results["credSavedShowsUserNotPass"] = credSavedWin.CurrentState == CredentialReadStatus.Saved &&
                    credSavedWin.DisplayedUserName == syntheticUser1 &&
                    credSavedWin.FormPanel.Visibility == Visibility.Collapsed &&
                    credSavedWin.PasswordInput.Password.Length == 0 &&
                    credSavedWin.ChangeButton.Visibility == Visibility.Visible &&
                    !credSavedWin.SavedPassword.Revealed && credSavedWin.SavedPassword.VisibleText.Text == "••••••••";
                var savedField = credSavedWin.SavedPassword;
                savedField.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                bool revealed = savedField.Revealed && savedField.VisibleText.IsReadOnly &&
                    savedField.VisibleText.Text == syntheticPass1;
                savedField.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["credSavedToggle"] = revealed && !savedField.Revealed && savedField.VisibleText.Text == "••••••••" &&
                    File.ReadAllBytes(credentialPath).SequenceEqual(credBytesAfterFirstSave);
                savedField.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                credSavedWin.ConcealPasswords();
                results["credMaskedOnLeave"] = !savedField.Revealed && savedField.VisibleText.Text == "••••••••";

                // Click "更换账号或密码": prefills username, password empty
                savedField.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                credSavedWin.BeginChange();
                results["credChangePrefillsUserEmptyPass"] = credSavedWin.FormPanel.Visibility == Visibility.Visible &&
                    !savedField.Revealed && savedField.Visibility == Visibility.Collapsed &&
                    credSavedWin.UserNameBox.Text == syntheticUser1 &&
                    credSavedWin.PasswordInput.Password.Length == 0;

                // Attempt save with empty password: must reject and preserve file byte-for-byte
                credSavedWin.UserNameBox.Text = syntheticUser2;
                credSavedWin.PasswordInput.Password = "";
                string emptyPassErr = credSavedWin.TrySave(false);
                bool credUnchangedAfterEmpty = File.ReadAllBytes(credentialPath).SequenceEqual(credBytesAfterFirstSave);
                results["credEmptyPasswordPreservesFile"] = emptyPassErr != null && credUnchangedAfterEmpty;

                // Cancel change: collapses form and preserves file byte-for-byte
                credSavedWin.NewPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                credSavedWin.NewPassword.VisibleText.Text = syntheticPass2;
                credSavedWin.CancelChange();
                bool credUnchangedAfterCancel = File.ReadAllBytes(credentialPath).SequenceEqual(credBytesAfterFirstSave);
                results["credCancelPreservesFile"] = credSavedWin.FormPanel.Visibility == Visibility.Collapsed && credUnchangedAfterCancel &&
                    credSavedWin.PasswordInput.Password.Length == 0 && credSavedWin.NewPassword.VisibleText.Text.Length == 0;

                // Valid replacement: updates DPAPI file and refreshes username immediately
                credSavedWin.BeginChange();
                credSavedWin.UserNameBox.Text = syntheticUser2;
                credSavedWin.NewPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                credSavedWin.NewPassword.VisibleText.Text = syntheticPass2;
                string replaceErr = credSavedWin.TrySave(false);
                results["credReplaceUpdatesImmediately"] = replaceErr == null &&
                    credSavedWin.CurrentState == CredentialReadStatus.Saved &&
                    credSavedWin.DisplayedUserName == syntheticUser2 &&
                    credSavedWin.PasswordInput.Password.Length == 0 && credSavedWin.NewPassword.VisibleText.Text.Length == 0;
                credMissingWin.SavedPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["credChangedAccountMasked"] = !credMissingWin.SavedPassword.Revealed &&
                    credMissingWin.DisplayedUserName == syntheticUser2;
                savedField.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["credReplacedToggle"] = savedField.VisibleText.Text == syntheticPass2 &&
                    !File.ReadAllText(credentialPath).Contains(syntheticPass2);
                credSavedWin.Close();
                results["credCloseConceals"] = !savedField.Revealed && savedField.VisibleText.Text == "••••••••";

                var multi = new CredentialWindow(root);
                multi.AddAccount.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                bool blank = multi.UserNameBox.Text == "" && multi.PasswordInput.Password == "" &&
                    multi.MakeDefault.IsChecked == false && multi.FormPanel.Visibility == Visibility.Visible;
                multi.UserNameBox.Text = syntheticUser1;
                multi.PasswordInput.Password = syntheticPass1;
                results["credAddSecondary"] = blank && multi.TrySave(false) == null && multi.AccountPicker.Items.Count == 2 &&
                    multi.DisplayedUserName == syntheticUser1 && ReadSavedCredentialSummary(root).UserName == syntheticUser2;
                multi.SavedPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                bool secondaryRevealed = multi.SavedPassword.VisibleText.Text == syntheticPass1;
                multi.AccountPicker.SelectedIndex = 0;
                results["credSelectMasks"] = secondaryRevealed && !multi.SavedPassword.Revealed &&
                    multi.DisplayedUserName == syntheticUser2 && !multi.SetDefault.IsEnabled && !multi.DeleteAccount.IsEnabled;
                multi.AccountPicker.SelectedIndex = 1;
                results["credSelectDefault"] = multi.ChangeSelection("Default",false) &&
                    ReadSavedCredentialSummary(root).UserName == syntheticUser1 && multi.AccountPicker.SelectedIndex == 0;
                multi.BeginChange(true);
                multi.UserNameBox.Text = syntheticUser2;
                multi.PasswordInput.Password = "Duplicate!";
                var beforeDuplicate = File.ReadAllBytes(credentialPath);
                results["credDuplicate"] = multi.TrySave(false) != null && multi.ErrorText.Text.Contains("已保存") &&
                    beforeDuplicate.SequenceEqual(File.ReadAllBytes(credentialPath));
                multi.CancelChange();
                multi.AccountPicker.SelectedIndex = 1;
                multi.BeginChange();
                multi.PasswordInput.Password = "ChangedSecondary!";
                bool updated = multi.TrySave(false) == null && ReadSavedCredentialSummary(root).UserName == syntheticUser1;
                multi.SavedPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["credEditSecondary"] = updated && multi.SavedPassword.VisibleText.Text == "ChangedSecondary!" &&
                    !File.ReadAllText(credentialPath).Contains("ChangedSecondary!");
                multi.BeginChange(true);
                multi.UserNameBox.Text = "third@example";
                multi.PasswordInput.Password = "Third!";
                multi.MakeDefault.IsChecked = true;
                results["credAddDefault"] = multi.TrySave(false) == null && multi.AccountPicker.Items.Count == 3 &&
                    ReadSavedCredentialSummary(root).UserName == "third@example";
                multi.Close();
                var reopenedAccounts = new CredentialWindow(root);
                results["credMultiReopen"] = reopenedAccounts.DisplayedUserName == "third@example" &&
                    reopenedAccounts.AccountPicker.Items.Count == 3 && !reopenedAccounts.SavedPassword.Revealed;
                reopenedAccounts.AccountPicker.SelectedIndex = 1;
                results["credDeleteSecondary"] = reopenedAccounts.ChangeSelection("Delete",false) &&
                    reopenedAccounts.AccountPicker.Items.Count == 2 && reopenedAccounts.DisplayedUserName == "third@example";
                reopenedAccounts.Close();

                // Unreadable credential file
                File.WriteAllText(credentialPath, "<corrupt-xml", new UTF8Encoding(false));
                credMissingWin.SavedPassword.Eye.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["credCorruptRevealBlocked"] = !credMissingWin.SavedPassword.Revealed &&
                    credMissingWin.CurrentState == CredentialReadStatus.Unreadable;
                InvalidateCredentialSummaryCache();
                var credCorruptWin = new CredentialWindow(root);
                results["credUnreadableDetected"] = credCorruptWin.CurrentState == CredentialReadStatus.Unreadable &&
                    !credCorruptWin.SaveButton.IsEnabled;

                // Restore valid synthetic credential for status window test
                if (hadCred && File.Exists(credBackup)) File.Copy(credBackup, credentialPath, true);
                else
                {
                    credCorruptWin.UserNameBox.Text = syntheticUser1;
                    credCorruptWin.PasswordInput.Password = syntheticPass1;
                    credCorruptWin.TrySave(false);
                }
                InvalidateCredentialSummaryCache();

                // 5. StatusWindow states, ExternalAvailable honesty, collapsed troubleshooting, refresh preserves expander, real WPF layout & resize/scroll
                var closeCfgSettings = new SettingsWindow(root, false);
                ((CheckBox)closeCfgSettings.Controls["closeToTray"]).IsChecked = false;
                SettingsWindow.Save(root, closeCfgSettings.ConfigValues, closeCfgSettings.Controls, closeCfgSettings.Profiles, false);

                var status = new StatusWindow(root);
                results["statusTroubleshootingCollapsedByDefault"] = status.TroubleshootingExpander != null && !status.TroubleshootingExpander.IsExpanded;
                ActivityWindow.TestHistory(root, results);
                results["statusScrollableAndResizable"] = status.MainScrollViewer != null && status.ResizeMode == ResizeMode.CanResize;

                // Real WPF layout check: focused 3-action bar + Bento nav triggers + 7-page single-window navigation + no clipping at default (940), compact (740), or high-DPI (740 + font 16)
                bool btnOrderOk = status.ActionWrapPanel.Children.Count == 3 &&
                    status.AccountButton != null && status.IntervalsButton != null && status.SettingsButton != null;
                bool allPagesOk = true;
                foreach (string pageKey in new[] { "accounts", "activity", "intervals", "settings", "diagnostics", "updates", "overview" })
                {
                    status.NavigateTo(pageKey);
                    if (status.ActivePageKey != pageKey) allPagesOk = false;
                }
                ThemeSystem.SetPreference(ThemePreference.Dark);
                bool darkThemeOk = ThemeSystem.IsDark && ThemeSystem.GetBrush("Brush.WindowBg").Color.R < 40;
                ThemeSystem.SetPreference(ThemePreference.Light);
                bool lightThemeOk = !ThemeSystem.IsDark && ThemeSystem.GetBrush("Brush.WindowBg").Color.R > 220;
                ThemeSystem.SetPreference(ThemePreference.System);
                results["themeSystemSwitching"] = darkThemeOk && lightThemeOk;
                results["singleWindowNavigation"] = allPagesOk;

                Func<Window, WrapPanel, bool> verifyWrapNoClip = (win, wrap) =>
                {
                    win.UpdateLayout();
                    if (wrap.ActualWidth <= 0) return false;
                    foreach (UIElement child in wrap.Children)
                    {
                        var fe = child as FrameworkElement;
                        if (fe == null || fe.Visibility != Visibility.Visible) continue;
                        if (fe.ActualWidth <= 0 || fe.ActualHeight <= 0) return false;
                        if (fe.ActualWidth + 1.0 < fe.DesiredSize.Width - fe.Margin.Left - fe.Margin.Right) return false;
                        Point topLeft = fe.TranslatePoint(new Point(0, 0), wrap);
                        if (topLeft.X < -1.0 || (topLeft.X + fe.ActualWidth) > wrap.ActualWidth + 1.5) return false;
                    }
                    return true;
                };
                status.Show();
                status.Width = 940; status.Height = 640;
                bool layoutDefaultOk = verifyWrapNoClip(status, status.ActionWrapPanel);
                status.Width = 740; status.Height = 500;
                bool layoutNarrowOk = verifyWrapNoClip(status, status.ActionWrapPanel);
                // Simulate high-DPI density pressure (compact logical width 740 + larger UI font size 16)
                double origFontSize = status.FontSize;
                status.FontSize = 16;
                bool layoutHighDpiOk = verifyWrapNoClip(status, status.ActionWrapPanel);
                status.FontSize = origFontSize;
                status.Width = 940; status.Height = 640;

                // Also verify IntervalsWindow and SettingsWindow real WPF layout at default, narrow, and high-DPI simulated font
                Func<TextBlock, bool> verifyTextNoClip = (tb) =>
                {
                    if (tb == null || tb.Visibility != Visibility.Visible) return false;
                    if (tb.ActualWidth <= 40 || tb.ActualHeight <= 10) return false;
                    double neededHeight = tb.DesiredSize.Height - tb.Margin.Top - tb.Margin.Bottom;
                    return tb.ActualHeight + 1.5 >= neededHeight;
                };
                Func<FrameworkElement, FrameworkElement, bool> verifyLeftOf = (leftEl, rightEl) =>
                {
                    if (leftEl == null || rightEl == null) return false;
                    var parent = VisualTreeHelper.GetParent(leftEl) as FrameworkElement;
                    if (parent == null) return false;
                    Point leftRightEdge = leftEl.TranslatePoint(new Point(leftEl.ActualWidth, 0), parent);
                    Point rightLeftEdge = rightEl.TranslatePoint(new Point(0, 0), parent);
                    return leftRightEdge.X <= rightLeftEdge.X + 1.5;
                };

                var layoutIv = new IntervalsWindow(root);
                layoutIv.Show();
                layoutIv.Width = 640; layoutIv.Height = 680;
                layoutIv.UpdateLayout();
                TextBlock ivNetHint = layoutIv.FieldHints["internetCheckSeconds"];
                FrameworkElement ivNetLabelStack = VisualTreeHelper.GetParent(ivNetHint) as FrameworkElement;
                bool ivDefaultOk = layoutIv.SaveButton.ActualWidth > 40 && layoutIv.CancelButton.ActualWidth > 40 &&
                    layoutIv.RestoreDefaultsButton.ActualWidth > 40 && layoutIv.MainScrollViewer.ViewportWidth > 0 &&
                    verifyTextNoClip(ivNetHint) && verifyLeftOf(ivNetLabelStack, layoutIv.Controls["internetCheckSeconds"]);
                layoutIv.Width = 480; layoutIv.Height = 460;
                layoutIv.AdvancedExpander.IsExpanded = true;
                layoutIv.UpdateLayout();
                bool ivNarrowOk = layoutIv.SaveButton.ActualWidth > 40 && layoutIv.CancelButton.ActualWidth > 40 &&
                    layoutIv.RestoreDefaultsButton.ActualWidth > 40 && layoutIv.Controls["uiRefreshIntervalSeconds"].ActualWidth >= 80 &&
                    verifyTextNoClip(ivNetHint) && verifyLeftOf(ivNetLabelStack, layoutIv.Controls["internetCheckSeconds"]);
                double ivOrigFont = layoutIv.FontSize;
                layoutIv.FontSize = 16;
                layoutIv.UpdateLayout();
                bool ivHighDpiOk = layoutIv.SaveButton.ActualWidth > 40 && layoutIv.Controls["internetCheckSeconds"].ActualWidth >= 80 &&
                    verifyTextNoClip(ivNetHint) && verifyLeftOf(ivNetLabelStack, layoutIv.Controls["internetCheckSeconds"]);
                layoutIv.FontSize = ivOrigFont;
                layoutIv.Close();

                var layoutSettings = new SettingsWindow(root, false);
                layoutSettings.Show();
                layoutSettings.Width = 600; layoutSettings.Height = 640;
                layoutSettings.UpdateLayout();
                bool setDefaultOk = layoutSettings.SaveButton.ActualWidth > 40 && layoutSettings.CancelButton.ActualWidth > 40 &&
                    verifyTextNoClip(layoutSettings.IntervalsSummaryText) &&
                    verifyLeftOf(layoutSettings.IntervalsSummaryText, layoutSettings.OpenIntervalsButton);
                layoutSettings.Width = 480; layoutSettings.Height = 460;
                layoutSettings.UpdateLayout();
                bool setNarrowOk = layoutSettings.SaveButton.ActualWidth > 40 && layoutSettings.CancelButton.ActualWidth > 40 &&
                    verifyTextNoClip(layoutSettings.IntervalsSummaryText) &&
                    verifyLeftOf(layoutSettings.IntervalsSummaryText, layoutSettings.OpenIntervalsButton);
                double setOrigFont = layoutSettings.FontSize;
                layoutSettings.FontSize = 16;
                layoutSettings.UpdateLayout();
                bool setHighDpiOk = layoutSettings.SaveButton.ActualWidth > 40 &&
                    verifyTextNoClip(layoutSettings.IntervalsSummaryText) &&
                    verifyLeftOf(layoutSettings.IntervalsSummaryText, layoutSettings.OpenIntervalsButton);
                layoutSettings.FontSize = setOrigFont;
                layoutSettings.Close();

                results["statusIntervalsButtonAndLayout"] = btnOrderOk && layoutDefaultOk && layoutNarrowOk && layoutHighDpiOk && ivDefaultOk && ivNarrowOk;

                // 5a. ExternalAvailable -> must say 当前网络可上网 / 暂无需校园网登录, MUST NOT claim 校园网已登录
                string nowIso = DateTime.UtcNow.ToString("o");
                File.WriteAllText(statePath, new JavaScriptSerializer().Serialize(new Dictionary<string, object>
                {
                    { "running", true }, { "lastCommandOutcome", "Detected" }, { "networkStage", "ExternalAvailable" },
                    { "lastDetectionKind", "InternetAvailable" }, { "lastAuthOutcome", "DetectionOnly" },
                    { "paused", false }, { "automaticPaused", false }, { "instanceId", "ui-test-ext" },
                    { "heartbeatUtc", nowIso }, { "lastCheckUtc", nowIso }, { "nextCheckUtc", DateTime.UtcNow.AddSeconds(30).ToString("o") },
                    { "nextAllowedUtc", "" }, { "lastReason", "NoCandidateForSubmission" },
                    { "wlanStatus", "Idle" }, { "wlanReason", "None" }, { "wlanRadioState", "On" },
                    { "wlanFailures", 0 }, { "wlanNextAttemptUtc", "" },
                    { "lastCommandId", "ui-cmd-ext" }, { "pid", Process.GetCurrentProcess().Id },
                    { "startedUtc", Process.GetCurrentProcess().StartTime.ToUniversalTime().ToString("o") }, { "lastWakeUtc", "" }
                }));
                status.Show();
                status.RefreshButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                string extPrimary = status.HeadlineText.Text + " " + status.BadgeText.Text + " " + status.GuidanceText.Text + " " + status.LastCheckValue.Text;
                results["statusExternalAvailableHonest"] =
                    status.HeadlineText.Text.Contains("当前网络可上网") &&
                    status.BadgeText.Text.Contains("暂无需校园网登录") &&
                    status.GuidanceText.Text.Contains("公共互联网") &&
                    status.GuidanceText.Text.Contains(PublicInternetProbeNote) &&
                    !extPrimary.Contains("外网") &&
                    !extPrimary.Contains("外部网络") &&
                    !extPrimary.Contains("校园网已登录") &&
                    !extPrimary.Contains("ExternalAvailable") &&
                    !extPrimary.Contains("DetectionOnly") &&
                    !status.LastCheckValue.Text.Contains("T") && !status.LastCheckValue.Text.Contains("Z");

                // 5b. OnlineExternalFailure -> explicitly states logged in but public internet unreachable
                File.WriteAllText(statePath, new JavaScriptSerializer().Serialize(new Dictionary<string, object>
                {
                    { "running", true }, { "lastCommandOutcome", "Detected" }, { "networkStage", "OnlineExternalFailure" },
                    { "lastDetectionKind", "OnlineExternalFailure" }, { "lastAuthOutcome", "AlreadyOnline" },
                    { "paused", false }, { "automaticPaused", false }, { "instanceId", "ui-test-oef" },
                    { "heartbeatUtc", nowIso }, { "lastCheckUtc", nowIso }, { "nextCheckUtc", DateTime.UtcNow.AddSeconds(30).ToString("o") },
                    { "nextAllowedUtc", "" }, { "lastReason", "PortalAlreadyOnline" },
                    { "wlanStatus", "Idle" }, { "wlanReason", "None" }, { "wlanRadioState", "On" },
                    { "wlanFailures", 0 }, { "wlanNextAttemptUtc", "" },
                    { "lastCommandId", "ui-cmd-oef" }, { "pid", Process.GetCurrentProcess().Id },
                    { "startedUtc", Process.GetCurrentProcess().StartTime.ToUniversalTime().ToString("o") }, { "lastWakeUtc", "" }
                }));
                status.RefreshButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                string oefPrimary = status.HeadlineText.Text + " " + status.BadgeText.Text + " " + status.GuidanceText.Text;
                results["statusOnlineExternalFailureClear"] =
                    status.HeadlineText.Text.Contains("校园网已登录") &&
                    status.HeadlineText.Text.Contains("无法访问公共互联网") &&
                    status.BadgeText.Text.Contains("公共互联网不通") &&
                    status.GuidanceText.Text.Contains("公共互联网") &&
                    status.GuidanceText.Text.Contains(PublicInternetProbeNote) &&
                    !oefPrimary.Contains("外网") &&
                    !oefPrimary.Contains("外部网络");

                // Verify StatusWindow real WPF layout with the longer OnlineExternalFailure copy & note at default, compact, and high-DPI
                status.Width = 940; status.Height = 640;
                status.UpdateLayout();
                bool statusOefDefaultOk = verifyTextNoClip(status.HeadlineText) && verifyTextNoClip(status.GuidanceText) &&
                    verifyWrapNoClip(status, status.ActionWrapPanel);
                status.Width = 740; status.Height = 500;
                status.UpdateLayout();
                bool statusOefNarrowOk = verifyTextNoClip(status.HeadlineText) && verifyTextNoClip(status.GuidanceText) &&
                    verifyWrapNoClip(status, status.ActionWrapPanel);
                status.FontSize = 16;
                status.UpdateLayout();
                bool statusOefHighDpiOk = verifyTextNoClip(status.HeadlineText) && verifyTextNoClip(status.GuidanceText) &&
                    verifyWrapNoClip(status, status.ActionWrapPanel);
                status.FontSize = origFontSize;
                status.Width = 940; status.Height = 640;
                results["publicInternetLayoutNoClip"] = ivDefaultOk && ivNarrowOk && ivHighDpiOk &&
                    setDefaultOk && setNarrowOk && setHighDpiOk &&
                    statusOefDefaultOk && statusOefNarrowOk && statusOefHighDpiOk;

                // 5b2. Comprehensive public-internet copy consistency & explanation note checks across Status, Settings, Intervals, and Detect feedback
                var copyCheckIv = new IntervalsWindow(root);
                copyCheckIv.SelectPreset("powerSaving");
                string psHint = copyCheckIv.ModeHintText.Text;
                copyCheckIv.SelectPreset("balanced");
                string balHint = copyCheckIv.ModeHintText.Text;
                copyCheckIv.SelectPreset("fast");
                string fastHint = copyCheckIv.ModeHintText.Text;
                string wifiHint = copyCheckIv.FieldHints["wifiRadioCheckSeconds"].Text;
                string netLabel = copyCheckIv.FieldLabels["internetCheckSeconds"].Text;
                string netHint = copyCheckIv.FieldHints["internetCheckSeconds"].Text;
                copyCheckIv.Controls["internetCheckSeconds"].Text = "29";
                string netErrBadKey;
                string netErrText = IntervalsWindow.Save(root, copyCheckIv.SelectedPreset, copyCheckIv.Controls, null, out netErrBadKey);
                var copyCheckSet = new SettingsWindow(root, false);
                string setSummary = copyCheckSet.IntervalsSummaryText.Text;
                CommandFeedback fbDetOef = FormatCommandFeedback("Detect", new CommandWaitResult
                {
                    Outcome = "Detected", SnapshotMatched = true, DetectionKind = "OnlineExternalFailure"
                });
                var oefVm = BuildStatusViewModel(
                    new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath)),
                    true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                var extVmDict = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                extVmDict["networkStage"] = "ExternalAvailable";
                extVmDict["lastDetectionKind"] = "InternetAvailable";
                var extVm = BuildStatusViewModel(extVmDict, true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                string allPublicCopy = String.Join("\n", new[]
                {
                    psHint, balHint, fastHint, wifiHint, netLabel, netHint, netErrText ?? "", setSummary,
                    fbDetOef.Message, oefVm.Headline, oefVm.BadgeText, oefVm.SummaryGuidance, oefVm.TrayTooltipText, oefVm.TechnicalDetailsText,
                    extVm.Headline, extVm.BadgeText, extVm.SummaryGuidance, extVm.TrayTooltipText, extVm.TechnicalDetailsText
                });
                results["publicInternetTerminologyAndNote"] =
                    !allPublicCopy.Contains("外网") &&
                    !allPublicCopy.Contains("外部网络") &&
                    netLabel == "公共互联网连通性检测间隔" &&
                    netHint.Contains(PublicInternetProbeNote) &&
                    setSummary.Contains("公共互联网") && setSummary.Contains(PublicInternetProbeNote) &&
                    wifiHint.Contains("公共互联网") &&
                    psHint.Contains("公共互联网") && balHint.Contains("公共互联网") && fastHint.Contains("公共互联网") &&
                    netErrText != null && netErrText.Contains("公共互联网连通性检测间隔") && netErrBadKey == "internetCheckSeconds" &&
                    fbDetOef.Message.Contains("无法访问公共互联网") &&
                    oefVm.TrayTooltipText.Contains("公共互联网不通") &&
                    oefVm.TechnicalDetailsText.Contains("公共互联网异常") &&
                    extVm.TechnicalDetailsText.Contains("公共互联网可上网");

                // A rejection does not prove the password is wrong.
                File.WriteAllText(statePath, new JavaScriptSerializer().Serialize(new Dictionary<string, object>
                {
                    { "running", true }, { "lastCommandOutcome", "Rejected" }, { "networkStage", "AuthenticationNeeded" },
                    { "lastDetectionKind", "CandidateForRecheck" }, { "lastAuthOutcome", "Rejected" },
                    { "paused", true }, { "automaticPaused", false }, { "instanceId", "ui-test-rej" },
                    { "heartbeatUtc", nowIso }, { "lastCheckUtc", nowIso }, { "nextCheckUtc", DateTime.UtcNow.AddSeconds(30).ToString("o") },
                    { "nextAllowedUtc", "" }, { "lastReason", "Rejected" },
                    { "wlanStatus", "Idle" }, { "wlanReason", "None" }, { "wlanRadioState", "On" },
                    { "wlanFailures", 0 }, { "wlanNextAttemptUtc", "" },
                    { "lastCommandId", "ui-cmd-rej" }, { "pid", Process.GetCurrentProcess().Id },
                    { "startedUtc", Process.GetCurrentProcess().StartTime.ToUniversalTime().ToString("o") }, { "lastWakeUtc", "" }
                }));
                status.RefreshButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["statusRejectedGuidesAccountChange"] =
                    status.HeadlineText.Text.Contains("已暂停") && !status.HeadlineText.Text.Contains("密码") &&
                    status.GuidanceText.Text.Contains("账号管理");

                // Manual Pause (automaticPaused=true even if paused=false) immediately renders paused & Resume action
                var manualPauseState = new Dictionary<string, object>
                {
                    { "running", true }, { "lastCommandAction", "Pause" }, { "lastCommandOutcome", "Paused" },
                    { "networkStage", "ExternalAvailable" }, { "lastDetectionKind", "InternetAvailable" },
                    { "lastAuthOutcome", "DetectionOnly" }, { "paused", false }, { "automaticPaused", true },
                    { "instanceId", "ui-test-mpause" }, { "heartbeatUtc", nowIso }, { "lastCheckUtc", nowIso },
                    { "nextCheckUtc", DateTime.UtcNow.AddSeconds(600).ToString("o") }, { "nextAllowedUtc", "" },
                    { "lastReason", "OfflineButExternalReady" }, { "wlanStatus", "Idle" }, { "wlanReason", "None" },
                    { "wlanRadioState", "On" }, { "wlanFailures", 0 }, { "wlanNextAttemptUtc", "" },
                    { "lastCommandId", "ui-cmd-mpause" }, { "pid", Process.GetCurrentProcess().Id },
                    { "startedUtc", Process.GetCurrentProcess().StartTime.ToUniversalTime().ToString("o") }, { "lastWakeUtc", "" }
                };
                var manualPauseVm = BuildStatusViewModel(manualPauseState, true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                results["manualPauseShowsResume"] =
                    manualPauseVm.AutoConnectActionKind == "Resume" &&
                    manualPauseVm.AutoConnectActionLabel == "继续自动连接" &&
                    manualPauseVm.AutoConnectText.Contains("手动暂停");

                // 5c2. Online (running) -> shows 校园网已登录; WaitingForNetwork / NetworkMismatch / Unknown / Starting -> friendly & never claims 校园网已登录
                var curProc = Process.GetCurrentProcess();
                string curStartIso = curProc.StartTime.ToUniversalTime().ToString("o");
                Func<string, Dictionary<string, object>> makeLiveState = (st) => new Dictionary<string, object>
                {
                    { "running", true }, { "lastCommandOutcome", "Detected" }, { "networkStage", st },
                    { "lastDetectionKind", st == "Online" ? "AlreadyOnline" : "" }, { "lastAuthOutcome", st == "Online" ? "Accepted" : "DetectionOnly" },
                    { "paused", false }, { "automaticPaused", false }, { "instanceId", "ui-test-" + st },
                    { "heartbeatUtc", nowIso }, { "lastCheckUtc", nowIso }, { "nextCheckUtc", DateTime.UtcNow.AddSeconds(30).ToString("o") },
                    { "nextAllowedUtc", "" }, { "lastReason", "" },
                    { "wlanStatus", "Idle" }, { "wlanReason", "None" }, { "wlanRadioState", "On" },
                    { "wlanFailures", 0 }, { "wlanNextAttemptUtc", "" },
                    { "lastCommandId", "ui-cmd-" + st }, { "pid", curProc.Id },
                    { "startedUtc", curStartIso }, { "lastWakeUtc", "" }
                };
                File.WriteAllText(statePath, new JavaScriptSerializer().Serialize(makeLiveState("Online")));
                status.RefreshButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                bool onlineOk = status.HeadlineText.Text.Contains("校园网已登录") && status.BadgeText.Text == "已登录";

                bool nonOnlineHonest = true;
                foreach (string st in new[] { "WaitingForNetwork", "NetworkMismatch", "Unknown", "Starting" })
                {
                    File.WriteAllText(statePath, new JavaScriptSerializer().Serialize(makeLiveState(st)));
                    status.RefreshButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    string visiblePrimary = status.HeadlineText.Text + " " + status.BadgeText.Text + " " + status.GuidanceText.Text;
                    if (visiblePrimary.Contains("校园网已登录") || visiblePrimary.Contains(st) || visiblePrimary.Contains("DetectionOnly"))
                        nonOnlineHonest = false;
                }
                results["statusOtherStagesHonestAndFriendly"] = onlineOk && nonOnlineHonest;
                var waiting = makeLiveState("AuthenticationNeeded");
                waiting["lastAuthOutcome"] = "Cooldown";
                waiting["lastReason"] = "UnconfirmedOfflineBackoff";
                waiting["nextAllowedUtc"] = DateTime.UtcNow.AddMinutes(12).ToString("o");
                var retryAccount = new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" };
                var retryVm = BuildStatusViewModel(waiting, true, true, retryAccount, null, "", root);
                waiting["lastAuthOutcome"] = "UnconfirmedCooldown";
                waiting["lastReason"] = "PendingAttemptCooldown";
                var pendingVm = BuildStatusViewModel(waiting, true, true, retryAccount, null, "", root);
                var shortGuard = FormatCommandFeedback("Authenticate", new CommandWaitResult { Outcome = "UnconfirmedCooldown" });
                results["retryGuidance"] = retryVm.SummaryGuidance.Contains("现在也可以点击")
                    && pendingVm.SummaryGuidance.Contains("复查") && shortGuard.Message.Contains("未再次提交");
                results["pendingTooltip"] = pendingVm.TrayTooltipText.Contains("正在确认") && !pendingVm.HighlightLoginPrimary
                    && retryVm.TrayTooltipText.Contains("等待重试") && retryVm.HighlightLoginPrimary;
                foreach (string outcome in new[] { "Accepted", "AlreadyOnline" })
                {
                    waiting["lastAuthOutcome"] = outcome;
                    waiting["lastReason"] = outcome;
                    var acceptedVm = BuildStatusViewModel(waiting, true, true, retryAccount, null, "", root);
                    results["confirming" + outcome] = acceptedVm.TrayTooltipText.Contains("正在确认")
                        && !acceptedVm.HighlightLoginPrimary && acceptedVm.BadgeText == "正在确认";
                }
                waiting["lastAuthOutcome"] = "Cooldown";
                waiting["lastReason"] = "ClockRollbackClamped";
                var clockVm = BuildStatusViewModel(waiting, true, true, retryAccount, null, "", root);
                var clockFeedback = FormatCommandFeedback("Authenticate", new CommandWaitResult {
                    Outcome = "UnconfirmedCooldown", Reason = "ClockRollbackClamped", NextAttemptUtc = nowIso });
                results["clockChangeGuidance"] = clockVm.TrayTooltipText.Contains("系统时间")
                    && clockVm.SummaryGuidance.Contains("本次未提交") && !clockVm.HighlightLoginPrimary
                    && clockFeedback.Message.Contains("系统时间") && !clockFeedback.Message.Contains("已发送");

                // 5d. Stopped worker with old Online stage -> must NOT claim logged in, preserves technical details in troubleshooting
                File.WriteAllText(statePath, new JavaScriptSerializer().Serialize(new Dictionary<string, object>
                {
                    { "running", false }, { "lastCommandOutcome", "Stopped" }, { "networkStage", "Online" },
                    { "lastAuthOutcome", "Accepted" }, { "paused", false }, { "instanceId", "ui-test" },
                    { "heartbeatUtc", DateTime.UtcNow.ToString("o") }, { "lastCheckUtc", DateTime.UtcNow.ToString("o") },
                    { "nextCheckUtc", DateTime.UtcNow.AddSeconds(30).ToString("o") },
                    { "nextAllowedUtc", DateTime.UtcNow.AddSeconds(60).ToString("o") }, { "lastReason", "UiTestReason" },
                    { "wlanStatus", "Cooldown" }, { "wlanReason", "ConnectFailed" }, { "wlanRadioState", "On" },
                    { "wlanFailures", 2 }, { "wlanNextAttemptUtc", DateTime.UtcNow.AddSeconds(120).ToString("o") },
                    { "lastCommandId", "ui-command" }, { "pid", 0 }, { "startedUtc", DateTime.UtcNow.ToString("o") },
                    { "lastWakeUtc", "" }
                }));
                // Also verify refresh preserves user's expanded troubleshooting state
                status.TroubleshootingExpander.IsExpanded = true;
                status.RefreshButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["statusStoppedDoesNotClaimOnline"] = !status.HeadlineText.Text.Contains("校园网已登录") && status.HeadlineText.Text.Contains("已停止");
                results["refreshPreservesExpanderState"] = status.TroubleshootingExpander.IsExpanded;
                results["refreshReadsState"] = status.TechnicalDetailsText.Text.Contains("Online") &&
                    status.TechnicalDetailsText.Text.Contains("UiTestReason") &&
                    status.TechnicalDetailsText.Text.Contains("允许提交") &&
                    status.WifiValue.Text.Contains("连续失败 2 次");

                statusWindow = status;
                status.Close();
                OnTrayMouseClick(null, new WinForms.MouseEventArgs(WinForms.MouseButtons.Right, 1, 0, 0, 0));
                results["trayRightClickKeepsStatusClosed"] = statusWindow == null && (trayFlyout == null || !trayFlyout.IsVisible);
                var leftClick = new WinForms.MouseEventArgs(WinForms.MouseButtons.Left, 1, 0, 0, 0);
                OnTrayMouseClick(null, leftClick);
                bool flyoutOpened = trayFlyout != null && trayFlyout.IsVisible;
                trayFlyout.OpenMainButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                results["trayFlyoutInteraction"] = flyoutOpened && !trayFlyout.IsVisible && statusWindow != null && statusWindow.IsVisible;
                results["closeReopen"] = statusWindow != null && statusWindow.IsVisible;
                var reopened = statusWindow;
                reopened.WindowState = WindowState.Minimized;
                OnTrayMouseDoubleClick(null, new WinForms.MouseEventArgs(WinForms.MouseButtons.Left, 2, 0, 0, 0));
                results["trayLeftClickRestores"] = ReferenceEquals(statusWindow, reopened) &&
                    reopened.IsVisible && reopened.WindowState == WindowState.Normal;
                if (trayFlyout != null) { try { trayFlyout.Close(); } catch { } trayFlyout = null; }

                // Verify user+root isolation naming, launch switch parsing, hide-to-tray wake, and close-to-null rebuild
                string sidA = "S-1-5-21-100000000-200000000-300000000-1001";
                string sidB = "S-1-5-21-100000000-200000000-300000000-1002";
                string otherRoot = Path.Combine(root, "isolated-subroot");
                results["userRootIsolationNames"] =
                    BuildUserRootScopedName("Tray", root, sidA) != BuildUserRootScopedName("Tray", root, sidB) &&
                    BuildUserRootScopedName("Tray", root, sidA) != BuildUserRootScopedName("Tray", otherRoot, sidA) &&
                    BuildUserRootScopedName("Tray", root + "\\", sidA) == BuildUserRootScopedName("Tray", root.ToUpperInvariant(), sidA) &&
                    BuildUserRootScopedName("Tray", root, sidA) != BuildUserRootScopedName("TrayShow", root, sidA);
                results["launchSwitchParsing"] =
                    !ShouldShowMainWindowOnLaunch(new string[0]) &&
                    ShouldShowMainWindowOnLaunch(new[] { "-ShowWindow" }) &&
                    ShouldShowMainWindowOnLaunch(new[] { "/showwindow" }) &&
                    !ShouldShowMainWindowOnLaunch(new[] { "-Silent" }) &&
                    !ShouldShowMainWindowOnLaunch(new[] { "-Quiet" }) &&
                    !ShouldShowMainWindowOnLaunch(new[] { "-ShowWindow", "-Silent" });

                string cfgSnapForClosePref = ReadTextShared(configPath);
                try
                {
                    var cfgDict = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(cfgSnapForClosePref);
                    var appDict = SettingsWindow.EnsureSection(cfgDict, "app");
                    appDict["closeToTray"] = true;
                    cfgDict["app"] = appDict;
                    WriteTextSharedRetry(configPath, new JavaScriptSerializer().Serialize(cfgDict));
                    var beforeHide = statusWindow;
                    beforeHide.Close();
                    bool hiddenKeptInstance = ReferenceEquals(statusWindow, beforeHide) && !beforeHide.IsVisible && !beforeHide.IsPermanentlyClosed;
                    ShowStatus();
                    bool hiddenWokeSame = ReferenceEquals(statusWindow, beforeHide) && beforeHide.IsVisible && beforeHide.WindowState == WindowState.Normal;

                    appDict["closeToTray"] = false;
                    cfgDict["app"] = appDict;
                    WriteTextSharedRetry(configPath, new JavaScriptSerializer().Serialize(cfgDict));
                    beforeHide.Close();
                    bool closedClearedRef = statusWindow == null && beforeHide.IsPermanentlyClosed;
                    ShowStatus();
                    bool rebuiltNewInstance = statusWindow != null && !ReferenceEquals(statusWindow, beforeHide) && statusWindow.IsVisible;
                    statusWindow.Close();
                    results["hideAndCloseRebuildWake"] = hiddenKeptInstance && hiddenWokeSame && closedClearedRef && rebuiltNewInstance;
                }
                finally
                {
                    WriteTextSharedRetry(configPath, cfgSnapForClosePref);
                }

                var uiState = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                results["stoppedNoRestart"] = !Program.ShouldRestartWorker(uiState, DateTime.MinValue, DateTime.UtcNow);
                var wakeState = new Dictionary<string, object>(uiState);
                wakeState["running"] = true;
                wakeState["lastCommandOutcome"] = "Detected";
                wakeState["lastWakeUtc"] = DateTime.UtcNow.AddSeconds(-10).ToString("o");
                results["wakeGraceNoRestart"] = !Program.ShouldRestartWorker(wakeState, DateTime.UtcNow.AddSeconds(-45), DateTime.UtcNow);
                // Verify dynamic 4-node ConnectionPipelineControl (Wired / ahu.dot1x / ahu.portal / Other),
                // campus-only Wi-Fi dropdown filtering, and 3-state UpdatesPageView!
                var pipeCtrl = new ConnectionPipelineControl();
                var wiredVm = new StatusViewModel
                {
                    WorkerRunning = true, RawNetworkStage = "Online", AccessMedium = "Wired",
                    CampusWifiKind = "None", TargetWifiName = "ahu.portal"
                };
                pipeCtrl.Apply(wiredVm);
                bool pipeWiredOk = pipeCtrl.GetNodeTitle(0) == "有线网卡" &&
                    pipeCtrl.GetNodeTitle(1) == "网线连接" &&
                    pipeCtrl.GetNodeSubtitle(1) == "有线已连接" &&
                    pipeCtrl.GetNodeSubtitle(1) != "ahu.portal";

                var dot1xExtDict = new Dictionary<string, object>(uiState);
                dot1xExtDict["running"] = true;
                dot1xExtDict["lastCommandOutcome"] = "Detected";
                dot1xExtDict["networkStage"] = "ExternalAvailable";
                dot1xExtDict["lastDetectionKind"] = "InternetAvailable";
                dot1xExtDict["accessMedium"] = "Wifi";
                dot1xExtDict["campusWifiKind"] = "AhuDot1x";
                var dot1xVm = BuildStatusViewModel(dot1xExtDict, true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                pipeCtrl.Apply(dot1xVm);
                bool pipeDot1xOk = dot1xVm.Headline.Contains("ahu.dot1x") &&
                    dot1xVm.BadgeText.Contains("802.1X") &&
                    pipeCtrl.GetNodeSubtitle(1) == "ahu.dot1x" &&
                    pipeCtrl.GetNodeTitle(2) == "802.1X 认证" &&
                    pipeCtrl.GetNodeGlyph(2) == "✓" &&
                    pipeCtrl.GetNodeTone(2) == StatusTone.Success;

                var portalExtDict = new Dictionary<string, object>(dot1xExtDict);
                portalExtDict["campusWifiKind"] = "AhuPortal";
                var portalExtVm = BuildStatusViewModel(portalExtDict, true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                pipeCtrl.Apply(portalExtVm);
                bool pipePortalExtOk = portalExtVm.Headline.Contains("ahu.portal") &&
                    portalExtVm.BadgeText == "已认证" &&
                    pipeCtrl.GetNodeSubtitle(1) == "ahu.portal" &&
                    pipeCtrl.GetNodeTitle(2) == "网页认证" &&
                    pipeCtrl.GetNodeSubtitle(2) == "已认证" &&
                    pipeCtrl.GetNodeGlyph(2) == "✓" &&
                    pipeCtrl.GetNodeTone(2) == StatusTone.Success &&
                    pipeCtrl.GetNodeSubtitle(3) == "可正常上网";

                var wiredExtDict = new Dictionary<string, object>(dot1xExtDict);
                wiredExtDict["accessMedium"] = "Wired";
                wiredExtDict["campusWifiKind"] = "None";
                var wiredExtVm = BuildStatusViewModel(wiredExtDict, true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                pipeCtrl.Apply(wiredExtVm);
                bool pipeWiredExtOk = wiredExtVm.Headline.Contains("校园有线网") &&
                    wiredExtVm.BadgeText == "已认证" &&
                    pipeCtrl.GetNodeTitle(1) == "网线连接" &&
                    pipeCtrl.GetNodeTitle(2) == "网页认证" &&
                    pipeCtrl.GetNodeSubtitle(2) == "已认证" &&
                    pipeCtrl.GetNodeGlyph(2) == "✓" &&
                    pipeCtrl.GetNodeTone(2) == StatusTone.Success;

                var otherExtDict = new Dictionary<string, object>(dot1xExtDict);
                otherExtDict["accessMedium"] = "Other";
                otherExtDict["campusWifiKind"] = "OtherWifi";
                var otherExtVm = BuildStatusViewModel(otherExtDict, true, true, new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = "test" }, null, "", root);
                pipeCtrl.Apply(otherExtVm);
                bool pipeOtherExtOk = pipeCtrl.GetNodeTitle(1) == "当前网络" && pipeCtrl.GetNodeTitle(1) != "校园网络" &&
                    pipeCtrl.GetNodeGlyph(2) == "–" && pipeCtrl.GetNodeSubtitle(2) == "已跳过认证";

                var authRespVm = new StatusViewModel
                {
                    WorkerRunning = true, RawNetworkStage = "AuthenticationNeeded", RawAuthOutcome = "AlreadyOnline",
                    Tone = StatusTone.Info, AccessMedium = "Wifi", CampusWifiKind = "AhuPortal", TargetWifiName = "ahu.portal"
                };
                pipeCtrl.Apply(authRespVm);
                bool pipeAuthRespondedOk = pipeCtrl.GetNodeGlyph(2) == "✓" &&
                    pipeCtrl.GetNodeTone(2) == StatusTone.Info &&
                    pipeCtrl.GetNodeSubtitle(2) == "已返回在线" &&
                    pipeCtrl.GetNodeSubtitle(2) != "等待网页认证" &&
                    pipeCtrl.GetNodeSubtitle(3) == "正在确认连通";
                results["dynamicPipelineFlows"] = pipeWiredOk && pipeDot1xOk && pipePortalExtOk && pipeWiredExtOk && pipeOtherExtOk && pipeAuthRespondedOk;

                var testWifiCombo = new ComboBox();
                SettingsWindow.PopulateCampusWifiProfiles(testWifiCombo, root, "ahu.portal");
                var comboValues = new List<string>();
                foreach (object item in testWifiCombo.Items)
                {
                    var opt = item as SettingsWindow.CampusWifiOption;
                    if (opt != null) comboValues.Add(opt.Value);
                }
                results["campusWifiFilterOnly"] =
                    comboValues.Count == 3 &&
                    comboValues[0] == "" &&
                    comboValues[1] == "ahu.portal" &&
                    comboValues[2] == "ahu.dot1x" &&
                    SettingsWindow.ExtractSelectedProfileName(testWifiCombo) == "ahu.portal";

                var updView = new UpdatesPageView(null);
                var updSvc = new ReleaseUpdates(root, () => null, new Version(1, 0, 22), true);
                updView.AttachService(updSvc, new ReleaseInfo { Number = new Version(1, 0, 21), Notes = "v1.0.21 notes" });
                bool aheadOk = updView.HeroTitleValue == "当前版本高于最新正式版" &&
                    updView.TransferMessageValue.Contains("v1.0.22") &&
                    updView.TransferMessageValue.Contains("v1.0.21") &&
                    !updView.TransferMessageValue.Contains("一致") &&
                    updView.NotesHeaderValue.Contains("v1.0.21");
                updView.DisplayRelease(new ReleaseInfo { Number = new Version(1, 0, 22), Notes = "v1.0.22 notes" });
                bool equalOk = updView.HeroTitleValue == "当前已是最新版本（v1.0.22）" &&
                    updView.TransferMessageValue.Contains("一致");
                results["updatesVersionThreeState"] = aheadOk && equalOk;

                results["psModulePathClean"] = !Environment.GetEnvironmentVariable("PSModulePath").ToLowerInvariant().Contains("windowsapps");

                int reportIndex = Array.IndexOf(args, "-ReportPath");
                if (reportIndex >= 0 && reportIndex + 1 < args.Length)
                    File.WriteAllText(args[reportIndex + 1], new JavaScriptSerializer().Serialize(results), new UTF8Encoding(false));
                application.Shutdown(0);
            }
            catch (Exception ex)
            {
                int errorReportIndex = Array.IndexOf(args, "-ReportPath");
                if (errorReportIndex >= 0 && errorReportIndex + 1 < args.Length)
                    File.WriteAllText(args[errorReportIndex + 1], new JavaScriptSerializer().Serialize(new Dictionary<string, object> { { "error", ex.ToString() } }), new UTF8Encoding(false));
                Environment.ExitCode = 1;
            }
            finally
            {
                try
                {
                    if (hadCred && credBackup != null && File.Exists(credBackup))
                    {
                        File.Copy(credBackup, credentialPath, true);
                        File.Delete(credBackup);
                    }
                    else if (!hadCred && File.Exists(credentialPath))
                    {
                        File.Delete(credentialPath);
                    }
                }
                catch { }
            }
        }

        internal static string BuildCleanWinPs51ModulePath()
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

        internal static bool HasSwitch(string[] args, params string[] switches)
        {
            if (args == null || switches == null) return false;
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (String.IsNullOrEmpty(a)) continue;
                for (int j = 0; j < switches.Length; j++)
                {
                    if (String.Equals(a, switches[j], StringComparison.OrdinalIgnoreCase))
                        return true;
                }
            }
            return false;
        }

        internal static int FindArgIndex(string[] args, string name)
        {
            if (args == null || String.IsNullOrEmpty(name)) return -1;
            for (int i = 0; i < args.Length; i++)
            {
                if (String.Equals(args[i], name, StringComparison.OrdinalIgnoreCase))
                    return i;
            }
            return -1;
        }

        internal static bool ShouldShowMainWindowOnLaunch(string[] args)
        {
            if (HasSwitch(args, "-Silent", "/Silent", "-Quiet", "/Quiet")) return false;
            return HasSwitch(args, "-ShowWindow", "/ShowWindow");
        }

        internal static string GetCurrentUserSid()
        {
            try
            {
                WindowsIdentity id = WindowsIdentity.GetCurrent();
                if (id != null && id.User != null) return id.User.Value;
            }
            catch { }
            return Environment.UserDomainName + "\\" + Environment.UserName;
        }

        internal static string BuildUserRootScopedName(string component, string rootPath, string userSid = null)
        {
            string sid = String.IsNullOrWhiteSpace(userSid) ? GetCurrentUserSid() : userSid.Trim();
            string norm = Path.GetFullPath(rootPath).TrimEnd('\\').ToLowerInvariant();
            string raw = sid.ToLowerInvariant() + "|" + norm;
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(raw));
                string hex = BitConverter.ToString(hash).Replace("-", "").Substring(0, 24);
                return "Local\\AHUCampusHelper-" + component + "-" + hex;
            }
        }

        private static Mutex CreateCurrentUserMutex(string name)
        {
            try
            {
                WindowsIdentity id = WindowsIdentity.GetCurrent();
                if (id != null && id.User != null)
                {
                    bool createdNew;
                    var sec = new MutexSecurity();
                    sec.AddAccessRule(new MutexAccessRule(id.User, MutexRights.FullControl, AccessControlType.Allow));
                    return new Mutex(false, name, out createdNew, sec);
                }
            }
            catch { }
            return new Mutex(false, name);
        }

        private static EventWaitHandle CreateCurrentUserAutoResetEvent(string name)
        {
            try
            {
                WindowsIdentity id = WindowsIdentity.GetCurrent();
                if (id != null && id.User != null)
                {
                    bool createdNew;
                    var sec = new EventWaitHandleSecurity();
                    sec.AddAccessRule(new EventWaitHandleAccessRule(id.User, EventWaitHandleRights.FullControl, AccessControlType.Allow));
                    return new EventWaitHandle(false, EventResetMode.AutoReset, name, out createdNew, sec);
                }
            }
            catch { }
            return new EventWaitHandle(false, EventResetMode.AutoReset, name);
        }

        private static bool TryAcquireMutexZero(Mutex mutex)
        {
            try { return mutex.WaitOne(0); }
            catch (AbandonedMutexException) { return true; }
        }

        private static int WaitForAckOrMutex(EventWaitHandle ackEvent, Mutex single, int timeoutMs)
        {
            try
            {
                return WaitHandle.WaitAny(new WaitHandle[] { ackEvent, single }, timeoutMs);
            }
            catch (AbandonedMutexException ex)
            {
                return ex.MutexIndex == 1 ? 1 : WaitHandle.WaitTimeout;
            }
        }

        private static void TryAllowAnySetForegroundWindow()
        {
            try { AllowSetForegroundWindow(AsfwAny); }
            catch { }
        }

        internal static string BuildRootScopedMutexName(string component, string rootPath)
        {
            string norm = Path.GetFullPath(rootPath).TrimEnd('\\').ToLowerInvariant();
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(norm));
                string hex = BitConverter.ToString(hash).Replace("-", "").Substring(0, 16);
                return "Local\\AHUCampusHelper-" + component + "-" + hex;
            }
        }

        internal static string ResolveRunValueName(string rootPath)
        {
            string leaf = Path.GetFileName(Path.GetFullPath(rootPath).TrimEnd('\\'));
            if (String.Equals(leaf, "CampusAutoLogin", StringComparison.OrdinalIgnoreCase))
                return "CampusAutoLoginTray";
            return "AHUCampusHelperTray";
        }

        internal static void WriteTextSharedRetry(string path, string content)
        {
            for (int attempt = 0; attempt < 12; attempt++)
            {
                try
                {
                    File.WriteAllText(path, content, new UTF8Encoding(false));
                    return;
                }
                catch (IOException)
                {
                    if (attempt == 11) throw;
                    Thread.Sleep(10 * (attempt + 1));
                }
            }
        }

        internal static string ReadTextShared(string path)
        {
            for (int attempt = 0; attempt < 12; attempt++)
            {
                try
                {
                    using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                    using (StreamReader reader = new StreamReader(stream, Encoding.UTF8, true))
                    {
                        return reader.ReadToEnd();
                    }
                }
                catch (IOException)
                {
                    if (attempt == 11) throw;
                    Thread.Sleep(10 * (attempt + 1));
                }
            }
            throw new IOException("Unable to read file.");
        }

        internal static PowerShell CreateSanitizedPowerShell(out Runspace runspace)
        {
            Environment.SetEnvironmentVariable("PSModulePath", cleanPsModulePath, EnvironmentVariableTarget.Process);
            Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass", EnvironmentVariableTarget.Process);
            runspace = RunspaceFactory.CreateRunspace();
            runspace.Open();
            PowerShell ps = PowerShell.Create();
            ps.Runspace = runspace;
            string runtimePath = Path.Combine(root, "Runtime.ps1");
            if (File.Exists(runtimePath))
            {
                ps.AddScript(". " + PsQuote(runtimePath));
                ps.Invoke();
                if (ps.HadErrors)
                {
                    string err = String.Join("; ", ps.Streams.Error.Select(e => e.Exception.GetBaseException().Message));
                    ps.Dispose();
                    runspace.Dispose();
                    throw new InvalidOperationException("Runtime initialization failed: " + err);
                }
                ps.Commands.Clear();
                ps.Streams.ClearStreams();
            }
            return ps;
        }

        internal static void InvalidateCredentialSummaryCache()
        {
            lock (credCacheLock)
            {
                cachedCredPath = "";
                cachedCredSummary = null;
            }
        }

        internal static PSCredential ReadCredential(string rootPath)
        {
            Runspace rs;
            using (PowerShell ps = CreateSanitizedPowerShell(out rs))
            {
                try
                {
                    ps.AddCommand("Import-Clixml").AddParameter("LiteralPath", Path.Combine(rootPath, "credential.xml"));
                    var output = ps.Invoke();
                    var credential = output.Count == 1 ? output[0].BaseObject as PSCredential : null;
                    if (ps.HadErrors || credential == null || String.IsNullOrWhiteSpace(credential.UserName) ||
                        credential.Password == null || credential.Password.Length == 0)
                        throw new InvalidDataException("无法读取已保存的账号。");
                    return credential;
                }
                finally { rs.Dispose(); }
            }
        }

        internal static CredentialSummary ReadSavedCredentialSummary(string rootPath)
        {
            string credFile = Path.Combine(rootPath, "credential.xml");
            bool exists = File.Exists(credFile);
            long writeTicks = 0;
            long length = 0;
            if (exists)
            {
                try
                {
                    var info = new FileInfo(credFile);
                    writeTicks = info.LastWriteTimeUtc.Ticks;
                    length = info.Length;
                }
                catch { }
            }

            lock (credCacheLock)
            {
                if (cachedCredSummary != null &&
                    String.Equals(cachedCredPath, credFile, StringComparison.OrdinalIgnoreCase) &&
                    cachedCredExists == exists &&
                    cachedCredWriteTicks == writeTicks &&
                    cachedCredLength == length)
                {
                    return cachedCredSummary;
                }
            }

            CredentialSummary summary;
            if (!exists)
            {
                summary = new CredentialSummary { Status = CredentialReadStatus.Missing, UserName = "" };
            }
            else
            {
                try
                {
                    var credential = ReadCredential(rootPath);
                    using (credential.Password)
                    {
                        summary = new CredentialSummary { Status = CredentialReadStatus.Saved, UserName = credential.UserName.Trim() };
                    }
                }
                catch
                {
                    summary = new CredentialSummary { Status = CredentialReadStatus.Unreadable, UserName = "" };
                }
            }

            lock (credCacheLock)
            {
                cachedCredPath = credFile;
                cachedCredExists = exists;
                cachedCredWriteTicks = writeTicks;
                cachedCredLength = length;
                cachedCredSummary = summary;
            }
            return summary;
        }

        private sealed class FluentTrayMenuRenderer : WinForms.ToolStripRenderer
        {
            private static System.Drawing.Drawing2D.GraphicsPath BuildRoundRect(System.Drawing.Rectangle r, int radius)
            {
                var path = new System.Drawing.Drawing2D.GraphicsPath();
                int d = radius * 2;
                path.AddArc(r.X, r.Y, d, d, 180, 90);
                path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
                path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
                path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
                path.CloseFigure();
                return path;
            }

            protected override void OnRenderToolStripBackground(WinForms.ToolStripRenderEventArgs e)
            {
                bool dark = ThemeSystem.IsDark;
                var bg = dark ? System.Drawing.Color.FromArgb(0x1E, 0x24, 0x30) : System.Drawing.Color.FromArgb(0xFF, 0xFF, 0xFF);
                using (var br = new System.Drawing.SolidBrush(bg))
                    e.Graphics.FillRectangle(br, e.AffectedBounds);
            }

            protected override void OnRenderToolStripBorder(WinForms.ToolStripRenderEventArgs e)
            {
                bool dark = ThemeSystem.IsDark;
                var border = dark ? System.Drawing.Color.FromArgb(0x3B, 0x46, 0x5C) : System.Drawing.Color.FromArgb(0xCB, 0xD5, 0xE1);
                var rect = new System.Drawing.Rectangle(0, 0, e.AffectedBounds.Width - 1, e.AffectedBounds.Height - 1);
                using (var pen = new System.Drawing.Pen(border, 1f))
                    e.Graphics.DrawRectangle(pen, rect);
            }

            protected override void OnRenderMenuItemBackground(WinForms.ToolStripItemRenderEventArgs e)
            {
                bool dark = ThemeSystem.IsDark;
                if (!e.Item.Selected || !e.Item.Enabled) return;
                bool isDanger = String.Equals(e.Item.Tag as string, "danger", StringComparison.Ordinal);
                System.Drawing.Color hoverBg = isDanger
                    ? (dark ? System.Drawing.Color.FromArgb(0x3E, 0x20, 0x26) : System.Drawing.Color.FromArgb(0xFE, 0xEC, 0xEC))
                    : (dark ? System.Drawing.Color.FromArgb(0x2B, 0x35, 0x48) : System.Drawing.Color.FromArgb(0xEE, 0xF4, 0xFB));
                var rect = new System.Drawing.Rectangle(4, 1, e.Item.Width - 8, e.Item.Height - 2);
                var oldSmooth = e.Graphics.SmoothingMode;
                e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                try
                {
                    using (var path = BuildRoundRect(rect, 5))
                    using (var br = new System.Drawing.SolidBrush(hoverBg))
                        e.Graphics.FillPath(br, path);
                }
                finally { e.Graphics.SmoothingMode = oldSmooth; }
            }

            protected override void OnRenderItemText(WinForms.ToolStripItemTextRenderEventArgs e)
            {
                bool dark = ThemeSystem.IsDark;
                bool isDanger = String.Equals(e.Item.Tag as string, "danger", StringComparison.Ordinal);
                if (!e.Item.Enabled)
                    e.TextColor = dark ? System.Drawing.Color.FromArgb(0x64, 0x74, 0x8B) : System.Drawing.Color.FromArgb(0x94, 0xA3, 0xB8);
                else if (isDanger && e.Item.Selected)
                    e.TextColor = dark ? System.Drawing.Color.FromArgb(0xFC, 0xA5, 0xA5) : System.Drawing.Color.FromArgb(0xB4, 0x23, 0x18);
                else
                    e.TextColor = dark ? System.Drawing.Color.FromArgb(0xF1, 0xF5, 0xF9) : System.Drawing.Color.FromArgb(0x18, 0x20, 0x2C);
                base.OnRenderItemText(e);
            }

            protected override void OnRenderSeparator(WinForms.ToolStripSeparatorRenderEventArgs e)
            {
                bool dark = ThemeSystem.IsDark;
                var lineColor = dark ? System.Drawing.Color.FromArgb(0x2C, 0x34, 0x45) : System.Drawing.Color.FromArgb(0xE5, 0xEA, 0xF1);
                int y = e.Item.Height / 2;
                using (var pen = new System.Drawing.Pen(lineColor, 1f))
                    e.Graphics.DrawLine(pen, 10, y, e.Item.Width - 10, y);
            }
        }

        private static string ResolveCurrentAutoConnectActionKind()
        {
            try
            {
                if (String.IsNullOrWhiteSpace(statePath) || !File.Exists(statePath))
                    return "StartWorker";
                var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                var cred = ReadSavedCredentialSummary(root);
                var config = TryReadConfigDictionary();
                var vm = BuildStatusViewModel(state, true, true, cred, config, "", root);
                return vm != null && !String.IsNullOrEmpty(vm.AutoConnectActionKind) ? vm.AutoConnectActionKind : "StartWorker";
            }
            catch
            {
                return "StartWorker";
            }
        }

        internal static WinForms.ContextMenuStrip BuildTrayMenu()
        {
            var menu = new WinForms.ContextMenuStrip();
            menu.ShowImageMargin = false;
            menu.ShowCheckMargin = false;
            menu.DropShadowEnabled = true;
            menu.Padding = new WinForms.Padding(3, 5, 3, 5);
            menu.Font = new System.Drawing.Font("Microsoft YaHei UI", 9.5f, System.Drawing.FontStyle.Regular);
            menu.Renderer = new FluentTrayMenuRenderer();

            Func<string, bool, string, EventHandler, WinForms.ToolStripMenuItem> makeItem = (text, bold, tag, onClick) =>
            {
                var mi = new WinForms.ToolStripMenuItem(text, null, onClick);
                mi.Padding = new WinForms.Padding(8, 5, 16, 5);
                mi.Tag = tag;
                if (bold) mi.Font = new System.Drawing.Font("Microsoft YaHei UI", 9.5f, System.Drawing.FontStyle.Bold);
                return mi;
            };

            menu.Items.Add(makeItem("打开主界面", true, null, (s, e) => ShowStatusPage("overview")));

            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add(makeItem("检测校园网", false, null, (s, e) => SendCommandWithFeedback("Detect")));
            menu.Items.Add(makeItem("登录校园网", false, null, (s, e) => SendCommandWithFeedback("Authenticate")));
            menu.Items.Add(makeItem("重试校园 Wi-Fi", false, null, (s, e) => SendCommandWithFeedback("ReconnectWifi")));

            menu.Items.Add(new WinForms.ToolStripSeparator());
            string autoActionKind = ResolveCurrentAutoConnectActionKind();
            WinForms.ToolStripMenuItem autoToggleItem = null;
            Action syncAutoItem = () =>
            {
                autoActionKind = ResolveCurrentAutoConnectActionKind();
                if (autoToggleItem == null) return;
                if (autoActionKind == "Pause") autoToggleItem.Text = "暂停自动连接";
                else if (autoActionKind == "Resume") autoToggleItem.Text = "继续自动连接";
                else autoToggleItem.Text = "启动自动连接";
            };
            autoToggleItem = makeItem("暂停自动连接", false, null, (s, e) =>
            {
                if (autoActionKind == "Pause") SendCommandWithFeedback("Pause");
                else if (autoActionKind == "Resume") SendCommandWithFeedback("Resume");
                else { StartWorkerInteractive(); Refresh(); }
            });
            syncAutoItem();
            menu.Items.Add(autoToggleItem);

            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add(makeItem("账号管理", false, null, (s, e) => ShowStatusPage("accounts")));
            menu.Items.Add(makeItem("连接记录", false, null, (s, e) => ShowStatusPage("activity")));
            menu.Items.Add(makeItem("检测频率", false, null, (s, e) => ShowStatusPage("intervals")));
            menu.Items.Add(makeItem("应用设置", false, null, (s, e) => ShowStatusPage("settings")));
            menu.Items.Add(makeItem("检查更新", false, null, (s, e) => ShowStatusPage("updates")));

            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add(makeItem("退出", false, "danger", (s, e) => RequestExitApplication(true)));

            menu.HandleCreated += (s, e) =>
            {
                ThemeSystem.ApplyDwmAttributesToHandle(menu.Handle, ThemeSystem.IsDark, true);
            };
            menu.Opening += (s, e) =>
            {
                syncAutoItem();
                if (menu.IsHandleCreated)
                    ThemeSystem.ApplyDwmAttributesToHandle(menu.Handle, ThemeSystem.IsDark, true);
                menu.Invalidate(true);
            };

            return menu;
        }

        internal static void RequestExitApplication(bool stopWorker)
        {
            if (stopWorker) RequestStopWorker(true);
            exitRequested = true;
            if (Application.Current != null) Application.Current.Shutdown();
        }

        internal static void ApplyConfiguredTheme(Dictionary<string, object> config)
        {
            ThemePreference pref = ThemePreference.System;
            try
            {
                if (config != null && config.ContainsKey("app"))
                {
                    var app = config["app"] as Dictionary<string, object>;
                    if (app != null && app.ContainsKey("themeMode") && app["themeMode"] != null)
                        pref = ThemeSystem.ParsePreference(Convert.ToString(app["themeMode"], CultureInfo.InvariantCulture));
                }
            }
            catch { }
            ThemeSystem.SetPreference(pref);
        }

        internal static void PersistThemePreferenceQuietly(ThemePreference pref)
        {
            if (String.IsNullOrWhiteSpace(root)) return;
            Mutex saveMutex = null;
            bool locked = false;
            try
            {
                saveMutex = new Mutex(false, BuildRootScopedMutexName("ConfigSave", root));
                try { locked = saveMutex.WaitOne(2000); }
                catch (AbandonedMutexException) { locked = true; }
                if (!locked) return;

                bool existed;
                Dictionary<string, object> latest;
                string loadErr;
                if (!SettingsWindow.TryLoadExistingConfig(root, out existed, out latest, out loadErr)) return;
                if (!existed) return; // Don't manufacture a partial config.json if none exists
                var app = SettingsWindow.EnsureSection(latest, "app");
                app["themeMode"] = ThemeSystem.FormatPreferenceKey(pref);
                latest["schemaVersion"] = 1;
                latest["app"] = app;
                SettingsWindow.WriteValidatedConfigAtomic(root, latest);
            }
            catch { }
            finally
            {
                if (locked && saveMutex != null) { try { saveMutex.ReleaseMutex(); } catch { } }
                if (saveMutex != null) saveMutex.Dispose();
            }
        }

        internal static void NotifyMainWindowUpdateAvailable(ReleaseInfo release)
        {
            if (statusWindow != null && !statusWindow.IsPermanentlyClosed)
            {
                try { statusWindow.NotifyUpdateDiscovered(release); }
                catch { }
            }
        }

        private static void Run(bool showOnStartup, EventWaitHandle showEvent, EventWaitHandle ackEvent, EventWaitHandle exitEvent, bool forceStartWorker = false, bool noAutoStartWorker = false)
        {
            exitRequested = false;
            workerAutoRestartSuppressed = noAutoStartWorker;
            Interlocked.Exchange(ref externalShowPending, 0);
            Interlocked.Exchange(ref diagShowCount, 0);
            Interlocked.Exchange(ref diagExternalWakeCount, 0);
            currentShowOnStartup = showOnStartup;
            diagOutputPath = Environment.GetEnvironmentVariable("CAMPUS_TRAY_DIAG_PATH");
            diagTestCmdPath = Environment.GetEnvironmentVariable("CAMPUS_TRAY_TEST_CMD_PATH");
            try { System.Threading.Tasks.Task.Run(() => ReleasePackage.CleanupStaleStageDirectories()); } catch { }

            ManualResetEvent stopListenEvent = new ManualResetEvent(false);
            Thread listenerThread = null;

            SystemEvents.PowerModeChanged += OnPowerModeChanged;
            ApplyConfiguredTheme(TryReadConfigDictionary());
            statusWindow = new StatusWindow(root);
            var menu = BuildTrayMenu();
            var appIcon = System.Drawing.Icon.ExtractAssociatedIcon(WinForms.Application.ExecutablePath);
            tray = new WinForms.NotifyIcon { Icon = appIcon, Text = "校园网助手", Visible = true, ContextMenuStrip = menu };
            tray.MouseClick += OnTrayMouseClick;
            tray.MouseDoubleClick += OnTrayMouseDoubleClick;
            updates = new ReleaseUpdates(root, ReleaseUpdates.Fetch);
            statusWindow.AttachUpdatesService(updates, latestDiscoveredRelease);
            tray.BalloonTipClicked += OnUpdateClick;
            int initialRefreshSec = GetConfiguredUiRefreshSeconds();
            refreshTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(initialRefreshSec) };
            refreshTimer.Tick += (s, e) =>
            {
                if (!IsUserInteractionActive) Refresh();
            };
            refreshTimer.Start();
            if (!String.IsNullOrWhiteSpace(diagTestCmdPath))
            {
                testCmdTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(40) };
                testCmdTimer.Tick += (s, e) => PollTestControlCommand();
                testCmdTimer.Start();
            }
            try
            {
                if (noAutoStartWorker)
                {
                    // Keep background Worker stopped when restoring a pre-upgrade stopped state.
                }
                else if (forceStartWorker)
                {
                    StartWorkerIfNotRunning();
                }
                else if (File.Exists(configPath))
                {
                    var config = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                    var app = config.ContainsKey("app") ? config["app"] as Dictionary<string, object> : null;
                    if (app != null && app.ContainsKey("startWorkerOnLaunch") && Convert.ToBoolean(app["startWorkerOnLaunch"]))
                        StartWorkerIfNotRunning();
                }
            }
            catch { }
            Refresh();

            Dispatcher uiDispatcher = Dispatcher.CurrentDispatcher;
            if (showOnStartup)
            {
                if (showEvent != null)
                {
                    try
                    {
                        if (showEvent.WaitOne(0) && ackEvent != null) ackEvent.Set();
                    }
                    catch { }
                }
                ShowStatusCore(false);
                uiDispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(() =>
                {
                    if (!exitRequested && statusWindow != null && !statusWindow.IsPermanentlyClosed && statusWindow.IsVisible)
                    {
                        BringWindowToFront(statusWindow);
                        WriteRuntimeDiagnosticSnapshot();
                    }
                }));
            }
            else
            {
                WriteRuntimeDiagnosticSnapshot();
            }

            if (showEvent != null)
            {
                listenerThread = new Thread(() =>
                {
                    WaitHandle[] waitHandles = exitEvent != null
                        ? new WaitHandle[] { stopListenEvent, showEvent, exitEvent }
                        : new WaitHandle[] { stopListenEvent, showEvent };
                    while (!exitRequested)
                    {
                        int idx;
                        try { idx = WaitHandle.WaitAny(waitHandles); }
                        catch { break; }
                        if (idx == 0 || idx == WaitHandle.WaitTimeout || exitRequested) break;
                        if (idx == 2)
                        {
                            exitRequested = true;
                            uiDispatcher.BeginInvoke(DispatcherPriority.Send, new Action(() =>
                            {
                                exitRequested = true;
                                WriteRuntimeDiagnosticSnapshot();
                                if (Application.Current != null) Application.Current.Shutdown(0);
                            }));
                            break;
                        }
                        if (idx == 1)
                        {
                            RequestExternalShow(uiDispatcher, ackEvent);
                        }
                    }
                });
                listenerThread.IsBackground = true;
                listenerThread.Name = "CampusTrayActivationListener";
                listenerThread.Start();
            }

            if (exitEvent != null)
            {
                try
                {
                    if (exitEvent.WaitOne(0))
                    {
                        exitRequested = true;
                        WriteRuntimeDiagnosticSnapshot();
                    }
                }
                catch { }
            }

            try
            {
                if (!exitRequested)
                {
                    Application.Current.Run();
                }
            }
            finally
            {
                exitRequested = true;
                if (testCmdTimer != null) { testCmdTimer.Stop(); testCmdTimer = null; }
                try { stopListenEvent.Set(); } catch { }
                if (listenerThread != null && listenerThread.IsAlive)
                {
                    try { listenerThread.Join(1000); } catch { }
                }
                stopListenEvent.Dispose();
                SystemEvents.PowerModeChanged -= OnPowerModeChanged;
                if (refreshTimer != null) refreshTimer.Stop();
                if (tray != null)
                {
                    tray.BalloonTipClicked -= OnUpdateClick;
                    tray.MouseClick -= OnTrayMouseClick;
                    tray.MouseDoubleClick -= OnTrayMouseDoubleClick;
                    tray.Visible = false;
                    tray.Dispose();
                }
                if (menu != null) menu.Dispose();
                if (appIcon != null) appIcon.Dispose();
                if (trayFlyout != null) { try { trayFlyout.Close(); } catch { } trayFlyout = null; }
                if (activityWindow != null) activityWindow.Close();
                if (statusWindow != null) statusWindow.Close();
                ThemeSystem.Shutdown();
            }
        }

        private static void RequestExternalShow(Dispatcher uiDispatcher, EventWaitHandle ackEvent)
        {
            if (uiDispatcher == null || exitRequested) return;
            if (Interlocked.Exchange(ref externalShowPending, 1) == 0)
            {
                uiDispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(() =>
                {
                    Interlocked.Exchange(ref externalShowPending, 0);
                    if (!exitRequested)
                    {
                        ShowStatusCore(true);
                    }
                    if (ackEvent != null)
                    {
                        try { ackEvent.Set(); } catch { }
                    }
                }));
            }
            else if (ackEvent != null)
            {
                try { ackEvent.Set(); } catch { }
            }
        }

        private static void PollTestControlCommand()
        {
            if (String.IsNullOrWhiteSpace(diagTestCmdPath) || !File.Exists(diagTestCmdPath)) return;
            string cmd;
            try
            {
                cmd = ReadTextShared(diagTestCmdPath).Trim();
                File.Delete(diagTestCmdPath);
            }
            catch { return; }
            if (String.IsNullOrEmpty(cmd)) return;

            if (String.Equals(cmd, "Minimize", StringComparison.OrdinalIgnoreCase))
            {
                if (statusWindow != null && !statusWindow.IsPermanentlyClosed)
                {
                    if (!statusWindow.IsVisible) statusWindow.Show();
                    statusWindow.WindowState = WindowState.Minimized;
                }
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "CloseWindow", StringComparison.OrdinalIgnoreCase))
            {
                if (statusWindow != null && !statusWindow.IsPermanentlyClosed)
                    statusWindow.Close();
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "TrayLeftClick", StringComparison.OrdinalIgnoreCase))
            {
                OnTrayMouseClick(null, new WinForms.MouseEventArgs(WinForms.MouseButtons.Left, 1, 0, 0, 0));
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "TrayDoubleClick", StringComparison.OrdinalIgnoreCase))
            {
                OnTrayMouseDoubleClick(null, new WinForms.MouseEventArgs(WinForms.MouseButtons.Left, 2, 0, 0, 0));
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "FlyoutOpenMain", StringComparison.OrdinalIgnoreCase))
            {
                if (trayFlyout != null) trayFlyout.HideFlyout();
                ShowStatusPage("overview");
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "TrayRightClick", StringComparison.OrdinalIgnoreCase))
            {
                OnTrayMouseClick(null, new WinForms.MouseEventArgs(WinForms.MouseButtons.Right, 1, 0, 0, 0));
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "Snapshot", StringComparison.OrdinalIgnoreCase))
            {
                WriteRuntimeDiagnosticSnapshot();
            }
            else if (String.Equals(cmd, "Shutdown", StringComparison.OrdinalIgnoreCase))
            {
                exitRequested = true;
                WriteRuntimeDiagnosticSnapshot();
                if (Application.Current != null) Application.Current.Shutdown(0);
            }
        }

        internal static void WriteRuntimeDiagnosticSnapshot()
        {
            if (String.IsNullOrWhiteSpace(diagOutputPath)) return;
            try
            {
                StatusWindow win = statusWindow;
                bool exists = win != null && !win.IsPermanentlyClosed;
                IntPtr hwnd = exists ? new WindowInteropHelper(win).Handle : IntPtr.Zero;
                bool isFg = hwnd != IntPtr.Zero && GetForegroundWindow() == hwnd;
                var snapshot = new Dictionary<string, object>
                {
                    { "pid", Process.GetCurrentProcess().Id },
                    { "root", root },
                    { "ready", !exitRequested },
                    { "exiting", exitRequested },
                    { "showOnStartup", currentShowOnStartup },
                    { "windowExists", exists },
                    { "windowInstanceId", exists ? win.InstanceId : "" },
                    { "windowVisible", exists && win.IsVisible },
                    { "flyoutExists", trayFlyout != null },
                    { "flyoutVisible", trayFlyout != null && trayFlyout.IsVisible },
                    { "win32Visible", hwnd != IntPtr.Zero && IsWindowVisible(hwnd) },
                    { "windowState", exists ? win.WindowState.ToString() : "Closed" },
                    { "hwnd", hwnd.ToInt64() },
                    { "isIconic", hwnd != IntPtr.Zero && IsIconic(hwnd) },
                    { "isForeground", isFg },
                    { "isActive", exists && win.IsActive },
                    { "showCount", Interlocked.CompareExchange(ref diagShowCount, 0, 0) },
                    { "externalWakeCount", Interlocked.CompareExchange(ref diagExternalWakeCount, 0, 0) },
                    { "updatedUtc", DateTime.UtcNow.ToString("o") }
                };
                string json = new JavaScriptSerializer().Serialize(snapshot);
                lock (diagWriteLock)
                {
                    string dir = Path.GetDirectoryName(diagOutputPath);
                    if (!String.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
                    string tmp = diagOutputPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
                    File.WriteAllText(tmp, json, new UTF8Encoding(false));
                    if (File.Exists(diagOutputPath))
                    {
                        try { File.Replace(tmp, diagOutputPath, null, true); }
                        catch
                        {
                            File.Copy(tmp, diagOutputPath, true);
                            try { File.Delete(tmp); } catch { }
                        }
                    }
                    else
                    {
                        File.Move(tmp, diagOutputPath);
                    }
                }
            }
            catch { }
        }

        private static void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Resume) localLastWakeUtc = DateTime.UtcNow;
        }

        internal static void OnStatusClosed(StatusWindow window) { if (ReferenceEquals(statusWindow, window)) statusWindow = null; }

        private static void OnTrayMouseClick(object sender, WinForms.MouseEventArgs e)
        {
            if (e.Button == WinForms.MouseButtons.Left) ToggleTrayFlyout();
        }

        private static void OnTrayMouseDoubleClick(object sender, WinForms.MouseEventArgs e)
        {
            if (e.Button == WinForms.MouseButtons.Left)
            {
                if (trayFlyout != null) trayFlyout.HideFlyout();
                ShowStatus();
            }
        }

        internal static void ToggleTrayFlyout()
        {
            if (trayFlyout == null)
                trayFlyout = new TrayFlyoutWindow(root);

            if (trayFlyout.IsVisible)
            {
                trayFlyout.HideFlyout();
                return;
            }
            if ((DateTime.UtcNow - trayFlyout.LastHiddenUtc).TotalMilliseconds < 220)
                return;

            RefreshFlyoutData(trayFlyout);
            trayFlyout.ShowNearTray();
        }

        private static void RefreshFlyoutData(TrayFlyoutWindow flyout)
        {
            if (flyout == null) return;
            try
            {
                var cred = ReadSavedCredentialSummary(root);
                var config = TryReadConfigDictionary();
                if (!File.Exists(statePath))
                {
                    flyout.ApplyStatus(BuildStatusViewModel(null, false, true, cred, config, "", root), config);
                    return;
                }
                var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                var vm = BuildStatusViewModel(state, true, true, cred, config, "", root);
                flyout.ApplyStatus(vm, config);
            }
            catch { }
        }

        internal static void BringWindowToFront(Window window)
        {
            if (window == null) return;
            if (!window.IsVisible) window.Show();
            if (window.WindowState == WindowState.Minimized)
                window.WindowState = WindowState.Normal;
            IntPtr hwnd = new WindowInteropHelper(window).Handle;
            if (hwnd != IntPtr.Zero)
            {
                if (IsIconic(hwnd))
                {
                    try { ShowWindow(hwnd, SwRestore); } catch { }
                }
                else if (!IsWindowVisible(hwnd))
                {
                    // Guard against WPF's first-window STARTUPINFO.wShowWindow=SW_HIDE inheritance
                    // when launched via ShellExecute/.lnk from a hidden parent host.
                    try { ShowWindow(hwnd, SwShowNormal); } catch { }
                }
            }
            if (hwnd != IntPtr.Zero)
            {
                try { SetForegroundWindow(hwnd); } catch { }
            }
            bool wasTopmost = window.Topmost;
            if (!wasTopmost)
            {
                window.Topmost = true;
                window.Topmost = false;
            }
            if (hwnd != IntPtr.Zero)
            {
                try { SetForegroundWindow(hwnd); } catch { }
            }
            window.Activate();
            window.Focus();
        }

        internal static void ShowStatus()
        {
            ShowStatusCore(false);
        }

        internal static void ShowStatusPage(string pageKey, ReleaseInfo preloadedRelease = null)
        {
            if (trayFlyout != null) trayFlyout.HideFlyout();
            ShowStatusCore(false);
            if (statusWindow != null && !statusWindow.IsPermanentlyClosed)
            {
                if (updates != null) statusWindow.AttachUpdatesService(updates, preloadedRelease ?? latestDiscoveredRelease);
                statusWindow.NavigateTo(pageKey);
            }
        }

        private static void ShowStatusCore(bool fromExternalWake)
        {
            Interlocked.Increment(ref diagShowCount);
            if (fromExternalWake) Interlocked.Increment(ref diagExternalWakeCount);

            if (statusWindow == null || statusWindow.IsPermanentlyClosed)
            {
                statusWindow = new StatusWindow(root);
                if (updates != null) statusWindow.AttachUpdatesService(updates, latestDiscoveredRelease);
            }
            RefreshStatus(statusWindow);
            BringWindowToFront(statusWindow);

            if (Application.Current != null)
            {
                foreach (Window win in Application.Current.Windows)
                {
                    if (win != null && !ReferenceEquals(win, statusWindow) && win.IsVisible && ReferenceEquals(win.Owner, statusWindow))
                    {
                        BringWindowToFront(win);
                    }
                }
            }
            WriteRuntimeDiagnosticSnapshot();
        }

        internal static void ShowActivity()
        {
            if (activityWindow == null)
            {
                activityWindow = new ActivityWindow(root);
                activityWindow.Closed += (s, e) => activityWindow = null;
            }
            activityWindow.Show();
            if (activityWindow.WindowState == WindowState.Minimized) activityWindow.WindowState = WindowState.Normal;
            activityWindow.Activate();
        }

        internal static bool OpenIntervalsDialog(Window owner = null)
        {
            EnterUserInteraction();
            try
            {
                var win = new IntervalsWindow(root);
                if (owner != null && owner.IsVisible) win.Owner = owner;
                bool? res = win.ShowDialog();
                return res == true;
            }
            finally
            {
                LeaveUserInteraction();
                ApplyUiRefreshInterval(TryReadConfigDictionary());
                Refresh();
            }
        }

        internal static void OpenSettingsDialog(Window owner = null)
        {
            EnterUserInteraction();
            try
            {
                var win = new SettingsWindow(root);
                if (owner != null && owner.IsVisible) win.Owner = owner;
                win.ShowDialog();
            }
            finally
            {
                LeaveUserInteraction();
                ApplyUiRefreshInterval(TryReadConfigDictionary());
                Refresh();
            }
        }

        internal static void OpenCredentialDialog(Window owner = null)
        {
            EnterUserInteraction();
            try
            {
                var win = new CredentialWindow(root);
                if (owner != null && owner.IsVisible) win.Owner = owner;
                win.ShowDialog();
            }
            finally
            {
                LeaveUserInteraction();
                InvalidateCredentialSummaryCache();
                Refresh();
            }
        }

        internal static void Refresh()
        {
            if (statusWindow != null) RefreshStatus(statusWindow);
            else
            {
                MonitorWorkerBackground();
                if (trayFlyout != null && trayFlyout.IsVisible) RefreshFlyoutData(trayFlyout);
            }
        }

        internal static int GetConfiguredUiRefreshSeconds(Dictionary<string, object> config = null)
        {
            try
            {
                var cfg = config ?? TryReadConfigDictionary();
                if (cfg != null && cfg.ContainsKey("app"))
                {
                    var app = cfg["app"] as Dictionary<string, object>;
                    if (app != null && app.ContainsKey("uiRefreshIntervalSeconds") && app["uiRefreshIntervalSeconds"] != null)
                    {
                        int val = Convert.ToInt32(app["uiRefreshIntervalSeconds"], CultureInfo.InvariantCulture);
                        if (val >= 2 && val <= 60) return val;
                    }
                }
            }
            catch { }
            return 5;
        }

        internal static void ApplyUiRefreshInterval(Dictionary<string, object> config)
        {
            int seconds = GetConfiguredUiRefreshSeconds(config);
            TimeSpan next = TimeSpan.FromSeconds(seconds);
            if (refreshTimer != null && refreshTimer.Interval != next) refreshTimer.Interval = next;
            if (activityWindow != null) activityWindow.UpdateRefreshIntervalSeconds(seconds);
            if (statusWindow != null && !statusWindow.IsPermanentlyClosed) statusWindow.UpdateRefreshIntervalSeconds(seconds);
        }

        private static void MonitorWorkerBackground()
        {
            try
            {
                var config = TryReadConfigDictionary();
                ApplyUiRefreshInterval(config);
                if (!File.Exists(statePath))
                {
                    var credMissing = ReadSavedCredentialSummary(root);
                    var vmMissing = BuildStatusViewModel(null, false, true, credMissing, config, "", root);
                    UpdateTrayTooltip(vmMissing.TrayTooltipText);
                    if (trayFlyout != null && trayFlyout.IsVisible) trayFlyout.ApplyStatus(vmMissing, config);
                    return;
                }
                var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                var cred = ReadSavedCredentialSummary(root);
                string note = MonitorWorker(state, config);
                var vm = BuildStatusViewModel(state, true, true, cred, config, note, root);
                UpdateTrayTooltip(vm.TrayTooltipText);
                if (trayFlyout != null && trayFlyout.IsVisible) trayFlyout.ApplyStatus(vm, config);
                NotifyAuthIfNeeded(state);
                NotifyMonitorIfNeeded(note);
                NotifyWlanAlertIfNeeded(state);
                ConsiderUpdates(state, config);
            }
            catch { }
        }

        private static void UpdateTrayTooltip(string text)
        {
            if (tray == null || String.IsNullOrEmpty(text)) return;
            try
            {
                tray.Text = text.Length <= 63 ? text : text.Substring(0, 62) + "…";
            }
            catch { }
        }

        private static Dictionary<string, object> TryReadConfigDictionary()
        {
            try
            {
                if (!File.Exists(configPath)) return null;
                return new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
            }
            catch { return null; }
        }

        private static string GetString(Dictionary<string, object> dict, string key)
        {
            object val;
            return (dict != null && dict.TryGetValue(key, out val) && val != null) ? Convert.ToString(val) : "";
        }

        private static bool GetBool(Dictionary<string, object> dict, string key, bool fallback = false)
        {
            object val;
            if (dict != null && dict.TryGetValue(key, out val) && val != null)
            {
                try { return Convert.ToBoolean(val); }
                catch { return fallback; }
            }
            return fallback;
        }

        private static int GetInt(Dictionary<string, object> dict, string key)
        {
            object val;
            if (dict != null && dict.TryGetValue(key, out val) && val != null)
            {
                try { return Convert.ToInt32(val); }
                catch { return 0; }
            }
            return 0;
        }

        private static string FormatTimeForDisplay(string utcText)
        {
            DateTime dt = ParseUtcOrMin(utcText);
            if (dt == DateTime.MinValue) return "";
            return dt.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture);
        }

        internal static string FormatLocalDateTimeFriendly(string utcText, string emptyText)
        {
            DateTime dt = ParseUtcOrMin(utcText);
            if (dt == DateTime.MinValue) return emptyText;
            DateTime local = dt.ToLocalTime();
            if (local.Date == DateTime.Now.Date)
                return "今天 " + local.ToString("HH:mm:ss", CultureInfo.InvariantCulture);
            return local.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
        }

        private static string FormatLocalDateTimeFull(string utcText, string emptyText)
        {
            DateTime dt = ParseUtcOrMin(utcText);
            if (dt == DateTime.MinValue) return emptyText;
            return dt.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
        }

        private static string FormatWlanReasonLabel(string reason)
        {
            switch (reason)
            {
                case "SoftwareRadioOff": return "Windows Wi-Fi 开关已关闭";
                case "SoftwareRadioOffAutoEnableDelay": return "Windows Wi-Fi 开关已关闭（等待按设定延时自动开启）";
                case "SoftwareRadioOffManualCooldown": return "Windows Wi-Fi 开关已关闭（冷却等待中）";
                case "HardwareRadioOff": return "硬件无线开关已关闭（软件无法开启）";
                case "AirplaneModeOn": return "Windows 飞行模式已开启";
                case "NoWirelessInterface": return "未检测到可用无线网卡";
                case "WlanServiceUnavailable": return "Windows 无线网络服务不可用";
                case "AccessDenied": return "访问无线网络接口权限失败";
                case "SystemRejected": return "开启请求被系统拒绝";
                case "RadioEnableRequested": return "已提交开启 Wi-Fi 请求";
                case "WaitingRadioOn": return "等待系统确认 Wi-Fi 已开启";
                case "RadioEnableTimeout": return "开启 Wi-Fi 超时未确认";
                case "RadioEnableFailed": return "自动开启 Wi-Fi 失败";
                case "RadioOnWaitingConnectCooldown": return "Wi-Fi 已开启，等待连接";
                case "RadioEnabledAndConnectRequested": return "Wi-Fi 已开启并已提交连接请求，等待网络就绪";
                case "ProfileNotFound": return "未找到已保存的目标校园 Wi-Fi 配置";
                case "InvalidState": return "无线网卡当前状态暂不可连接";
                case "ConnectFailed":
                case "WlanReconnectFailed": return "连接请求未成功";
                case "PhysicalWiredActive": return "当前正在使用有线宽带";
                case "PppoeBroadbandActive": return "当前正在使用 Windows 宽带拨号";
                case "RasQueryUnknown": return "宽带状态暂不可知，已保守跳过";
                case "OtherNetworkActive":
                case "OtherWirelessActive": return "已有其他有效网络连接，不抢占";
                case "WlanDisabled": return "未开启自动重连校园 Wi-Fi";
                case "NoTargetProfile": return "未选择目标校园 Wi-Fi";
                case "WorkerPaused": return "自动连接已暂停或停止";
                case "ConfigUnreliable": return "配置文件异常或无法读取";
                case "WlanRequestAcceptedWaitingIp": return "已提交连接请求，等待获取网络地址";
                case "NetworkRecovered": return "网络已恢复，空闲";
                case "TargetProfileChanged": return "目标校园 Wi-Fi 已更新";
                default: return String.IsNullOrEmpty(reason) ? "无" : "暂无法连接";
            }
        }

        internal static string FormatWlanStatusLine(Dictionary<string, object> state)
        {
            string wlanStatus = GetString(state, "wlanStatus");
            string wlanReason = GetString(state, "wlanReason");
            string radio = GetString(state, "wlanRadioState");
            string nextUtc = GetString(state, "wlanNextAttemptUtc");
            string nextRadioUtc = GetString(state, "wlanRadioEnableNextAttemptUtc");
            int failures = GetInt(state, "wlanFailures");
            int radioFailures = GetInt(state, "wlanRadioEnableFailures");
            string nextDisplay = !String.IsNullOrEmpty(nextUtc) ? FormatTimeForDisplay(nextUtc) : "";
            string nextRadioDisplay = !String.IsNullOrEmpty(nextRadioUtc) ? FormatTimeForDisplay(nextRadioUtc) : nextDisplay;

            string summary;
            switch (wlanStatus)
            {
                case "EnablingRadio":
                    summary = wlanReason == "WaitingRadioOn"
                        ? "正在开启 Wi-Fi（等待系统确认就绪）"
                        : "正在开启 Wi-Fi（已向系统提交请求，等待确认）";
                    break;
                case "RadioOnWaitingConnect":
                    summary = "Wi-Fi 已开启，等待连接目标校园网络";
                    if (!String.IsNullOrEmpty(nextDisplay)) summary += "（下次连接尝试 " + nextDisplay + "）";
                    break;
                case "RequestAccepted":
                    summary = wlanReason == "RadioEnabledAndConnectRequested"
                        ? "Wi-Fi 已开启并已提交连接请求，等待网络就绪"
                        : "已提交 Wi-Fi 连接请求，等待获取网络地址";
                    if (!String.IsNullOrEmpty(nextDisplay)) summary += "（若未就绪，下次自动尝试 " + nextDisplay + "）";
                    break;
                case "SkippedBroadband":
                    if (wlanReason == "PppoeBroadbandActive")
                        summary = "暂缓（正在使用宽带：Windows 宽带拨号已连接）";
                    else if (wlanReason == "PhysicalWiredActive")
                        summary = "暂缓（正在使用宽带：有线网络已连接）";
                    else
                        summary = "暂缓（正在使用宽带）";
                    break;
                case "RadioEnableFailed":
                    if (wlanReason == "AccessDenied")
                        summary = "自动开启 Wi-Fi 权限失败（受当前会话或系统策略限制）";
                    else if (wlanReason == "SystemRejected")
                        summary = "自动开启 Wi-Fi 被系统拒绝（受驱动或系统策略限制）";
                    else if (wlanReason == "RadioEnableTimeout")
                        summary = "自动开启 Wi-Fi 超时未确认就绪";
                    else
                        summary = "自动开启 Wi-Fi 失败：" + FormatWlanReasonLabel(wlanReason);
                    if (radioFailures > 0) summary += "（连续失败 " + radioFailures + " 次）";
                    if (!String.IsNullOrEmpty(nextRadioDisplay)) summary += "，预计下次尝试 " + nextRadioDisplay;
                    break;
                case "RadioOff":
                    if (wlanReason == "AirplaneModeOn")
                        summary = "飞行模式已开启（不自动关闭飞行模式，已跳过）";
                    else if (wlanReason == "HardwareRadioOff")
                        summary = "硬件无线开关已关闭（软件不可控，已跳过）";
                    else if (wlanReason == "SoftwareRadioOffAutoEnableDelay")
                    {
                        summary = "Windows Wi-Fi 开关已关闭（按设置延时等待自动开启）";
                        if (!String.IsNullOrEmpty(nextRadioDisplay)) summary += "，预计开启时间 " + nextRadioDisplay;
                    }
                    else if (wlanReason == "SoftwareRadioOffManualCooldown")
                    {
                        summary = "Windows Wi-Fi 开关已关闭（冷却等待中，避免反复触发）";
                        if (!String.IsNullOrEmpty(nextRadioDisplay)) summary += "，下次检查 " + nextRadioDisplay;
                    }
                    else
                        summary = "Windows Wi-Fi 开关已关闭（已跳过连接）";
                    break;
                case "Unavailable":
                    summary = FormatWlanReasonLabel(wlanReason);
                    break;
                case "ProfileNotFound":
                    summary = "未找到已保存的目标校园 Wi-Fi 配置";
                    if (failures > 0) summary += "（连续失败 " + failures + " 次）";
                    else if (radioFailures > 0) summary += "（未开启 Wi-Fi，连续失败 " + radioFailures + " 次）";
                    if (!String.IsNullOrEmpty(nextDisplay)) summary += "，下次自动尝试 " + nextDisplay;
                    break;
                case "Failed":
                case "Cooldown":
                    summary = (wlanStatus == "Cooldown" ? "冷却等待中：" : "最近连接未成功：") + FormatWlanReasonLabel(wlanReason);
                    if (failures > 0) summary += "（连续失败 " + failures + " 次）";
                    if (!String.IsNullOrEmpty(nextDisplay)) summary += "，预计下次自动尝试 " + nextDisplay;
                    break;
                case "Disabled":
                    summary = "未启用自动重连（由 Windows 自行管理）";
                    break;
                case "NoTargetProfile":
                    summary = "未选择目标校园 Wi-Fi";
                    break;
                case "SkippedPaused":
                    summary = "自动连接已暂停，暂不自动重连 Wi-Fi";
                    break;
                case "SkippedOtherNetwork":
                    summary = wlanReason == "RasQueryUnknown"
                        ? "暂缓（宽带状态未知，已保守跳过）"
                        : "已有其他有效物理连接，不抢占";
                    break;
                default:
                    if (wlanReason == "NetworkRecovered")
                    {
                        if (radio == "SoftwareOff") summary = "空闲（网络已恢复；Windows Wi-Fi 开关已关闭）";
                        else if (radio == "HardwareOff") summary = "空闲（网络已恢复；硬件无线开关已关闭）";
                        else summary = "空闲（网络已恢复）";
                    }
                    else if (wlanReason == "TargetProfileChanged") summary = "空闲（目标 Wi-Fi 已更新）";
                    else if (radio == "SoftwareOff") summary = "空闲（Windows Wi-Fi 开关已关闭）";
                    else if (radio == "HardwareOff") summary = "空闲（飞行模式或硬件开关已关闭）";
                    else summary = "空闲";
                    break;
            }
            if (radio == "Unknown" && (wlanStatus == "Failed" || wlanStatus == "Cooldown" || wlanStatus == "RequestAccepted"))
                summary += "（无线状态未知）";
            return summary;
        }

        private static string FormatStageTechnicalLabel(string stage)
        {
            switch (stage)
            {
                case "Online": return "Online（校园网已在线）";
                case "OnlineExternalFailure": return "OnlineExternalFailure（校园网已在线，公共互联网异常）";
                case "NetworkMismatch": return "NetworkMismatch（网络不匹配或下级路由）";
                case "WaitingForNetwork": return "WaitingForNetwork（等待网络就绪）";
                case "ExternalAvailable": return "ExternalAvailable（公共互联网可上网，跳过校园网登录）";
                case "AuthenticationNeeded": return "AuthenticationNeeded（校园网离线，需要登录）";
                case "Starting": return "Starting（正在初始化检测）";
                case "Unknown": return "Unknown（无法判断）";
                default: return String.IsNullOrEmpty(stage) ? "无" : stage;
            }
        }

        private static DateTime ParseUtcOrMin(string text)
        {
            DateTime dt;
            if (!String.IsNullOrWhiteSpace(text) && DateTime.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out dt))
                return dt.ToUniversalTime();
            return DateTime.MinValue;
        }

        private static int ReadHeartbeatIntervalFromFile(string expectedInstanceId)
        {
            if (String.IsNullOrEmpty(expectedInstanceId) || !File.Exists(heartbeatPath)) return 0;
            try
            {
                var hb = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(heartbeatPath));
                if (GetString(hb, "instanceId") == expectedInstanceId)
                {
                    int sec = GetInt(hb, "heartbeatIntervalSeconds");
                    if (sec >= 5 && sec <= 60) return sec;
                }
            }
            catch { }
            return 0;
        }

        internal static int GetEffectiveHeartbeatSeconds(Dictionary<string, object> state, Dictionary<string, object> config)
        {
            int effective = 0;
            if (config != null && config.ContainsKey("worker"))
            {
                var w = config["worker"] as Dictionary<string, object>;
                if (w != null && w.ContainsKey("heartbeatIntervalSeconds") && w["heartbeatIntervalSeconds"] != null)
                {
                    try
                    {
                        int cfgSec = Convert.ToInt32(w["heartbeatIntervalSeconds"], CultureInfo.InvariantCulture);
                        if (cfgSec >= 5 && cfgSec <= 60) effective = Math.Max(effective, cfgSec);
                    }
                    catch { }
                }
            }
            if (state != null)
            {
                int stateSec = GetInt(state, "heartbeatIntervalSeconds");
                if (stateSec >= 5 && stateSec <= 60) effective = Math.Max(effective, stateSec);
                int fileSec = ReadHeartbeatIntervalFromFile(GetString(state, "instanceId"));
                if (fileSec >= 5 && fileSec <= 60) effective = Math.Max(effective, fileSec);
            }
            return effective > 0 ? effective : 15;
        }

        internal static double GetHeartbeatStaleThresholdSeconds(Dictionary<string, object> state, Dictionary<string, object> config)
        {
            int hbSec = GetEffectiveHeartbeatSeconds(state, config);
            return Math.Max(30.0, (hbSec * 3.0) + 10.0);
        }

        internal static double GetWakeGraceSeconds(Dictionary<string, object> state, Dictionary<string, object> config)
        {
            int hbSec = GetEffectiveHeartbeatSeconds(state, config);
            return Math.Max(30.0, (hbSec * 2.0) + 10.0);
        }

        private static DateTime ReadLatestHeartbeatUtc(Dictionary<string, object> state)
        {
            DateTime hb1 = ParseUtcOrMin(GetString(state, "heartbeatUtc"));
            DateTime hb2 = DateTime.MinValue;
            if (File.Exists(heartbeatPath))
            {
                try
                {
                    var hb = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(heartbeatPath));
                    if (GetString(hb, "instanceId") == GetString(state, "instanceId"))
                        hb2 = ParseUtcOrMin(GetString(hb, "heartbeatUtc"));
                }
                catch { }
            }
            return hb2 > hb1 ? hb2 : hb1;
        }

        internal static StatusViewModel BuildStatusViewModel(
            Dictionary<string, object> state,
            bool stateExists,
            bool stateReadable,
            CredentialSummary cred,
            Dictionary<string, object> config,
            string monitorNote,
            string rootPath)
        {
            var vm = new StatusViewModel
            {
                Tone = StatusTone.Neutral,
                Headline = "后台自动连接未运行",
                BadgeText = "未运行",
                SummaryGuidance = "后台自动连接服务尚未运行。点击下方“启动后台自动连接”即可自动检测并按需登录校园网。",
                HighlightLoginPrimary = false,
                AutoConnectText = "未运行",
                AutoConnectTone = StatusTone.Neutral,
                AutoConnectActionLabel = "启动后台自动连接",
                AutoConnectActionKind = "StartWorker",
                LastCheckLocalText = "尚未检测",
                WifiStatusText = "待后台启动后检测",
                TrayTooltipText = "校园网助手 - 后台自动连接未运行",
                TechnicalDetailsText = "安装目录：" + rootPath,
                WorkerRunning = false,
                RawNetworkStage = "",
                RawDetectionKind = "",
                RawAuthOutcome = "",
                RawWlanStatus = "",
                RawWlanRadioState = "",
                AccessMedium = "Unknown",
                CampusWifiKind = "None",
                HeartbeatLocalText = "无",
                NextCheckLocalText = "无",
                DefaultUserName = "",
                TargetWifiName = "",
                AutoEnableWifi = false,
                CheckAfterResume = true,
                EffectiveHeartbeatSeconds = GetEffectiveHeartbeatSeconds(state, config),
                PresetLabel = "均衡模式",
                PresetDetailText = "校园网 30 秒 · 公共互联网 180 秒",
                SavedAccountCount = 0
            };

            if (config != null && config.ContainsKey("worker"))
            {
                var wCfg = config["worker"] as Dictionary<string, object>;
                if (wCfg != null)
                {
                    vm.TargetWifiName = GetString(wCfg, "targetWifiProfile");
                    vm.AutoEnableWifi = GetBool(wCfg, "autoEnableWifiWhenNoBroadband", false);
                    vm.CheckAfterResume = GetBool(wCfg, "checkAfterResume", true);
                    string presetKey = IntervalsWindow.ResolvePresetFromWorker(wCfg);
                    vm.PresetLabel = IntervalsWindow.FormatPresetLabel(presetKey);
                    int cSec = IntervalsWindow.ReadIntOrDefault(wCfg, "checkIntervalSeconds", 30);
                    int iSec = IntervalsWindow.ReadIntOrDefault(wCfg, "internetCheckSeconds", 180);
                    vm.PresetDetailText = "校园网 " + cSec + " 秒 · 公共互联网 " + iSec + " 秒";
                }
            }

            // Account status (UserName only, NEVER password)
            if (cred == null || cred.Status == CredentialReadStatus.Missing)
            {
                vm.AccountStatusText = "未设置（请点击“账号管理”保存）";
                vm.AccountTone = StatusTone.Warning;
                vm.DefaultUserName = "";
            }
            else if (cred.Status == CredentialReadStatus.Unreadable)
            {
                vm.AccountStatusText = "无法读取（请重新保存账号密码）";
                vm.AccountTone = StatusTone.Danger;
                vm.DefaultUserName = "";
            }
            else
            {
                vm.AccountStatusText = "默认账号：" + cred.UserName;
                vm.AccountTone = StatusTone.Success;
                vm.DefaultUserName = cred.UserName;
                vm.SavedAccountCount = 1;
            }

            if (!stateReadable)
            {
                vm.Tone = StatusTone.Warning;
                vm.Headline = "状态暂时不可读取";
                vm.BadgeText = "读取中";
                vm.SummaryGuidance = "状态文件可能正在更新或已损坏，请稍候片刻后点击“刷新”。";
                vm.TrayTooltipText = "校园网助手 - 状态暂时不可读取";
                vm.TechnicalDetailsText = "状态文件暂时不可读\n安装目录：" + rootPath;
                return vm;
            }

            if (!stateExists || state == null)
            {
                if (cred != null && cred.Status == CredentialReadStatus.Missing)
                    vm.SummaryGuidance = "尚未保存校园网账号，且后台自动连接未运行。建议先点击“账号管理”保存账号密码，再启动后台自动连接。";
                return vm;
            }

            bool running = GetBool(state, "running", false);
            bool paused = GetBool(state, "paused", false);
            bool autoPaused = GetBool(state, "automaticPaused", false);
            bool configReliable = GetBool(state, "configReliable", true);
            string configState = GetString(state, "configState");
            string stage = GetString(state, "networkStage");
            string detKind = GetString(state, "lastDetectionKind");
            string authOutcome = GetString(state, "lastAuthOutcome");
            string lastReason = GetString(state, "lastReason");
            string lastCmdAction = GetString(state, "lastCommandAction");
            string lastCmdOutcome = GetString(state, "lastCommandOutcome");
            string lastCheckUtc = GetString(state, "lastCheckUtc");
            string nextCheckUtc = GetString(state, "nextCheckUtc");
            string nextAllowedUtc = GetString(state, "nextAllowedUtc");
            string instanceId = GetString(state, "instanceId");
            DateTime latestHb = ReadLatestHeartbeatUtc(state);
            string hbLocal = latestHb == DateTime.MinValue ? "无" : latestHb.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);

            bool workerEnabledInConfig = true;
            if (config != null && config.ContainsKey("worker"))
            {
                var w = config["worker"] as Dictionary<string, object>;
                if (w != null && w.ContainsKey("enabled")) workerEnabledInConfig = GetBool(w, "enabled", true);
            }

            vm.LastCheckLocalText = FormatLocalDateTimeFriendly(lastCheckUtc, "尚未检测");
            vm.WifiStatusText = FormatWlanStatusLine(state);
            vm.RawNetworkStage = stage;
            vm.RawDetectionKind = detKind;
            vm.RawAuthOutcome = authOutcome;
            vm.RawWlanStatus = GetString(state, "wlanStatus");
            vm.RawWlanRadioState = GetString(state, "wlanRadioState");
            vm.AccessMedium = GetString(state, "accessMedium");
            if (String.IsNullOrEmpty(vm.AccessMedium)) vm.AccessMedium = "Unknown";
            vm.CampusWifiKind = GetString(state, "campusWifiKind");
            if (String.IsNullOrEmpty(vm.CampusWifiKind)) vm.CampusWifiKind = "None";
            vm.HeartbeatLocalText = hbLocal;
            vm.NextCheckLocalText = FormatLocalDateTimeFull(nextCheckUtc, "无");
            vm.WorkerRunning = running && lastCmdOutcome != "Stopped";

            // Build technical details strictly for the collapsed troubleshooting panel
            var tech = new List<string>();
            tech.Add("网络阶段：" + FormatStageTechnicalLabel(stage));
            if (!String.IsNullOrEmpty(detKind)) tech.Add("最近检测类型：" + detKind);
            tech.Add("最近认证结果：" + (String.IsNullOrEmpty(authOutcome) ? "无" : authOutcome) +
                (String.IsNullOrEmpty(lastReason) ? "" : "（原因：" + lastReason + "）"));
            if (!String.IsNullOrEmpty(lastCmdAction) || !String.IsNullOrEmpty(lastCmdOutcome))
                tech.Add("最近命令：" + (String.IsNullOrEmpty(lastCmdAction) ? "无" : lastCmdAction) + " -> " + (String.IsNullOrEmpty(lastCmdOutcome) ? "无" : lastCmdOutcome));
            tech.Add("服务监控：" + (String.IsNullOrEmpty(monitorNote) ? "正常" : monitorNote));
            tech.Add("最近心跳（本地）：" + hbLocal + "   下次检测：" + FormatLocalDateTimeFull(nextCheckUtc, "无"));
            if (!String.IsNullOrEmpty(nextAllowedUtc))
                tech.Add("下次允许提交（本地）：" + FormatLocalDateTimeFull(nextAllowedUtc, "无"));
            string wlanStatusTech = GetString(state, "wlanStatus");
            string wlanRadioTech = GetString(state, "wlanRadioState");
            string wlanPhaseTech = GetString(state, "wlanAutoEnablePhase");
            if (!String.IsNullOrEmpty(vm.AccessMedium) && vm.AccessMedium != "Unknown")
                tech.Add("接入方式：" + vm.AccessMedium + (vm.CampusWifiKind != "None" ? "   校园 Wi-Fi 分类：" + vm.CampusWifiKind : ""));
            if (!String.IsNullOrEmpty(wlanStatusTech) || !String.IsNullOrEmpty(wlanRadioTech))
                tech.Add("Wi-Fi 状态：" + (String.IsNullOrEmpty(wlanStatusTech) ? "无" : wlanStatusTech) +
                    "   开关：" + (String.IsNullOrEmpty(wlanRadioTech) ? "Unknown" : wlanRadioTech) +
                    (String.IsNullOrEmpty(wlanPhaseTech) ? "" : "   自动开启阶段：" + wlanPhaseTech));
            if (!String.IsNullOrEmpty(instanceId))
                tech.Add("后台实例标识：" + instanceId);
            tech.Add("安装目录：" + rootPath);
            vm.TechnicalDetailsText = String.Join("\n", tech);

            // Check whether background service is stopped or dead (adaptive to configured heartbeat interval)
            bool processAlive = ProcessIdentityMatches(state);
            double staleThreshold = GetHeartbeatStaleThresholdSeconds(state, config);
            bool heartbeatStale = latestHb != DateTime.MinValue && (DateTime.UtcNow - latestHb).TotalSeconds > (staleThreshold + 5.0);

            if (!running || lastCmdOutcome == "Stopped")
            {
                vm.Tone = StatusTone.Neutral;
                vm.Headline = lastCmdOutcome == "Stopped" ? "后台自动连接已停止" : "后台自动连接未运行";
                vm.BadgeText = lastCmdOutcome == "Stopped" ? "已停止" : "未运行";
                vm.SummaryGuidance = "后台自动连接当前未运行，不会自动检测或登录校园网。点击“启动后台自动连接”可恢复运行。";
                vm.AutoConnectText = lastCmdOutcome == "Stopped" ? "已停止" : "未运行";
                vm.AutoConnectTone = StatusTone.Neutral;
                vm.AutoConnectActionLabel = "启动后台自动连接";
                vm.AutoConnectActionKind = "StartWorker";
                vm.TrayTooltipText = "校园网助手 - " + vm.Headline;
                return vm;
            }

            if (!processAlive && heartbeatStale)
            {
                vm.Tone = StatusTone.Warning;
                vm.Headline = "后台自动连接未响应";
                vm.BadgeText = "服务异常";
                vm.SummaryGuidance = String.IsNullOrEmpty(monitorNote)
                    ? "后台自动连接服务似乎已意外退出，请尝试重新启动后台自动连接。"
                    : monitorNote;
                vm.AutoConnectText = "异常退出";
                vm.AutoConnectTone = StatusTone.Danger;
                vm.AutoConnectActionLabel = "启动后台自动连接";
                vm.AutoConnectActionKind = "StartWorker";
                vm.TrayTooltipText = "校园网助手 - 后台自动连接异常";
                return vm;
            }

            // Auto-connect tile state while running
            bool effectivePaused = paused || autoPaused;
            if (effectivePaused)
            {
                bool authRejectedPause = !autoPaused && (authOutcome == "Rejected" || paused);
                vm.AutoConnectText = authRejectedPause ? "已暂停（上次认证未通过）" : "已暂停（手动暂停）";
                vm.AutoConnectTone = StatusTone.Warning;
                vm.AutoConnectActionLabel = "继续自动连接";
                vm.AutoConnectActionKind = "Resume";
            }
            else if (!workerEnabledInConfig)
            {
                vm.AutoConnectText = "仅检测（设置中已关闭自动登录）";
                vm.AutoConnectTone = StatusTone.Info;
                vm.AutoConnectActionLabel = "暂停自动连接";
                vm.AutoConnectActionKind = "Pause";
            }
            else
            {
                vm.AutoConnectText = "运行中";
                vm.AutoConnectTone = StatusTone.Success;
                vm.AutoConnectActionLabel = "暂停自动连接";
                vm.AutoConnectActionKind = "Pause";
            }

            // Primary hero status: strictly truthful — NEVER claim "校园网已登录" without confirmed Online!
            switch (stage)
            {
                case "Online":
                    vm.Tone = StatusTone.Success;
                    vm.Headline = "校园网已登录";
                    vm.BadgeText = "已登录";
                    vm.SummaryGuidance = vm.AccessMedium == "Wired"
                        ? "已通过校园有线网完成网页认证，当前可正常访问公共互联网。"
                        : (vm.CampusWifiKind == "AhuPortal"
                            ? "已连接 ahu.portal 并完成网页认证，当前可正常访问公共互联网。"
                            : "校园网认证已生效，当前网络可正常使用。");
                    vm.TrayTooltipText = "校园网助手 - 校园网已登录";
                    break;

                case "OnlineExternalFailure":
                    vm.Tone = StatusTone.Warning;
                    vm.Headline = "校园网已登录，但无法访问公共互联网";
                    vm.BadgeText = "公共互联网不通";
                    vm.SummaryGuidance = "校园网账号已在线，但公共互联网暂不可用，可能是校园网出口或线路异常。公共互联网检测" + PublicInternetProbeNote + "。系统不会重复提交登录，请稍后点击“检测校园网”复查。";
                    vm.TrayTooltipText = "校园网助手 - 校园网已登录但公共互联网不通";
                    break;

                case "ExternalAvailable":
                    vm.Tone = StatusTone.Success;
                    if (vm.CampusWifiKind == "AhuDot1x")
                    {
                        vm.Headline = "已通过 ahu.dot1x 联网";
                        vm.BadgeText = "802.1X 已认证";
                        vm.SummaryGuidance = "当前已连接 ahu.dot1x 并通过 802.1X 认证直接访问公共互联网，无需再提交网页认证。";
                        vm.TrayTooltipText = "校园网助手 - ahu.dot1x 已联网";
                    }
                    else if (vm.CampusWifiKind == "AhuPortal")
                    {
                        vm.Headline = "已通过 ahu.portal 联网";
                        vm.BadgeText = "已认证";
                        vm.SummaryGuidance = "当前已连接 ahu.portal 且可直接访问公共互联网，当前终端已认证在线，无需再次提交网页登录。网络可用时，助手会停止重试。";
                        vm.TrayTooltipText = "校园网助手 - ahu.portal 已联网";
                    }
                    else if (vm.AccessMedium == "Wired")
                    {
                        vm.Headline = "已通过校园有线网联网";
                        vm.BadgeText = "已认证";
                        vm.SummaryGuidance = "当前通过校园有线网已可直接访问公共互联网，当前终端已认证在线，无需再次提交网页登录。网络可用时，助手会停止重试。";
                        vm.TrayTooltipText = "校园网助手 - 校园有线网已联网";
                    }
                    else
                    {
                        vm.Headline = "当前网络可上网";
                        vm.BadgeText = "暂无需校园网登录";
                        vm.SummaryGuidance = "当前网络可直接访问公共互联网，暂无需校园网登录。公共互联网检测" + PublicInternetProbeNote + "。网络可用时，助手会停止重试。";
                        vm.TrayTooltipText = "校园网助手 - 当前网络可上网";
                    }
                    break;

                case "AuthenticationNeeded":
                    vm.HighlightLoginPrimary = true;
                    if (authOutcome == "Rejected" || (paused && !autoPaused))
                    {
                        vm.Tone = StatusTone.Danger;
                        vm.Headline = "自动登录已暂停";
                        vm.BadgeText = "认证未通过";
                        vm.SummaryGuidance = "请按学校认证页的提示处理。需要修改账号时可打开“账号管理”，也可点击“登录校园网”再次尝试。";
                        vm.HighlightLoginPrimary = false;
                        vm.TrayTooltipText = "校园网助手 - 自动登录已暂停";
                    }
                    else if (cred == null || cred.Status == CredentialReadStatus.Missing)
                    {
                        vm.Tone = StatusTone.Warning;
                        vm.Headline = "需要设置校园网账号";
                        vm.BadgeText = "未设置账号";
                        vm.SummaryGuidance = "已接入校园网但尚未登录，目前还没有保存校园网账号密码。请先点击“账号管理”保存账号。";
                        vm.HighlightLoginPrimary = false;
                        vm.TrayTooltipText = "校园网助手 - 请先设置校园网账号";
                    }
                    else if (cred.Status == CredentialReadStatus.Unreadable)
                    {
                        vm.Tone = StatusTone.Danger;
                        vm.Headline = "需要重新保存校园网账号";
                        vm.BadgeText = "账号需重设";
                        vm.SummaryGuidance = "本机保存的校园网账号无法读取，暂时无法自动登录。请点击“账号管理”重新输入并保存。";
                        vm.HighlightLoginPrimary = false;
                        vm.TrayTooltipText = "校园网助手 - 请重新保存校园网账号";
                    }
                    else if (effectivePaused || !workerEnabledInConfig)
                    {
                        vm.Tone = StatusTone.Warning;
                        vm.Headline = "校园网未登录（自动连接已暂停）";
                        vm.BadgeText = "已暂停";
                        vm.SummaryGuidance = "当前校园网未登录且无法上网。你可以点击“登录校园网”手动登录，或恢复自动连接。";
                        vm.TrayTooltipText = "校园网助手 - 校园网未登录（已暂停）";
                    }
                    else if (lastReason == "ClockRollbackClamped")
                    {
                        vm.Tone = StatusTone.Info;
                        vm.Headline = "系统时间发生变化，等待复查";
                        vm.BadgeText = "等待复查";
                        vm.SummaryGuidance = ClockChangeGuidance(nextAllowedUtc) + "仍可点击“登录校园网”立即提交一次。";
                        vm.TrayTooltipText = "校园网助手 - 系统时间变化，等待复查";
                        vm.HighlightLoginPrimary = false;
                    }
                    else if (authOutcome == "Accepted" || authOutcome == "AlreadyOnline")
                    {
                        vm.Tone = StatusTone.Info;
                        vm.Headline = "校园网已响应，等待检测上网状态";
                        vm.BadgeText = "正在确认";
                        vm.SummaryGuidance = "校园网已接受登录或返回已在线。可以点击“检测校园网”查看最新状态。";
                        vm.TrayTooltipText = "校园网助手 - 校园网已响应，正在确认";
                        vm.HighlightLoginPrimary = false;
                    }
                    else if (authOutcome == "Cooldown" || authOutcome == "UnconfirmedCooldown" || authOutcome == "UnconfirmedBackoff" || authOutcome == "Unconfirmed" || authOutcome == "UnconfirmedStatusUnknown")
                    {
                        string nextTry = FormatTimeForDisplay(nextAllowedUtc);
                        bool backoff = lastReason == "UnconfirmedOfflineBackoff" || authOutcome == "UnconfirmedBackoff";
                        string when = String.IsNullOrEmpty(nextTry) ? "稍后" : nextTry;
                        vm.Tone = StatusTone.Warning;
                        vm.Headline = backoff ? "校园网未登录，等待自动重试" : "正在确认校园网登录结果";
                        vm.BadgeText = backoff ? "等待重试" : "等待复查";
                        vm.SummaryGuidance = backoff
                            ? "预计 " + when + " 自动重试。现在也可以点击“登录校园网”，无需重连 Wi-Fi。"
                            : "后台预计 " + when + " 自动复查。现在点击“登录校园网”可立即提交一次。";
                        vm.TrayTooltipText = backoff ? "校园网助手 - 校园网未登录，等待重试" : "校园网助手 - 正在确认校园网登录结果";
                        vm.HighlightLoginPrimary = backoff;
                    }
                    else
                    {
                        vm.Tone = StatusTone.Warning;
                        vm.Headline = "需要登录校园网";
                        vm.BadgeText = "未登录";
                        vm.SummaryGuidance = "已连接到校园网，但当前未登录无法上网。点击“登录校园网”立即登录，或等待后台自动完成。";
                        vm.TrayTooltipText = "校园网助手 - 需要登录校园网";
                    }
                    break;

                case "WaitingForNetwork":
                {
                    vm.Tone = StatusTone.Info;
                    vm.Headline = "等待连接到校园网";
                    vm.BadgeText = "等待网络";
                    string wlanStatus = GetString(state, "wlanStatus");
                    if (wlanStatus == "EnablingRadio" || wlanStatus == "RadioOnWaitingConnect" || wlanStatus == "RequestAccepted")
                        vm.SummaryGuidance = vm.WifiStatusText + "。待网络就绪后会自动检测校园网状态。";
                    else if (wlanStatus == "SkippedBroadband" || wlanStatus == "SkippedOtherNetwork")
                        vm.SummaryGuidance = vm.WifiStatusText + "，因此当前未尝试切换校园 Wi-Fi。";
                    else if (wlanStatus == "RadioOff" || wlanStatus == "RadioEnableFailed" || wlanStatus == "Unavailable" || wlanStatus == "ProfileNotFound")
                        vm.SummaryGuidance = "尚未检测到校园网络连接：" + vm.WifiStatusText + "。";
                    else
                        vm.SummaryGuidance = "尚未检测到可用的校园有线网络或校园 Wi-Fi。请确认网线已插好或连接到校园 Wi-Fi 后重试。";
                    vm.TrayTooltipText = "校园网助手 - 等待连接到校园网";
                    break;
                }

                case "NetworkMismatch":
                    vm.Tone = StatusTone.Warning;
                    vm.Headline = "当前网络不是校园网直连";
                    vm.BadgeText = "网络不匹配";
                    vm.SummaryGuidance = "当前处于其他网络、路由器下级网络，或网络正在切换中。为避免误提交账号信息，系统已跳过登录。";
                    vm.TrayTooltipText = "校园网助手 - 当前网络不匹配";
                    break;

                case "Starting":
                case "":
                    vm.Tone = StatusTone.Info;
                    vm.Headline = "待检测校园网状态";
                    vm.BadgeText = "待检测";
                    vm.SummaryGuidance = "后台自动连接服务刚刚启动，正在准备首次检测。你也可以点击“检测校园网”立即查看。";
                    vm.TrayTooltipText = "校园网助手 - 待检测";
                    break;

                default:
                    vm.Tone = StatusTone.Neutral;
                    vm.Headline = "暂时无法判断校园网状态";
                    vm.BadgeText = "状态未知";
                    vm.SummaryGuidance = "暂无法访问校园网认证页面或返回结果异常，系统已保守跳过登录。请确认网络连接后点击“检测校园网”。";
                    vm.TrayTooltipText = "校园网助手 - 状态未知";
                    break;
            }

            if (!configReliable && (configState == "Invalid" || configState == "Unreadable"))
            {
                vm.SummaryGuidance += "（配置文件存在异常，请打开“设置”检查并重新保存。）";
            }

            return vm;
        }

        internal static void RefreshStatus(StatusWindow target)
        {
            try
            {
                var cred = ReadSavedCredentialSummary(root);
                var config = TryReadConfigDictionary();
                ApplyUiRefreshInterval(config);
                if (!File.Exists(statePath))
                {
                    var vmMissing = BuildStatusViewModel(null, false, true, cred, config, "", root);
                    target.ApplyViewModel(vmMissing);
                    target.RefreshDiagnosticsPreview();
                    UpdateTrayTooltip(vmMissing.TrayTooltipText);
                    if (trayFlyout != null && trayFlyout.IsVisible) trayFlyout.ApplyStatus(vmMissing, config);
                    return;
                }
                var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                string monitorNote = MonitorWorker(state, config);
                var vm = BuildStatusViewModel(state, true, true, cred, config, monitorNote, root);
                target.ApplyViewModel(vm);
                target.RefreshDiagnosticsPreview();
                UpdateTrayTooltip(vm.TrayTooltipText);
                if (trayFlyout != null && trayFlyout.IsVisible) trayFlyout.ApplyStatus(vm, config);
                NotifyAuthIfNeeded(state);
                NotifyMonitorIfNeeded(monitorNote);
                NotifyWlanAlertIfNeeded(state);
                ConsiderUpdates(state, config);
            }
            catch
            {
                var cred = ReadSavedCredentialSummary(root);
                var vmErr = BuildStatusViewModel(null, true, false, cred, null, "", root);
                target.ApplyViewModel(vmErr);
            }
        }

        private static string ReadLoginReply(Dictionary<string, object> state, string instance, string command)
        {
            object value;
            if (String.IsNullOrEmpty(instance) || GetString(state, "instanceId") != instance ||
                !state.TryGetValue("lastLoginReply", out value)) return "";
            var reply = value as Dictionary<string, object>;
            if (GetString(reply, "instanceId") != instance || GetString(reply, "commandId") != command) return "";
            return PortalReply.Open(GetString(reply, "protectedText"));
        }

        private static void NotifyAuthIfNeeded(Dictionary<string, object> state)
        {
            string auth = GetString(state, "lastAuthOutcome");
            if (GetBool(state, "lastAuthFromClick")) { lastAuthOutcome = auth; return; }
            if (String.IsNullOrEmpty(auth) || auth == lastAuthOutcome) return;
            lastAuthOutcome = auth;
            if (tray == null || !NotificationsEnabled()) return;
            string original = ReadLoginReply(state, GetString(state, "instanceId"), "");
            if (original.Length > 0) {
                ShowStatusBalloon(3500, "学校认证页", original, auth == "Rejected" ? WinForms.ToolTipIcon.Warning : WinForms.ToolTipIcon.Info);
                return;
            }

            string text = null;
            WinForms.ToolTipIcon icon = WinForms.ToolTipIcon.Info;
            switch (auth)
            {
                case "Accepted":
                case "ConfirmedOnline":
                    text = "未获取到学校认证页原文，可点击“检测校园网”查看联网状态。";
                    break;
                case "Rejected":
                    text = "未获取到学校认证页原文，助手已暂停自动登录。";
                    icon = WinForms.ToolTipIcon.Warning;
                    break;
                case "CredentialUnavailable":
                    text = "未找到可用的校园网账号，请打开“账号管理”保存账号密码。";
                    icon = WinForms.ToolTipIcon.Warning;
                    break;
                case "UnconfirmedBackoff":
                    text = "校园网登录暂未确认，稍后将自动重试。";
                    icon = WinForms.ToolTipIcon.Warning;
                    break;
                default:
                    return; // Skip routine DetectionOnly / AlreadyOnline / None / Cooldown noise
            }
            if (!String.IsNullOrEmpty(text))
                ShowStatusBalloon(3500, "校园网助手", text, icon);
        }

        private static void NotifyWlanAlertIfNeeded(Dictionary<string, object> state)
        {
            if (state == null || tray == null || !NotificationsEnabled()) return;
            string wlanStatus = GetString(state, "wlanStatus");
            string wlanReason = GetString(state, "wlanReason");
            string phase = GetString(state, "wlanAutoEnablePhase");
            bool alertWorthy = (wlanStatus == "RadioEnableFailed" && (wlanReason == "AccessDenied" || wlanReason == "SystemRejected" || wlanReason == "RadioEnableTimeout")) ||
                (wlanStatus == "RadioOff" && (phase == "BlockedHardwareOff" || phase == "BlockedAirplaneMode"));
            if (!alertWorthy)
            {
                if (wlanStatus == "Idle" || wlanStatus == "RequestAccepted") lastWlanAlert = null;
                return;
            }
            string key = wlanStatus + ":" + wlanReason + ":" + phase;
            if (key == lastWlanAlert) return;
            lastWlanAlert = key;
            ShowStatusBalloon(4000, "校园网助手", FormatWlanStatusLine(state), WinForms.ToolTipIcon.Warning);
        }

        private static void NotifyMonitorIfNeeded(string monitorNote)
        {
            if (String.IsNullOrEmpty(monitorNote) || monitorNote == lastMonitorAlert) return;
            lastMonitorAlert = monitorNote;
            if (tray != null && NotificationsEnabled() && (monitorNote.Contains("长时间未响应") || monitorNote.Contains("多次异常退出")))
                ShowStatusBalloon(4000, "校园网助手", monitorNote, WinForms.ToolTipIcon.Warning);
        }

        private static bool NotificationsEnabled()
        {
            try
            {
                var config = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath));
                return Convert.ToBoolean(((Dictionary<string, object>)config["app"])["showNotifications"]);
            }
            catch { return false; }
        }

        private static bool InWakeGrace(Dictionary<string, object> state, DateTime now, Dictionary<string, object> config)
        {
            DateTime wake = ParseUtcOrMin(GetString(state, "lastWakeUtc"));
            if (localLastWakeUtc > wake) wake = localLastWakeUtc;
            double wakeGrace = GetWakeGraceSeconds(state, config);
            return wake != DateTime.MinValue && (now - wake).TotalSeconds >= 0 && (now - wake).TotalSeconds <= wakeGrace;
        }

        internal static bool ShouldRestartWorker(Dictionary<string, object> state, DateTime heartbeat, DateTime now, Dictionary<string, object> config = null)
        {
            if (state == null || !Convert.ToBoolean(state["running"])) return false;
            if (GetString(state, "lastCommandOutcome") == "Stopped") return false;
            Dictionary<string, object> cfg = config;
            if (cfg == null)
            {
                try { cfg = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(configPath)); }
                catch { return false; }
            }
            if (InWakeGrace(state, now, cfg)) return false;
            try
            {
                if (!Convert.ToBoolean(((Dictionary<string, object>)cfg["worker"])["enabled"])) return false;
            }
            catch { return false; }
            if (ProcessIdentityMatches(state)) return false;
            double staleThreshold = GetHeartbeatStaleThresholdSeconds(state, cfg);
            if (heartbeat == DateTime.MinValue || (now - heartbeat.ToUniversalTime()).TotalSeconds <= staleThreshold) return false;
            restartHistory.RemoveAll(t => (now - t).TotalMinutes > 10);
            return restartHistory.Count < 3;
        }

        private static string MonitorWorker(Dictionary<string, object> state, Dictionary<string, object> config = null)
        {
            DateTime now = DateTime.UtcNow;
            DateTime heartbeat = ReadLatestHeartbeatUtc(state);
            Dictionary<string, object> cfg = config ?? TryReadConfigDictionary();
            double staleThreshold = GetHeartbeatStaleThresholdSeconds(state, cfg);
            if (GetBool(state, "running", false) && ProcessIdentityMatches(state))
                workerAutoRestartSuppressed = false;
            if (!Convert.ToBoolean(state["running"])) return "后台自动连接已停止，不自动重启。";
            if (GetString(state, "lastCommandOutcome") == "Stopped") return "已确认停止，不自动重启。";
            if (workerAutoRestartSuppressed) return "升级前后台自动连接已停止，保持未启动状态。";
            if (InWakeGrace(state, now, cfg)) return "系统刚从休眠唤醒，正在等待网络恢复。";
            if (ShouldRestartWorker(state, heartbeat, now, cfg))
            {
                restartHistory.Add(now);
                StartWorker();
                return "检测到后台服务意外退出，已自动重新启动（10 分钟内第 " + restartHistory.Count + "/3 次）。";
            }
            restartHistory.RemoveAll(t => (now - t).TotalMinutes > 10);
            if (!ProcessIdentityMatches(state) && heartbeat != DateTime.MinValue && (now - heartbeat).TotalSeconds > staleThreshold && restartHistory.Count >= 3)
                return "后台自动连接服务多次异常退出，已暂停自动重启（3/3）。请展开“故障排查”查看日志后手动启动。";
            if (heartbeat != DateTime.MinValue && (now - heartbeat).TotalSeconds > staleThreshold)
                return "后台自动连接服务长时间未响应，请稍候或检查网络状态。";
            return "后台服务运行正常。";
        }

        private static bool ProcessIdentityMatches(Dictionary<string, object> state)
        {
            try
            {
                int pid = Convert.ToInt32(state["pid"]);
                if (pid <= 0) return false;
                Process process = Process.GetProcessById(pid);
                DateTime started = ParseUtcOrMin(GetString(state, "startedUtc"));
                if (started == DateTime.MinValue) return false;
                return Math.Abs((process.StartTime.ToUniversalTime() - started).TotalSeconds) < 5;
            }
            catch { return false; }
        }

        private sealed class WorkerUnavailableException : InvalidOperationException
        {
            public WorkerUnavailableException(string message) : base(message) { }
        }

        internal sealed class CommandSubmission
        {
            public string CommandId { get; set; }
            public string TargetInstanceId { get; set; }
        }

        internal sealed class CommandWaitResult
        {
            public string PortalMessage { get; set; }
            public string Outcome { get; set; }
            public string CommandId { get; set; }
            public string TargetInstanceId { get; set; }
            public bool SnapshotMatched { get; set; }
            public string DetectionKind { get; set; }
            public string NetworkStage { get; set; }
            public string Reason { get; set; }
            public string RadioState { get; set; }
            public string NextAttemptUtc { get; set; }
            public int WlanFailures { get; set; }
            public int Win32Error { get; set; }
        }

        internal sealed class CommandFeedback
        {
            public string Title { get; set; }
            public string Message { get; set; }
            public MessageBoxImage Icon { get; set; }
            public CommandWaitResult WaitResult { get; set; }
        }

        private static CommandSubmission SubmitCommand(string action)
        {
            if (!File.Exists(statePath)) throw new WorkerUnavailableException("后台自动连接服务当前未运行。");
            var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
            string targetInstanceId = GetString(state, "instanceId");
            bool running = state != null && state.ContainsKey("running") && Convert.ToBoolean(state["running"]);
            if (String.IsNullOrWhiteSpace(targetInstanceId) || !running || !ProcessIdentityMatches(state))
                throw new WorkerUnavailableException("后台自动连接服务当前未运行。");
            Runspace rs;
            using (PowerShell ps = CreateSanitizedPowerShell(out rs))
            {
                try
                {
                    ps.AddScript("Import-Module " + PsQuote(Path.Combine(root, "CampusCommands.psm1")) + " -Force; " +
                        "Send-CampusWorkerCommand -CommandPath " + PsQuote(commandPath) + " -StatePath " + PsQuote(statePath) +
                        " -Action " + PsQuote(action) + " -TargetInstanceId " + PsQuote(targetInstanceId) + " | ConvertTo-Json -Compress");
                    var output = ps.Invoke();
                    if (ps.HadErrors || output.Count == 0)
                        throw new InvalidOperationException(String.Join("; ", ps.Streams.Error.Select(e => e.Exception.GetBaseException().Message)));
                    string cmdId = Convert.ToString(new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(Convert.ToString(output[output.Count - 1].BaseObject))["commandId"]);
                    return new CommandSubmission { CommandId = cmdId, TargetInstanceId = targetInstanceId };
                }
                finally { rs.Dispose(); }
            }
        }

        private static bool TryExtractBoundDetectResult(Dictionary<string, object> state, string commandId, string targetInstanceId,
            out string detectionKind, out string networkStage, out string reason)
        {
            detectionKind = "";
            networkStage = "";
            reason = "";
            if (state == null || !state.ContainsKey("lastDetectResult")) return false;
            var detect = state["lastDetectResult"] as Dictionary<string, object>;
            if (detect == null) return false;
            if (GetString(detect, "commandId") != commandId || GetString(detect, "instanceId") != targetInstanceId) return false;
            detectionKind = GetString(detect, "detectionKind");
            networkStage = GetString(detect, "networkStage");
            reason = GetString(detect, "reason");
            return true;
        }

        private static bool TryExtractBoundWlanRetryResult(Dictionary<string, object> state, string commandId, string targetInstanceId,
            out string outcome, out string radioState, out string reason, out string nextAttemptUtc, out int wlanFailures, out int win32Error)
        {
            outcome = "";
            radioState = "";
            reason = "";
            nextAttemptUtc = "";
            wlanFailures = 0;
            win32Error = 0;
            if (state == null || !state.ContainsKey("lastWlanRetryResult")) return false;
            var retry = state["lastWlanRetryResult"] as Dictionary<string, object>;
            if (retry == null) return false;
            if (GetString(retry, "commandId") != commandId || GetString(retry, "instanceId") != targetInstanceId) return false;
            outcome = GetString(retry, "outcome");
            radioState = GetString(retry, "radioState");
            reason = GetString(retry, "reason");
            nextAttemptUtc = GetString(retry, "nextAttemptUtc");
            wlanFailures = GetInt(retry, "wlanFailures");
            win32Error = GetInt(retry, "win32Error");
            return !String.IsNullOrEmpty(outcome);
        }

        internal static CommandWaitResult WaitForCommand(string commandId, string targetInstanceId, string action, int timeoutMs = 10000)
        {
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(Math.Max(200, timeoutMs));
            while (DateTime.UtcNow < deadline)
            {
                if (File.Exists(statePath))
                {
                    try
                    {
                        var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                        string currentInstance = GetString(state, "instanceId");
                        if (action == "Detect")
                        {
                            string detKind, netStage, detReason;
                            if (TryExtractBoundDetectResult(state, commandId, targetInstanceId, out detKind, out netStage, out detReason))
                            {
                                return new CommandWaitResult
                                {
                                    Outcome = "Detected",
                                    CommandId = commandId,
                                    TargetInstanceId = targetInstanceId,
                                    SnapshotMatched = true,
                                    DetectionKind = detKind,
                                    NetworkStage = netStage,
                                    Reason = detReason
                                };
                            }
                        }
                        if (action == "ReconnectWifi")
                        {
                            string wOutcome, wRadio, wReason, wNext;
                            int wFailures, wErr;
                            if (TryExtractBoundWlanRetryResult(state, commandId, targetInstanceId, out wOutcome, out wRadio, out wReason, out wNext, out wFailures, out wErr))
                            {
                                return new CommandWaitResult
                                {
                                    Outcome = wOutcome,
                                    CommandId = commandId,
                                    TargetInstanceId = targetInstanceId,
                                    SnapshotMatched = true,
                                    RadioState = wRadio,
                                    Reason = wReason,
                                    NextAttemptUtc = wNext,
                                    WlanFailures = wFailures,
                                    Win32Error = wErr
                                };
                            }
                        }
                        if (currentInstance == targetInstanceId && GetString(state, "lastCommandId") == commandId)
                        {
                            string outcome = GetString(state, "lastCommandOutcome");
                            if (!String.IsNullOrEmpty(outcome) && outcome != "Running")
                            {
                                return new CommandWaitResult
                                {
                                    Outcome = outcome,
                                    PortalMessage = action == "Authenticate" ? ReadLoginReply(state, targetInstanceId, commandId) : "",
                                    CommandId = commandId,
                                    TargetInstanceId = targetInstanceId,
                                    SnapshotMatched = false,
                                    NetworkStage = GetString(state, "networkStage"),
                                    DetectionKind = GetString(state, "lastDetectionKind"),
                                    Reason = GetString(state, "lastReason"),
                                    NextAttemptUtc = GetString(state, "nextAllowedUtc")
                                };
                            }
                        }
                        if (!String.IsNullOrEmpty(currentInstance) && currentInstance != targetInstanceId)
                        {
                            return new CommandWaitResult
                            {
                                Outcome = "WorkerInstanceChanged",
                                CommandId = commandId,
                                TargetInstanceId = targetInstanceId,
                                SnapshotMatched = false
                            };
                        }
                        bool running = state != null && state.ContainsKey("running") && Convert.ToBoolean(state["running"]);
                        if (currentInstance == targetInstanceId && !running && !ProcessIdentityMatches(state) && GetString(state, "lastCommandId") != commandId)
                        {
                            return new CommandWaitResult
                            {
                                Outcome = "WorkerUnavailable",
                                CommandId = commandId,
                                TargetInstanceId = targetInstanceId,
                                SnapshotMatched = false
                            };
                        }
                    }
                    catch { }
                }
                Thread.Sleep(150);
            }
            return new CommandWaitResult
            {
                Outcome = "Timeout",
                CommandId = commandId,
                TargetInstanceId = targetInstanceId,
                SnapshotMatched = false
            };
        }

        internal static string FormatFriendlyException(Exception ex, string actionLabel)
        {
            string raw = ex != null ? (ex.Message ?? "") : "";
            if (raw.IndexOf("already in flight", StringComparison.OrdinalIgnoreCase) >= 0)
                return "当前已有其他操作正在执行，请稍后再试。";
            if (raw.IndexOf("lock is busy", StringComparison.OrdinalIgnoreCase) >= 0)
                return "后台服务正忙，请稍候片刻再试。";
            if (raw.IndexOf("Access to the path", StringComparison.OrdinalIgnoreCase) >= 0 ||
                raw.IndexOf("access is denied", StringComparison.OrdinalIgnoreCase) >= 0)
                return "访问安装目录文件权限不足，请检查当前目录权限后重试。";
            if (raw.IndexOf("used by another process", StringComparison.OrdinalIgnoreCase) >= 0 ||
                raw.IndexOf("Unable to read file", StringComparison.OrdinalIgnoreCase) >= 0)
                return "状态或配置文件正在被读写，请稍后再试。";
            if (raw.IndexOf("Runtime initialization failed", StringComparison.OrdinalIgnoreCase) >= 0)
                return "初始化运行环境失败，请重启校园网助手或检查安装文件是否完整。";
            if (raw.IndexOf("Username and password are required", StringComparison.OrdinalIgnoreCase) >= 0)
                return "请输入校园网账号和密码。";
            if (raw.IndexOf("自启动项被其他安装路径占用", StringComparison.OrdinalIgnoreCase) >= 0)
                return "开机自启动项当前指向其他位置的程序，为避免冲突未覆盖该设置。";
            return "执行“" + actionLabel + "”时发生异常，请稍后重试或展开“故障排查”查看日志。";
        }

        private static string GetActionTitle(string action)
        {
            switch (action)
            {
                case "Detect": return "检测校园网";
                case "Authenticate": return "登录校园网";
                case "ReconnectWifi": return "重试校园 Wi-Fi";
                case "Pause": return "暂停自动连接";
                case "Resume": return "继续自动连接";
                case "Stop": return "停止后台自动连接";
                default: return "校园网助手";
            }
        }

        private static string ClockChangeGuidance(string deadline)
        {
            string when = FormatTimeForDisplay(deadline);
            return "检测到系统时间变化。为避免重复登录，本次未提交，" +
                (String.IsNullOrEmpty(when) ? "稍后复查。" : "预计 " + when + " 复查。");
        }

        internal static CommandFeedback FormatCommandFeedback(string action, CommandWaitResult result)
        {
            string title = GetActionTitle(action);

            if (action == "Detect")
            {
                if (result == null)
                    return new CommandFeedback { Title = title, Message = "未获取到检测结果，暂时无法判断当前校园网状态。", Icon = MessageBoxImage.Warning };
                if (result.Outcome == "Detected" && result.SnapshotMatched)
                {
                    switch (result.DetectionKind)
                    {
                        case "InternetAvailable":
                            return new CommandFeedback { Title = title, Message = "当前网络可上网，暂无需校园网登录。\n本次仅检测状态，未提交校园网认证。", Icon = MessageBoxImage.Information, WaitResult = result };
                        case "AlreadyOnline":
                            return new CommandFeedback { Title = title, Message = "校园网已登录，当前网络可正常上网。", Icon = MessageBoxImage.Information, WaitResult = result };
                        case "OnlineExternalFailure":
                            return new CommandFeedback { Title = title, Message = "校园网已登录，但当前无法访问公共互联网。\n可能是校园网出口或线路异常，系统未重复提交登录。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "CandidateForRecheck":
                            return new CommandFeedback { Title = title, Message = "校园网未登录，当前无法上网。\n本次仅检测状态，未提交登录；如需上网请点击“登录校园网”。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "NoUsableRoute":
                            return new CommandFeedback { Title = title, Message = "尚未连接到校园网络。\n请先连接校园有线网络或校园 Wi-Fi，待获取网络地址后再试。", Icon = MessageBoxImage.Information, WaitResult = result };
                        case "NetworkMismatch":
                        case "RouteChanged":
                            return new CommandFeedback { Title = title, Message = "当前网络不是校园网直连环境。\n可能处于其他网络、路由器下级网络，或网络正在切换中，未提交登录。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        default:
                            return new CommandFeedback { Title = title, Message = "暂时无法判断当前校园网状态。\n无法连接校园网认证页面或返回结果异常，未提交登录。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    }
                }
                if (result.Outcome == "Timeout")
                    return new CommandFeedback { Title = title, Message = "检测超时：后台服务未在规定时间内返回结果，暂时无法判断当前网络状态，请稍后重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "WorkerUnavailable")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务当前未运行或不可用，无法执行检测。请先启动后台自动连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "WorkerInstanceChanged")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务刚刚重启，本次检测未完成，暂时无法判断当前网络状态，请重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "IgnoredExpired" || result.Outcome == "IgnoredTarget" || result.Outcome == "IgnoredInvalid" || result.Outcome == "Duplicate")
                    return new CommandFeedback { Title = title, Message = "本次检测请求已失效或重复，未能执行，请重新点击检测。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "Detected")
                    return new CommandFeedback { Title = title, Message = "后台已完成检测，但暂未读取到本次详细结果，请刷新状态或重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                return new CommandFeedback { Title = title, Message = "未能完成本次检测，暂时无法判断当前网络状态，请稍后重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
            }

            if (action == "ReconnectWifi")
            {
                if (result == null)
                    return new CommandFeedback { Title = title, Message = "未获取到 Wi-Fi 重连结果，请稍后查看状态窗口。", Icon = MessageBoxImage.Warning };
                if (result.SnapshotMatched)
                {
                    string nextText = !String.IsNullOrEmpty(result.NextAttemptUtc) ? FormatTimeForDisplay(result.NextAttemptUtc) : "";
                    switch (result.Outcome)
                    {
                        case "RequestAccepted":
                        {
                            string msg = "已向系统提交 Wi-Fi 连接请求，正在等待无线连接与网络地址就绪。\n本次仅请求连接 Wi-Fi，未直接提交校园网登录。";
                            if (result.RadioState == "Unknown" || result.Reason == "RadioStateUnknownAccepted")
                                msg += "\n提示：系统未返回明确无线开关状态，已尝试发起连接。";
                            if (!String.IsNullOrEmpty(nextText))
                                msg += "\n若尚未就绪，下次自动检查时间：" + nextText;
                            return new CommandFeedback { Title = title, Message = msg, Icon = MessageBoxImage.Information, WaitResult = result };
                        }
                        case "SoftwareRadioOff":
                            return new CommandFeedback { Title = title, Message = "Windows Wi-Fi 开关当前已关闭，未发起连接请求，也未修改系统开关。\n请先在 Windows 中开启 Wi-Fi 后再试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "AirplaneModeOn":
                            return new CommandFeedback { Title = title, Message = "检测到 Windows 飞行模式已开启，未发起连接请求，也未关闭飞行模式。\n请先关闭飞行模式后再试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "HardwareRadioOff":
                            return new CommandFeedback { Title = title, Message = "检测到飞行模式或无线硬件开关已关闭，未发起连接请求。\n请先关闭飞行模式或打开无线硬件开关后再试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "NoWirelessInterface":
                            return new CommandFeedback { Title = title, Message = "未检测到可用的无线网卡（可能已禁用或不存在），无法发起 Wi-Fi 连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "WlanServiceUnavailable":
                            return new CommandFeedback { Title = title, Message = "Windows 无线自动配置服务不可用，无法发起 Wi-Fi 连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "AccessDenied":
                            return new CommandFeedback { Title = title, Message = "访问 Windows 无线网络接口权限不足，无法发起 Wi-Fi 连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "ProfileNotFound":
                        {
                            string msg = "Windows 和助手都没有可用的校园 Wi-Fi 配置。\n请在 Windows 中连接一次该网络，然后在助手中重新保存设置。";
                            if (result.WlanFailures > 0) msg += "\n当前连续失败：" + result.WlanFailures + " 次";
                            if (!String.IsNullOrEmpty(nextText)) msg += "；下次自动重试：" + nextText;
                            return new CommandFeedback { Title = title, Message = msg, Icon = MessageBoxImage.Warning, WaitResult = result };
                        }
                        case "OtherNetworkActive":
                        {
                            string otherMsg = result.Reason == "PppoeBroadbandActive"
                                ? "当前正在使用 Windows 宽带拨号，为避免抢占网络，未发起 Wi-Fi 连接。"
                                : (result.Reason == "PhysicalWiredActive"
                                    ? "当前正在使用有线宽带，为避免抢占网络，未发起 Wi-Fi 连接。"
                                    : (result.Reason == "RasQueryUnknown"
                                        ? "当前宽带连接状态暂不可知，为避免抢占网络，未发起 Wi-Fi 连接。"
                                        : "当前已有其他有效网络连接（如有线、热点或其他 Wi-Fi），为避免抢占网络，未发起 Wi-Fi 连接。"));
                            return new CommandFeedback { Title = title, Message = otherMsg, Icon = MessageBoxImage.Information, WaitResult = result };
                        }
                        case "NetworkAlreadyConnected":
                            return new CommandFeedback { Title = title, Message = "当前已连接到校园网络（待登录），无需重连 Wi-Fi。\n本次未直接提交登录，如需上网请点击“登录校园网”。", Icon = MessageBoxImage.Information, WaitResult = result };
                        case "Disabled":
                            return new CommandFeedback { Title = title, Message = "自动重连校园 Wi-Fi 当前已关闭，未发起连接请求。\n如需使用，请在“设置”中开启“断网时自动尝试连接校园 Wi-Fi”并选择目标 Wi-Fi。", Icon = MessageBoxImage.Information, WaitResult = result };
                        case "NoTargetProfile":
                            return new CommandFeedback { Title = title, Message = "尚未选择目标校园 Wi-Fi 配置，未发起连接请求。\n请在“设置”中选择一个本机已保存的校园 Wi-Fi。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        case "RateLimited":
                            return new CommandFeedback { Title = title, Message = "操作过于频繁，请 5 秒后再重试校园 Wi-Fi 连接。", Icon = MessageBoxImage.Information, WaitResult = result };
                        case "ConfigUnreliable":
                            return new CommandFeedback { Title = title, Message = "配置文件无效或无法读取，未发起 Wi-Fi 连接，请先在“设置”中检查并保存配置。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        default:
                        {
                            string reasonText = result.Outcome == "InvalidState"
                                ? "无线网卡当前状态暂不可连接（可能正在切换或无线未就绪）。"
                                : "系统未能受理本次 Wi-Fi 连接请求（" + FormatWlanReasonLabel(result.Outcome) + "）。";
                            if (result.RadioState == "Unknown") reasonText += "\n提示：系统未能提供明确的无线开关状态。";
                            if (result.WlanFailures > 0) reasonText += "\n连续失败：" + result.WlanFailures + " 次";
                            if (!String.IsNullOrEmpty(nextText)) reasonText += "；预计下次自动重试：" + nextText;
                            return new CommandFeedback { Title = title, Message = reasonText, Icon = MessageBoxImage.Warning, WaitResult = result };
                        }
                    }
                }
                if (result.Outcome == "Timeout")
                    return new CommandFeedback { Title = title, Message = "重试校园 Wi-Fi 超时：后台服务未在规定时间内返回结果，请稍后查看状态窗口或重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "WorkerUnavailable")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务当前未运行或不可用，无法执行 Wi-Fi 重连。请先启动后台自动连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "WorkerInstanceChanged")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务刚刚重启，本次 Wi-Fi 重连未完成，请重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (result.Outcome == "IgnoredExpired" || result.Outcome == "IgnoredTarget" || result.Outcome == "IgnoredInvalid" || result.Outcome == "Duplicate")
                    return new CommandFeedback { Title = title, Message = "本次 Wi-Fi 重连请求已失效或重复，未能执行，请重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                return new CommandFeedback { Title = title, Message = "后台已收到 Wi-Fi 重连请求，但暂未读取到详细结果，请刷新状态后确认。", Icon = MessageBoxImage.Warning, WaitResult = result };
            }

            if (action == "Authenticate")
            {
                string outcome = result != null ? (result.Outcome ?? "") : "";
                if (result != null && !String.IsNullOrWhiteSpace(result.PortalMessage))
                    return new CommandFeedback { Title = "学校认证页", Message = result.PortalMessage,
                        Icon = outcome == "Accepted" || outcome == "AlreadyOnline" ? MessageBoxImage.Information : MessageBoxImage.Warning,
                        WaitResult = result };
                title = "校园网助手提示";
                switch (outcome)
                {
                    case "Accepted":
                    case "AlreadyOnline":
                    case "ConfirmedOnline":
                    case "Rejected":
                        return new CommandFeedback { Title = title, Message = "未获取到学校认证页的提示原文。可点击“检测校园网”查看当前状态。", Icon = MessageBoxImage.Information, WaitResult = result };
                    case "InternetRestored":
                        return new CommandFeedback { Title = title, Message = "网络已恢复可用，校园网登录结果尚未确认，已停止重试。", Icon = MessageBoxImage.Information, WaitResult = result };
                    case "InternetAvailable":
                        return new CommandFeedback { Title = title, Message = "复查时网络已可用，无需登录校园网，本次未提交。", Icon = MessageBoxImage.Information, WaitResult = result };
                    case "PageTimeout":
                        return new CommandFeedback { Title = title, Message = "学校认证页加载超时，未提交账号密码。请检查校园网连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "Challenge":
                        return new CommandFeedback { Title = title, Message = "学校要求额外验证，未提交账号密码。请在浏览器中打开 http://172.16.253.3/ 完成验证。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "Unsupported":
                        return new CommandFeedback { Title = title, Message = "无法识别学校认证页，未提交登录。请在浏览器中打开 http://172.16.253.3/ 检查。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "RouteChanged":
                        return new CommandFeedback { Title = title, Message = "校园网地址已变化或与本机不符，未提交账号密码。请检查网络连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "PortalUnavailable":
                        return new CommandFeedback { Title = title, Message = "无法打开学校认证页，未提交登录。请检查校园网连接和 Microsoft Edge WebView2 运行时。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "DetectionOnly":
                    case "DetectionSkipped":
                    {
                        string stage = result != null ? (result.NetworkStage ?? "") : "";
                        string kind = result != null ? (result.DetectionKind ?? "") : "";
                        if (stage == "ExternalAvailable" || kind == "InternetAvailable")
                            return new CommandFeedback { Title = title, Message = "当前网络可上网，暂无需校园网登录，已跳过本次登录。", Icon = MessageBoxImage.Information, WaitResult = result };
                        if (stage == "WaitingForNetwork" || kind == "NoUsableRoute")
                            return new CommandFeedback { Title = title, Message = "尚未连接到校园网络，暂无法登录。请先连接校园有线或校园 Wi-Fi。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        if (stage == "NetworkMismatch" || kind == "NetworkMismatch" || kind == "RouteChanged")
                            return new CommandFeedback { Title = title, Message = "当前网络不是校园网直连环境（或网络正在切换），为保证安全已跳过登录。", Icon = MessageBoxImage.Warning, WaitResult = result };
                        return new CommandFeedback { Title = title, Message = "当前网络不满足校园网登录条件，已跳过本次登录。", Icon = MessageBoxImage.Information, WaitResult = result };
                    }
                    case "InvalidInput":
                    case "CredentialUnavailable":
                        return new CommandFeedback { Title = title, Message = "未找到可用的校园网账号密码（未设置或无法读取）。请先打开“账号管理”保存账号密码。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "CredentialChanged":
                        return new CommandFeedback { Title = title, Message = "检测到账号信息刚刚变更，请重新点击“登录校园网”。", Icon = MessageBoxImage.Information, WaitResult = result };
                    case "Paused":
                        return new CommandFeedback { Title = title, Message = "自动连接当前处于暂停状态，未提交登录。请先在“账号管理”更新账号或点击“继续自动连接”。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "Cooldown":
                    case "UnconfirmedCooldown":
                    case "UnconfirmedBackoff":
                    {
                        if (result.Reason == "ClockRollbackClamped")
                            return new CommandFeedback { Title = title, Message = ClockChangeGuidance(result.NextAttemptUtc), Icon = MessageBoxImage.Information, WaitResult = result };
                        string nextText = (result != null && !String.IsNullOrEmpty(result.NextAttemptUtc)) ? FormatTimeForDisplay(result.NextAttemptUtc) : "";
                        string when = String.IsNullOrEmpty(nextText) ? "稍后" : nextText;
                        string msg = outcome == "UnconfirmedBackoff" || result.Reason == "UnconfirmedOfflineBackoff"
                            ? "上次登录尚未成功，预计 " + when + " 自动重试。也可以点击“登录校园网”立即尝试。"
                            : "已发送登录请求，预计 " + when + " 复查。为避免重复登录，本次未再次提交。";
                        return new CommandFeedback { Title = title, Message = msg, Icon = MessageBoxImage.Information, WaitResult = result };
                    }
                    case "Unconfirmed":
                    case "UnconfirmedStatusUnknown":
                        return new CommandFeedback { Title = title, Message = "已提交校园网登录请求，但暂未收到明确回应。请稍后点击“检测校园网”确认是否已在线。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "LockBusy":
                        return new CommandFeedback { Title = title, Message = "当前已有登录任务正在执行中，请稍后再试。", Icon = MessageBoxImage.Information, WaitResult = result };
                    case "BudgetExhausted":
                    case "Timeout":
                        return new CommandFeedback { Title = title, Message = "登录校园网超时：后台服务未在规定时间内返回结果，请稍后刷新状态或点击“检测校园网”确认。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "ConfigInvalid":
                    case "ConfigUnreadable":
                    case "ConfigUnreliable":
                        return new CommandFeedback { Title = title, Message = "配置文件无效或无法读取，请打开“设置”检查并重新保存配置。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "RecordCorrupt":
                    case "RecordUnavailable":
                    case "RecordWriteFailedAfterSubmission":
                        return new CommandFeedback { Title = title, Message = "本地登录状态记录读写异常，请检查安装目录权限或稍后重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "WorkerDisabled":
                        return new CommandFeedback { Title = title, Message = "自动登录功能当前已在设置中关闭，请先在“设置”中开启。", Icon = MessageBoxImage.Information, WaitResult = result };
                    case "WorkerUnavailable":
                        return new CommandFeedback { Title = title, Message = "后台自动连接服务当前未运行，无法执行登录。请先启动后台自动连接。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "WorkerInstanceChanged":
                        return new CommandFeedback { Title = title, Message = "后台自动连接服务刚刚重启，本次登录未完成，请重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    case "IgnoredExpired":
                    case "IgnoredTarget":
                    case "IgnoredInvalid":
                    case "Duplicate":
                        return new CommandFeedback { Title = title, Message = "本次登录请求已失效或重复，未能执行，请重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
                    default:
                        return new CommandFeedback { Title = title, Message = "未能完成校园网登录，请稍后重试或展开“故障排查”查看日志。", Icon = MessageBoxImage.Warning, WaitResult = result };
                }
            }

            if (action == "Pause")
            {
                string outcome = result != null ? (result.Outcome ?? "") : "";
                if (outcome == "Paused")
                    return new CommandFeedback { Title = title, Message = "已暂停自动连接。\n后台服务仍会保持运行并更新状态，但不会自动登录校园网或自动重连 Wi-Fi。", Icon = MessageBoxImage.Information, WaitResult = result };
                if (outcome == "Timeout")
                    return new CommandFeedback { Title = title, Message = "暂停自动连接超时：后台服务未在 10 秒内确认，请稍后刷新查看。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (outcome == "WorkerUnavailable")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务当前未运行，无需暂停。", Icon = MessageBoxImage.Information, WaitResult = result };
                if (outcome == "WorkerInstanceChanged")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务刚刚重启，请重新点击“暂停自动连接”。", Icon = MessageBoxImage.Warning, WaitResult = result };
                return new CommandFeedback { Title = title, Message = "未能完成暂停操作，请稍后重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
            }

            if (action == "Resume")
            {
                string outcome = result != null ? (result.Outcome ?? "") : "";
                if (outcome == "Resumed")
                    return new CommandFeedback { Title = title, Message = "已恢复自动连接。\n如之前因账号密码被拒绝而暂停，也已同时解除锁定。", Icon = MessageBoxImage.Information, WaitResult = result };
                if (outcome == "NotPaused")
                    return new CommandFeedback { Title = title, Message = "当前未处于暂停状态，自动连接已正常运行。", Icon = MessageBoxImage.Information, WaitResult = result };
                if (outcome == "LockBusy")
                    return new CommandFeedback { Title = title, Message = "当前有登录操作正在进行，请稍后再试。", Icon = MessageBoxImage.Information, WaitResult = result };
                if (outcome == "Timeout")
                    return new CommandFeedback { Title = title, Message = "继续自动连接超时：后台服务未在 10 秒内确认，请稍后刷新查看。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (outcome == "WorkerUnavailable")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务当前未运行，请先点击“启动后台自动连接”。", Icon = MessageBoxImage.Warning, WaitResult = result };
                if (outcome == "WorkerInstanceChanged")
                    return new CommandFeedback { Title = title, Message = "后台自动连接服务刚刚重启，请重新点击“继续自动连接”。", Icon = MessageBoxImage.Warning, WaitResult = result };
                return new CommandFeedback { Title = title, Message = "未能恢复自动连接，请检查本地状态文件权限或稍后重试。", Icon = MessageBoxImage.Warning, WaitResult = result };
            }

            string fallbackOutcome = result != null ? (result.Outcome ?? "") : "";
            if (fallbackOutcome == "Timeout")
                return new CommandFeedback { Title = title, Message = title + "超时：后台服务未在规定时间内确认完成。", Icon = MessageBoxImage.Warning, WaitResult = result };
            if (fallbackOutcome == "WorkerUnavailable")
                return new CommandFeedback { Title = title, Message = "后台自动连接服务当前未运行或不可用。", Icon = MessageBoxImage.Warning, WaitResult = result };
            return new CommandFeedback { Title = title, Message = title + "已完成。", Icon = MessageBoxImage.Information, WaitResult = result };
        }

        internal static CommandFeedback ExecuteCommandForFeedback(string action, int timeoutMs = 10000)
        {
            string title = GetActionTitle(action);
            try
            {
                CommandSubmission sub = SubmitCommand(action);
                if (action == "Authenticate" && timeoutMs == 10000) timeoutMs = 60000;
                CommandWaitResult wait = WaitForCommand(sub.CommandId, sub.TargetInstanceId, action, timeoutMs);
                return FormatCommandFeedback(action, wait);
            }
            catch (WorkerUnavailableException)
            {
                return FormatCommandFeedback(action, new CommandWaitResult { Outcome = "WorkerUnavailable" });
            }
            catch (Exception ex)
            {
                string raw = ex.Message ?? "";
                if (raw.IndexOf("already in flight", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return new CommandFeedback
                    {
                        Title = title,
                        Message = "当前已有其他操作正在执行，请稍后再试。",
                        Icon = MessageBoxImage.Information,
                        WaitResult = new CommandWaitResult { Outcome = "CommandBusy" }
                    };
                }
                return new CommandFeedback
                {
                    Title = title,
                    Message = FormatFriendlyException(ex, title),
                    Icon = MessageBoxImage.Warning,
                    WaitResult = new CommandWaitResult { Outcome = "Error" }
                };
            }
        }

        private static void SendCommandWithFeedback(string action)
        {
            EnterUserInteraction();
            ThreadPool.QueueUserWorkItem(_ =>
            {
                CommandFeedback feedback = null;
                try
                {
                    feedback = ExecuteCommandForFeedback(action, 10000);
                }
                finally
                {
                    Action finish = () =>
                    {
                        try
                        {
                            Refresh();
                            if (feedback != null)
                            {
                                bool needModal = action == "Authenticate" || feedback.Icon == MessageBoxImage.Warning;
                                if (needModal)
                                {
                                    MessageBox.Show(feedback.Message, feedback.Title, MessageBoxButton.OK, feedback.Icon);
                                }
                                else if (statusWindow != null && statusWindow.IsVisible)
                                {
                                    statusWindow.ShowToast(feedback.Message.Replace("\n", " "));
                                }
                                else if (tray != null && NotificationsEnabled())
                                {
                                    ShowStatusBalloon(2800, feedback.Title, feedback.Message.Replace("\n", " "), WinForms.ToolTipIcon.Info);
                                }
                            }
                        }
                        finally
                        {
                            LeaveUserInteraction();
                        }
                    };
                    Dispatcher disp = Application.Current != null ? Application.Current.Dispatcher : null;
                    if (disp != null && !disp.CheckAccess()) disp.BeginInvoke(finish);
                    else finish();
                }
            });
        }

        internal static void StartWorkerInteractive()
        {
            EnterUserInteraction();
            try
            {
                if (File.Exists(statePath))
                {
                    try
                    {
                        var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                        if (GetBool(state, "running", false) && ProcessIdentityMatches(state))
                        {
                            MessageBox.Show("后台自动连接服务已在运行中。", "启动后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
                            Refresh();
                            return;
                        }
                    }
                    catch { }
                }
                StartWorker();
                Thread.Sleep(350);
                Refresh();
                MessageBox.Show("已启动后台自动连接服务。", "启动后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show(FormatFriendlyException(ex, "启动后台自动连接"), "启动后台自动连接", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                LeaveUserInteraction();
            }
        }

        internal static void RequestStopWorker(bool quietIfAlreadyStopped)
        {
            EnterUserInteraction();
            try
            {
                if (!File.Exists(statePath))
                {
                    if (!quietIfAlreadyStopped)
                        MessageBox.Show("后台自动连接服务当前未运行。", "停止后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }
                var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                if (!ProcessIdentityMatches(state) && !GetBool(state, "running", false))
                {
                    if (!quietIfAlreadyStopped)
                        MessageBox.Show("后台自动连接服务已处于停止状态。", "停止后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }
                CommandSubmission sub = SubmitCommand("Stop");
                CommandWaitResult wait = WaitForCommand(sub.CommandId, sub.TargetInstanceId, "Stop", 10000);
                if (wait.Outcome == "Stopped")
                {
                    DateTime exitDeadline = DateTime.UtcNow.AddSeconds(3);
                    while (DateTime.UtcNow < exitDeadline && ProcessIdentityMatches(state)) Thread.Sleep(150);
                    if (!ProcessIdentityMatches(state))
                    {
                        if (!quietIfAlreadyStopped)
                            MessageBox.Show("后台自动连接服务已停止。", "停止后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
                        return;
                    }
                }
                if (MessageBox.Show("后台自动连接服务在 10 秒内未完成停止。是否核验归属后强制结束该后台服务？", "停止后台自动连接", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes) return;
                if (!ProcessIdentityMatches(state)) return;
                int pid = Convert.ToInt32(state["pid"]);
                Process process = Process.GetProcessById(pid);
                DateTime started = ParseUtcOrMin(GetString(state, "startedUtc"));
                if (started == DateTime.MinValue || Math.Abs((process.StartTime.ToUniversalTime() - started).TotalSeconds) >= 5) return;
                process.Kill();
                if (!quietIfAlreadyStopped)
                    MessageBox.Show("已强制停止后台自动连接服务。", "停止后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (WorkerUnavailableException)
            {
                if (!quietIfAlreadyStopped)
                    MessageBox.Show("后台自动连接服务当前未运行。", "停止后台自动连接", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show(FormatFriendlyException(ex, "停止后台自动连接"), "停止后台自动连接", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                LeaveUserInteraction();
            }
        }

        internal static void StartWorkerIfNotRunning()
        {
            try
            {
                if (File.Exists(statePath))
                {
                    var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                    if (GetBool(state, "running", false) && ProcessIdentityMatches(state))
                        return;
                }
            }
            catch { }
            StartWorker();
        }

        internal static bool IsWorkerCurrentlyRunning()
        {
            try
            {
                if (String.IsNullOrEmpty(statePath) || !File.Exists(statePath)) return false;
                var state = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(ReadTextShared(statePath));
                return GetBool(state, "running", false) && ProcessIdentityMatches(state);
            }
            catch { return false; }
        }

        internal static void StartWorker()
        {
            workerAutoRestartSuppressed = false;
            string powerShell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32\\WindowsPowerShell\\v1.0\\powershell.exe");
            ProcessStartInfo psi = new ProcessStartInfo(powerShell, "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + Path.Combine(root, "Worker.ps1") + "\"")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = root
            };
            psi.EnvironmentVariables["PSModulePath"] = cleanPsModulePath;
            Process.Start(psi);
        }

        internal static string PsQuote(string value)
        {
            string s = value ?? "";
            var sb = new StringBuilder(s.Length + 8);
            sb.Append('\'');
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                sb.Append(c);
                // PowerShell treats ASCII U+0027 and Unicode curly single quotes U+2018..U+201B as single-quote delimiters.
                if (c == '\'' || c == '\u2018' || c == '\u2019' || c == '\u201A' || c == '\u201B')
                    sb.Append(c);
            }
            sb.Append('\'');
            return sb.ToString();
        }
    }

    internal sealed class StatusWindow : Window
    {
        internal readonly string InstanceId = Guid.NewGuid().ToString("N");
        internal bool IsPermanentlyClosed { get; private set; }
        internal string ActivePageKey { get; private set; }

        private readonly string root;
        private readonly Dictionary<string, Button> navButtons = new Dictionary<string, Button>();
        private readonly Dictionary<string, Border> navActiveBars = new Dictionary<string, Border>();
        private readonly Dictionary<string, Viewbox> navIcons = new Dictionary<string, Viewbox>();
        private readonly Dictionary<string, UIElement> pages = new Dictionary<string, UIElement>();
        private readonly Dictionary<ThemePreference, Button> sidebarThemeBtns = new Dictionary<ThemePreference, Button>();

        private readonly TextBlock crumbCurrentText;
        private readonly TextBlock sidebarAccountBadgeText;
        private readonly Border sidebarAccountBadge;
        private readonly TextBlock sidebarPresetBadgeText;
        private readonly Border sidebarUpdateDot;
        private readonly Border sidebarDaemonDot;
        private readonly Border sidebarDaemonHalo;
        private readonly TextBlock sidebarDaemonText;
        private readonly TextBlock sidebarDaemonSub;
        private readonly Button sidebarDaemonToggleBtn;

        private readonly Border heroTopStripe;
        private readonly Border heroIconRing;
        private readonly Border badgeBorder;
        private readonly Border busyBanner;
        private readonly TextBlock busyText;
        private readonly ConnectionPipelineControl pipelineControl;
        private readonly Button detectButton;
        private readonly Button loginButton;
        private readonly Button wifiRetryButton;
        internal readonly Button AccountButton;
        internal readonly Button IntervalsButton;
        internal readonly Button SettingsButton;
        internal readonly WrapPanel ActionWrapPanel;
        private readonly Button autoConnectActionButton;
        private readonly Border autoDot;
        private readonly Border accountDot;
        private readonly TextBlock autoCardFootLeft;
        private readonly TextBlock autoCardFootRight;
        private readonly TextBlock accountCardFootLeft;
        private readonly TextBlock wifiCardTitleVal;
        private readonly TextBlock wifiCardFootRight;
        private readonly TextBlock presetCardVal;
        private readonly TextBlock presetCardDetail;
        private readonly StackPanel recentFeedPanel;

        private readonly AccountsPageView accountsPage;
        private readonly ActivityPageView activityPage;
        private readonly IntervalsPageView intervalsPage;
        private readonly SettingsPageView settingsPage;
        private readonly DiagnosticsPageView diagnosticsPage;
        private readonly UpdatesPageView updatesPage;

        private readonly Border toastBorder;
        private readonly TextBlock toastText;
        private readonly DispatcherTimer toastTimer;

        private string currentAutoActionKind = "StartWorker";
        private bool actionInFlight;
        private StatusViewModel lastVm;
        private DateTime lastMiniFeedWrite = DateTime.MinValue;

        internal readonly ScrollViewer MainScrollViewer;
        internal readonly Button RefreshButton;
        internal readonly TextBlock HeadlineText;
        internal readonly TextBlock BadgeText;
        internal readonly TextBlock GuidanceText;
        internal readonly TextBlock AutoConnectValue;
        internal readonly TextBlock AccountValue;
        internal readonly TextBlock LastCheckValue;
        internal readonly TextBlock WifiValue;
        internal readonly Expander TroubleshootingExpander;
        internal readonly TextBlock TechnicalDetailsText;

        private static readonly Dictionary<string, string> PageTitles = new Dictionary<string, string>
        {
            { "overview", "状态概览" },
            { "accounts", "账号管理" },
            { "activity", "连接记录" },
            { "intervals", "检测频率" },
            { "settings", "应用设置" },
            { "diagnostics", "故障排查" },
            { "updates", "软件更新" }
        };

        public StatusWindow(string root)
        {
            this.root = root;
            ActivePageKey = "overview";
            UiTheme.ApplyWindowDefaults(this, "AHU 校园网助手", 940, 640, 740, 500);
            ResizeMode = ResizeMode.CanResize;

            // Root 2-Column Shell: [212px Sidebar] | [* Content Area]
            var shellGrid = new Grid();
            shellGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(212) });
            shellGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            // =========================================================
            // LEFT NAVIGATION SIDEBAR
            // =========================================================
            var sidebarDock = new DockPanel { LastChildFill = true };

            // Brand Header (Top)
            var brandRow = new DockPanel { Margin = new Thickness(8, 6, 8, 16) };
            var logo = FluentIcons.CreateBrandLogo(36);
            logo.Margin = new Thickness(0, 0, 10, 0);
            DockPanel.SetDock(logo, Dock.Left);
            brandRow.Children.Add(logo);

            var brandTextStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var brandTitle = new TextBlock { Text = "AHU 校园网助手", FontSize = 13.5, FontWeight = FontWeights.Bold };
            brandTitle.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            brandTextStack.Children.Add(brandTitle);

            var brandSubRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 3, 0, 0) };
            var verText = new TextBlock { Text = ReleaseUpdates.VersionText, FontSize = 10, FontWeight = FontWeights.SemiBold };
            verText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.InfoText");
            var verChip = new Border
            {
                CornerRadius = new CornerRadius(4),
                Padding = new Thickness(5, 1, 5, 1),
                Margin = new Thickness(0, 0, 5, 0),
                Child = verText
            };
            verChip.SetResourceReference(Border.BackgroundProperty, "Brush.AccentSoft");
            var nativeLbl = new TextBlock { Text = "Windows 原生", FontSize = 10.5, VerticalAlignment = VerticalAlignment.Center };
            nativeLbl.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            brandSubRow.Children.Add(verChip);
            brandSubRow.Children.Add(nativeLbl);
            brandTextStack.Children.Add(brandSubRow);
            brandRow.Children.Add(brandTextStack);
            DockPanel.SetDock(brandRow, Dock.Top);
            sidebarDock.Children.Add(brandRow);

            // Sidebar Footer (Bottom: Updates + Theme Switcher + Daemon Pill)
            var footerStack = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
            footerStack.Children.Add(ThemeSystem.CreateDivider(new Thickness(2, 0, 2, 8)));

            sidebarUpdateDot = new Border
            {
                Width = 8,
                Height = 8,
                CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center,
                Visibility = Visibility.Collapsed,
                ToolTip = "发现官方新版本"
            };
            sidebarUpdateDot.SetResourceReference(Border.BackgroundProperty, "Brush.Accent");
            footerStack.Children.Add(CreateNavButton("updates", "软件更新", FluentIcons.Update, sidebarUpdateDot));

            // Compact 3-state theme switcher in sidebar footer
            var themeSegGrid = new Grid { Margin = new Thickness(0, 6, 0, 6) };
            themeSegGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            themeSegGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            themeSegGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            AddSidebarThemeBtn(themeSegGrid, 0, ThemePreference.Light, "浅色", "Fluent 浅色模式");
            AddSidebarThemeBtn(themeSegGrid, 1, ThemePreference.Dark, "深色", "Fluent 深色模式");
            AddSidebarThemeBtn(themeSegGrid, 2, ThemePreference.System, "自动", "跟随 Windows 系统深浅色");
            var themeBox = ThemeSystem.CreateSubtleBox(themeSegGrid, new Thickness(3), new Thickness(0, 2, 0, 6), 8);
            footerStack.Children.Add(themeBox);

            // Daemon Status Pill
            var daemonDock = new DockPanel { LastChildFill = true };
            sidebarDaemonToggleBtn = new Button
            {
                Width = 26,
                Height = 26,
                Padding = new Thickness(0),
                Style = ThemeSystem.CompactSecondaryButtonStyle,
                ToolTip = "暂停 / 恢复后台自动连接",
                VerticalAlignment = VerticalAlignment.Center,
                Content = FluentIcons.CreateIcon(FluentIcons.Pause, 12, "Brush.TextSecondary", 2.0)
            };
            sidebarDaemonToggleBtn.Click += (s, e) => TriggerAutoConnectAction();
            DockPanel.SetDock(sidebarDaemonToggleBtn, Dock.Right);
            daemonDock.Children.Add(sidebarDaemonToggleBtn);

            sidebarDaemonDot = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            sidebarDaemonHalo = new Border { Width = 18, Height = 18, CornerRadius = new CornerRadius(9), Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center, Child = sidebarDaemonDot };
            DockPanel.SetDock(sidebarDaemonHalo, Dock.Left);
            daemonDock.Children.Add(sidebarDaemonHalo);

            var daemonInfo = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) };
            sidebarDaemonText = new TextBlock { Text = "自动连接未运行", FontSize = 11.5, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis };
            sidebarDaemonText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            sidebarDaemonSub = new TextBlock { Text = "托盘常驻", FontSize = 10.5, TextTrimming = TextTrimming.CharacterEllipsis };
            sidebarDaemonSub.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            daemonInfo.Children.Add(sidebarDaemonText);
            daemonInfo.Children.Add(sidebarDaemonSub);
            daemonDock.Children.Add(daemonInfo);

            footerStack.Children.Add(ThemeSystem.CreateCard(daemonDock, new Thickness(9, 8, 8, 8), new Thickness(0), 9));
            DockPanel.SetDock(footerStack, Dock.Bottom);
            sidebarDock.Children.Add(footerStack);

            // Nav Sections (Middle)
            var navStack = new StackPanel();
            navStack.Children.Add(CreateNavSectionLabel("日常控制"));
            navStack.Children.Add(CreateNavButton("overview", "状态概览", FluentIcons.Overview, null));

            sidebarAccountBadgeText = new TextBlock { Text = "0", FontSize = 10.5, FontWeight = FontWeights.SemiBold };
            sidebarAccountBadgeText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            sidebarAccountBadge = new Border
            {
                CornerRadius = new CornerRadius(9),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(6, 0, 6, 1),
                VerticalAlignment = VerticalAlignment.Center,
                Visibility = Visibility.Collapsed,
                Child = sidebarAccountBadgeText
            };
            sidebarAccountBadge.SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
            sidebarAccountBadge.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            navStack.Children.Add(CreateNavButton("accounts", "账号管理", FluentIcons.Account, sidebarAccountBadge));
            navStack.Children.Add(CreateNavButton("activity", "连接记录", FluentIcons.History, null));

            var sec2 = CreateNavSectionLabel("策略与配置");
            sec2.Margin = new Thickness(10, 12, 10, 4);
            navStack.Children.Add(sec2);

            sidebarPresetBadgeText = new TextBlock { Text = "均衡", FontSize = 10.5, FontWeight = FontWeights.SemiBold };
            sidebarPresetBadgeText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            var presetBadge = new Border
            {
                CornerRadius = new CornerRadius(9),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(6, 0, 6, 1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = sidebarPresetBadgeText
            };
            presetBadge.SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
            presetBadge.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            navStack.Children.Add(CreateNavButton("intervals", "检测频率", FluentIcons.Sliders, presetBadge));
            navStack.Children.Add(CreateNavButton("settings", "应用设置", FluentIcons.Settings, null));
            navStack.Children.Add(CreateNavButton("diagnostics", "故障排查", FluentIcons.Diagnostics, null));

            sidebarDock.Children.Add(navStack);

            var sidebarBorder = new Border
            {
                BorderThickness = new Thickness(0, 0, 1, 0),
                Padding = new Thickness(10, 12, 10, 12),
                Child = sidebarDock
            };
            sidebarBorder.SetResourceReference(Border.BackgroundProperty, "Brush.SidebarBg");
            sidebarBorder.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            Grid.SetColumn(sidebarBorder, 0);
            shellGrid.Children.Add(sidebarBorder);

            // =========================================================
            // RIGHT MAIN CONTENT AREA
            // =========================================================
            var rightHost = new Grid();
            rightHost.SetResourceReference(Panel.BackgroundProperty, "Brush.ContentBg");
            rightHost.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rightHost.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            // Top Breadcrumb Bar
            var crumbBar = new DockPanel { Margin = new Thickness(24, 10, 24, 9) };
            var crumbLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var crumbApp = new TextBlock { Text = "AHU 校园网助手", FontSize = 12 };
            crumbApp.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            var crumbSep = new TextBlock { Text = "  /  ", FontSize = 12 };
            crumbSep.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            crumbCurrentText = new TextBlock { Text = "状态概览", FontSize = 12, FontWeight = FontWeights.SemiBold };
            crumbCurrentText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            crumbLeft.Children.Add(crumbApp);
            crumbLeft.Children.Add(crumbSep);
            crumbLeft.Children.Add(crumbCurrentText);
            crumbBar.Children.Add(crumbLeft);

            var crumbBorder = new Border { BorderThickness = new Thickness(0, 0, 0, 1), Child = crumbBar };
            crumbBorder.SetResourceReference(Border.BorderBrushProperty, "Brush.Divider");
            Grid.SetRow(crumbBorder, 0);
            rightHost.Children.Add(crumbBorder);

            // --- Build Page 1: Overview ---
            var overviewStack = new StackPanel();

            // 1A. Hero Card (flush 3px top semantic stripe + icon ring + headline/badge/guidance + 4-node pipeline + 3 core actions)
            var heroOuter = new StackPanel();
            heroTopStripe = new Border { Height = 3.5, CornerRadius = new CornerRadius(11, 11, 0, 0), Margin = new Thickness(-0.5, -0.5, -0.5, 0) };
            heroTopStripe.SetResourceReference(Border.BackgroundProperty, "Brush.Accent");
            heroOuter.Children.Add(heroTopStripe);

            var heroInner = new StackPanel { Margin = new Thickness(20, 18, 20, 16) };
            var heroTopGrid = new Grid { Margin = new Thickness(0, 0, 0, 14) };
            heroTopGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            heroTopGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            heroTopGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            heroIconRing = new Border
            {
                Width = 46,
                Height = 46,
                CornerRadius = new CornerRadius(12),
                BorderThickness = new Thickness(1),
                Margin = new Thickness(0, 0, 14, 0),
                VerticalAlignment = VerticalAlignment.Top,
                Child = FluentIcons.CreateIcon(FluentIcons.Check, 22, "Brush.Success", 2.2)
            };
            heroIconRing.SetResourceReference(Border.BackgroundProperty, "Brush.SuccessBg");
            heroIconRing.SetResourceReference(Border.BorderBrushProperty, "Brush.SuccessBorder");
            Grid.SetColumn(heroIconRing, 0);
            heroTopGrid.Children.Add(heroIconRing);

            var heroInfoStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            var heroHeadWrap = new WrapPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 4) };
            HeadlineText = new TextBlock
            {
                Text = "正在读取校园网状态...",
                FontSize = 18.5,
                FontWeight = FontWeights.Bold,
                TextWrapping = TextWrapping.Wrap,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 10, 0)
            };
            HeadlineText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            badgeBorder = ThemeSystem.CreateStatusPill("待检测", StatusTone.Neutral, out BadgeText);
            heroHeadWrap.Children.Add(HeadlineText);
            heroHeadWrap.Children.Add(badgeBorder);
            heroInfoStack.Children.Add(heroHeadWrap);

            GuidanceText = new TextBlock
            {
                Text = "正在获取最新网络与自动连接信息。",
                FontSize = 12.5,
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 19.5
            };
            GuidanceText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            heroInfoStack.Children.Add(GuidanceText);
            Grid.SetColumn(heroInfoStack, 1);
            heroTopGrid.Children.Add(heroInfoStack);

            var heroMetaRight = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Top };
            LastCheckValue = new TextBlock { Text = "尚未检测", FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) };
            LastCheckValue.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            RefreshButton = new Button
            {
                Width = 28,
                Height = 28,
                Padding = new Thickness(0),
                Style = ThemeSystem.CompactSecondaryButtonStyle,
                ToolTip = "刷新校园网与后台服务状态",
                Content = FluentIcons.CreateIcon(FluentIcons.Refresh, 13, "Brush.TextSecondary", 1.8)
            };
            RefreshButton.Click += (s, e) => { Program.RefreshStatus(this); ShowToast("已刷新校园网与后台服务状态"); };
            heroMetaRight.Children.Add(LastCheckValue);
            heroMetaRight.Children.Add(RefreshButton);
            Grid.SetColumn(heroMetaRight, 2);
            heroTopGrid.Children.Add(heroMetaRight);
            heroInner.Children.Add(heroTopGrid);

            // Inline busy banner
            busyText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap };
            busyText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.InfoText");
            busyBanner = new Border
            {
                CornerRadius = new CornerRadius(7),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(11, 7, 11, 7),
                Margin = new Thickness(0, 0, 0, 12),
                Visibility = Visibility.Collapsed,
                Child = busyText
            };
            busyBanner.SetResourceReference(Border.BackgroundProperty, "Brush.InfoBg");
            busyBanner.SetResourceReference(Border.BorderBrushProperty, "Brush.InfoBorder");
            heroInner.Children.Add(busyBanner);

            // 4-Node Visual Connection Pipeline
            pipelineControl = new ConnectionPipelineControl();
            heroInner.Children.Add(pipelineControl);

            // Focused Action Bar (ONLY 3 core network operations!)
            ActionWrapPanel = new WrapPanel { Orientation = Orientation.Horizontal };
            detectButton = CreateIconActionButton("检测校园网", FluentIcons.Search, true);
            detectButton.Margin = new Thickness(0, 0, 8, 4);
            detectButton.Click += (s, e) => RunAsyncCommand("Detect", "正在检测校园网状态，请稍候...");

            loginButton = CreateIconActionButton("登录校园网", FluentIcons.Login, false);
            loginButton.Margin = new Thickness(0, 0, 8, 4);
            loginButton.ToolTip = "使用已保存的账号密码在学校认证页登录一次。即使已在线也会提交。";
            loginButton.Click += (s, e) => RunAsyncCommand("Authenticate", "正在打开独立隐私认证页并填写账号密码…");

            wifiRetryButton = CreateIconActionButton("重试校园 Wi-Fi", FluentIcons.Wifi, false);
            wifiRetryButton.Margin = new Thickness(0, 0, 0, 4);
            wifiRetryButton.Click += (s, e) => RunAsyncCommand("ReconnectWifi", "正在请求 Windows 重连校园 Wi-Fi，请稍候...");

            ActionWrapPanel.Children.Add(detectButton);
            ActionWrapPanel.Children.Add(loginButton);
            ActionWrapPanel.Children.Add(wifiRetryButton);
            heroInner.Children.Add(ActionWrapPanel);

            heroOuter.Children.Add(heroInner);
            var heroCard = ThemeSystem.CreateCard(heroOuter, new Thickness(0), new Thickness(0, 0, 0, 14), 12);
            heroCard.ClipToBounds = true;
            overviewStack.Children.Add(heroCard);

            // 1B. 2x2 Bento Metric Cards
            var bentoGrid = new Grid { Margin = new Thickness(0, 0, 0, 14) };
            bentoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            bentoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
            bentoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            bentoGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            bentoGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(12) });
            bentoGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            // Card (0,0): 后台自动连接
            autoDot = CreateStatusDot();
            AutoConnectValue = new TextBlock { Text = "未运行", FontSize = 14, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
            AutoConnectValue.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            autoConnectActionButton = new Button { Content = "启动后台自动连接", Style = ThemeSystem.CompactSecondaryButtonStyle, MinHeight = 26 };
            autoConnectActionButton.Click += (s, e) => TriggerAutoConnectAction();
            var autoValRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 8) };
            autoValRow.Children.Add(autoDot);
            autoValRow.Children.Add(AutoConnectValue);
            autoCardFootLeft = ThemeSystem.CreateHintText("休眠唤醒检测：已开启");
            autoCardFootRight = ThemeSystem.CreateHintText("心跳 15s");
            var bentoAuto = BuildBentoCard("后台自动连接", autoConnectActionButton, autoValRow, autoCardFootLeft, autoCardFootRight);
            Grid.SetRow(bentoAuto, 0); Grid.SetColumn(bentoAuto, 0);
            bentoGrid.Children.Add(bentoAuto);

            // Card (0,2): 默认校园网账号
            accountDot = CreateStatusDot();
            AccountValue = new TextBlock { Text = "读取中...", FontSize = 14, FontWeight = FontWeights.SemiBold, FontFamily = ThemeSystem.MonoFont, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
            AccountValue.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            AccountButton = new Button { Content = "管理账号 →", Style = ThemeSystem.GhostButtonStyle };
            AccountButton.Click += (s, e) => NavigateTo("accounts");
            var accValRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 8) };
            accValRow.Children.Add(accountDot);
            accValRow.Children.Add(AccountValue);
            accountCardFootLeft = ThemeSystem.CreateHintText("DPAPI 当前用户加密保存");
            var accFootRight = ThemeSystem.CreateHintText("支持多账号切换");
            var bentoAcc = BuildBentoCard("默认校园网账号", AccountButton, accValRow, accountCardFootLeft, accFootRight);
            Grid.SetRow(bentoAcc, 0); Grid.SetColumn(bentoAcc, 2);
            bentoGrid.Children.Add(bentoAcc);

            // Card (2,0): 校园 Wi-Fi 辅助恢复
            SettingsButton = new Button { Content = "Wi-Fi 设置 →", Style = ThemeSystem.GhostButtonStyle };
            SettingsButton.Click += (s, e) => NavigateTo("settings");
            wifiCardTitleVal = new TextBlock { Text = "未指定校园 Wi-Fi", FontSize = 14, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 6, 0, 8) };
            wifiCardTitleVal.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            WifiValue = ThemeSystem.CreateHintText("空闲");
            wifiCardFootRight = ThemeSystem.CreateHintText("自动开 Wi-Fi：关");
            var bentoWifi = BuildBentoCard("校园 Wi-Fi 辅助恢复", SettingsButton, wifiCardTitleVal, WifiValue, wifiCardFootRight);
            Grid.SetRow(bentoWifi, 2); Grid.SetColumn(bentoWifi, 0);
            bentoGrid.Children.Add(bentoWifi);

            // Card (2,2): 检测频率策略
            IntervalsButton = new Button { Content = "调整频率 →", Style = ThemeSystem.GhostButtonStyle };
            IntervalsButton.Click += (s, e) => NavigateTo("intervals");
            presetCardVal = new TextBlock { Text = "均衡模式", FontSize = 14, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 8) };
            presetCardVal.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            presetCardDetail = ThemeSystem.CreateHintText("校园网 30 秒 · 公共互联网 180 秒");
            var presetRight = ThemeSystem.CreateHintText("即时生效");
            var bentoPreset = BuildBentoCard("检测频率策略", IntervalsButton, presetCardVal, presetCardDetail, presetRight);
            Grid.SetRow(bentoPreset, 2); Grid.SetColumn(bentoPreset, 2);
            bentoGrid.Children.Add(bentoPreset);

            overviewStack.Children.Add(bentoGrid);

            // 1C. Recent Activity Preview Card (Latest 3 sanitized events)
            var feedWrap = new StackPanel();
            var feedHead = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var allLogsBtn = new Button { Content = "查看全部记录 →", Style = ThemeSystem.GhostButtonStyle };
            allLogsBtn.Click += (s, e) => NavigateTo("activity");
            DockPanel.SetDock(allLogsBtn, Dock.Right);
            feedHead.Children.Add(allLogsBtn);
            var feedTitle = ThemeSystem.CreateSectionTitle("最近动态");
            feedTitle.Margin = new Thickness(0);
            feedHead.Children.Add(feedTitle);
            feedWrap.Children.Add(feedHead);

            recentFeedPanel = new StackPanel();
            feedWrap.Children.Add(recentFeedPanel);
            overviewStack.Children.Add(ThemeSystem.CreateCard(feedWrap, new Thickness(16, 13, 16, 13), new Thickness(0)));

            // --- Build Pages 2..7 ---
            accountsPage = new AccountsPageView(root, ShowToast, () => { Program.RefreshStatus(this); RefreshAccountBadge(); });
            activityPage = new ActivityPageView(root, ShowToast);
            intervalsPage = new IntervalsPageView(root, ShowToast, () => Program.RefreshStatus(this));
            settingsPage = new SettingsPageView(root, ShowToast, NavigateTo, () => Program.RefreshStatus(this));
            diagnosticsPage = new DiagnosticsPageView(root, ShowToast);
            updatesPage = new UpdatesPageView(ShowToast);

            // Keep TroubleshootingExpander & TechnicalDetailsText wired cleanly on Diagnostics page
            TechnicalDetailsText = diagnosticsPage.TechnicalDetailsMirror;
            var rawTechBox = new TextBlock { FontFamily = ThemeSystem.MonoFont, FontSize = 11.5, TextWrapping = TextWrapping.Wrap, LineHeight = 18 };
            rawTechBox.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            rawTechBox.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding("Text") { Source = TechnicalDetailsText });
            var rawExpHeader = new TextBlock { Text = "原始技术详情文本（供排查与复制）", FontSize = 12.5, FontWeight = FontWeights.SemiBold };
            rawExpHeader.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            TroubleshootingExpander = new Expander
            {
                Header = rawExpHeader,
                IsExpanded = false,
                Content = ThemeSystem.CreateSubtleBox(rawTechBox, new Thickness(10, 8, 10, 8), new Thickness(0, 8, 0, 0), 7)
            };
            var diagWrapper = new StackPanel();
            diagWrapper.Children.Add(diagnosticsPage);
            diagWrapper.Children.Add(ThemeSystem.CreateCard(TroubleshootingExpander, new Thickness(16, 12, 16, 12), new Thickness(0, 12, 0, 0)));

            pages["overview"] = overviewStack;
            pages["accounts"] = accountsPage;
            pages["intervals"] = intervalsPage;
            pages["settings"] = settingsPage;
            pages["diagnostics"] = diagWrapper;
            pages["updates"] = updatesPage;

            // Scrollable host for Overview/Accounts/Intervals/Settings/Diagnostics/Updates
            var scrollableContentHost = new Grid { Margin = new Thickness(24, 16, 24, 24) };
            foreach (var kv in pages)
            {
                kv.Value.Visibility = kv.Key == "overview" ? Visibility.Visible : Visibility.Collapsed;
                scrollableContentHost.Children.Add(kv.Value);
            }
            MainScrollViewer = new ScrollViewer
            {
                Content = scrollableContentHost,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            };

            // Full-height host for ActivityPageView so DataGrid stretches nicely
            var activityHost = new Border
            {
                Padding = new Thickness(24, 16, 24, 18),
                Visibility = Visibility.Collapsed,
                Child = activityPage
            };
            pages["activity"] = activityHost;

            var pageLayer = new Grid();
            pageLayer.Children.Add(MainScrollViewer);
            pageLayer.Children.Add(activityHost);

            // Floating Non-Blocking Toast Overlay (bottom-right)
            var toastRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var toastIcon = FluentIcons.CreateIconWithBrush(FluentIcons.Check, 14, ThemeSystem.FreezeBrush("#38BDF8"), 2.2);
            toastIcon.Margin = new Thickness(0, 0, 8, 0);
            toastText = new TextBlock { Text = "", FontSize = 12, FontWeight = FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center };
            toastText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.ToastText");
            toastRow.Children.Add(toastIcon);
            toastRow.Children.Add(toastText);
            toastBorder = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(14, 9, 16, 9),
                Margin = new Thickness(0, 0, 22, 18),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                Visibility = Visibility.Collapsed,
                IsHitTestVisible = false,
                Effect = ThemeSystem.CreateSoftShadow(18, 4, 0.25),
                Child = toastRow
            };
            toastBorder.SetResourceReference(Border.BackgroundProperty, "Brush.ToastBg");
            pageLayer.Children.Add(toastBorder);

            toastTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(2600) };
            toastTimer.Tick += (s, e) => { toastTimer.Stop(); toastBorder.Visibility = Visibility.Collapsed; };

            Grid.SetRow(pageLayer, 1);
            rightHost.Children.Add(pageLayer);

            Grid.SetColumn(rightHost, 1);
            shellGrid.Children.Add(rightHost);

            Content = shellGrid;

            UpdateNavVisualState();
            UpdateSidebarThemeVisuals();
            RefreshAccountBadge();

            ThemeSystem.ThemeChanged += OnThemeChanged;
            Closing += (s, e) =>
            {
                accountsPage.ConcealAll();
                if (Program.exitRequested) return;
                try
                {
                    var config = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(Program.ReadTextShared(Path.Combine(root, "config.json")));
                    if (Convert.ToBoolean(((Dictionary<string, object>)config["app"])["closeToTray"]))
                    {
                        e.Cancel = true;
                        Hide();
                        Program.WriteRuntimeDiagnosticSnapshot();
                    }
                    else { Program.OnStatusClosed(this); }
                }
                catch
                {
                    e.Cancel = true;
                    Hide();
                    Program.WriteRuntimeDiagnosticSnapshot();
                }
            };
            Closed += (s, e) =>
            {
                ThemeSystem.ThemeChanged -= OnThemeChanged;
                toastTimer.Stop();
                accountsPage.ConcealAll();
                IsPermanentlyClosed = true;
                Program.OnStatusClosed(this);
                Program.WriteRuntimeDiagnosticSnapshot();
            };
            Deactivated += (s, e) => accountsPage.ConcealAll();
            StateChanged += (s, e) => Program.WriteRuntimeDiagnosticSnapshot();
            IsVisibleChanged += (s, e) => Program.WriteRuntimeDiagnosticSnapshot();
            Activated += (s, e) => Program.WriteRuntimeDiagnosticSnapshot();
        }

        private static TextBlock CreateNavSectionLabel(string text)
        {
            var tb = new TextBlock
            {
                Text = text,
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(10, 4, 10, 4)
            };
            tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            return tb;
        }

        private Button CreateNavButton(string pageKey, string label, string iconPath, UIElement trailingBadge)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var activeBar = new Border
            {
                Width = 3,
                Height = 16,
                CornerRadius = new CornerRadius(1.5),
                Margin = new Thickness(-4, 0, 7, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Visibility = Visibility.Hidden
            };
            activeBar.SetResourceReference(Border.BackgroundProperty, "Brush.Accent");
            Grid.SetColumn(activeBar, 0);
            grid.Children.Add(activeBar);
            navActiveBars[pageKey] = activeBar;

            var icon = FluentIcons.CreateIcon(iconPath, 15, "Brush.TextSecondary", 1.75);
            icon.Margin = new Thickness(0, 0, 10, 0);
            icon.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(icon, 1);
            grid.Children.Add(icon);
            navIcons[pageKey] = icon;

            var text = new TextBlock { Text = label, FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(text, 2);
            grid.Children.Add(text);

            if (trailingBadge != null)
            {
                Grid.SetColumn(trailingBadge, 3);
                grid.Children.Add(trailingBadge);
            }

            var btn = new Button
            {
                Content = grid,
                Cursor = Cursors.Hand,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 1.5, 0, 1.5),
                BorderThickness = new Thickness(1),
                Background = Brushes.Transparent,
                BorderBrush = Brushes.Transparent
            };

            var tpl = new ControlTemplate(typeof(Button));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "nbd";
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(7));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Stretch);
            cp.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
            bd.AppendChild(cp);
            tpl.VisualTree = bd;

            var hover = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hover.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.NavHover"), "nbd"));
            tpl.Triggers.Add(hover);
            btn.Template = tpl;

            btn.Click += (s, e) => NavigateTo(pageKey);
            navButtons[pageKey] = btn;
            return btn;
        }

        private void AddSidebarThemeBtn(Grid grid, int col, ThemePreference pref, string label, string tip)
        {
            var btn = new Button
            {
                Content = label,
                ToolTip = tip,
                Style = ThemeSystem.FluentSegmentedButtonStyle,
                FontSize = 11,
                Padding = new Thickness(2, 4, 2, 4)
            };
            btn.Click += (s, e) =>
            {
                ThemeSystem.SetPreference(pref);
                Program.PersistThemePreferenceQuietly(pref);
                UpdateSidebarThemeVisuals();
                settingsPage.UpdateThemeButtons();
                ShowToast("主题已切换为：" + ThemeSystem.FormatPreferenceLabel(pref));
            };
            sidebarThemeBtns[pref] = btn;
            Grid.SetColumn(btn, col);
            grid.Children.Add(btn);
        }

        private void UpdateSidebarThemeVisuals()
        {
            foreach (var kv in sidebarThemeBtns)
            {
                bool active = kv.Key == ThemeSystem.CurrentPreference;
                kv.Value.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                if (active)
                {
                    kv.Value.SetResourceReference(Control.BackgroundProperty, "Brush.CardBg");
                    kv.Value.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
                    kv.Value.SetResourceReference(Control.BorderBrushProperty, "Brush.Border");
                }
                else
                {
                    kv.Value.Background = Brushes.Transparent;
                    kv.Value.BorderBrush = Brushes.Transparent;
                    kv.Value.SetResourceReference(Control.ForegroundProperty, "Brush.TextMuted");
                }
            }
        }

        private static Button CreateIconActionButton(string label, string iconPath, bool primary)
        {
            var stack = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var icon = FluentIcons.CreateIconWithBrush(iconPath, 14, primary ? Brushes.White : ThemeSystem.GetBrush("Brush.TextPrimary"), 1.85);
            icon.Margin = new Thickness(0, 0, 6, 0);
            var text = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center };
            stack.Children.Add(icon);
            stack.Children.Add(text);
            return new Button
            {
                Content = stack,
                Style = primary ? ThemeSystem.PrimaryButtonStyle : ThemeSystem.SecondaryButtonStyle,
                MinHeight = 34,
                Padding = new Thickness(14, 6, 14, 6),
                Tag = icon
            };
        }

        private static void UpdateActionButtonEmphasis(Button btn, bool primary)
        {
            btn.Style = primary ? ThemeSystem.PrimaryButtonStyle : ThemeSystem.SecondaryButtonStyle;
            var vb = btn.Tag as Viewbox;
            if (vb != null && vb.Child is System.Windows.Shapes.Path)
            {
                var path = (System.Windows.Shapes.Path)vb.Child;
                if (primary) path.Stroke = Brushes.White;
                else path.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "Brush.TextPrimary");
            }
        }

        private static Border BuildBentoCard(string label, Button actionBtn, UIElement mainValue, TextBlock footLeft, TextBlock footRight)
        {
            var stack = new StackPanel();
            var top = new DockPanel();
            DockPanel.SetDock(actionBtn, Dock.Right);
            top.Children.Add(actionBtn);
            var lbl = new TextBlock { Text = label, FontSize = 12, FontWeight = FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center };
            lbl.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            top.Children.Add(lbl);
            stack.Children.Add(top);

            stack.Children.Add(mainValue);

            var foot = new DockPanel();
            footRight.Margin = new Thickness(8, 0, 0, 0);
            DockPanel.SetDock(footRight, Dock.Right);
            foot.Children.Add(footRight);
            footLeft.TextTrimming = TextTrimming.CharacterEllipsis;
            footLeft.TextWrapping = TextWrapping.NoWrap;
            foot.Children.Add(footLeft);
            stack.Children.Add(foot);

            return ThemeSystem.CreateCard(stack, new Thickness(15, 13, 15, 13), new Thickness(0), 10);
        }

        private static Border CreateStatusDot()
        {
            return new Border
            {
                Width = 8,
                Height = 8,
                CornerRadius = new CornerRadius(4),
                Margin = new Thickness(0, 0, 7, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
        }

        internal void AttachUpdatesService(ReleaseUpdates updatesService, ReleaseInfo preloaded = null)
        {
            updatesPage.AttachService(updatesService, preloaded);
            if (preloaded != null && updatesService != null && updatesService.InstalledVersion != null && preloaded.Number > updatesService.InstalledVersion)
                sidebarUpdateDot.Visibility = Visibility.Visible;
        }

        internal void NotifyUpdateDiscovered(ReleaseInfo release)
        {
            if (release != null)
            {
                sidebarUpdateDot.Visibility = Visibility.Visible;
                updatesPage.AttachService(Program.UpdatesService, release);
            }
        }

        internal void UpdateRefreshIntervalSeconds(int seconds)
        {
            activityPage.UpdateRefreshInterval(seconds);
        }

        internal void NavigateTo(string pageKey)
        {
            if (String.IsNullOrEmpty(pageKey) || !pages.ContainsKey(pageKey)) pageKey = "overview";
            accountsPage.ConcealAll();
            ActivePageKey = pageKey;

            bool isActivity = pageKey == "activity";
            MainScrollViewer.Visibility = isActivity ? Visibility.Collapsed : Visibility.Visible;
            foreach (var kv in pages)
            {
                kv.Value.Visibility = kv.Key == pageKey ? Visibility.Visible : Visibility.Collapsed;
            }
            if (!isActivity) MainScrollViewer.ScrollToTop();

            string title;
            crumbCurrentText.Text = PageTitles.TryGetValue(pageKey, out title) ? title : "状态概览";
            UpdateNavVisualState();

            if (pageKey == "accounts") { accountsPage.Reload(); RefreshAccountBadge(); }
            else if (pageKey == "activity") activityPage.Reload(true);
            else if (pageKey == "intervals") intervalsPage.ReloadFromDisk();
            else if (pageKey == "settings") settingsPage.ReloadFromDisk();
            else if (pageKey == "diagnostics") diagnosticsPage.RefreshLogs();
            else if (pageKey == "updates") updatesPage.EnsureCheckedOnVisit();
        }

        private void UpdateNavVisualState()
        {
            foreach (var kv in navButtons)
            {
                bool active = kv.Key == ActivePageKey;
                Button b = kv.Value;
                b.FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium;
                if (active)
                {
                    b.SetResourceReference(Control.BackgroundProperty, "Brush.NavActiveBg");
                    b.SetResourceReference(Control.BorderBrushProperty, "Brush.NavActiveBorder");
                    b.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
                }
                else
                {
                    b.Background = Brushes.Transparent;
                    b.BorderBrush = Brushes.Transparent;
                    b.SetResourceReference(Control.ForegroundProperty, "Brush.TextSecondary");
                }
                navActiveBars[kv.Key].Visibility = active ? Visibility.Visible : Visibility.Hidden;
                var vb = navIcons[kv.Key];
                if (vb != null && vb.Child is System.Windows.Shapes.Path)
                {
                    ((System.Windows.Shapes.Path)vb.Child).SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, active ? "Brush.InfoText" : "Brush.TextSecondary");
                }
            }
        }

        internal void ShowToast(string message)
        {
            if (String.IsNullOrWhiteSpace(message)) return;
            toastText.Text = message;
            toastBorder.Visibility = Visibility.Visible;
            toastTimer.Stop();
            toastTimer.Start();
        }

        private void OnThemeChanged()
        {
            UpdateNavVisualState();
            UpdateSidebarThemeVisuals();
            if (lastVm != null) ApplyViewModel(lastVm);
            UpdateActionButtonEmphasis(wifiRetryButton, false);
        }

        private void RefreshAccountBadge()
        {
            int count = accountsPage.AccountCount;
            sidebarAccountBadgeText.Text = count.ToString(CultureInfo.InvariantCulture);
            sidebarAccountBadge.Visibility = count > 0 ? Visibility.Visible : Visibility.Collapsed;
            accountCardFootLeft.Text = count > 0 ? ("已保存 " + count + " 个 DPAPI 加密账号") : "尚未保存校园网账号";
        }

        private void TriggerAutoConnectAction()
        {
            if (currentAutoActionKind == "StartWorker")
            {
                Program.StartWorkerInteractive();
                Program.RefreshStatus(this);
            }
            else if (currentAutoActionKind == "Pause")
            {
                RunAsyncCommand("Pause", "正在暂停自动连接...");
            }
            else if (currentAutoActionKind == "Resume")
            {
                RunAsyncCommand("Resume", "正在恢复自动连接...");
            }
        }

        private void SetActionBusy(bool busy, string message)
        {
            actionInFlight = busy;
            detectButton.IsEnabled = !busy;
            loginButton.IsEnabled = !busy;
            wifiRetryButton.IsEnabled = !busy;
            autoConnectActionButton.IsEnabled = !busy;
            sidebarDaemonToggleBtn.IsEnabled = !busy;
            RefreshButton.IsEnabled = !busy;
            busyText.Text = message ?? "";
            busyBanner.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        }

        private void RunAsyncCommand(string action, string busyMessage)
        {
            if (actionInFlight) return;
            SetActionBusy(true, busyMessage);
            Program.EnterUserInteraction();
            ThreadPool.QueueUserWorkItem(_ =>
            {
                Program.CommandFeedback feedback = null;
                try
                {
                    feedback = Program.ExecuteCommandForFeedback(action, 10000);
                }
                finally
                {
                    Dispatcher.BeginInvoke(new Action(() =>
                    {
                        try
                        {
                            SetActionBusy(false, "");
                            Program.RefreshStatus(this);
                            if (feedback != null)
                            {
                                // Keep exact school portal replies & warnings visible in dialog; use crisp Toast for routine confirmations
                                if (action == "Authenticate" || feedback.Icon == MessageBoxImage.Warning)
                                    MessageBox.Show(this, feedback.Message, feedback.Title, MessageBoxButton.OK, feedback.Icon);
                                else
                                    ShowToast(feedback.Message.Replace("\n", " "));
                            }
                        }
                        finally
                        {
                            Program.LeaveUserInteraction();
                        }
                    }));
                }
            });
        }

        private static string SelectHeroIconPath(StatusViewModel vm)
        {
            if (vm == null) return FluentIcons.Alert;
            if (vm.RawNetworkStage == "ExternalAvailable")
            {
                bool campusVerified = vm.CampusWifiKind == "AhuPortal" || vm.CampusWifiKind == "AhuDot1x" || vm.AccessMedium == "Wired";
                return campusVerified ? FluentIcons.Check : FluentIcons.Globe;
            }
            if (vm.RawNetworkStage == "WaitingForNetwork") return FluentIcons.Wifi;
            if (vm.Tone == StatusTone.Success) return FluentIcons.Check;
            if (vm.Tone == StatusTone.Danger) return FluentIcons.Cross;
            return FluentIcons.Alert;
        }

        public void ApplyViewModel(StatusViewModel vm)
        {
            if (vm == null) return;
            lastVm = vm;
            SolidColorBrush accent, softBg, border, text;
            ThemeSystem.GetToneBrushes(vm.Tone, out accent, out softBg, out border, out text);

            heroTopStripe.Background = accent;
            heroIconRing.Background = softBg;
            heroIconRing.BorderBrush = border;
            heroIconRing.Child = FluentIcons.CreateIconWithBrush(SelectHeroIconPath(vm), 22, accent, 2.2);

            ThemeSystem.ApplyPillTone(badgeBorder, BadgeText, vm.Tone);
            BadgeText.Text = vm.BadgeText;
            HeadlineText.Text = vm.Headline;
            GuidanceText.Text = vm.SummaryGuidance;
            LastCheckValue.Text = vm.LastCheckLocalText;

            pipelineControl.Apply(vm);

            UpdateActionButtonEmphasis(loginButton, vm.HighlightLoginPrimary);
            UpdateActionButtonEmphasis(detectButton, !vm.HighlightLoginPrimary);
            UpdateActionButtonEmphasis(wifiRetryButton, false);

            // Auto-connect Bento card & Sidebar Daemon Pill
            SolidColorBrush autoAccent, autoSoft, autoBorder, autoText;
            ThemeSystem.GetToneBrushes(vm.AutoConnectTone, out autoAccent, out autoSoft, out autoBorder, out autoText);
            autoDot.Background = autoAccent;
            AutoConnectValue.Text = vm.AutoConnectText;
            autoConnectActionButton.Content = vm.AutoConnectActionLabel;
            currentAutoActionKind = vm.AutoConnectActionKind;
            autoCardFootLeft.Text = "休眠唤醒检测：" + (vm.CheckAfterResume ? "已开启" : "已关闭");
            autoCardFootRight.Text = "心跳 " + (vm.EffectiveHeartbeatSeconds > 0 ? vm.EffectiveHeartbeatSeconds : 15) + "s";

            sidebarDaemonDot.Background = autoAccent;
            sidebarDaemonHalo.Background = autoSoft;
            sidebarDaemonText.Text = vm.AutoConnectActionKind == "Pause" ? "自动连接运行中"
                : (vm.AutoConnectActionKind == "Resume" ? "自动连接已暂停" : "后台服务未运行");
            sidebarDaemonSub.Text = vm.AutoConnectActionKind == "Pause" ? "心跳正常 · 托盘常驻"
                : (vm.AutoConnectActionKind == "Resume" ? "点击右侧按钮恢复" : "点击右侧按钮启动");
            sidebarDaemonToggleBtn.Content = FluentIcons.CreateIcon(
                vm.AutoConnectActionKind == "Pause" ? FluentIcons.Pause : FluentIcons.Play,
                12, "Brush.TextSecondary", 2.0);
            sidebarDaemonToggleBtn.ToolTip = vm.AutoConnectActionLabel;

            // Account Bento card
            SolidColorBrush accAccent, accSoft, accBorder, accText;
            ThemeSystem.GetToneBrushes(vm.AccountTone, out accAccent, out accSoft, out accBorder, out accText);
            accountDot.Background = accAccent;
            AccountValue.Text = String.IsNullOrWhiteSpace(vm.DefaultUserName) ? vm.AccountStatusText : vm.DefaultUserName;

            // Wi-Fi Bento card
            wifiCardTitleVal.Text = String.IsNullOrWhiteSpace(vm.TargetWifiName) ? "由 Windows 管理" : vm.TargetWifiName;
            WifiValue.Text = vm.WifiStatusText;
            wifiCardFootRight.Text = "自动开 Wi-Fi：" + (vm.AutoEnableWifi ? "开" : "关");

            // Preset Bento card & Sidebar Preset Badge
            presetCardVal.Text = String.IsNullOrWhiteSpace(vm.PresetLabel) ? "均衡模式" : vm.PresetLabel;
            presetCardDetail.Text = String.IsNullOrWhiteSpace(vm.PresetDetailText) ? "校园网 30 秒 · 公共互联网 180 秒" : vm.PresetDetailText;
            sidebarPresetBadgeText.Text = presetCardVal.Text.Replace("模式", "");

            // Diagnostics page & Activity mini feed
            diagnosticsPage.ApplyViewModel(vm);
            RefreshOverviewRecentFeed();
            if (ActivePageKey == "activity") activityPage.ReloadIfChanged();
        }

        private void RefreshOverviewRecentFeed()
        {
            try
            {
                string logFile = Path.Combine(root, "campus-activity.log");
                DateTime wt = File.Exists(logFile) ? File.GetLastWriteTimeUtc(logFile) : DateTime.MinValue;
                if (wt == lastMiniFeedWrite && recentFeedPanel.Children.Count > 0) return;
                lastMiniFeedWrite = wt;
                recentFeedPanel.Children.Clear();
                var entries = ActivityEntry.ReadRecent(root);
                if (entries.Count == 0)
                {
                    var empty = ThemeSystem.CreateHintText("暂无连接动态。后台服务运行后将自动记录网络与认证事件。");
                    empty.Margin = new Thickness(0, 6, 0, 2);
                    recentFeedPanel.Children.Add(empty);
                    return;
                }
                int showCount = Math.Min(3, entries.Count);
                for (int i = 0; i < showCount; i++)
                {
                    ActivityEntry item = entries[i];
                    var row = new Grid { Margin = new Thickness(0, 6, 0, 6) };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(68) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(84) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var tm = new TextBlock
                    {
                        Text = item.Utc.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture),
                        FontFamily = ThemeSystem.MonoFont,
                        FontSize = 11.5,
                        VerticalAlignment = VerticalAlignment.Center
                    };
                    tm.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    Grid.SetColumn(tm, 0);
                    row.Children.Add(tm);

                    StatusTone catTone = item.Category == "校园网认证" ? StatusTone.Success
                        : (item.Category == "Wi-Fi" ? StatusTone.Info
                        : (item.Category == "网络检测" ? StatusTone.Warning : StatusTone.Neutral));
                    TextBlock catTb;
                    var catPill = ThemeSystem.CreateStatusPill(item.Category, catTone, out catTb);
                    catTb.FontSize = 10.5;
                    catPill.Padding = new Thickness(7, 1, 7, 1);
                    catPill.HorizontalAlignment = HorizontalAlignment.Left;
                    Grid.SetColumn(catPill, 1);
                    row.Children.Add(catPill);

                    var msg = new TextBlock
                    {
                        Text = item.Message,
                        FontSize = 12,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                        Margin = new Thickness(6, 0, 8, 0)
                    };
                    msg.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
                    Grid.SetColumn(msg, 2);
                    row.Children.Add(msg);

                    var src = new TextBlock { Text = item.Source, FontSize = 11, VerticalAlignment = VerticalAlignment.Center };
                    src.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    Grid.SetColumn(src, 3);
                    row.Children.Add(src);

                    recentFeedPanel.Children.Add(row);
                    if (i < showCount - 1) recentFeedPanel.Children.Add(ThemeSystem.CreateDivider(new Thickness(0)));
                }
            }
            catch { }
        }

        public void RefreshDiagnosticsPreview()
        {
            diagnosticsPage.RefreshLogs();
        }
    }

    internal sealed class SettingsWindow : Window
    {
        private readonly string root;
        internal readonly Dictionary<string, Control> Controls = new Dictionary<string, Control>();
        internal readonly ComboBox Profiles;
        internal readonly TextBlock IntervalsSummaryText;
        internal readonly Button OpenIntervalsButton;
        internal readonly Button WifiIntervalsLinkButton;
        internal readonly Button AdvancedIntervalsLinkButton;
        internal readonly Button SaveButton;
        internal readonly Button CancelButton;
        internal readonly ScrollViewer MainScrollViewer;
        internal readonly Expander AdvancedExpander;
        internal readonly List<string> GroupTitles = new List<string>();
        internal readonly TextBlock ErrorText;
        internal Dictionary<string, object> ConfigValues;
        internal readonly bool ConfigLoadedReliably;
        internal readonly string InitialLoadError;
        private readonly bool updateRegistry;

        private static readonly HashSet<string> AdvancedKeys = new HashSet<string>
        {
            "retentionDays", "maxFileSizeMb"
        };

        public SettingsWindow(string root, bool updateRegistry = true)
        {
            this.root = root;
            this.updateRegistry = updateRegistry;
            UiTheme.ApplyWindowDefaults(this, "设置 - AHU 校园网助手", 600, 640, 480, 460);
            ResizeMode = ResizeMode.CanResize;

            bool initialExisted;
            Dictionary<string, object> values;
            string initialLoadError;
            bool loadedOk = TryLoadExistingConfig(root, out initialExisted, out values, out initialLoadError);
            ConfigLoadedReliably = loadedOk;
            InitialLoadError = loadedOk ? null : (initialLoadError + " 为防止默认值覆盖原有设置，已禁止保存；请关闭并在恢复配置后重新打开窗口。");
            if (!loadedOk)
                values = new Dictionary<string, object>();
            var worker = EnsureSection(values, "worker");
            var app = EnsureSection(values, "app");
            var logging = EnsureSection(values, "logging");
            if (!loadedOk)
                values["__unreliableLoadError"] = InitialLoadError;
            ConfigValues = values;

            var defaults = new Dictionary<string, object>
            {
                { "retentionDays", 14 },
                { "maxFileSizeMb", 5 }
            };

            Action<StackPanel, string, string, string, Dictionary<string, object>, bool> addBool = (parent, key, label, hint, source, defaultVal) =>
            {
                bool checkedVal = defaultVal;
                if (source.ContainsKey(key) && source[key] != null)
                {
                    try { checkedVal = Convert.ToBoolean(source[key]); }
                    catch { checkedVal = defaultVal; }
                }
                var box = new CheckBox
                {
                    Content = label,
                    IsChecked = checkedVal,
                    Style = ThemeSystem.FluentToggleSwitchStyle,
                    Margin = new Thickness(0, 7, 0, String.IsNullOrEmpty(hint) ? 5 : 2)
                };
                Controls[key] = box;
                parent.Children.Add(box);
                if (!String.IsNullOrEmpty(hint))
                {
                    var h = UiTheme.CreateHintText(hint);
                    h.Margin = new Thickness(50, 0, 0, 6);
                    parent.Children.Add(h);
                }
            };

            Action<StackPanel, string, string, string, string, Dictionary<string, object>> addNumber = (parent, key, label, unit, rangeHint, source) =>
            {
                var rowGrid = new Grid { Margin = new Thickness(0, 6, 0, 4) };
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(36) });

                var labelStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
                labelStack.Children.Add(new TextBlock { Text = label, Foreground = UiTheme.TextPrimary, TextWrapping = TextWrapping.Wrap });
                if (!String.IsNullOrEmpty(rangeHint))
                    labelStack.Children.Add(UiTheme.CreateHintText(rangeHint));
                Grid.SetColumn(labelStack, 0);
                rowGrid.Children.Add(labelStack);

                object initial = (source.ContainsKey(key) && source[key] != null) ? source[key] : defaults[key];
                var box = new TextBox { Width = 88, Text = Convert.ToString(initial, CultureInfo.InvariantCulture) };
                UiTheme.StyleInputControl(box);
                box.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(box, 1);
                rowGrid.Children.Add(box);
                Controls[key] = box;

                var unitText = new TextBlock
                {
                    Text = unit,
                    Foreground = UiTheme.TextSecondary,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(8, 0, 0, 0)
                };
                Grid.SetColumn(unitText, 2);
                rowGrid.Children.Add(unitText);

                parent.Children.Add(rowGrid);
            };

            var contentStack = new StackPanel { Margin = new Thickness(20, 18, 20, 14) };

            // --- Group 1: 自动登录 ---
            GroupTitles.Add("自动登录");
            var autoLoginStack = new StackPanel();
            autoLoginStack.Children.Add(UiTheme.CreateSectionTitle("自动登录"));
            addBool(autoLoginStack, "enabled", "开启后台自动登录", "检测到校园网离线且无法上网时，自动尝试登录。", worker, true);
            addBool(autoLoginStack, "checkAfterResume", "电脑唤醒后立即检测校园网", "从睡眠或休眠恢复后主动检查一次网络状态。", worker, true);

            // Unified single entry point link for all detection/retry/timeout intervals
            var intervalLinkGrid = new Grid { Margin = new Thickness(0, 8, 0, 0) };
            intervalLinkGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            intervalLinkGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            IntervalsSummaryText = UiTheme.CreateHintText("");
            IntervalsSummaryText.VerticalAlignment = VerticalAlignment.Center;
            IntervalsSummaryText.Margin = new Thickness(0, 0, 10, 0);
            Grid.SetColumn(IntervalsSummaryText, 0);
            intervalLinkGrid.Children.Add(IntervalsSummaryText);

            OpenIntervalsButton = UiTheme.CreateCompactButton("打开检测间隔设置");
            OpenIntervalsButton.VerticalAlignment = VerticalAlignment.Center;
            OpenIntervalsButton.Click += (s, e) => OpenLinkedIntervals();
            Grid.SetColumn(OpenIntervalsButton, 1);
            intervalLinkGrid.Children.Add(OpenIntervalsButton);

            var intervalLinkBox = new Border
            {
                Background = UiTheme.SubtleBg,
                BorderBrush = UiTheme.DividerBrush,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 6, 0, 0),
                Child = intervalLinkGrid
            };
            autoLoginStack.Children.Add(intervalLinkBox);
            contentStack.Children.Add(UiTheme.CreateCard(autoLoginStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // --- Group 2: 校园 Wi-Fi ---
            GroupTitles.Add("校园 Wi-Fi");
            var wifiStack = new StackPanel();
            wifiStack.Children.Add(UiTheme.CreateSectionTitle("校园 Wi-Fi"));
            addBool(wifiStack, "reconnectWifi", "断网时自动尝试连接校园 Wi-Fi", "默认关闭（由 Windows 自行管理）；仅在无其他有效网络连接时尝试。", worker, false);

            wifiStack.Children.Add(new TextBlock
            {
                Text = "目标校园 Wi-Fi",
                Foreground = UiTheme.TextPrimary,
                Margin = new Thickness(0, 8, 0, 4)
            });
            Profiles = new ComboBox { IsEditable = false, Margin = new Thickness(0, 0, 0, 6), HorizontalAlignment = HorizontalAlignment.Stretch };
            UiTheme.StyleInputControl(Profiles);
            string currentProfile = Convert.ToString(worker.ContainsKey("targetWifiProfile") && worker["targetWifiProfile"] != null ? worker["targetWifiProfile"] : "");
            PopulateCampusWifiProfiles(Profiles, root, currentProfile);
            wifiStack.Children.Add(Profiles);
            var targetHint = UiTheme.CreateHintText("");
            Action refreshTargetHint = () =>
            {
                string selected = ExtractSelectedProfileName(Profiles);
                bool stored = new AHU.CampusNetwork.NativeCampusWlanReconnector(root).HasRememberedTarget(selected);
                if (String.Equals(selected, AHU.CampusNetwork.NativeCampusWlanReconnector.AhuDot1xProfileName, StringComparison.OrdinalIgnoreCase))
                {
                    bool hasDot1xCred = File.Exists(Path.Combine(root, "dot1x-credential.xml"));
                    targetHint.Text = (hasDot1xCred
                        ? "ahu.dot1x 使用 802.1X 无线认证，已配置独立 802.1X 账号（与 ahu.portal 网页账号独立）。"
                        : "ahu.dot1x 使用 802.1X 无线认证（无需网页登录），可在「账号管理 → ahu.dot1x」单独设置 802.1X 账号密码。") +
                        (stored ? " 已保存配置副本。" : "");
                }
                else if (String.Equals(selected, AHU.CampusNetwork.NativeCampusWlanReconnector.AhuPortalProfileName, StringComparison.OrdinalIgnoreCase))
                {
                    targetHint.Text = (stored ? "已加密保存 ahu.portal 配置副本（即使系统忘记也可临时重连）。" : "开启自动重连并保存后，将加密保留 ahu.portal 连接配置。") +
                        " 连上后自动使用「账号管理 → ahu.portal / 校园有线网」完成网页认证。";
                }
                else
                {
                    targetHint.Text = "仅保留校园 Wi-Fi（ahu.portal / ahu.dot1x），已自动过滤家庭 Wi-Fi 与手机热点。";
                }
            };
            Profiles.SelectionChanged += (s, e) => refreshTargetHint();
            refreshTargetHint();
            wifiStack.Children.Add(targetHint);

            addBool(wifiStack, "autoEnableWifiWhenNoBroadband", "无宽带时自动开启 Wi-Fi",
                "仅在开启上方自动重连、已选目标校园 Wi-Fi、未使用有线/宽带拨号且未开飞行模式时尝试开启系统 Wi-Fi 开关。", worker, false);

            var wifiTimingRow = new Grid { Margin = new Thickness(22, 6, 0, 2) };
            wifiTimingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            wifiTimingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var wifiTimingHint = UiTheme.CreateHintText("自动打开 Wi-Fi 延时、Wi-Fi 检测与重试间隔已统一迁移至「检测间隔」设置。");
            wifiTimingHint.VerticalAlignment = VerticalAlignment.Center;
            wifiTimingHint.Margin = new Thickness(0, 0, 8, 0);
            Grid.SetColumn(wifiTimingHint, 0);
            wifiTimingRow.Children.Add(wifiTimingHint);

            WifiIntervalsLinkButton = UiTheme.CreateCompactButton("调整检测间隔");
            WifiIntervalsLinkButton.VerticalAlignment = VerticalAlignment.Center;
            WifiIntervalsLinkButton.Click += (s, e) => OpenLinkedIntervals();
            Grid.SetColumn(WifiIntervalsLinkButton, 1);
            wifiTimingRow.Children.Add(WifiIntervalsLinkButton);
            wifiStack.Children.Add(wifiTimingRow);

            contentStack.Children.Add(UiTheme.CreateCard(wifiStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // --- Group 3: 启动与通知 ---
            GroupTitles.Add("启动与通知");
            var startupStack = new StackPanel();
            startupStack.Children.Add(UiTheme.CreateSectionTitle("启动与通知"));
            addBool(startupStack, "startWithWindows", "登录 Windows 时自动启动校园网助手托盘", "开机进入桌面后自动在右下角显示托盘图标。", app, false);
            addBool(startupStack, "loginScriptEnabled", "系统登录时运行一次校园网登录", "仅在登录 Windows 时尝试执行一次校园网登录，不常驻后台。", app, true);
            addBool(startupStack, "startWorkerOnLaunch", "打开托盘时自动启动后台持续自动连接", "在后台持续监测断网与唤醒，并按需自动登录校园网。", app, true);
            addBool(startupStack, "closeToTray", "关闭状态窗口时收起到托盘", "关闭窗口后，左键单击托盘图标即可重新打开。", app, true);
            addBool(startupStack, "showNotifications", "重要状态变化或异常时显示桌面通知", "如登录成功、账号被拒绝或 Wi-Fi 自动开启受阻时发出提醒。", app, true);
            addBool(startupStack, "checkForUpdates", "自动检查软件更新", "托盘在后台公共互联网可用时每天查询一次 GitHub 正式版。仅提醒，不自动下载安装。", app, true);
            var updateRow = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
            var checkButton = UiTheme.CreateCompactButton("检查更新");
            checkButton.Click += (s, e) => Program.OpenUpdates(this);
            DockPanel.SetDock(checkButton, Dock.Right);
            updateRow.Children.Add(checkButton);
            var versionHint = UiTheme.CreateHintText("当前版本  " + ReleaseUpdates.VersionText);
            versionHint.VerticalAlignment = VerticalAlignment.Center;
            updateRow.Children.Add(versionHint);
            startupStack.Children.Add(updateRow);
            contentStack.Children.Add(UiTheme.CreateCard(startupStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // --- Group 4: 高级选项（默认折叠） ---
            GroupTitles.Add("高级选项");
            var advStack = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
            addNumber(advStack, "retentionDays", "运行日志保留天数", "天", "默认 14 天，范围 1–365 天", logging);
            addNumber(advStack, "maxFileSizeMb", "单个日志文件大小上限", "MB", "默认 5 MB，范围 1–100 MB", logging);

            var advLinkRow = new Grid { Margin = new Thickness(0, 8, 0, 0) };
            advLinkRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            advLinkRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var advLinkHint = UiTheme.CreateHintText("失败重试上限、请求超时、开机网络等待、心跳与界面刷新已统一归入「检测间隔」。");
            advLinkHint.VerticalAlignment = VerticalAlignment.Center;
            advLinkHint.Margin = new Thickness(0, 0, 8, 0);
            Grid.SetColumn(advLinkHint, 0);
            advLinkRow.Children.Add(advLinkHint);

            AdvancedIntervalsLinkButton = UiTheme.CreateCompactButton("前往检测间隔");
            AdvancedIntervalsLinkButton.VerticalAlignment = VerticalAlignment.Center;
            AdvancedIntervalsLinkButton.Click += (s, e) => OpenLinkedIntervals();
            Grid.SetColumn(AdvancedIntervalsLinkButton, 1);
            advLinkRow.Children.Add(AdvancedIntervalsLinkButton);
            advStack.Children.Add(advLinkRow);

            AdvancedExpander = new Expander
            {
                Header = new TextBlock
                {
                    Text = "高级选项（日志保留与大小）",
                    FontSize = 13.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = UiTheme.TextPrimary
                },
                IsExpanded = false,
                Content = advStack
            };
            contentStack.Children.Add(UiTheme.CreateCard(AdvancedExpander, new Thickness(16, 12, 16, 12), new Thickness(0, 0, 0, 4)));

            RefreshIntervalsSummary();

            // --- Root Layout: Scrollable body + Fixed bottom action bar ---
            var rootGrid = new Grid();
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            MainScrollViewer = new ScrollViewer
            {
                Content = contentStack,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            };
            Grid.SetRow(MainScrollViewer, 0);
            rootGrid.Children.Add(MainScrollViewer);

            var footerPanel = new StackPanel();
            ErrorText = new TextBlock
            {
                Foreground = UiTheme.BrushFromHex("#C42B1C"),
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 8),
                Visibility = String.IsNullOrEmpty(InitialLoadError) ? Visibility.Collapsed : Visibility.Visible,
                Text = InitialLoadError ?? ""
            };
            footerPanel.Children.Add(ErrorText);

            var buttonBar = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            CancelButton = UiTheme.CreateSecondaryButton("取消");
            CancelButton.IsCancel = true;
            CancelButton.MinWidth = 84;
            CancelButton.Margin = new Thickness(0, 0, 8, 0);
            CancelButton.Click += (s, e) => Close();

            SaveButton = UiTheme.CreatePrimaryButton("保存设置");
            SaveButton.IsDefault = true;
            SaveButton.MinWidth = 100;
            SaveButton.IsEnabled = ConfigLoadedReliably;
            SaveButton.Click += (s, e) =>
            {
                string badKey;
                string error = Save(root, ConfigValues, Controls, Profiles, updateRegistry, out badKey);
                if (error == null)
                {
                    ErrorText.Visibility = Visibility.Collapsed;
                    string selected = ExtractSelectedProfileName(Profiles);
                    bool retain = ((CheckBox)Controls["reconnectWifi"]).IsChecked == true && !String.IsNullOrWhiteSpace(selected);
                    bool stored = new AHU.CampusNetwork.NativeCampusWlanReconnector(root).HasRememberedTarget(selected);
                    bool failed = retain ? !stored : File.Exists(Path.Combine(root, "wifi-target.bin"));
                    string feedback = !failed ? (retain ? "设置已保存。助手已加密保留所选 Wi-Fi 的连接配置。" : "设置已保存。") :
                        (retain ? "设置已保存，但暂时无法保留此 Wi-Fi 的连接配置。请先在 Windows 中连接一次，再保存设置。" :
                        "设置已保存，但助手未能删除 Wi-Fi 配置副本，请稍后再试。");
                    MessageBox.Show(this, feedback, "设置", MessageBoxButton.OK, failed ? MessageBoxImage.Warning : MessageBoxImage.Information);
                    Close();
                }
                else
                {
                    ErrorText.Text = error;
                    ErrorText.Visibility = Visibility.Visible;
                    if (!String.IsNullOrEmpty(badKey) && AdvancedKeys.Contains(badKey))
                        AdvancedExpander.IsExpanded = true;
                    if (!String.IsNullOrEmpty(badKey) && Controls.ContainsKey(badKey))
                    {
                        Controls[badKey].Focus();
                        Controls[badKey].BringIntoView();
                    }
                }
            };
            buttonBar.Children.Add(CancelButton);
            buttonBar.Children.Add(SaveButton);
            footerPanel.Children.Add(buttonBar);

            var footerBorder = new Border
            {
                Background = UiTheme.CardBg,
                BorderBrush = UiTheme.CardBorder,
                BorderThickness = new Thickness(0, 1, 0, 0),
                Padding = new Thickness(20, 12, 20, 12),
                Child = footerPanel
            };
            Grid.SetRow(footerBorder, 1);
            rootGrid.Children.Add(footerBorder);

            Content = rootGrid;
        }

        internal sealed class CampusWifiOption
        {
            internal readonly string Value;
            internal readonly string Label;
            internal CampusWifiOption(string value, string label) { Value = value ?? ""; Label = label ?? ""; }
            public override string ToString() { return Label; }
        }

        internal static string ExtractSelectedProfileName(ComboBox profiles)
        {
            if (profiles == null) return "";
            var opt = profiles.SelectedItem as CampusWifiOption;
            if (opt != null) return opt.Value ?? "";
            if (profiles.SelectedItem != null) return Convert.ToString(profiles.SelectedItem) ?? "";
            return profiles.Text ?? "";
        }

        internal static void PopulateCampusWifiProfiles(ComboBox combo, string rootPath, string currentProfile)
        {
            if (combo == null) return;
            combo.Items.Clear();

            var savedSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                foreach (string p in new AHU.CampusNetwork.NativeCampusWlanReconnector().GetSavedProfiles())
                {
                    if (!String.IsNullOrWhiteSpace(p)) savedSet.Add(p.Trim());
                }
            }
            catch { }

            string cur = (currentProfile ?? "").Trim();
            bool hasDot1xSaved = savedSet.Contains(AHU.CampusNetwork.NativeCampusWlanReconnector.AhuDot1xProfileName);
            bool hasDot1xCred = !String.IsNullOrWhiteSpace(rootPath) && File.Exists(Path.Combine(rootPath, "dot1x-credential.xml"));

            var options = new List<CampusWifiOption>();
            options.Add(new CampusWifiOption("", "不指定（关闭自动重连）"));
            options.Add(new CampusWifiOption(
                AHU.CampusNetwork.NativeCampusWlanReconnector.AhuPortalProfileName,
                "ahu.portal（网页认证 · 推荐）"));
            options.Add(new CampusWifiOption(
                AHU.CampusNetwork.NativeCampusWlanReconnector.AhuDot1xProfileName,
                (hasDot1xSaved || hasDot1xCred) ? "ahu.dot1x（802.1X 认证 · 已配置）" : "ahu.dot1x（802.1X 认证 · 独立账号）"));

            if (!String.IsNullOrEmpty(cur) &&
                !AHU.CampusNetwork.NativeCampusWlanReconnector.IsCampusWifiProfileName(cur))
            {
                options.Add(new CampusWifiOption(cur, cur + "（历史自定义配置）"));
            }

            CampusWifiOption matched = options[0];
            foreach (var opt in options)
            {
                combo.Items.Add(opt);
                if (String.Equals(opt.Value, cur, StringComparison.OrdinalIgnoreCase))
                    matched = opt;
            }
            combo.SelectedItem = matched;
        }

        private void OpenLinkedIntervals()
        {
            Program.OpenIntervalsDialog(this);
            RefreshIntervalsSummary();
        }

        internal void RefreshIntervalsSummary()
        {
            bool existed;
            Dictionary<string, object> latest;
            string loadErr;
            if (!TryLoadExistingConfig(root, out existed, out latest, out loadErr))
            {
                IntervalsSummaryText.Text = "现有配置文件暂时无法读取或格式异常，请先检查 config.json 后再调整检测间隔。";
                return;
            }
            var w = EnsureSection(latest, "worker");
            string modeLabel = IntervalsWindow.FormatPresetLabel(IntervalsWindow.ResolvePresetFromWorker(w));
            int campusSec = IntervalsWindow.ReadIntOrDefault(w, "checkIntervalSeconds", 30);
            int internetSec = IntervalsWindow.ReadIntOrDefault(w, "internetCheckSeconds", 180);
            int delaySec = IntervalsWindow.ReadIntOrDefault(w, "autoEnableWifiDelaySeconds", 0);
            IntervalsSummaryText.Text = "检测频率与超时已统一到「检测间隔」：当前为" + modeLabel +
                "（校园网 " + campusSec + " 秒 / 公共互联网 " + internetSec + " 秒 / 自动开 Wi-Fi 延时 " + delaySec + " 秒）。公共互联网检测" + Program.PublicInternetProbeNote + "。";
        }

        internal static bool TryLoadExistingConfig(string rootPath, out bool existed, out Dictionary<string, object> parsed, out string error)
        {
            existed = false;
            parsed = null;
            error = null;
            string cfgFile = Path.Combine(rootPath, "config.json");
            if (Directory.Exists(cfgFile))
            {
                existed = true;
                error = "配置文件路径异常（不是文件），为避免覆盖原有设置已取消保存。";
                return false;
            }
            if (!File.Exists(cfgFile))
            {
                existed = false;
                parsed = new Dictionary<string, object>();
                return true;
            }
            existed = true;
            string text;
            try
            {
                text = Program.ReadTextShared(cfgFile);
            }
            catch
            {
                error = "无法读取现有配置文件（可能正被其他程序占用或无访问权限），为避免覆盖原有设置与自动登录开关已取消保存，请稍后重试。";
                return false;
            }
            if (String.IsNullOrWhiteSpace(text))
            {
                error = "现有配置文件为空或损坏，为避免覆盖原有设置与自动登录开关已取消保存，请检查 config.json 后重试。";
                return false;
            }
            try
            {
                object rawObj = new JavaScriptSerializer().DeserializeObject(text);
                var dict = rawObj as Dictionary<string, object>;
                if (dict == null)
                {
                    error = "现有配置文件格式无效，为避免覆盖原有设置与自动登录开关已取消保存，请检查 config.json 后重试。";
                    return false;
                }
                object svObj;
                if (!dict.TryGetValue("schemaVersion", out svObj) || svObj == null)
                {
                    error = "现有配置文件缺少有效的 schemaVersion，为避免覆盖原有设置已取消保存。";
                    return false;
                }
                int sv;
                if (svObj is int) sv = (int)svObj;
                else if (svObj is long && (long)svObj >= Int32.MinValue && (long)svObj <= Int32.MaxValue) sv = (int)(long)svObj;
                else
                {
                    error = "现有配置文件 schemaVersion 必须为整数 1，为避免覆盖原有设置已取消保存。";
                    return false;
                }
                if (sv != 1)
                {
                    error = "现有配置文件版本不受支持，为避免覆盖原有设置已取消保存。";
                    return false;
                }
                object workerObj;
                if (!dict.TryGetValue("worker", out workerObj) || !(workerObj is Dictionary<string, object>))
                {
                    error = "现有配置文件缺少有效的 worker 配置段，为避免覆盖原有设置与自动登录开关已取消保存。";
                    return false;
                }
                object appObj;
                if (dict.TryGetValue("app", out appObj) && !(appObj is Dictionary<string, object>))
                {
                    error = "现有配置文件 app 配置段格式无效，为避免覆盖原有设置已取消保存。";
                    return false;
                }
                object logObj;
                if (dict.TryGetValue("logging", out logObj) && !(logObj is Dictionary<string, object>))
                {
                    error = "现有配置文件 logging 配置段格式无效，为避免覆盖原有设置已取消保存。";
                    return false;
                }
                parsed = dict;
                return true;
            }
            catch
            {
                error = "现有配置文件损坏或 JSON 解析失败，为避免覆盖原有设置与自动登录开关已取消保存，请检查 config.json 后重试。";
                return false;
            }
        }

        internal static Dictionary<string, object> LoadConfigDictionaryOrEmpty(string rootPath)
        {
            bool existed;
            Dictionary<string, object> parsed;
            string ignored;
            return TryLoadExistingConfig(rootPath, out existed, out parsed, out ignored) && parsed != null
                ? parsed : new Dictionary<string, object>();
        }

        internal static Dictionary<string, object> EnsureSection(Dictionary<string, object> rootDict, string name)
        {
            object existing;
            if (rootDict.TryGetValue(name, out existing) && existing is Dictionary<string, object>)
                return (Dictionary<string, object>)existing;
            var created = new Dictionary<string, object>();
            rootDict[name] = created;
            return created;
        }

        internal static void WriteValidatedConfigAtomic(string rootPath, Dictionary<string, object> values)
        {
            string path = Path.Combine(rootPath, "config.json");
            string candidatePath = Path.Combine(rootPath, ".cfg-" + Guid.NewGuid().ToString("N").Substring(0, 12) + ".json");
            string json = new JavaScriptSerializer().Serialize(values);
            Runspace rs;
            using (PowerShell ps = Program.CreateSanitizedPowerShell(out rs))
            {
                try
                {
                    ps.AddScript("$storage = Import-Module " + Program.PsQuote(Path.Combine(rootPath, "CampusStorage.psm1")) + " -PassThru -Force; " +
                        "$configModule = Import-Module " + Program.PsQuote(Path.Combine(rootPath, "CampusConfig.psm1")) + " -PassThru -Force; " +
                        "$candidate = " + Program.PsQuote(json) + " | ConvertFrom-Json; " +
                        "[IO.File]::WriteAllText(" + Program.PsQuote(candidatePath) + ", " + Program.PsQuote(json) + ", [Text.UTF8Encoding]::new($false)); " +
                        "$check = & $configModule { param($Path) Get-CampusConfig $Path } " + Program.PsQuote(candidatePath) + "; " +
                        "if ($check.State -ne 'Valid') { throw ('Invalid configuration: ' + $check.Failure) }; " +
                        "& $storage { param($Path, $Value) Write-CampusAtomicJson $Path $Value } " + Program.PsQuote(path) + " $candidate");
                    ps.Invoke();
                    if (ps.HadErrors) throw new InvalidOperationException(String.Join("; ", ps.Streams.Error.Select(e => e.Exception.GetBaseException().Message)));
                }
                finally { rs.Dispose(); try { if (File.Exists(candidatePath)) File.Delete(candidatePath); } catch { } }
            }
            AHU.CampusNetwork.CampusWindowsEventSource.PulseSignal("Config", path);
        }

        private static string ValidateNumericField(Dictionary<string, Control> controls, string key, string label, int min, int max, string unit, out int parsedValue)
        {
            parsedValue = 0;
            Control ctrl;
            if (!controls.TryGetValue(key, out ctrl) || !(ctrl is TextBox)) return null;
            string raw = (((TextBox)ctrl).Text ?? "").Trim();
            if (!Int32.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out parsedValue) || parsedValue < min || parsedValue > max)
                return "“" + label + "”需要填写 " + min + " 到 " + max + " 之间的整数（单位：" + unit + "）。";
            return null;
        }

        internal static string Save(string root, Dictionary<string, object> values, Dictionary<string, Control> controls, ComboBox profiles, bool updateRegistry)
        {
            string ignoredKey;
            return Save(root, values, controls, profiles, updateRegistry, out ignoredKey);
        }

        internal static string Save(string root, Dictionary<string, object> values, Dictionary<string, Control> controls, ComboBox profiles, bool updateRegistry, out string invalidKey)
        {
            invalidKey = null;
            if (values != null && values.ContainsKey("__unreliableLoadError"))
            {
                string initialErr = Convert.ToString(values["__unreliableLoadError"]);
                return String.IsNullOrWhiteSpace(initialErr)
                    ? "打开设置窗口时未能可靠读取现有配置，为防止默认值覆盖原配置已禁止保存，请关闭后重新打开窗口。"
                    : initialErr;
            }
            Mutex saveMutex = null;
            bool locked = false;
            try
            {
                int retentionDays, maxFileSizeMb;
                string err;

                err = ValidateNumericField(controls, "retentionDays", "运行日志保留天数", 1, 365, "天", out retentionDays);
                if (err != null) { invalidKey = "retentionDays"; return err; }

                err = ValidateNumericField(controls, "maxFileSizeMb", "单个日志文件大小上限", 1, 100, "MB", out maxFileSizeMb);
                if (err != null) { invalidKey = "maxFileSizeMb"; return err; }

                string profileName = ExtractSelectedProfileName(profiles);
                if (profileName.Length > 256)
                {
                    invalidKey = "targetWifiProfile";
                    return "目标校园 Wi-Fi 名称长度不能超过 256 个字符。";
                }

                saveMutex = new Mutex(false, Program.BuildRootScopedMutexName("ConfigSave", root));
                try { locked = saveMutex.WaitOne(5000); }
                catch (AbandonedMutexException) { locked = true; }
                if (!locked) return "配置文件正在被保存，请稍后重试。";

                // Always fail closed if an existing config.json cannot be reliably read or parsed.
                // Never fall back to empty defaults or stale in-memory snapshots.
                bool existed;
                Dictionary<string, object> latest;
                string loadErr;
                if (!TryLoadExistingConfig(root, out existed, out latest, out loadErr))
                    return loadErr;
                var worker = EnsureSection(latest, "worker");
                var app = EnsureSection(latest, "app");
                var logging = EnsureSection(latest, "logging");

                var workerKeys = new HashSet<string> { "enabled", "checkAfterResume", "reconnectWifi", "autoEnableWifiWhenNoBroadband", "targetWifiProfile" };
                var appKeys = new HashSet<string> { "startWithWindows", "loginScriptEnabled", "startWorkerOnLaunch", "closeToTray", "showNotifications", "checkForUpdates" };
                var loggingKeys = new HashSet<string> { "retentionDays", "maxFileSizeMb" };

                foreach (var pair in controls)
                {
                    object value;
                    if (pair.Value is CheckBox) value = ((CheckBox)pair.Value).IsChecked == true;
                    else
                    {
                        int numeric;
                        string raw = (((TextBox)pair.Value).Text ?? "").Trim();
                        value = Int32.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out numeric) ? (object)numeric : raw;
                    }
                    if (workerKeys.Contains(pair.Key)) worker[pair.Key] = value;
                    else if (appKeys.Contains(pair.Key)) app[pair.Key] = value;
                    else if (loggingKeys.Contains(pair.Key)) logging[pair.Key] = value;
                }

                if (profiles != null && controls.Count > 0)
                    worker["targetWifiProfile"] = profileName;
                latest["schemaVersion"] = 1;
                latest["worker"] = worker;
                latest["app"] = app;
                latest["logging"] = logging;

                WriteValidatedConfigAtomic(root, latest);

                if (controls.Count > 0)
                {
                    bool remember = worker.ContainsKey("reconnectWifi") && Convert.ToBoolean(worker["reconnectWifi"]);
                    new AHU.CampusNetwork.NativeCampusWlanReconnector(root).RememberTarget(remember ? profileName : "");
                }
                if (updateRegistry)
                {
                    string runName = Program.ResolveRunValueName(root);
                    string expectedExe = Path.GetFullPath(Path.Combine(root, "Tray\\CampusTray.exe"));
                    using (RegistryKey key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
                    {
                        string existing = Convert.ToString(key.GetValue(runName, "")).Trim('"');
                        if (app.ContainsKey("startWithWindows") && Convert.ToBoolean(app["startWithWindows"]))
                        {
                            if (!String.IsNullOrEmpty(existing) && !String.Equals(existing, expectedExe, StringComparison.OrdinalIgnoreCase))
                                throw new InvalidOperationException("自启动项被其他安装路径占用: " + runName);
                            key.SetValue(runName, "\"" + expectedExe + "\"");
                        }
                        else if (String.Equals(existing, expectedExe, StringComparison.OrdinalIgnoreCase))
                        {
                            key.DeleteValue(runName, false);
                        }
                    }
                }
                return null;
            }
            catch (Exception ex)
            {
                return TranslateSettingsSaveError(ex);
            }
            finally
            {
                if (locked && saveMutex != null) { try { saveMutex.ReleaseMutex(); } catch { } }
                if (saveMutex != null) saveMutex.Dispose();
            }
        }

        private static string TranslateSettingsSaveError(Exception ex)
        {
            string msg = ex != null ? (ex.Message ?? "") : "";
            if (msg.IndexOf("retry ordering", StringComparison.OrdinalIgnoreCase) >= 0)
                return "“连续失败最长重试等待”不能小于“失败后首次重试等待”。";
            if (msg.IndexOf("Invalid configuration", StringComparison.OrdinalIgnoreCase) >= 0)
                return "部分配置项数值超出允许范围，请检查输入后重试。";
            return Program.FormatFriendlyException(ex, "保存设置");
        }
    }

    internal sealed class IntervalsWindow : Window
    {
        internal sealed class PresetValues
        {
            public int WifiRadio;
            public int WifiConnect;
            public int WiredBroadband;
            public int CampusAuth;
            public int Internet;
            public double NetworkDebounce;
            public int AutoEnableWifiDelay;
            public int WifiRetryBase;
            public int AuthRetryBase;
        }

        internal static readonly PresetValues PowerSavingPreset = new PresetValues
        {
            WifiRadio = 30, WifiConnect = 30, WiredBroadband = 60,
            CampusAuth = 120, Internet = 600,
            NetworkDebounce = 3.0, AutoEnableWifiDelay = 0, WifiRetryBase = 120, AuthRetryBase = 120
        };

        internal static readonly PresetValues BalancedPreset = new PresetValues
        {
            WifiRadio = 10, WifiConnect = 15, WiredBroadband = 30,
            CampusAuth = 30, Internet = 180,
            NetworkDebounce = 2.5, AutoEnableWifiDelay = 0, WifiRetryBase = 60, AuthRetryBase = 60
        };

        internal static readonly PresetValues FastPreset = new PresetValues
        {
            WifiRadio = 5, WifiConnect = 5, WiredBroadband = 15,
            CampusAuth = 15, Internet = 60,
            NetworkDebounce = 1.0, AutoEnableWifiDelay = 0, WifiRetryBase = 30, AuthRetryBase = 30
        };

        private static readonly string[] BasicOrder = new[]
        {
            "wifiRadioCheckSeconds", "wifiConnectCheckSeconds", "wiredBroadbandCheckSeconds",
            "checkIntervalSeconds", "internetCheckSeconds",
            "networkChangeDebounceSeconds", "autoEnableWifiDelaySeconds", "wifiRetryBaseSeconds", "retryBaseSeconds"
        };

        private static readonly HashSet<string> AdvancedKeys = new HashSet<string>
        {
            "wifiEnablePollSeconds", "wifiEnableTimeoutSeconds", "wifiRetryMaxSeconds", "retryMaxSeconds",
            "requestTimeoutSeconds", "networkReadyTimeoutSeconds", "heartbeatIntervalSeconds", "uiRefreshIntervalSeconds"
        };

        private readonly string root;
        private readonly Dictionary<string, string> initialLegacyValues = new Dictionary<string, string>();
        private bool suppressPresetSwitch;

        internal readonly Dictionary<string, TextBox> Controls = new Dictionary<string, TextBox>();
        internal readonly Dictionary<string, TextBlock> FieldLabels = new Dictionary<string, TextBlock>();
        internal readonly Dictionary<string, TextBlock> FieldHints = new Dictionary<string, TextBlock>();
        internal readonly Dictionary<string, RadioButton> PresetButtons = new Dictionary<string, RadioButton>();
        internal readonly List<string> GroupTitles = new List<string>();
        internal readonly List<string> BasicFieldOrder = new List<string>();
        internal readonly TextBlock ModeHintText;
        internal readonly Expander AdvancedExpander;
        internal readonly ScrollViewer MainScrollViewer;
        internal readonly Button RestoreDefaultsButton;
        internal readonly Button CancelButton;
        internal readonly Button SaveButton;
        internal readonly TextBlock ErrorText;
        internal readonly bool ConfigLoadedReliably;
        internal readonly string InitialLoadError;
        internal string SelectedPreset { get; private set; }

        public IntervalsWindow(string root)
        {
            this.root = root;
            UiTheme.ApplyWindowDefaults(this, "检测间隔 - AHU 校园网助手", 640, 680, 480, 460);
            ResizeMode = ResizeMode.CanResize;

            bool ivExisted;
            Dictionary<string, object> loaded;
            string ivLoadError;
            bool ivLoadedOk = SettingsWindow.TryLoadExistingConfig(root, out ivExisted, out loaded, out ivLoadError);
            ConfigLoadedReliably = ivLoadedOk;
            InitialLoadError = ivLoadedOk ? null : (ivLoadError + " 为防止默认值覆盖原有设置，已禁止保存；请关闭并在恢复配置后重新打开窗口。");
            if (!ivLoadedOk)
                loaded = new Dictionary<string, object>();
            var worker = SettingsWindow.EnsureSection(loaded, "worker");
            var app = SettingsWindow.EnsureSection(loaded, "app");

            var contentStack = new StackPanel { Margin = new Thickness(20, 18, 20, 14) };

            // --- Mode Preset Card ---
            var modeStack = new StackPanel();
            modeStack.Children.Add(UiTheme.CreateSectionTitle("检测模式"));
            var modeWrap = new WrapPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 6) };
            string radioGroupName = "IntervalPresetGroup_" + Guid.NewGuid().ToString("N");
            Action<string, string, string> addModeOption = (key, title, desc) =>
            {
                var rb = new RadioButton
                {
                    GroupName = radioGroupName,
                    Style = ThemeSystem.FluentPresetCardStyle,
                    Margin = new Thickness(0, 0, 8, 6),
                    Padding = new Thickness(12, 7, 12, 7),
                    Content = title,
                    ToolTip = desc
                };
                rb.Checked += (s, e) =>
                {
                    if (suppressPresetSwitch) return;
                    SelectedPreset = key;
                    if (key == "powerSaving") ApplyPreset(PowerSavingPreset, "powerSaving");
                    else if (key == "balanced") ApplyPreset(BalancedPreset, "balanced");
                    else if (key == "fast") ApplyPreset(FastPreset, "fast");
                    else UpdateModeHint("custom");
                };
                PresetButtons[key] = rb;
                modeWrap.Children.Add(rb);
            };
            addModeOption("powerSaving", "节能", "更低唤醒频率，减少后台检测与网络请求");
            addModeOption("balanced", "均衡（默认）", "兼顾响应速度与低资源占用，推荐日常使用");
            addModeOption("fast", "快速", "更高检测频率，适合容易掉线的无线环境");
            addModeOption("custom", "自定义", "修改任一预设参数后自动切换为自定义");
            modeStack.Children.Add(modeWrap);

            ModeHintText = UiTheme.CreateHintText("");
            modeStack.Children.Add(ModeHintText);
            contentStack.Children.Add(UiTheme.CreateCard(modeStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            Action<StackPanel, string, string, string, string, bool> addIntervalRow = (parent, key, label, hint, initialText, isBasic) =>
            {
                var rowGrid = new Grid { Margin = new Thickness(0, 6, 0, 4) };
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });

                var labelStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
                var labelText = new TextBlock { Text = label, Foreground = UiTheme.TextPrimary, TextWrapping = TextWrapping.Wrap };
                FieldLabels[key] = labelText;
                labelStack.Children.Add(labelText);
                if (!String.IsNullOrEmpty(hint))
                {
                    var hintText = UiTheme.CreateHintText(hint);
                    FieldHints[key] = hintText;
                    labelStack.Children.Add(hintText);
                }
                Grid.SetColumn(labelStack, 0);
                rowGrid.Children.Add(labelStack);

                var box = new TextBox { Width = 88, Text = initialText };
                UiTheme.StyleInputControl(box);
                box.VerticalAlignment = VerticalAlignment.Center;
                if (isBasic)
                {
                    BasicFieldOrder.Add(key);
                    box.TextChanged += (s, e) =>
                    {
                        if (suppressPresetSwitch) return;
                        if (SelectedPreset != "custom")
                        {
                            suppressPresetSwitch = true;
                            try
                            {
                                SelectedPreset = "custom";
                                PresetButtons["custom"].IsChecked = true;
                                UpdateModeHint("custom");
                            }
                            finally { suppressPresetSwitch = false; }
                        }
                    };
                }
                Grid.SetColumn(box, 1);
                rowGrid.Children.Add(box);
                Controls[key] = box;

                var unitText = new TextBlock
                {
                    Text = "秒",
                    Foreground = UiTheme.TextSecondary,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(8, 0, 0, 0)
                };
                Grid.SetColumn(unitText, 2);
                rowGrid.Children.Add(unitText);

                parent.Children.Add(rowGrid);
            };

            // --- Group 1: 网络检测 ---
            GroupTitles.Add("网络检测");
            var netStack = new StackPanel();
            netStack.Children.Add(UiTheme.CreateSectionTitle("网络检测"));
            addIntervalRow(netStack, "wifiRadioCheckSeconds", "Wi-Fi 开关检测间隔",
                "仅本地检查无线开关状态，不顺带请求学校或公共互联网（2–300 秒）",
                ReadIntOrDefault(worker, "wifiRadioCheckSeconds", BalancedPreset.WifiRadio).ToString(CultureInfo.InvariantCulture), true);
            addIntervalRow(netStack, "wifiConnectCheckSeconds", "Wi-Fi 连接检测间隔",
                "断网时检查无线连接与重连状态的周期（2–300 秒）",
                ReadIntOrDefault(worker, "wifiConnectCheckSeconds", BalancedPreset.WifiConnect).ToString(CultureInfo.InvariantCulture), true);
            addIntervalRow(netStack, "wiredBroadbandCheckSeconds", "有线及宽带检测间隔",
                "本地检查有线网卡与宽带拨号，避免抢占正在使用的网络（5–600 秒）",
                ReadIntOrDefault(worker, "wiredBroadbandCheckSeconds", BalancedPreset.WiredBroadband).ToString(CultureInfo.InvariantCulture), true);
            contentStack.Children.Add(UiTheme.CreateCard(netStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // --- Group 2: 校园网检测 ---
            GroupTitles.Add("校园网检测");
            var campusStack = new StackPanel();
            campusStack.Children.Add(UiTheme.CreateSectionTitle("校园网检测"));
            addIntervalRow(campusStack, "checkIntervalSeconds", "校园网认证状态检测间隔",
                "检查学校认证页是否在线的常规周期（15–3600 秒）",
                ReadIntOrDefault(worker, "checkIntervalSeconds", BalancedPreset.CampusAuth).ToString(CultureInfo.InvariantCulture), true);
            addIntervalRow(campusStack, "internetCheckSeconds", "公共互联网连通性检测间隔",
                Program.PublicInternetProbeNote + "。网络稳定时复核公共互联网连通性的周期，减少多余请求（30–3600 秒）",
                ReadIntOrDefault(worker, "internetCheckSeconds", BalancedPreset.Internet).ToString(CultureInfo.InvariantCulture), true);
            contentStack.Children.Add(UiTheme.CreateCard(campusStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // --- Group 3: 自动恢复 ---
            GroupTitles.Add("自动恢复");
            var recoveryStack = new StackPanel();
            recoveryStack.Children.Add(UiTheme.CreateSectionTitle("自动恢复"));
            addIntervalRow(recoveryStack, "networkChangeDebounceSeconds", "网络变化等待时间",
                "Wi-Fi 变化、网卡地址变更或系统唤醒后的合并防抖等待，支持小数（0.5–30 秒）",
                FormatDouble(ReadDoubleOrDefault(worker, "networkChangeDebounceSeconds", BalancedPreset.NetworkDebounce)), true);
            addIntervalRow(recoveryStack, "autoEnableWifiDelaySeconds", "自动打开 Wi-Fi 延时",
                "Wi-Fi 软件关闭且无宽带时等待多久再自动开启，0 为立即开启（0–3600 秒）",
                ReadIntOrDefault(worker, "autoEnableWifiDelaySeconds", BalancedPreset.AutoEnableWifiDelay).ToString(CultureInfo.InvariantCulture), true);
            addIntervalRow(recoveryStack, "wifiRetryBaseSeconds", "Wi-Fi 首次失败重试间隔",
                "自动连接校园 Wi-Fi 失败后的首次等待时间（10–1800 秒）",
                ReadIntOrDefault(worker, "wifiRetryBaseSeconds", BalancedPreset.WifiRetryBase).ToString(CultureInfo.InvariantCulture), true);
            string initRetryBase = ReadIntOrDefault(worker, "retryBaseSeconds", BalancedPreset.AuthRetryBase).ToString(CultureInfo.InvariantCulture);
            addIntervalRow(recoveryStack, "retryBaseSeconds", "登录首次失败重试间隔",
                "校园网自动登录未成功后的首次重试等待时间（10–3600 秒）",
                initRetryBase, true);
            contentStack.Children.Add(UiTheme.CreateCard(recoveryStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // --- Group 4: 高级设置（默认折叠） ---
            GroupTitles.Add("高级设置");
            var advStack = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
            addIntervalRow(advStack, "wifiEnablePollSeconds", "Wi-Fi 开启确认轮询",
                "请求打开 Wi-Fi 后确认开关已就绪的轮询周期（默认 2 秒，范围 1–10 秒）",
                ReadIntOrDefault(worker, "wifiEnablePollSeconds", 2).ToString(CultureInfo.InvariantCulture), false);
            addIntervalRow(advStack, "wifiEnableTimeoutSeconds", "Wi-Fi 开启超时",
                "等待系统确认 Wi-Fi 开关开启的最长时间（默认 15 秒，范围 5–60 秒）",
                ReadIntOrDefault(worker, "wifiEnableTimeoutSeconds", 15).ToString(CultureInfo.InvariantCulture), false);
            addIntervalRow(advStack, "wifiRetryMaxSeconds", "Wi-Fi 最大重试间隔",
                "Wi-Fi 连续失败退避等待上限，不可小于首次重试（默认 240 秒，范围 60–1800 秒）",
                ReadIntOrDefault(worker, "wifiRetryMaxSeconds", 240).ToString(CultureInfo.InvariantCulture), false);
            string initRetryMax = ReadIntOrDefault(worker, "retryMaxSeconds", 900).ToString(CultureInfo.InvariantCulture);
            addIntervalRow(advStack, "retryMaxSeconds", "认证最大重试间隔",
                "校园网认证连续失败退避等待上限，不可小于首次重试（默认 900 秒，范围 60–3600 秒）",
                initRetryMax, false);
            string initReqTimeout = ReadIntOrDefault(worker, "requestTimeoutSeconds", 10).ToString(CultureInfo.InvariantCulture);
            addIntervalRow(advStack, "requestTimeoutSeconds", "请求超时",
                "单次校园网检测或登录请求的超时上限（默认 10 秒，范围 3–60 秒）",
                initReqTimeout, false);
            string initNetReady = ReadIntOrDefault(worker, "networkReadyTimeoutSeconds", 120).ToString(CultureInfo.InvariantCulture);
            addIntervalRow(advStack, "networkReadyTimeoutSeconds", "开机网络等待",
                "开机一次登录等待网络就绪的最长时间（默认 120 秒，范围 15–600 秒）",
                initNetReady, false);
            addIntervalRow(advStack, "heartbeatIntervalSeconds", "后台心跳",
                "后台服务更新独立心跳文件的周期，托盘失联判定会自动适配（默认 15 秒，范围 5–60 秒）",
                ReadIntOrDefault(worker, "heartbeatIntervalSeconds", 15).ToString(CultureInfo.InvariantCulture), false);
            addIntervalRow(advStack, "uiRefreshIntervalSeconds", "主界面刷新",
                "主窗口与托盘自动刷新的周期（默认 5 秒，范围 2–60 秒）",
                ReadIntOrDefault(app, "uiRefreshIntervalSeconds", 5).ToString(CultureInfo.InvariantCulture), false);

            // Track historical legacy values that were valid in older versions so untouched legacy fields remain compatible on save.
            RecordLegacyIfOutsideUiRange("retryBaseSeconds", initRetryBase, 10, 3600, 1, 86400);
            RecordLegacyIfOutsideUiRange("retryMaxSeconds", initRetryMax, 60, 3600, 1, 86400);
            RecordLegacyIfOutsideUiRange("requestTimeoutSeconds", initReqTimeout, 3, 60, 1, 60);
            RecordLegacyIfOutsideUiRange("networkReadyTimeoutSeconds", initNetReady, 15, 600, 1, 3600);

            AdvancedExpander = new Expander
            {
                Header = new TextBlock
                {
                    Text = "高级设置（开启确认、重试上限、超时、心跳与刷新）",
                    FontSize = 13.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = UiTheme.TextPrimary
                },
                IsExpanded = false,
                Content = advStack
            };
            contentStack.Children.Add(UiTheme.CreateCard(AdvancedExpander, new Thickness(16, 12, 16, 12), new Thickness(0, 0, 0, 4)));

            // Initialize mode selection from loaded config
            string initialPreset = ResolvePresetFromWorker(worker);
            suppressPresetSwitch = true;
            try
            {
                SelectedPreset = initialPreset;
                PresetButtons[initialPreset].IsChecked = true;
                UpdateModeHint(initialPreset);
            }
            finally { suppressPresetSwitch = false; }

            // --- Root Layout: Scrollable body + Fixed bottom action bar ---
            var rootGrid = new Grid();
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            MainScrollViewer = new ScrollViewer
            {
                Content = contentStack,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            };
            Grid.SetRow(MainScrollViewer, 0);
            rootGrid.Children.Add(MainScrollViewer);

            var footerPanel = new StackPanel();
            ErrorText = new TextBlock
            {
                Foreground = UiTheme.BrushFromHex("#C42B1C"),
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 8),
                Visibility = String.IsNullOrEmpty(InitialLoadError) ? Visibility.Collapsed : Visibility.Visible,
                Text = InitialLoadError ?? ""
            };
            footerPanel.Children.Add(ErrorText);

            var footerRow = new DockPanel { LastChildFill = false };
            RestoreDefaultsButton = UiTheme.CreateSecondaryButton("恢复默认");
            RestoreDefaultsButton.MinWidth = 88;
            RestoreDefaultsButton.IsEnabled = ConfigLoadedReliably;
            RestoreDefaultsButton.Click += (s, e) => RestoreDefaults();
            DockPanel.SetDock(RestoreDefaultsButton, Dock.Left);
            footerRow.Children.Add(RestoreDefaultsButton);

            var rightButtons = new StackPanel { Orientation = Orientation.Horizontal };
            CancelButton = UiTheme.CreateSecondaryButton("取消");
            CancelButton.IsCancel = true;
            CancelButton.MinWidth = 84;
            CancelButton.Margin = new Thickness(0, 0, 8, 0);
            CancelButton.Click += (s, e) => Close();

            SaveButton = UiTheme.CreatePrimaryButton("保存");
            SaveButton.IsDefault = true;
            SaveButton.MinWidth = 92;
            SaveButton.IsEnabled = ConfigLoadedReliably;
            SaveButton.Click += (s, e) =>
            {
                string badKey;
                string error = TrySaveForTest(out badKey);
                if (error == null)
                {
                    ErrorText.Visibility = Visibility.Collapsed;
                    Program.ApplyUiRefreshInterval(SettingsWindow.LoadConfigDictionaryOrEmpty(root));
                    MessageBox.Show(this, "检测间隔已保存并即时生效，无需重启。", "检测间隔", MessageBoxButton.OK, MessageBoxImage.Information);
                    if (System.Windows.Interop.ComponentDispatcher.IsThreadModal) DialogResult = true;
                    Close();
                }
                else
                {
                    ErrorText.Text = error;
                    ErrorText.Visibility = Visibility.Visible;
                    if (!String.IsNullOrEmpty(badKey) && AdvancedKeys.Contains(badKey))
                        AdvancedExpander.IsExpanded = true;
                    if (!String.IsNullOrEmpty(badKey) && Controls.ContainsKey(badKey))
                    {
                        Controls[badKey].Focus();
                        Controls[badKey].BringIntoView();
                    }
                }
            };
            rightButtons.Children.Add(CancelButton);
            rightButtons.Children.Add(SaveButton);
            DockPanel.SetDock(rightButtons, Dock.Right);
            footerRow.Children.Add(rightButtons);
            footerPanel.Children.Add(footerRow);

            var footerBorder = new Border
            {
                Background = UiTheme.CardBg,
                BorderBrush = UiTheme.CardBorder,
                BorderThickness = new Thickness(0, 1, 0, 0),
                Padding = new Thickness(20, 12, 20, 12),
                Child = footerPanel
            };
            Grid.SetRow(footerBorder, 1);
            rootGrid.Children.Add(footerBorder);

            Content = rootGrid;
        }

        private void RecordLegacyIfOutsideUiRange(string key, string text, int uiMin, int uiMax, int legacyMin, int legacyMax)
        {
            int val;
            if (Int32.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out val))
            {
                if ((val < uiMin || val > uiMax) && val >= legacyMin && val <= legacyMax)
                    initialLegacyValues[key] = text;
            }
        }

        internal void SelectPreset(string presetKey)
        {
            if (!PresetButtons.ContainsKey(presetKey)) return;
            PresetButtons[presetKey].IsChecked = true;
        }

        internal string TrySaveForTest(out string invalidKey)
        {
            if (!ConfigLoadedReliably)
            {
                invalidKey = null;
                return InitialLoadError;
            }
            return Save(root, SelectedPreset, Controls, initialLegacyValues, out invalidKey);
        }

        private void ApplyPreset(PresetValues preset, string presetKey)
        {
            suppressPresetSwitch = true;
            try
            {
                SelectedPreset = presetKey;
                Controls["wifiRadioCheckSeconds"].Text = preset.WifiRadio.ToString(CultureInfo.InvariantCulture);
                Controls["wifiConnectCheckSeconds"].Text = preset.WifiConnect.ToString(CultureInfo.InvariantCulture);
                Controls["wiredBroadbandCheckSeconds"].Text = preset.WiredBroadband.ToString(CultureInfo.InvariantCulture);
                Controls["checkIntervalSeconds"].Text = preset.CampusAuth.ToString(CultureInfo.InvariantCulture);
                Controls["internetCheckSeconds"].Text = preset.Internet.ToString(CultureInfo.InvariantCulture);
                Controls["networkChangeDebounceSeconds"].Text = FormatDouble(preset.NetworkDebounce);
                Controls["autoEnableWifiDelaySeconds"].Text = preset.AutoEnableWifiDelay.ToString(CultureInfo.InvariantCulture);
                Controls["wifiRetryBaseSeconds"].Text = preset.WifiRetryBase.ToString(CultureInfo.InvariantCulture);
                Controls["retryBaseSeconds"].Text = preset.AuthRetryBase.ToString(CultureInfo.InvariantCulture);
                if (PresetButtons.ContainsKey(presetKey)) PresetButtons[presetKey].IsChecked = true;
                UpdateModeHint(presetKey);
                if (ConfigLoadedReliably) ErrorText.Visibility = Visibility.Collapsed;
            }
            finally { suppressPresetSwitch = false; }
        }

        internal void RestoreDefaults()
        {
            suppressPresetSwitch = true;
            try
            {
                ApplyPreset(BalancedPreset, "balanced");
                Controls["wifiEnablePollSeconds"].Text = "2";
                Controls["wifiEnableTimeoutSeconds"].Text = "15";
                Controls["wifiRetryMaxSeconds"].Text = "240";
                Controls["retryMaxSeconds"].Text = "900";
                Controls["requestTimeoutSeconds"].Text = "10";
                Controls["networkReadyTimeoutSeconds"].Text = "120";
                Controls["heartbeatIntervalSeconds"].Text = "15";
                Controls["uiRefreshIntervalSeconds"].Text = "5";
                initialLegacyValues.Clear();
                ErrorText.Visibility = Visibility.Collapsed;
            }
            finally { suppressPresetSwitch = false; }
        }

        private void UpdateModeHint(string presetKey)
        {
            switch (presetKey)
            {
                case "powerSaving":
                    ModeHintText.Text = "节能模式：更低频轮询（Wi-Fi 开关 30 秒 / 校园网 120 秒 / 公共互联网 600 秒），适合注重续航与极低后台开销的场景。";
                    break;
                case "fast":
                    ModeHintText.Text = "快速模式：更高频检测与更短重试等待（Wi-Fi 开关 5 秒 / 校园网 15 秒 / 公共互联网 60 秒），适合网络波动较多的环境。";
                    break;
                case "custom":
                    ModeHintText.Text = "自定义模式：按下方填写的数值即时调度；也可随时切回预设或点击左下角“恢复默认”。";
                    break;
                default:
                    ModeHintText.Text = "均衡模式（新用户默认）：本地 Wi-Fi 10/15 秒独立检测，校园网 30 秒、公共互联网 180 秒，兼顾响应速度与低功耗。";
                    break;
            }
        }

        internal static string FormatPresetLabel(string presetKey)
        {
            switch (presetKey)
            {
                case "powerSaving": return "节能模式";
                case "fast": return "快速模式";
                case "custom": return "自定义模式";
                default: return "均衡模式";
            }
        }

        internal static int ReadIntOrDefault(Dictionary<string, object> dict, string key, int fallback)
        {
            if (dict == null || !dict.ContainsKey(key) || dict[key] == null) return fallback;
            try { return Convert.ToInt32(dict[key], CultureInfo.InvariantCulture); }
            catch { return fallback; }
        }

        internal static double ReadDoubleOrDefault(Dictionary<string, object> dict, string key, double fallback)
        {
            if (dict == null || !dict.ContainsKey(key) || dict[key] == null) return fallback;
            try { return Convert.ToDouble(dict[key], CultureInfo.InvariantCulture); }
            catch { return fallback; }
        }

        internal static string FormatDouble(double value)
        {
            return Math.Round(value, 2).ToString("0.##", CultureInfo.InvariantCulture);
        }

        private static bool MatchesPreset(Dictionary<string, object> w, PresetValues p)
        {
            return ReadIntOrDefault(w, "wifiRadioCheckSeconds", BalancedPreset.WifiRadio) == p.WifiRadio &&
                ReadIntOrDefault(w, "wifiConnectCheckSeconds", BalancedPreset.WifiConnect) == p.WifiConnect &&
                ReadIntOrDefault(w, "wiredBroadbandCheckSeconds", BalancedPreset.WiredBroadband) == p.WiredBroadband &&
                ReadIntOrDefault(w, "checkIntervalSeconds", BalancedPreset.CampusAuth) == p.CampusAuth &&
                ReadIntOrDefault(w, "internetCheckSeconds", BalancedPreset.Internet) == p.Internet &&
                Math.Abs(ReadDoubleOrDefault(w, "networkChangeDebounceSeconds", BalancedPreset.NetworkDebounce) - p.NetworkDebounce) < 0.001 &&
                ReadIntOrDefault(w, "autoEnableWifiDelaySeconds", BalancedPreset.AutoEnableWifiDelay) == p.AutoEnableWifiDelay &&
                ReadIntOrDefault(w, "wifiRetryBaseSeconds", BalancedPreset.WifiRetryBase) == p.WifiRetryBase &&
                ReadIntOrDefault(w, "retryBaseSeconds", BalancedPreset.AuthRetryBase) == p.AuthRetryBase;
        }

        internal static string ResolveNumericPresetFromWorker(Dictionary<string, object> worker)
        {
            if (MatchesPreset(worker, PowerSavingPreset)) return "powerSaving";
            if (MatchesPreset(worker, BalancedPreset)) return "balanced";
            if (MatchesPreset(worker, FastPreset)) return "fast";
            return "custom";
        }

        internal static string ResolvePresetFromWorker(Dictionary<string, object> worker)
        {
            string declared = (worker != null && worker.ContainsKey("intervalPreset") && worker["intervalPreset"] != null)
                ? Convert.ToString(worker["intervalPreset"], CultureInfo.InvariantCulture) : "";
            if (declared == "custom") return "custom";
            return ResolveNumericPresetFromWorker(worker);
        }

        private static string ValidateInt(Dictionary<string, TextBox> controls, Dictionary<string, string> legacyUntouched,
            string key, string label, int uiMin, int uiMax, int legacyMin, int legacyMax, out int parsed)
        {
            parsed = 0;
            TextBox box;
            if (!controls.TryGetValue(key, out box)) return null;
            string raw = (box.Text ?? "").Trim();
            if (!Int32.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out parsed))
                return "“" + label + "”需要填写 " + uiMin + " 到 " + uiMax + " 之间的整数（单位：秒）。";
            if (parsed >= uiMin && parsed <= uiMax) return null;
            string initialLegacy;
            if (legacyUntouched != null && legacyUntouched.TryGetValue(key, out initialLegacy) &&
                String.Equals(raw, initialLegacy, StringComparison.Ordinal) &&
                parsed >= legacyMin && parsed <= legacyMax)
                return null;
            return "“" + label + "”需要填写 " + uiMin + " 到 " + uiMax + " 之间的整数（单位：秒）。";
        }

        private static string ValidateDouble(Dictionary<string, TextBox> controls, string key, string label, double min, double max, out double parsed)
        {
            parsed = 0;
            TextBox box;
            if (!controls.TryGetValue(key, out box)) return null;
            string raw = (box.Text ?? "").Trim();
            if (!Double.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out parsed) ||
                Double.IsNaN(parsed) || Double.IsInfinity(parsed) || parsed < min || parsed > max)
                return "“" + label + "”需要填写 " + FormatDouble(min) + " 到 " + FormatDouble(max) + " 之间的数字（单位：秒）。";
            parsed = Math.Round(parsed, 2);
            return null;
        }

        internal static string Save(string rootPath, string selectedPreset, Dictionary<string, TextBox> controls,
            Dictionary<string, string> legacyUntouched, out string invalidKey)
        {
            invalidKey = null;
            Mutex saveMutex = null;
            bool locked = false;
            try
            {
                int wifiRadio, wifiConnect, wiredBroadband, campusAuth, internetCheck, autoEnableDelay, wifiRetryBase, retryBase;
                int wifiEnablePoll, wifiEnableTimeout, wifiRetryMax, retryMax, reqTimeout, netReadyTimeout, heartbeatSec, uiRefreshSec;
                double debounceSec;
                string err;

                err = ValidateInt(controls, legacyUntouched, "wifiRadioCheckSeconds", "Wi-Fi 开关检测间隔", 2, 300, 2, 300, out wifiRadio);
                if (err != null) { invalidKey = "wifiRadioCheckSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "wifiConnectCheckSeconds", "Wi-Fi 连接检测间隔", 2, 300, 2, 300, out wifiConnect);
                if (err != null) { invalidKey = "wifiConnectCheckSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "wiredBroadbandCheckSeconds", "有线及宽带检测间隔", 5, 600, 5, 600, out wiredBroadband);
                if (err != null) { invalidKey = "wiredBroadbandCheckSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "checkIntervalSeconds", "校园网认证状态检测间隔", 15, 3600, 15, 3600, out campusAuth);
                if (err != null) { invalidKey = "checkIntervalSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "internetCheckSeconds", "公共互联网连通性检测间隔", 30, 3600, 30, 3600, out internetCheck);
                if (err != null) { invalidKey = "internetCheckSeconds"; return err; }

                err = ValidateDouble(controls, "networkChangeDebounceSeconds", "网络变化等待时间", 0.5, 30.0, out debounceSec);
                if (err != null) { invalidKey = "networkChangeDebounceSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "autoEnableWifiDelaySeconds", "自动打开 Wi-Fi 延时", 0, 3600, 0, 3600, out autoEnableDelay);
                if (err != null) { invalidKey = "autoEnableWifiDelaySeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "wifiRetryBaseSeconds", "Wi-Fi 首次失败重试间隔", 10, 1800, 10, 1800, out wifiRetryBase);
                if (err != null) { invalidKey = "wifiRetryBaseSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "retryBaseSeconds", "登录首次失败重试间隔", 10, 3600, 1, 86400, out retryBase);
                if (err != null) { invalidKey = "retryBaseSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "wifiEnablePollSeconds", "Wi-Fi 开启确认轮询", 1, 10, 1, 10, out wifiEnablePoll);
                if (err != null) { invalidKey = "wifiEnablePollSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "wifiEnableTimeoutSeconds", "Wi-Fi 开启超时", 5, 60, 5, 60, out wifiEnableTimeout);
                if (err != null) { invalidKey = "wifiEnableTimeoutSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "wifiRetryMaxSeconds", "Wi-Fi 最大重试间隔", 60, 1800, 60, 1800, out wifiRetryMax);
                if (err != null) { invalidKey = "wifiRetryMaxSeconds"; return err; }

                if (wifiRetryMax < wifiRetryBase)
                {
                    invalidKey = "wifiRetryMaxSeconds";
                    return "“Wi-Fi 最大重试间隔”不能小于“Wi-Fi 首次失败重试间隔”。";
                }

                err = ValidateInt(controls, legacyUntouched, "retryMaxSeconds", "认证最大重试间隔", 60, 3600, 1, 86400, out retryMax);
                if (err != null) { invalidKey = "retryMaxSeconds"; return err; }

                if (retryMax < retryBase)
                {
                    invalidKey = "retryMaxSeconds";
                    return "“认证最大重试间隔”不能小于“登录首次失败重试间隔”。";
                }

                err = ValidateInt(controls, legacyUntouched, "requestTimeoutSeconds", "请求超时", 3, 60, 1, 60, out reqTimeout);
                if (err != null) { invalidKey = "requestTimeoutSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "networkReadyTimeoutSeconds", "开机网络等待", 15, 600, 1, 3600, out netReadyTimeout);
                if (err != null) { invalidKey = "networkReadyTimeoutSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "heartbeatIntervalSeconds", "后台心跳", 5, 60, 5, 60, out heartbeatSec);
                if (err != null) { invalidKey = "heartbeatIntervalSeconds"; return err; }

                err = ValidateInt(controls, legacyUntouched, "uiRefreshIntervalSeconds", "主界面刷新", 2, 60, 2, 60, out uiRefreshSec);
                if (err != null) { invalidKey = "uiRefreshIntervalSeconds"; return err; }

                saveMutex = new Mutex(false, Program.BuildRootScopedMutexName("ConfigSave", rootPath));
                try { locked = saveMutex.WaitOne(5000); }
                catch (AbandonedMutexException) { locked = true; }
                if (!locked) return "配置文件正在被保存，请稍后重试。";

                // Always fail closed if an existing config.json cannot be reliably read or parsed.
                // Never overwrite disabled auto-login, notifications, logging, or unknown fields with defaults.
                bool existed;
                Dictionary<string, object> latest;
                string loadErr;
                if (!SettingsWindow.TryLoadExistingConfig(rootPath, out existed, out latest, out loadErr))
                    return loadErr;
                var worker = SettingsWindow.EnsureSection(latest, "worker");
                var app = SettingsWindow.EnsureSection(latest, "app");

                worker["wifiRadioCheckSeconds"] = wifiRadio;
                worker["wifiConnectCheckSeconds"] = wifiConnect;
                worker["wiredBroadbandCheckSeconds"] = wiredBroadband;
                worker["checkIntervalSeconds"] = campusAuth;
                worker["internetCheckSeconds"] = internetCheck;
                worker["networkChangeDebounceSeconds"] = debounceSec;
                worker["autoEnableWifiDelaySeconds"] = autoEnableDelay;
                worker["wifiRetryBaseSeconds"] = wifiRetryBase;
                worker["retryBaseSeconds"] = retryBase;
                worker["wifiEnablePollSeconds"] = wifiEnablePoll;
                worker["wifiEnableTimeoutSeconds"] = wifiEnableTimeout;
                worker["wifiRetryMaxSeconds"] = wifiRetryMax;
                worker["retryMaxSeconds"] = retryMax;
                worker["requestTimeoutSeconds"] = reqTimeout;
                worker["networkReadyTimeoutSeconds"] = netReadyTimeout;
                worker["heartbeatIntervalSeconds"] = heartbeatSec;
                string normalizedPreset = (selectedPreset == "powerSaving" || selectedPreset == "balanced" || selectedPreset == "fast")
                    ? selectedPreset : "custom";
                if (normalizedPreset != "custom")
                {
                    string matched = ResolveNumericPresetFromWorker(worker);
                    if (matched != normalizedPreset) normalizedPreset = "custom";
                }
                worker["intervalPreset"] = normalizedPreset;
                app["uiRefreshIntervalSeconds"] = uiRefreshSec;

                latest["schemaVersion"] = 1;
                latest["worker"] = worker;
                latest["app"] = app;

                SettingsWindow.WriteValidatedConfigAtomic(rootPath, latest);
                return null;
            }
            catch (Exception ex)
            {
                string msg = ex != null ? (ex.Message ?? "") : "";
                if (msg.IndexOf("wifi retry ordering", StringComparison.OrdinalIgnoreCase) >= 0)
                    return "“Wi-Fi 最大重试间隔”不能小于“Wi-Fi 首次失败重试间隔”。";
                if (msg.IndexOf("retry ordering", StringComparison.OrdinalIgnoreCase) >= 0)
                    return "“认证最大重试间隔”不能小于“登录首次失败重试间隔”。";
                if (msg.IndexOf("Invalid configuration", StringComparison.OrdinalIgnoreCase) >= 0)
                    return "部分检测间隔数值超出允许范围，请检查输入后重试。";
                return Program.FormatFriendlyException(ex, "保存检测间隔");
            }
            finally
            {
                if (locked && saveMutex != null) { try { saveMutex.ReleaseMutex(); } catch { } }
                if (saveMutex != null) saveMutex.Dispose();
            }
        }
    }

    internal sealed class PasswordField : DockPanel
    {
        private const string Mask = "••••••••";
        private readonly Func<string> readSavedPassword;
        internal readonly Button Eye = UiTheme.CreateCompactButton("");
        internal readonly TextBox VisibleText = new TextBox { IsUndoEnabled = false };
        internal readonly PasswordBox Input;
        internal bool Revealed { get; private set; }

        internal PasswordField(Func<string> readSavedPassword = null)
        {
            this.readSavedPassword = readSavedPassword;
            Eye.Width = 36;
            Eye.Padding = new Thickness(6);
            Eye.Margin = new Thickness(6, 0, 0, 0);
            SetDock(Eye, Dock.Right);
            Eye.Click += (s, e) => TogglePassword();
            Children.Add(Eye);

            var field = new Grid();
            Children.Add(field);
            UiTheme.StyleInputControl(VisibleText);
            VisibleText.IsReadOnly = readSavedPassword != null;
            if (readSavedPassword == null)
            {
                Input = new PasswordBox();
                UiTheme.StyleInputControl(Input);
                field.Children.Add(Input);
                VisibleText.Visibility = Visibility.Collapsed;
                KeyboardNavigation.SetTabIndex(Eye, 1);
                KeyboardNavigation.SetTabIndex(Input, 0);
                KeyboardNavigation.SetTabIndex(VisibleText, 0);
                KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Local);
            }
            else VisibleText.Text = Mask;
            field.Children.Add(VisibleText);
            UpdateEye();
        }

        private void UpdateEye()
        {
            string label = Revealed ? "隐藏密码" : "显示密码";
            Eye.ToolTip = label;
            System.Windows.Automation.AutomationProperties.SetName(Eye, label);
            var eyePath = new System.Windows.Shapes.Path
            {
                Data = Geometry.Parse("M1,10 Q10,-4 19,10 Q10,24 1,10 Z M13,10 A3,3 0 1 1 7,10 A3,3 0 1 1 13,10" +
                    (Revealed ? " M2,2 L18,18" : "")),
                Width = 20, Height = 20, StrokeThickness = 1.6,
                StrokeLineJoin = PenLineJoin.Round
            };
            eyePath.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "Brush.TextPrimary");
            Eye.Content = eyePath;
        }

        private void TogglePassword()
        {
            if (Revealed)
            {
                Conceal();
                return;
            }
            string password = Input == null ? readSavedPassword() : Input.Password;
            if (password == null) return;
            VisibleText.Text = password;
            VisibleText.Visibility = Visibility.Visible;
            Revealed = true;
            if (Input != null)
            {
                Input.Visibility = Visibility.Collapsed;
                VisibleText.Focus();
                VisibleText.CaretIndex = password.Length;
            }
            UpdateEye();
        }

        internal void Conceal()
        {
            if (!Revealed) return;
            Revealed = false;
            if (Input != null)
            {
                Input.Password = VisibleText.Text;
                VisibleText.Clear();
                VisibleText.Visibility = Visibility.Collapsed;
                Input.Visibility = Visibility.Visible;
            }
            else VisibleText.Text = Mask;
            UpdateEye();
        }
    }

    internal sealed class CredentialWindow : Window
    {
        private readonly string root;
        private readonly Border statusCard;
        private readonly Border formCard;
        private readonly Border statusBadgeBorder;
        private readonly TextBlock statusBadgeText;
        private readonly TextBlock statusTitleText;
        private readonly TextBlock statusDetailText;
        private readonly WrapPanel savedSummaryActions;
        private string revision;
        private string[] accounts = new string[0];
        private bool adding;
        internal readonly ComboBox AccountPicker = new ComboBox();
        internal readonly Button AddAccount = UiTheme.CreatePrimaryButton("新建账号");
        internal readonly Button SetDefault = UiTheme.CreateSecondaryButton("设为默认");
        internal readonly Button DeleteAccount = UiTheme.CreateSecondaryButton("删除");
        internal readonly CheckBox MakeDefault = new CheckBox { Content = "设为默认账号", Style = ThemeSystem.FluentToggleSwitchStyle, Margin = new Thickness(0, 6, 0, 10) };
        private readonly TextBlock formTitleText;
        private readonly TextBlock formHintText;
        private readonly TextBlock successBannerText;
        private readonly Border successBanner;

        internal CredentialReadStatus CurrentState { get; private set; }
        internal string DisplayedUserName { get; private set; }
        internal readonly StackPanel FormPanel;
        internal readonly TextBox UserNameBox;
        internal readonly PasswordField SavedPassword;
        internal readonly PasswordField NewPassword;
        internal PasswordBox PasswordInput { get { return NewPassword.Input; } }
        internal readonly Button ChangeButton;
        internal readonly Button CloseSummaryButton;
        internal readonly Button SaveButton;
        internal readonly Button CancelEditButton;
        internal readonly TextBlock ErrorText;

        public CredentialWindow(string root)
        {
            this.root = root;
            UiTheme.ApplyWindowDefaults(this, "账号管理 - AHU 校园网助手", 530, 456, 420, 320);
            MaxHeight = Math.Max(MinHeight, SystemParameters.WorkArea.Height - 48);
            SizeToContent = SizeToContent.Height;
            ResizeMode = ResizeMode.CanResize;
            DisplayedUserName = "";

            var page = new StackPanel { Margin = new Thickness(20, 18, 20, 20) };

            // --- Status Summary Card ---
            var statusStack = new StackPanel();
            var statusHeader = new DockPanel { LastChildFill = true, Margin = new Thickness(0, 0, 0, 6) };
            statusBadgeText = new TextBlock { FontSize = 12, FontWeight = FontWeights.SemiBold };
            statusBadgeBorder = new Border
            {
                CornerRadius = new CornerRadius(12),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 2, 10, 2),
                VerticalAlignment = VerticalAlignment.Center,
                Child = statusBadgeText
            };
            DockPanel.SetDock(statusBadgeBorder, Dock.Right);
            statusHeader.Children.Add(statusBadgeBorder);

            statusTitleText = new TextBlock
            {
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = UiTheme.TextPrimary,
                VerticalAlignment = VerticalAlignment.Center
            };
            statusHeader.Children.Add(statusTitleText);
            statusStack.Children.Add(statusHeader);
            UiTheme.StyleInputControl(AccountPicker);
            AccountPicker.Margin = new Thickness(0, 6, 0, 8);
            AccountPicker.MaxDropDownHeight = 240;
            System.Windows.Automation.AutomationProperties.SetName(AccountPicker, "已保存的校园网账号");
            AccountPicker.SelectionChanged += (s, e) => {
                if (AccountPicker.SelectedIndex < 0) return;
                successBanner.Visibility = Visibility.Collapsed;
                ShowSelection();
            };
            statusStack.Children.Add(AccountPicker);

            statusDetailText = new TextBlock
            {
                FontSize = 13,
                Foreground = UiTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 20
            };
            statusStack.Children.Add(statusDetailText);
            SavedPassword = new PasswordField(RevealSavedPassword) { Margin = new Thickness(0, 8, 0, 0) };
            statusStack.Children.Add(SavedPassword);

            savedSummaryActions = new WrapPanel
            {
                Orientation = Orientation.Horizontal,
                Margin = new Thickness(0, 14, 0, 0)
            };
            ChangeButton = UiTheme.CreateSecondaryButton("编辑");
            ChangeButton.Click += (s, e) => BeginChange();
            AddAccount.Click += (s,e) => BeginChange(true);
            SetDefault.Click += (s,e) => ChangeSelection("Default", true);
            DeleteAccount.Click += (s,e) => {
                ConcealPasswords();
                string warning = accounts.Length == 1 ? "\n删除后，自动登录将无法使用，直到重新保存账号。" : "";
                if (MessageBox.Show(this, "从本机删除“" + DisplayedUserName + "”及其密码？" + warning,
                    "删除账号", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes)
                    ChangeSelection("Delete", true);
            };

            CloseSummaryButton = UiTheme.CreateSecondaryButton("关闭");
            CloseSummaryButton.MinWidth = 60;
            CloseSummaryButton.Click += (s, e) => Close();

            foreach (var button in new[] {AddAccount, SetDefault, ChangeButton, DeleteAccount, CloseSummaryButton}) {
                button.Margin = new Thickness(0,0,7,6);
                savedSummaryActions.Children.Add(button);
            }
            statusStack.Children.Add(savedSummaryActions);

            statusCard = UiTheme.CreateCard(statusStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12));
            page.Children.Add(statusCard);

            // Inline success banner
            successBannerText = new TextBlock { FontSize = 12.5, Foreground = UiTheme.BrushFromHex("#0E630E"), TextWrapping = TextWrapping.Wrap };
            successBanner = new Border
            {
                Background = UiTheme.BrushFromHex("#EAF6EC"),
                BorderBrush = UiTheme.BrushFromHex("#B7DFC0"),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(12, 8, 12, 8),
                Margin = new Thickness(0, 0, 0, 12),
                Visibility = Visibility.Collapsed,
                Child = successBannerText
            };
            page.Children.Add(successBanner);

            // --- Credential Edit Form Card ---
            FormPanel = new StackPanel();
            formTitleText = UiTheme.CreateSectionTitle("填写校园网账号和密码");
            FormPanel.Children.Add(formTitleText);

            formHintText = UiTheme.CreateHintText("凭据仅使用 Windows 当前用户加密保存（DPAPI），不会明文写入配置或日志。");
            formHintText.Margin = new Thickness(0, 0, 0, 12);
            FormPanel.Children.Add(formHintText);

            FormPanel.Children.Add(new TextBlock { Text = "校园网账号", Foreground = UiTheme.TextPrimary, Margin = new Thickness(0, 0, 0, 4) });
            UserNameBox = new TextBox { Margin = new Thickness(0, 0, 0, 10) };
            UiTheme.StyleInputControl(UserNameBox);
            FormPanel.Children.Add(UserNameBox);

            FormPanel.Children.Add(new TextBlock { Text = "校园网密码", Foreground = UiTheme.TextPrimary, Margin = new Thickness(0, 0, 0, 4) });
            NewPassword = new PasswordField { Margin = new Thickness(0, 0, 0, 8) };
            FormPanel.Children.Add(NewPassword);
            FormPanel.Children.Add(MakeDefault);

            ErrorText = new TextBlock
            {
                Foreground = UiTheme.BrushFromHex("#C42B1C"),
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 2, 0, 10),
                Visibility = Visibility.Collapsed
            };
            FormPanel.Children.Add(ErrorText);

            var formButtons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 4, 0, 0) };
            CancelEditButton = UiTheme.CreateSecondaryButton("取消");
            CancelEditButton.MinWidth = 80;
            CancelEditButton.Margin = new Thickness(0, 0, 8, 0);
            CancelEditButton.Click += (s, e) =>
            {
                if (CurrentState == CredentialReadStatus.Saved) CancelChange();
                else Close();
            };

            SaveButton = UiTheme.CreatePrimaryButton("保存账号");
            SaveButton.IsDefault = true;
            SaveButton.MinWidth = 96;
            SaveButton.Click += (s, e) => TrySave(true);

            formButtons.Children.Add(CancelEditButton);
            formButtons.Children.Add(SaveButton);
            FormPanel.Children.Add(formButtons);

            formCard = UiTheme.CreateCard(FormPanel, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 0));
            page.Children.Add(formCard);

            Content = new ScrollViewer
            {
                Content = page,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            };

            KeyDown += (s, e) =>
            {
                if (e.Key == Key.Escape)
                {
                    if (CurrentState == CredentialReadStatus.Saved && FormPanel.Visibility == Visibility.Visible) CancelChange();
                    else Close();
                }
            };

            Deactivated += (s, e) => ConcealPasswords();
            Closed += (s, e) =>
            {
                ConcealPasswords();
                PasswordInput.Clear();
            };
            RefreshCredentialState(false);
        }

        internal void ConcealPasswords()
        {
            SavedPassword.Conceal();
            NewPassword.Conceal();
        }

        private string RevealSavedPassword()
        {
            if (CurrentState != CredentialReadStatus.Saved || FormPanel.Visibility == Visibility.Visible)
                return null;
            try
            {
                var credential = (PSCredential)RunAccountAction("Read")[0].BaseObject;
                using (credential.Password)
                {
                    if (credential.UserName.Trim() == DisplayedUserName)
                        return credential.GetNetworkCredential().Password;
                }
            }
            catch
            {
                // Refresh the account panel if the saved file was removed or became unreadable.
            }
            Program.InvalidateCredentialSummaryCache();
            RefreshCredentialState(false);
            return null;
        }

        private void SetFormVisible(bool visible)
        {
            ConcealPasswords();
            AccountPicker.Visibility = visible ? Visibility.Collapsed : Visibility.Visible;
            statusCard.Visibility = visible && CurrentState == CredentialReadStatus.Saved ? Visibility.Collapsed : Visibility.Visible;
            MakeDefault.Visibility = CurrentState == CredentialReadStatus.Saved && (adding || AccountPicker.SelectedIndex > 0)
                ? Visibility.Visible : Visibility.Collapsed;
            SavedPassword.Visibility = visible ? Visibility.Collapsed : Visibility.Visible;
            Visibility v = visible ? Visibility.Visible : Visibility.Collapsed;
            FormPanel.Visibility = v;
            formCard.Visibility = v;
        }

        private PSObject[] RunAccountAction(string operation, string user = null, SecureString secret = null)
        {
            Runspace rs;
            using (PowerShell ps = Program.CreateSanitizedPowerShell(out rs))
            {
                try {
                    ps.AddCommand(Path.Combine(root, "Set-CampusCredential.ps1"))
                        .AddParameter("Operation", operation)
                        .AddParameter("CredentialPath", Path.Combine(root, "credential.xml"));
                    if (operation != "List") ps.AddParameter("ExpectedRevision", revision);
                    if (operation != "List" && operation != "Add") ps.AddParameter("SelectedUser", DisplayedUserName);
                    if (secret != null) {
                        ps.AddParameter("UserName", user).AddParameter("Password", secret);
                        if (MakeDefault.IsChecked == true) ps.AddParameter("MakeDefault");
                    }
                    var output = ps.Invoke();
                    if (ps.HadErrors) throw new InvalidOperationException(ps.Streams.Error[0].Exception.Message);
                    return output.ToArray();
                } finally { rs.Dispose(); }
            }
        }

        private static string AccountError(Exception ex)
        {
            string reason = ex.ToString();
            if (reason.Contains("AccountDuplicate")) return "此账号已保存。如需修改密码，请选中该账号并点击“编辑”。";
            if (reason.Contains("AccountChanged")) return "账号列表已变更。请关闭并重新打开账号管理，再试一次。";
            if (reason.Contains("AccountBusy")) return "正在登录校园网，请在登录结束后重试。";
            if (reason.Contains("SelectAnotherDefault")) return "请先将其他账号设为默认，再删除此账号。";
            return "无法更新账号，请检查账号文件和目录权限后重试。";
        }

        private void ShowSelection()
        {
            ConcealPasswords();
            int index = AccountPicker.SelectedIndex;
            DisplayedUserName = accounts[index];
            statusBadgeText.Text = index == 0 ? "默认账号" : "备用账号";
            statusDetailText.Text = index == 0 ? "手动登录、开机登录和后台自动登录都使用此账号。" :
                "默认账号为 " + accounts[0] + "。点击“设为默认”可切换登录账号。";
            SetDefault.IsEnabled = index != 0;
            SetDefault.Content = index == 0 ? "已是默认" : "设为默认";
            DeleteAccount.IsEnabled = index != 0 || accounts.Length == 1;
            DeleteAccount.ToolTip = DeleteAccount.IsEnabled ? "删除本机保存的此账号和密码" : "请先将其他账号设为默认";
            ToolTipService.SetShowOnDisabled(DeleteAccount, true);
        }

        internal bool ChangeSelection(string operation, bool interactive)
        {
            ConcealPasswords();
            try {
                RunAccountAction(operation);
                Program.InvalidateCredentialSummaryCache();
                successBannerText.Text = operation == "Default" ? "默认账号已切换，下次登录时生效。" : "已删除本机保存的账号。";
                RefreshCredentialState(true);
                if (interactive) Program.Refresh();
                return true;
            } catch (Exception ex) {
                if (interactive) MessageBox.Show(this, AccountError(ex), "账号管理", MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }
        }

        private void RefreshCredentialState(bool showSavedBanner, string select = null)
        {
            ConcealPasswords();
            adding = false;
            MakeDefault.IsChecked = false;
            AccountPicker.Items.Clear();
            accounts = new string[0];
            revision = null;
            DisplayedUserName = "";
            try {
                var list = RunAccountAction("List").Select(o => Convert.ToString(o.BaseObject)).ToArray();
                revision = list[0];
                accounts = list.Skip(1).ToArray();
                CurrentState = accounts.Length > 0 ? CredentialReadStatus.Saved : CredentialReadStatus.Missing;
            } catch { CurrentState = CredentialReadStatus.Unreadable; }
            PasswordInput.Clear();
            ErrorText.Visibility = Visibility.Collapsed;
            SaveButton.IsEnabled = CurrentState != CredentialReadStatus.Unreadable;

            SolidColorBrush accent, softBg, border, text;
            if (CurrentState == CredentialReadStatus.Saved)
            {
                UiTheme.GetToneBrushes(StatusTone.Success, out accent, out softBg, out border, out text);
                statusBadgeBorder.Background = softBg;
                statusBadgeBorder.BorderBrush = border;
                statusBadgeText.Foreground = text;
                statusTitleText.Text = "已保存的账号（" + accounts.Length + "）";
                for (int i=0; i<accounts.Length; i++)
                    AccountPicker.Items.Add(accounts[i] + (i==0 ? "  · 默认" : ""));
                AccountPicker.SelectedIndex = Math.Max(0, Array.IndexOf(accounts, select));
                savedSummaryActions.Visibility = Visibility.Visible;
                ChangeButton.Visibility = Visibility.Visible;
                SetFormVisible(false);
            }
            else if (CurrentState == CredentialReadStatus.Unreadable)
            {
                UiTheme.GetToneBrushes(StatusTone.Danger, out accent, out softBg, out border, out text);
                statusBadgeBorder.Background = softBg;
                statusBadgeBorder.BorderBrush = border;
                statusBadgeText.Foreground = text;
                statusBadgeText.Text = "读取失败";
                statusTitleText.Text = "已保存的账号无法读取";
                statusDetailText.Text = "无法读取本机账号列表。为保护其他账号，已阻止覆盖。请检查 Windows 用户和账号文件，或从备份恢复。";
                savedSummaryActions.Visibility = Visibility.Collapsed;
                formTitleText.Text = "账号文件无法读取";
                formHintText.Text = "请关闭窗口后重试。";
                SaveButton.Content = "保存";
                CancelEditButton.Content = "取消";
                UserNameBox.Text = "";
                SetFormVisible(true);
                formCard.Visibility = Visibility.Collapsed;
            }
            else
            {
                UiTheme.GetToneBrushes(StatusTone.Info, out accent, out softBg, out border, out text);
                statusBadgeBorder.Background = softBg;
                statusBadgeBorder.BorderBrush = border;
                statusBadgeText.Foreground = text;
                statusBadgeText.Text = "未设置";
                statusTitleText.Text = "尚未保存校园网账号";
                statusDetailText.Text = "首次保存的账号会自动设为默认账号。";
                savedSummaryActions.Visibility = Visibility.Collapsed;
                formTitleText.Text = "保存校园网账号和密码";
                formHintText.Text = "凭据仅使用 Windows 当前用户加密保存（DPAPI），不会明文写入配置或日志。";
                SaveButton.Content = "保存账号";
                CancelEditButton.Content = "取消";
                UserNameBox.Text = "";
                SetFormVisible(true);
            }
            successBanner.Visibility = showSavedBanner && CurrentState != CredentialReadStatus.Unreadable ?
                Visibility.Visible : Visibility.Collapsed;
        }

        internal void BeginChange(bool create = false)
        {
            adding = create;
            MakeDefault.IsChecked = false;
            successBanner.Visibility = Visibility.Collapsed;
            ErrorText.Visibility = Visibility.Collapsed;
            formTitleText.Text = create ? "新建校园网账号" : "编辑校园网账号";
            formHintText.Text = create ? "密码由当前 Windows 用户加密保存。未设为默认时，原账号继续用于登录。" :
                "请输入此账号的密码。取消编辑或留空密码不会覆盖已保存的内容。";
            UserNameBox.Text = create ? "" : DisplayedUserName;
            PasswordInput.Clear();
            SaveButton.Content = create ? "保存账号" : "保存更改";
            CancelEditButton.Content = "取消";
            savedSummaryActions.Visibility = Visibility.Collapsed;
            SetFormVisible(true);
            if (create) UserNameBox.Focus(); else PasswordInput.Focus();
        }

        internal void CancelChange()
        {
            adding = false;
            MakeDefault.IsChecked = false;
            ErrorText.Visibility = Visibility.Collapsed;
            SetFormVisible(false);
            PasswordInput.Clear();
            savedSummaryActions.Visibility = Visibility.Visible;
        }

        internal string TrySave(bool interactiveUi)
        {
            ConcealPasswords();
            string userText = (UserNameBox.Text ?? "").Trim();
            if (String.IsNullOrWhiteSpace(userText))
            {
                string err = "请输入校园网账号。";
                ErrorText.Text = err;
                ErrorText.Visibility = Visibility.Visible;
                UserNameBox.Focus();
                return err;
            }
            try
            {
                using (SecureString secure = PasswordInput.SecurePassword)
                {
                    if (secure.Length == 0)
                    {
                        string err = CurrentState == CredentialReadStatus.Saved
                            ? "请输入新密码（密码为空不会覆盖原有账号）。"
                            : "请输入校园网密码。";
                        ErrorText.Text = err;
                        ErrorText.Visibility = Visibility.Visible;
                        PasswordInput.Focus();
                        return err;
                    }
                    secure.MakeReadOnly();
                    RunAccountAction(adding || CurrentState == CredentialReadStatus.Missing ? "Add" : "Edit", userText, secure);
                }
                PasswordInput.Clear();
                Program.InvalidateCredentialSummaryCache();
                successBannerText.Text = "校园网账号和密码已加密保存。";
                RefreshCredentialState(true, userText);
                if (interactiveUi) Program.Refresh();
                return null;
            }
            catch (Exception ex)
            {
                string friendly = AccountError(ex);
                ErrorText.Text = friendly;
                ErrorText.Visibility = Visibility.Visible;
                return friendly;
            }
        }
    }
}
