using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Security;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;
using WinForms = System.Windows.Forms;

namespace AHU.CampusNetwork.Tray
{
    // =========================================================================
    // 4-Node Connection Pipeline (Overview Hero Card visual)
    // =========================================================================
    internal sealed class ConnectionPipelineControl : Border
    {
        private readonly Border[] dots = new Border[4];
        private readonly TextBlock[] dotGlyphs = new TextBlock[4];
        private readonly TextBlock[] titleTexts = new TextBlock[4];
        private readonly TextBlock[] subTexts = new TextBlock[4];
        private readonly Border[] lines = new Border[3];
        private readonly StatusTone[] nodeTones = new StatusTone[4];
        private StatusViewModel lastVm;

        internal string GetNodeTitle(int idx) { return idx >= 0 && idx < 4 ? (titleTexts[idx].Text ?? "") : ""; }
        internal string GetNodeSubtitle(int idx) { return idx >= 0 && idx < 4 ? (subTexts[idx].Text ?? "") : ""; }
        internal string GetNodeGlyph(int idx) { return idx >= 0 && idx < 4 ? (dotGlyphs[idx].Text ?? "") : ""; }
        internal StatusTone GetNodeTone(int idx) { return idx >= 0 && idx < 4 ? nodeTones[idx] : StatusTone.Neutral; }

        public ConnectionPipelineControl()
        {
            CornerRadius = new CornerRadius(9);
            BorderThickness = new Thickness(1);
            Padding = new Thickness(12, 10, 12, 10);
            Margin = new Thickness(0, 0, 0, 14);
            SetResourceReference(BackgroundProperty, "Brush.CardSubtle");
            SetResourceReference(BorderBrushProperty, "Brush.Divider");

            var grid = new Grid();
            for (int i = 0; i < 4; i++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                if (i < 3) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
            }

            string[] titles = new[] { "网络接入", "校园连接", "认证状态", "网络连通" };
            string[] defaultSubs = new[] { "检测中", "等待检测", "172.16.253.3", "待检测" };

            for (int i = 0; i < 4; i++)
            {
                var nodePanel = new DockPanel { LastChildFill = true, VerticalAlignment = VerticalAlignment.Center };
                dotGlyphs[i] = new TextBlock
                {
                    Text = "·",
                    FontSize = 11,
                    FontWeight = FontWeights.Bold,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                };
                dots[i] = new Border
                {
                    Width = 22,
                    Height = 22,
                    CornerRadius = new CornerRadius(11),
                    BorderThickness = new Thickness(1),
                    Margin = new Thickness(0, 0, 7, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = dotGlyphs[i]
                };
                DockPanel.SetDock(dots[i], Dock.Left);
                nodePanel.Children.Add(dots[i]);

                var textStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                titleTexts[i] = new TextBlock
                {
                    Text = titles[i],
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    TextTrimming = TextTrimming.CharacterEllipsis
                };
                titleTexts[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
                subTexts[i] = new TextBlock
                {
                    Text = defaultSubs[i],
                    FontSize = 10.5,
                    TextTrimming = TextTrimming.CharacterEllipsis
                };
                subTexts[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                textStack.Children.Add(titleTexts[i]);
                textStack.Children.Add(subTexts[i]);
                nodePanel.Children.Add(textStack);

                Grid.SetColumn(nodePanel, i * 2);
                grid.Children.Add(nodePanel);

                if (i < 3)
                {
                    lines[i] = new Border
                    {
                        Height = 2,
                        CornerRadius = new CornerRadius(1),
                        Margin = new Thickness(3, 0, 3, 0),
                        VerticalAlignment = VerticalAlignment.Center
                    };
                    lines[i].SetResourceReference(BackgroundProperty, "Brush.BorderStrong");
                    Grid.SetColumn(lines[i], i * 2 + 1);
                    grid.Children.Add(lines[i]);
                }
            }

            Child = grid;
            ThemeSystem.ThemeChanged += () => { if (lastVm != null) Apply(lastVm); };
        }

        private void SetTitles(string t0, string t1, string t2, string t3)
        {
            titleTexts[0].Text = t0;
            titleTexts[1].Text = t1;
            titleTexts[2].Text = t2;
            titleTexts[3].Text = t3;
        }

        private void SetNode(int idx, StatusTone tone, string glyph, string sub)
        {
            nodeTones[idx] = tone;
            SolidColorBrush acc, bg, bd, txt;
            ThemeSystem.GetToneBrushes(tone, out acc, out bg, out bd, out txt);
            dots[idx].Background = bg;
            dots[idx].BorderBrush = bd;
            dotGlyphs[idx].Foreground = acc;
            dotGlyphs[idx].Text = glyph;
            subTexts[idx].Text = sub;
        }

        private void SetLine(int idx, StatusTone tone, bool active)
        {
            if (!active)
            {
                lines[idx].SetResourceReference(BackgroundProperty, "Brush.BorderStrong");
                lines[idx].Opacity = 0.55;
                return;
            }
            SolidColorBrush acc, bg, bd, txt;
            ThemeSystem.GetToneBrushes(tone, out acc, out bg, out bd, out txt);
            lines[idx].Background = acc;
            lines[idx].Opacity = 0.7;
        }

        internal void Apply(StatusViewModel vm)
        {
            if (vm == null) return;
            lastVm = vm;
            string stage = vm.RawNetworkStage ?? "";
            string auth = vm.RawAuthOutcome ?? "";
            string radio = vm.RawWlanRadioState ?? "";
            string medium = vm.AccessMedium ?? "Unknown";
            string wifiKind = vm.CampusWifiKind ?? "None";
            bool isWired = String.Equals(medium, "Wired", StringComparison.OrdinalIgnoreCase);
            bool isDot1x = String.Equals(wifiKind, "AhuDot1x", StringComparison.OrdinalIgnoreCase);
            bool isPortalWifi = String.Equals(wifiKind, "AhuPortal", StringComparison.OrdinalIgnoreCase);
            bool isWifi = isPortalWifi || isDot1x || String.Equals(medium, "Wifi", StringComparison.OrdinalIgnoreCase);
            string targetCampusWifi = !String.IsNullOrWhiteSpace(vm.TargetWifiName) ? vm.TargetWifiName : "ahu.portal";
            string radioOnLabel = (radio == "SoftwareOff" || radio == "HardwareOff") ? "Wi-Fi 已关闭" : "Wi-Fi 已开启";

            if (!vm.WorkerRunning)
            {
                SetTitles("网络接入", "校园连接", "认证状态", "网络连通");
                SetNode(0, StatusTone.Neutral, "–", "待启动");
                SetNode(1, StatusTone.Neutral, "–", "未监测");
                SetNode(2, StatusTone.Neutral, "–", "172.16.253.3");
                SetNode(3, StatusTone.Neutral, "–", "未知");
                SetLine(0, StatusTone.Neutral, false);
                SetLine(1, StatusTone.Neutral, false);
                SetLine(2, StatusTone.Neutral, false);
                return;
            }

            if (stage == "Online")
            {
                if (isWired)
                {
                    SetTitles("有线网卡", "网线连接", "网页认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", "有线已连接");
                    SetNode(2, StatusTone.Success, "✓", "已通过认证");
                    SetNode(3, StatusTone.Success, "✓", "可正常上网");
                }
                else if (isDot1x)
                {
                    SetTitles("Wi-Fi 开关", "校园 Wi-Fi", "802.1X 认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", radioOnLabel);
                    SetNode(1, StatusTone.Success, "✓", "ahu.dot1x");
                    SetNode(2, StatusTone.Success, "✓", "已认证在线");
                    SetNode(3, StatusTone.Success, "✓", "可正常上网");
                }
                else
                {
                    SetTitles(isWifi ? "Wi-Fi 开关" : "网络接入", isWifi ? "校园 Wi-Fi" : "校园连接", "网页认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", isWifi ? radioOnLabel : "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", isPortalWifi ? "ahu.portal" : (isWifi ? targetCampusWifi : "校园直连"));
                    SetNode(2, StatusTone.Success, "✓", "已通过认证");
                    SetNode(3, StatusTone.Success, "✓", "可正常上网");
                }
                SetLine(0, StatusTone.Success, true);
                SetLine(1, StatusTone.Success, true);
                SetLine(2, StatusTone.Success, true);
            }
            else if (stage == "OnlineExternalFailure")
            {
                if (isWired)
                {
                    SetTitles("有线网卡", "网线连接", "网页认证", "公共互联网");
                    SetNode(0, StatusTone.Success, "✓", "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", "有线已连接");
                }
                else
                {
                    SetTitles(isWifi ? "Wi-Fi 开关" : "网络接入", isWifi ? "校园 Wi-Fi" : "校园连接", "网页认证", "公共互联网");
                    SetNode(0, StatusTone.Success, "✓", isWifi ? radioOnLabel : "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", isPortalWifi ? "ahu.portal" : (isDot1x ? "ahu.dot1x" : (isWifi ? targetCampusWifi : "校园直连")));
                }
                SetNode(2, StatusTone.Success, "✓", "已认证在线");
                SetNode(3, StatusTone.Warning, "!", "暂不可达");
                SetLine(0, StatusTone.Success, true);
                SetLine(1, StatusTone.Success, true);
                SetLine(2, StatusTone.Warning, true);
            }
            else if (stage == "ExternalAvailable")
            {
                if (isDot1x)
                {
                    SetTitles("Wi-Fi 开关", "校园 Wi-Fi", "802.1X 认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", radioOnLabel);
                    SetNode(1, StatusTone.Success, "✓", "ahu.dot1x");
                    SetNode(2, StatusTone.Success, "✓", "已认证");
                    SetNode(3, StatusTone.Success, "✓", "可正常上网");
                    SetLine(0, StatusTone.Success, true);
                    SetLine(1, StatusTone.Success, true);
                    SetLine(2, StatusTone.Success, true);
                }
                else if (isPortalWifi)
                {
                    SetTitles("Wi-Fi 开关", "校园 Wi-Fi", "网页认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", radioOnLabel);
                    SetNode(1, StatusTone.Success, "✓", "ahu.portal");
                    SetNode(2, StatusTone.Success, "✓", "已认证");
                    SetNode(3, StatusTone.Success, "✓", "可正常上网");
                    SetLine(0, StatusTone.Success, true);
                    SetLine(1, StatusTone.Success, true);
                    SetLine(2, StatusTone.Success, true);
                }
                else if (isWired)
                {
                    SetTitles("有线网卡", "网线连接", "网页认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", "有线已连接");
                    SetNode(2, StatusTone.Success, "✓", "已认证");
                    SetNode(3, StatusTone.Success, "✓", "可正常上网");
                    SetLine(0, StatusTone.Success, true);
                    SetLine(1, StatusTone.Success, true);
                    SetLine(2, StatusTone.Success, true);
                }
                else
                {
                    SetTitles("网络接入", "当前网络", "校园网认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", "其他网络");
                    SetNode(2, StatusTone.Neutral, "–", "已跳过认证");
                    SetNode(3, StatusTone.Success, "✓", "可直接上网");
                    SetLine(0, StatusTone.Success, true);
                    SetLine(1, StatusTone.Neutral, false);
                    SetLine(2, StatusTone.Success, true);
                }
            }
            else if (stage == "AuthenticationNeeded")
            {
                bool rejected = auth == "Rejected" || vm.Tone == StatusTone.Danger;
                bool authResponded = !rejected && (auth == "Accepted" || auth == "AlreadyOnline");
                StatusTone authTone = rejected ? StatusTone.Danger : (authResponded ? StatusTone.Info : StatusTone.Warning);
                if (isWired)
                {
                    SetTitles("有线网卡", "网线连接", "网页认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", "有线已连接");
                }
                else
                {
                    SetTitles(isWifi ? "Wi-Fi 开关" : "网络接入", isWifi ? "校园 Wi-Fi" : "校园连接", "网页认证", "网络连通");
                    SetNode(0, StatusTone.Success, "✓", isWifi ? radioOnLabel : "网卡就绪");
                    SetNode(1, StatusTone.Success, "✓", isPortalWifi ? "ahu.portal" : (isWifi ? targetCampusWifi : "校园直连"));
                }
                SetNode(2, authTone, rejected ? "✕" : (authResponded ? "✓" : "!"),
                    rejected ? "认证未通过" : (auth == "AlreadyOnline" ? "已返回在线" : (auth == "Accepted" ? "已提交认证" : "等待网页认证")));
                SetNode(3, authResponded ? StatusTone.Info : StatusTone.Neutral, authResponded ? "…" : "–",
                    authResponded ? "正在确认连通" : "认证后上网");
                SetLine(0, StatusTone.Success, true);
                SetLine(1, authTone, true);
                SetLine(2, authResponded ? StatusTone.Info : StatusTone.Neutral, authResponded);
            }
            else if (stage == "WaitingForNetwork")
            {
                bool radioOff = radio == "SoftwareOff" || radio == "HardwareOff";
                SetTitles("Wi-Fi / 有线", "校园连接", "账号认证", "网络连通");
                SetNode(0, radioOff ? StatusTone.Warning : StatusTone.Info, radioOff ? "!" : "✓", radioOff ? "Wi-Fi 已关闭" : "等待接入");
                SetNode(1, StatusTone.Info, "…", "等待 " + targetCampusWifi + " / 网线");
                SetNode(2, StatusTone.Neutral, "–", "待连接后认证");
                SetNode(3, StatusTone.Neutral, "–", "未联网");
                SetLine(0, StatusTone.Neutral, false);
                SetLine(1, StatusTone.Neutral, false);
                SetLine(2, StatusTone.Neutral, false);
            }
            else if (stage == "NetworkMismatch")
            {
                SetTitles("网络接入", "当前网络", "校园网认证", "网络连通");
                SetNode(0, StatusTone.Success, "✓", "网卡就绪");
                SetNode(1, StatusTone.Warning, "!", "非校园直连");
                SetNode(2, StatusTone.Neutral, "–", "已跳过认证");
                SetNode(3, StatusTone.Neutral, "–", "未知");
                SetLine(0, StatusTone.Warning, true);
                SetLine(1, StatusTone.Neutral, false);
                SetLine(2, StatusTone.Neutral, false);
            }
            else
            {
                SetTitles("网络接入", "校园连接", "认证状态", "网络连通");
                SetNode(0, StatusTone.Info, "…", "检查中");
                SetNode(1, StatusTone.Neutral, "–", "待确认");
                SetNode(2, StatusTone.Neutral, "–", "172.16.253.3");
                SetNode(3, StatusTone.Neutral, "–", "待确认");
                SetLine(0, StatusTone.Neutral, false);
                SetLine(1, StatusTone.Neutral, false);
                SetLine(2, StatusTone.Neutral, false);
            }
        }
    }

    // =========================================================================
    // PAGE 2: AccountsPageView (Dual-Network Multi-Account Cards: ahu.portal/Wired + ahu.dot1x)
    // =========================================================================
    internal sealed class AccountsPageView : UserControl
    {
        private readonly string root;
        private readonly Action<string> notifyToast;
        private readonly Action onAccountsChanged;
        private readonly StackPanel cardsContainer;
        private readonly Border formCard;
        private readonly TextBlock formTitleText;
        private readonly TextBlock formHintText;
        private readonly TextBox userBox;
        private readonly PasswordField newPasswordField;
        private readonly CheckBox makeDefaultToggle;
        private readonly TextBlock errorText;
        private readonly Button saveBtn;
        private readonly Button addBtn;
        private readonly Border unreadableBanner;
        private readonly TextBlock unreadableText;
        private readonly Button portalTabBtn;
        private readonly Button dot1xTabBtn;
        private readonly TextBlock scopeHintText;
        private readonly Border syncStatusBanner;
        private readonly TextBlock syncStatusText;

        private readonly List<PasswordField> liveSavedFields = new List<PasswordField>();
        private bool isDot1xScope;
        private string revision;
        private string[] accounts = new string[0];
        private int portalAccountCount;
        private int dot1xAccountCount;
        private string editingTargetUser = "";
        private bool isAdding;
        private CredentialReadStatus currentState;

        internal int AccountCount { get { return portalAccountCount + dot1xAccountCount; } }
        internal int PortalAccountCount { get { return portalAccountCount; } }
        internal int Dot1xAccountCount { get { return dot1xAccountCount; } }
        internal bool IsDot1xScope { get { return isDot1xScope; } }

        private string CurrentCredentialFileName { get { return isDot1xScope ? "dot1x-credential.xml" : "credential.xml"; } }
        private string CurrentScopeLabel { get { return isDot1xScope ? "ahu.dot1x（802.1X）" : "ahu.portal / 有线网"; } }

        public AccountsPageView(string rootPath, Action<string> toast, Action changed)
        {
            root = rootPath;
            notifyToast = toast;
            onAccountsChanged = changed;

            var pageStack = new StackPanel();

            // Page Header
            var headDock = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
            addBtn = new Button
            {
                Content = "+ 新建账号",
                Style = ThemeSystem.PrimaryButtonStyle,
                MinHeight = 32,
                VerticalAlignment = VerticalAlignment.Center
            };
            addBtn.Click += (s, e) => OpenForm(true, "");
            DockPanel.SetDock(addBtn, Dock.Right);
            headDock.Children.Add(addBtn);

            var titleStack = new StackPanel();
            titleStack.Children.Add(ThemeSystem.CreatePageTitle("账号管理"));
            titleStack.Children.Add(ThemeSystem.CreatePageSubtitle("分别为 ahu.portal（含校园有线网）与 ahu.dot1x 配置独立加密账号，两套密码互不影响。"));
            headDock.Children.Add(titleStack);
            pageStack.Children.Add(headDock);

            // Dual-Network Scope Switcher (ahu.portal / Wired vs ahu.dot1x)
            var scopeBarPanel = new StackPanel { Orientation = Orientation.Horizontal };
            portalTabBtn = new Button
            {
                Content = "ahu.portal / 校园有线网",
                Style = ThemeSystem.FluentSegmentedButtonStyle,
                FontSize = 12.5,
                Padding = new Thickness(14, 6, 14, 6)
            };
            portalTabBtn.Click += (s, e) => SwitchScope(false);
            dot1xTabBtn = new Button
            {
                Content = "ahu.dot1x（802.1X 无线）",
                Style = ThemeSystem.FluentSegmentedButtonStyle,
                FontSize = 12.5,
                Padding = new Thickness(14, 6, 14, 6),
                Margin = new Thickness(4, 0, 0, 0)
            };
            dot1xTabBtn.Click += (s, e) => SwitchScope(true);
            scopeBarPanel.Children.Add(portalTabBtn);
            scopeBarPanel.Children.Add(dot1xTabBtn);

            var scopeBarWrap = new Border
            {
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(3),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 0, 0, 10),
                Child = scopeBarPanel
            };
            scopeBarWrap.SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
            scopeBarWrap.SetResourceReference(Border.BorderBrushProperty, "Brush.Divider");
            pageStack.Children.Add(scopeBarWrap);

            scopeHintText = ThemeSystem.CreateHintText("");
            scopeHintText.Margin = new Thickness(0, 0, 0, 12);
            pageStack.Children.Add(scopeHintText);

            // 802.1X sync feedback banner (hidden by default)
            syncStatusText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap };
            syncStatusBanner = new Border
            {
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 8, 12, 8),
                Margin = new Thickness(0, 0, 0, 12),
                Visibility = Visibility.Collapsed,
                Child = syncStatusText
            };
            pageStack.Children.Add(syncStatusBanner);

            // Unreadable warning banner
            unreadableText = new TextBlock { FontSize = 12.5, TextWrapping = TextWrapping.Wrap };
            unreadableText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.DangerText");
            unreadableBanner = new Border
            {
                CornerRadius = new CornerRadius(9),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 10, 14, 10),
                Margin = new Thickness(0, 0, 0, 12),
                Visibility = Visibility.Collapsed,
                Child = unreadableText
            };
            unreadableBanner.SetResourceReference(Border.BackgroundProperty, "Brush.DangerBg");
            unreadableBanner.SetResourceReference(Border.BorderBrushProperty, "Brush.DangerBorder");
            pageStack.Children.Add(unreadableBanner);

            // Inline Add / Edit Form Card
            var formStack = new StackPanel();
            var formHead = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
            var collapseBtn = new Button { Content = "收起", Style = ThemeSystem.GhostButtonStyle };
            collapseBtn.Click += (s, e) => CloseForm();
            DockPanel.SetDock(collapseBtn, Dock.Right);
            formHead.Children.Add(collapseBtn);
            formTitleText = ThemeSystem.CreateSectionTitle("新建校园网账号");
            formTitleText.Margin = new Thickness(0);
            formHead.Children.Add(formTitleText);
            formStack.Children.Add(formHead);

            formHintText = ThemeSystem.CreateHintText("密码由当前 Windows 用户 DPAPI 加密保存，绝不明文写入日志或诊断报告。");
            formHintText.Margin = new Thickness(0, 0, 0, 12);
            formStack.Children.Add(formHintText);

            var fieldGrid = new Grid { Margin = new Thickness(0, 0, 0, 10) };
            fieldGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            fieldGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
            fieldGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var userCol = new StackPanel();
            var userLbl = new TextBlock { Text = "校园网账号（学号 / 工号）", FontSize = 12, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 5) };
            userLbl.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            userBox = new TextBox();
            ThemeSystem.StyleInputControl(userBox);
            userCol.Children.Add(userLbl);
            userCol.Children.Add(userBox);
            Grid.SetColumn(userCol, 0);
            fieldGrid.Children.Add(userCol);

            var pwdCol = new StackPanel();
            var pwdLbl = new TextBlock { Text = "校园网密码", FontSize = 12, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 5) };
            pwdLbl.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            newPasswordField = new PasswordField();
            pwdCol.Children.Add(pwdLbl);
            pwdCol.Children.Add(newPasswordField);
            Grid.SetColumn(pwdCol, 2);
            fieldGrid.Children.Add(pwdCol);
            formStack.Children.Add(fieldGrid);

            errorText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8), Visibility = Visibility.Collapsed };
            errorText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.DangerText");
            formStack.Children.Add(errorText);

            var formFooter = new DockPanel { LastChildFill = false };
            makeDefaultToggle = new CheckBox
            {
                Content = "保存后设为默认登录账号",
                Style = ThemeSystem.FluentToggleSwitchStyle,
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(makeDefaultToggle, Dock.Left);
            formFooter.Children.Add(makeDefaultToggle);

            var formBtns = new StackPanel { Orientation = Orientation.Horizontal };
            var cancelFormBtn = new Button { Content = "取消", Style = ThemeSystem.CompactSecondaryButtonStyle, MinWidth = 72, Margin = new Thickness(0, 0, 8, 0) };
            cancelFormBtn.Click += (s, e) => CloseForm();
            saveBtn = new Button { Content = "保存账号", Style = ThemeSystem.CompactPrimaryButtonStyle, MinWidth = 92 };
            saveBtn.Click += (s, e) => SaveForm();
            formBtns.Children.Add(cancelFormBtn);
            formBtns.Children.Add(saveBtn);
            DockPanel.SetDock(formBtns, Dock.Right);
            formFooter.Children.Add(formBtns);
            formStack.Children.Add(formFooter);

            formCard = ThemeSystem.CreateCard(formStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12));
            formCard.SetResourceReference(Border.BorderBrushProperty, "Brush.AccentBorder");
            formCard.Visibility = Visibility.Collapsed;
            pageStack.Children.Add(formCard);

            // Accounts Cards Container
            cardsContainer = new StackPanel();
            pageStack.Children.Add(cardsContainer);

            // Security note bar
            var secDock = new DockPanel();
            var shield = FluentIcons.CreateIcon(FluentIcons.Shield, 16, "Brush.InfoText", 1.75);
            shield.Margin = new Thickness(0, 1, 10, 0);
            shield.VerticalAlignment = VerticalAlignment.Top;
            DockPanel.SetDock(shield, Dock.Left);
            secDock.Children.Add(shield);
            var secText = ThemeSystem.CreateHintText("两套账号分别由当前 Windows 用户 DPAPI 加密保存于本地 credential.xml（ahu.portal/有线）与 dot1x-credential.xml（ahu.dot1x）；窗口失焦或切换页面时自动隐藏明文，绝不写入日志或诊断报告。");
            secDock.Children.Add(secText);
            pageStack.Children.Add(ThemeSystem.CreateSubtleBox(secDock, new Thickness(12, 10, 12, 10), new Thickness(0, 4, 0, 0), 8));

            Content = pageStack;
            ThemeSystem.ThemeChanged += UpdateScopeTabStyles;
            Reload();
        }

        internal void SwitchScope(bool dot1x)
        {
            if (isDot1xScope == dot1x) return;
            isDot1xScope = dot1x;
            syncStatusBanner.Visibility = Visibility.Collapsed;
            formCard.Visibility = Visibility.Collapsed;
            Reload();
        }

        private void UpdateScopeTabStyles()
        {
            portalTabBtn.Content = "ahu.portal / 校园有线网" + (portalAccountCount > 0 ? " (" + portalAccountCount + ")" : "");
            dot1xTabBtn.Content = "ahu.dot1x（802.1X）" + (dot1xAccountCount > 0 ? " (" + dot1xAccountCount + ")" : "");

            Action<Button, bool> styleTab = (btn, active) =>
            {
                btn.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                if (active)
                {
                    btn.SetResourceReference(Control.BackgroundProperty, "Brush.CardBg");
                    btn.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
                    btn.SetResourceReference(Control.BorderBrushProperty, "Brush.Border");
                }
                else
                {
                    btn.Background = Brushes.Transparent;
                    btn.BorderBrush = Brushes.Transparent;
                    btn.SetResourceReference(Control.ForegroundProperty, "Brush.TextSecondary");
                }
            };
            styleTab(portalTabBtn, !isDot1xScope);
            styleTab(dot1xTabBtn, isDot1xScope);

            scopeHintText.Text = isDot1xScope
                ? "用于 ahu.dot1x 无线网的 802.1X 认证（无需网页登录），账号密码可与 ahu.portal 不同。保存或切换默认账号时将自动同步至当前用户的 Windows 无线配置（免管理员权限）。"
                : "用于 ahu.portal 无线网与校园有线网的网页认证（172.16.253.3），支持多账号与默认账号切换。与 ahu.dot1x 账号相互独立。";
        }

        private void ShowSyncFeedback(StatusTone tone, string message)
        {
            SolidColorBrush acc, bg, bd, txt;
            ThemeSystem.GetToneBrushes(tone, out acc, out bg, out bd, out txt);
            syncStatusBanner.Background = bg;
            syncStatusBanner.BorderBrush = bd;
            syncStatusText.Foreground = txt;
            syncStatusText.Text = message;
            syncStatusBanner.Visibility = Visibility.Visible;
        }

        private int TryCountAccountsForFile(string fileName)
        {
            try
            {
                string path = System.IO.Path.Combine(root, fileName);
                if (!File.Exists(path)) return 0;
                var list = RunActionForPath(path, "List", null, null, null, null).Select(o => Convert.ToString(o.BaseObject)).ToArray();
                return Math.Max(0, list.Length - 1);
            }
            catch
            {
                return 0;
            }
        }

        internal void ConcealAll()
        {
            newPasswordField.Conceal();
            for (int i = 0; i < liveSavedFields.Count; i++)
                liveSavedFields[i].Conceal();
        }

        internal void Reload()
        {
            ConcealAll();
            liveSavedFields.Clear();
            cardsContainer.Children.Clear();
            unreadableBanner.Visibility = Visibility.Collapsed;
            errorText.Visibility = Visibility.Collapsed;

            accounts = new string[0];
            revision = null;
            try
            {
                var list = RunAction("List", null, null, null).Select(o => Convert.ToString(o.BaseObject)).ToArray();
                revision = list[0];
                accounts = list.Skip(1).ToArray();
                currentState = accounts.Length > 0 ? CredentialReadStatus.Saved : CredentialReadStatus.Missing;
            }
            catch
            {
                currentState = CredentialReadStatus.Unreadable;
            }

            if (isDot1xScope)
            {
                dot1xAccountCount = accounts.Length;
                portalAccountCount = TryCountAccountsForFile("credential.xml");
            }
            else
            {
                portalAccountCount = accounts.Length;
                dot1xAccountCount = TryCountAccountsForFile("dot1x-credential.xml");
            }
            UpdateScopeTabStyles();

            addBtn.IsEnabled = currentState != CredentialReadStatus.Unreadable;
            saveBtn.IsEnabled = currentState != CredentialReadStatus.Unreadable;

            if (currentState == CredentialReadStatus.Unreadable)
            {
                formCard.Visibility = Visibility.Collapsed;
                unreadableText.Text = "已保存的账号文件（" + CurrentCredentialFileName + "）无法读取。为保护现有账号，已阻止覆盖。请检查 Windows 登录用户与目录权限，或从备份恢复。";
                unreadableBanner.Visibility = Visibility.Visible;
                return;
            }

            if (currentState == CredentialReadStatus.Missing)
            {
                var emptyStack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 8) };
                var emptyTitle = new TextBlock
                {
                    Text = isDot1xScope ? "尚未保存 ahu.dot1x（802.1X）账号" : "尚未保存 ahu.portal / 有线网账号",
                    FontSize = 14,
                    FontWeight = FontWeights.SemiBold,
                    HorizontalAlignment = HorizontalAlignment.Center
                };
                emptyTitle.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
                var emptySub = ThemeSystem.CreateHintText(isDot1xScope
                    ? "保存后将加密存储并自动同步至当前 Windows 用户的 ahu.dot1x 无线配置，可与 ahu.portal 使用不同账号密码。"
                    : "保存后将自动设为默认账号，用于 ahu.portal 与校园有线网的开机登录、手动登录与后台自动重连。");
                emptySub.TextAlignment = TextAlignment.Center;
                emptySub.Margin = new Thickness(0, 4, 0, 0);
                emptyStack.Children.Add(emptyTitle);
                emptyStack.Children.Add(emptySub);
                cardsContainer.Children.Add(ThemeSystem.CreateCard(emptyStack, new Thickness(20, 16, 20, 16), new Thickness(0, 0, 0, 12)));
                OpenForm(true, "");
                return;
            }

            for (int i = 0; i < accounts.Length; i++)
            {
                cardsContainer.Children.Add(BuildAccountCard(accounts[i], i == 0));
            }
        }

        private Border BuildAccountCard(string userName, bool isDefault)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            // Avatar Monogram
            string abbr = userName.Length >= 2 ? userName.Substring(0, 2).ToUpperInvariant() : userName.ToUpperInvariant();
            var avatarText = new TextBlock
            {
                Text = abbr,
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            avatarText.SetResourceReference(TextBlock.ForegroundProperty, isDefault ? "Brush.InfoText" : "Brush.TextSecondary");
            var avatar = new Border
            {
                Width = 40,
                Height = 40,
                CornerRadius = new CornerRadius(10),
                BorderThickness = new Thickness(1),
                Margin = new Thickness(0, 0, 14, 0),
                VerticalAlignment = VerticalAlignment.Top,
                Child = avatarText
            };
            avatar.SetResourceReference(Border.BackgroundProperty, isDefault ? "Brush.AccentSoft" : "Brush.CardSubtle");
            avatar.SetResourceReference(Border.BorderBrushProperty, isDefault ? "Brush.AccentBorder" : "Brush.Border");
            Grid.SetColumn(avatar, 0);
            grid.Children.Add(avatar);

            // Middle info + inline masked password reveal
            var infoStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            var nameRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var nameTb = new TextBlock
            {
                Text = userName,
                FontFamily = ThemeSystem.MonoFont,
                FontSize = 14.5,
                FontWeight = FontWeights.Bold,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 8, 0)
            };
            nameTb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            nameRow.Children.Add(nameTb);
            TextBlock pillTb;
            var pill = ThemeSystem.CreateStatusPill(
                isDefault ? (isDot1xScope ? "当前 802.1X 账号" : "默认账号") : "备用账号",
                isDefault ? StatusTone.Success : StatusTone.Neutral,
                out pillTb);
            nameRow.Children.Add(pill);
            infoStack.Children.Add(nameRow);

            var descTb = ThemeSystem.CreateHintText(isDot1xScope
                ? (isDefault ? "用于连接 ahu.dot1x 的 802.1X 无线认证（与 ahu.portal 独立）。" : "已加密保存，点击“设为默认”将切换并同步至 Windows ahu.dot1x 配置。")
                : (isDefault ? "用于 ahu.portal 无线网与校园有线网的手动登录、开机登录和后台自动重连。" : "已加密保存，点击右侧“设为默认”即可在下次网页认证时生效。"));
            descTb.Margin = new Thickness(0, 3, 0, 7);
            infoStack.Children.Add(descTb);

            var savedPwdField = new PasswordField(() => RevealPasswordFor(userName))
            {
                MaxWidth = 260,
                HorizontalAlignment = HorizontalAlignment.Left
            };
            liveSavedFields.Add(savedPwdField);
            infoStack.Children.Add(savedPwdField);

            Grid.SetColumn(infoStack, 1);
            grid.Children.Add(infoStack);

            // Right actions
            var actPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (isDot1xScope && isDefault)
            {
                var syncBtn = new Button { Content = "同步到系统 Wi-Fi", Style = ThemeSystem.CompactSecondaryButtonStyle, Margin = new Thickness(0, 0, 6, 0) };
                syncBtn.Click += (s, e) => SyncCurrentDot1xToWindows(userName);
                actPanel.Children.Add(syncBtn);
            }
            if (!isDefault)
            {
                var defBtn = new Button { Content = "设为默认", Style = ThemeSystem.CompactPrimaryButtonStyle, Margin = new Thickness(0, 0, 6, 0) };
                defBtn.Click += (s, e) => ExecuteSelectionAction("Default", userName);
                actPanel.Children.Add(defBtn);
            }
            var editBtn = new Button { Content = "编辑", Style = ThemeSystem.CompactSecondaryButtonStyle, Margin = new Thickness(0, 0, 6, 0) };
            editBtn.Click += (s, e) => OpenForm(false, userName);
            actPanel.Children.Add(editBtn);

            bool canDelete = !isDefault || accounts.Length == 1;
            var delBtn = new Button
            {
                Content = "删除",
                Style = canDelete ? ThemeSystem.DangerSoftButtonStyle : ThemeSystem.CompactSecondaryButtonStyle,
                IsEnabled = canDelete,
                ToolTip = canDelete ? "删除本机保存的此账号和密码" : "请先将其他账号设为默认"
            };
            ToolTipService.SetShowOnDisabled(delBtn, true);
            delBtn.Click += (s, e) =>
            {
                ConcealAll();
                string warning = accounts.Length == 1
                    ? (isDot1xScope ? "\n删除后将移除本助手保存的 ahu.dot1x 加密副本（不影响 ahu.portal / 有线网账号）。" : "\n删除后，ahu.portal 与校园有线网自动登录将无法使用，直到重新保存账号。")
                    : "";
                Window owner = Window.GetWindow(this);
                MessageBoxResult ans = owner != null
                    ? MessageBox.Show(owner, "从本机删除 " + CurrentScopeLabel + " 账号“" + userName + "”及其密码？" + warning, "删除账号", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No)
                    : MessageBox.Show("从本机删除 " + CurrentScopeLabel + " 账号“" + userName + "”及其密码？" + warning, "删除账号", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
                if (ans == MessageBoxResult.Yes) ExecuteSelectionAction("Delete", userName);
            };
            actPanel.Children.Add(delBtn);

            Grid.SetColumn(actPanel, 2);
            grid.Children.Add(actPanel);

            var card = ThemeSystem.CreateCard(grid, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 10));
            if (isDefault)
            {
                card.SetResourceReference(Border.BorderBrushProperty, "Brush.AccentBorder");
            }
            return card;
        }

        private void SyncCurrentDot1xToWindows(string userName)
        {
            if (!isDot1xScope || String.IsNullOrWhiteSpace(userName)) return;
            string pwd = RevealPasswordFor(userName);
            if (String.IsNullOrEmpty(pwd))
            {
                ShowSyncFeedback(StatusTone.Warning, "无法读取本地 ahu.dot1x 加密密码，请重新编辑保存。");
                return;
            }
            var res = new AHU.CampusNetwork.NativeCampusWlanReconnector(root).SyncDot1xCredentials(
                AHU.CampusNetwork.NativeCampusWlanReconnector.AhuDot1xProfileName,
                userName,
                pwd);
            ShowSyncFeedback(res.Succeeded ? StatusTone.Success : StatusTone.Warning, res.Message);
            if (notifyToast != null)
                notifyToast(res.Succeeded ? ("ahu.dot1x 802.1X 凭据已同步至 Windows（" + res.EapMethod + "）") : "已保存本地副本，但系统 802.1X 凭据同步未完成");
        }

        private void OpenForm(bool create, string targetUser)
        {
            ConcealAll();
            isAdding = create;
            editingTargetUser = targetUser ?? "";
            errorText.Visibility = Visibility.Collapsed;
            formTitleText.Text = create
                ? ("新建 " + CurrentScopeLabel + " 账号")
                : ("编辑 " + CurrentScopeLabel + " 账号 · " + editingTargetUser);
            formHintText.Text = create
                ? (isDot1xScope
                    ? "用于 ahu.dot1x 无线认证，可与 ahu.portal 账号不同；保存为默认账号时将自动同步至 Windows 802.1X 无线配置。"
                    : "密码由当前 Windows 用户 DPAPI 加密保存。未设为默认时，原默认账号继续用于登录。")
                : "请输入此账号的新密码；取消编辑或留空密码不会覆盖已保存的内容。";
            userBox.Text = create ? "" : editingTargetUser;
            newPasswordField.Input.Clear();
            bool showDefaultToggle = currentState == CredentialReadStatus.Saved && (create || (accounts.Length > 0 && !String.Equals(editingTargetUser, accounts[0], StringComparison.Ordinal)));
            makeDefaultToggle.Visibility = showDefaultToggle ? Visibility.Visible : Visibility.Collapsed;
            makeDefaultToggle.IsChecked = currentState == CredentialReadStatus.Missing;
            saveBtn.Content = create ? "保存账号" : "保存更改";
            formCard.Visibility = Visibility.Visible;
            if (create) userBox.Focus(); else newPasswordField.Input.Focus();
        }

        private void CloseForm()
        {
            ConcealAll();
            newPasswordField.Input.Clear();
            errorText.Visibility = Visibility.Collapsed;
            if (currentState == CredentialReadStatus.Saved)
                formCard.Visibility = Visibility.Collapsed;
        }

        private string RevealPasswordFor(string targetUser)
        {
            if (currentState != CredentialReadStatus.Saved) return null;
            try
            {
                var cred = (PSCredential)RunAction("Read", targetUser, null, null)[0].BaseObject;
                using (cred.Password)
                {
                    if (cred.UserName.Trim() == targetUser)
                        return cred.GetNetworkCredential().Password;
                }
            }
            catch { }
            Program.InvalidateCredentialSummaryCache();
            Reload();
            return null;
        }

        private void ExecuteSelectionAction(string operation, string targetUser)
        {
            ConcealAll();
            try
            {
                RunAction(operation, targetUser, null, null);
                Program.InvalidateCredentialSummaryCache();
                Reload();
                if (isDot1xScope && operation == "Default" && accounts.Length > 0)
                {
                    SyncCurrentDot1xToWindows(accounts[0]);
                }
                else if (isDot1xScope && operation == "Delete" && accounts.Length == 0)
                {
                    syncStatusBanner.Visibility = Visibility.Collapsed;
                }
                if (onAccountsChanged != null) onAccountsChanged();
                if (notifyToast != null)
                    notifyToast(operation == "Default"
                        ? ("已将 " + targetUser + " 设为 " + CurrentScopeLabel + " 默认账号")
                        : ("已删除 " + CurrentScopeLabel + " 账号 " + targetUser));
            }
            catch (Exception ex)
            {
                errorText.Text = FormatAccountError(ex);
                errorText.Visibility = Visibility.Visible;
            }
        }

        private void SaveForm()
        {
            ConcealAll();
            string userText = (userBox.Text ?? "").Trim();
            if (String.IsNullOrWhiteSpace(userText))
            {
                errorText.Text = "请输入校园网账号。";
                errorText.Visibility = Visibility.Visible;
                userBox.Focus();
                return;
            }
            bool shouldSyncDot1x = false;
            try
            {
                using (SecureString secure = newPasswordField.Input.SecurePassword)
                {
                    if (secure.Length == 0)
                    {
                        errorText.Text = currentState == CredentialReadStatus.Saved
                            ? "请输入新密码（密码为空不会覆盖原有账号）。"
                            : "请输入校园网密码。";
                        errorText.Visibility = Visibility.Visible;
                        newPasswordField.Input.Focus();
                        return;
                    }
                    secure.MakeReadOnly();
                    string op = (isAdding || currentState == CredentialReadStatus.Missing) ? "Add" : "Edit";
                    bool wasDefaultEdit = !isAdding && accounts.Length > 0 && String.Equals(editingTargetUser, accounts[0], StringComparison.Ordinal);
                    shouldSyncDot1x = isDot1xScope && (currentState == CredentialReadStatus.Missing || makeDefaultToggle.IsChecked == true || wasDefaultEdit);
                    RunAction(op, editingTargetUser, userText, secure);
                }
                newPasswordField.Input.Clear();
                formCard.Visibility = Visibility.Collapsed;
                Program.InvalidateCredentialSummaryCache();
                Reload();
                if (shouldSyncDot1x && accounts.Length > 0)
                {
                    SyncCurrentDot1xToWindows(accounts[0]);
                }
                if (onAccountsChanged != null) onAccountsChanged();
                if (!shouldSyncDot1x && notifyToast != null)
                    notifyToast(CurrentScopeLabel + " 账号 " + userText + " 已使用 DPAPI 加密保存");
            }
            catch (Exception ex)
            {
                errorText.Text = FormatAccountError(ex);
                errorText.Visibility = Visibility.Visible;
            }
        }

        private PSObject[] RunAction(string operation, string selectedUser, string user, SecureString secret)
        {
            return RunActionForPath(
                System.IO.Path.Combine(root, CurrentCredentialFileName),
                operation,
                revision,
                selectedUser,
                user,
                secret);
        }

        private PSObject[] RunActionForPath(string credFilePath, string operation, string expectedRev, string selectedUser, string user, SecureString secret)
        {
            Runspace rs;
            using (PowerShell ps = Program.CreateSanitizedPowerShell(out rs))
            {
                try
                {
                    ps.AddCommand(System.IO.Path.Combine(root, "Set-CampusCredential.ps1"))
                        .AddParameter("Operation", operation)
                        .AddParameter("CredentialPath", credFilePath);
                    if (operation != "List") ps.AddParameter("ExpectedRevision", expectedRev);
                    if (operation != "List" && operation != "Add") ps.AddParameter("SelectedUser", selectedUser);
                    if (secret != null)
                    {
                        ps.AddParameter("UserName", user).AddParameter("Password", secret);
                        if (makeDefaultToggle.IsChecked == true) ps.AddParameter("MakeDefault");
                    }
                    var output = ps.Invoke();
                    if (ps.HadErrors) throw new InvalidOperationException(ps.Streams.Error[0].Exception.Message);
                    return output.ToArray();
                }
                finally { rs.Dispose(); }
            }
        }

        private static string FormatAccountError(Exception ex)
        {
            string reason = ex.ToString();
            if (reason.Contains("AccountDuplicate")) return "此账号已保存。如需修改密码，请点击对应账号的“编辑”。";
            if (reason.Contains("AccountChanged")) return "账号列表已变更，请刷新后重试。";
            if (reason.Contains("AccountBusy")) return "正在登录校园网，请在登录结束后重试。";
            if (reason.Contains("SelectAnotherDefault")) return "请先将其他账号设为默认，再删除此账号。";
            return "无法更新账号，请检查账号文件和目录权限后重试。";
        }
    }

    // =========================================================================
    // PAGE 3: ActivityPageView (Embedded Segmented Filter + Modern Table)
    // =========================================================================
    internal sealed class ActivityPageView : UserControl
    {
        private readonly string root;
        private readonly Action<string> notifyToast;
        private readonly StackPanel segBar;
        private readonly List<Button> filterButtons = new List<Button>();
        private readonly DataGrid grid;
        private readonly TextBlock summaryText;
        private readonly TextBlock refreshBadgeText;
        private List<ActivityEntry> rows = new List<ActivityEntry>();
        private string activeCategory = "全部";
        private DateTime lastWrite = DateTime.MinValue;

        public ActivityPageView(string rootPath, Action<string> toast)
        {
            root = rootPath;
            notifyToast = toast;

            var dock = new DockPanel { LastChildFill = true };

            // Header
            var headDock = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
            var rightHead = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var refreshPill = ThemeSystem.CreateStatusPill("每 5 秒自动刷新", StatusTone.Neutral, out refreshBadgeText);
            refreshPill.Margin = new Thickness(0, 0, 8, 0);
            var refreshBtn = new Button { Content = "刷新", Style = ThemeSystem.CompactSecondaryButtonStyle };
            refreshBtn.Click += (s, e) => { Reload(true); if (notifyToast != null) notifyToast("已刷新最近连接记录"); };
            rightHead.Children.Add(refreshPill);
            rightHead.Children.Add(refreshBtn);
            DockPanel.SetDock(rightHead, Dock.Right);
            headDock.Children.Add(rightHead);

            var titleStack = new StackPanel();
            titleStack.Children.Add(ThemeSystem.CreatePageTitle("连接记录"));
            titleStack.Children.Add(ThemeSystem.CreatePageSubtitle("最近 500 条已脱敏网络与认证事件（不含账号、密码或私密字段）。"));
            headDock.Children.Add(titleStack);
            DockPanel.SetDock(headDock, Dock.Top);
            dock.Children.Add(headDock);

            // Segmented Filter Bar
            var filterDock = new DockPanel { LastChildFill = false, Margin = new Thickness(0, 0, 0, 10) };
            var copyHint = ThemeSystem.CreateHintText("选中行暂停刷新 · 支持 Ctrl+C 复制");
            copyHint.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(copyHint, Dock.Right);
            filterDock.Children.Add(copyHint);

            segBar = new StackPanel { Orientation = Orientation.Horizontal };
            string[] cats = new[] { "全部", "校园网认证", "Wi-Fi", "网络检测", "助手" };
            for (int i = 0; i < cats.Length; i++)
            {
                string cat = cats[i];
                var btn = new Button
                {
                    Content = cat,
                    Tag = cat,
                    Style = ThemeSystem.FluentSegmentedButtonStyle,
                    FontSize = 12,
                    Padding = new Thickness(10, 4, 10, 4),
                    Margin = new Thickness(i == 0 ? 0 : 2, 0, 0, 0)
                };
                btn.Click += (s, e) => SelectCategory(cat);
                filterButtons.Add(btn);
                segBar.Children.Add(btn);
            }
            var segBorder = ThemeSystem.CreateSubtleBox(segBar, new Thickness(3), new Thickness(0), 8);
            segBorder.HorizontalAlignment = HorizontalAlignment.Left;
            DockPanel.SetDock(segBorder, Dock.Left);
            filterDock.Children.Add(segBorder);
            DockPanel.SetDock(filterDock, Dock.Top);
            dock.Children.Add(filterDock);

            // Summary footer
            summaryText = ThemeSystem.CreateHintText("");
            summaryText.Margin = new Thickness(0, 8, 0, 0);
            DockPanel.SetDock(summaryText, Dock.Bottom);
            dock.Children.Add(summaryText);

            // Styled DataGrid
            grid = CreateStyledActivityGrid();
            var gridCard = ThemeSystem.CreateCard(grid, new Thickness(0), new Thickness(0), 10);
            gridCard.ClipToBounds = true;
            dock.Children.Add(gridCard);

            Content = dock;
            UpdateFilterStyles();
            UpdateRefreshInterval(Program.GetConfiguredUiRefreshSeconds());
            ThemeSystem.ThemeChanged += UpdateFilterStyles;
            Reload(true);
        }

        internal static DataGrid CreateStyledActivityGrid()
        {
            var dg = new DataGrid
            {
                IsReadOnly = true,
                AutoGenerateColumns = false,
                CanUserAddRows = false,
                CanUserSortColumns = false,
                HeadersVisibility = DataGridHeadersVisibility.Column,
                GridLinesVisibility = DataGridGridLinesVisibility.Horizontal,
                BorderThickness = new Thickness(0),
                MinRowHeight = 36,
                FontSize = 12.5,
                FontFamily = ThemeSystem.UiFont,
                ClipboardCopyMode = DataGridClipboardCopyMode.IncludeHeader
            };
            dg.SetResourceReference(Control.BackgroundProperty, "Brush.CardBg");
            dg.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
            dg.SetResourceReference(DataGrid.RowBackgroundProperty, "Brush.CardBg");
            dg.SetResourceReference(DataGrid.AlternatingRowBackgroundProperty, "Brush.CardSubtle");
            dg.SetResourceReference(DataGrid.HorizontalGridLinesBrushProperty, "Brush.Divider");

            var headerStyle = new Style(typeof(DataGridColumnHeader));
            headerStyle.Setters.Add(new Setter(Control.FontSizeProperty, 11.5));
            headerStyle.Setters.Add(new Setter(Control.FontWeightProperty, FontWeights.SemiBold));
            headerStyle.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(10, 9, 10, 9)));
            headerStyle.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.CardSubtle")));
            headerStyle.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.TextMuted")));
            headerStyle.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("Brush.Border")));
            headerStyle.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(0, 0, 0, 1)));
            dg.ColumnHeaderStyle = headerStyle;

            var cellStyle = new Style(typeof(DataGridCell));
            cellStyle.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(0)));
            cellStyle.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(4, 2, 4, 2)));
            cellStyle.Setters.Add(new Setter(Control.VerticalContentAlignmentProperty, VerticalAlignment.Center));
            dg.CellStyle = cellStyle;

            var timeStyle = new Style(typeof(TextBlock));
            timeStyle.Setters.Add(new Setter(TextBlock.FontFamilyProperty, ThemeSystem.MonoFont));
            timeStyle.Setters.Add(new Setter(TextBlock.FontSizeProperty, 12.0));
            timeStyle.Setters.Add(new Setter(TextBlock.ForegroundProperty, new DynamicResourceExtension("Brush.TextSecondary")));
            timeStyle.Setters.Add(new Setter(FrameworkElement.MarginProperty, new Thickness(8, 6, 8, 6)));
            timeStyle.Setters.Add(new Setter(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center));

            var catStyle = new Style(typeof(TextBlock));
            catStyle.Setters.Add(new Setter(TextBlock.FontWeightProperty, FontWeights.SemiBold));
            catStyle.Setters.Add(new Setter(TextBlock.ForegroundProperty, new DynamicResourceExtension("Brush.InfoText")));
            catStyle.Setters.Add(new Setter(FrameworkElement.MarginProperty, new Thickness(8, 6, 8, 6)));
            catStyle.Setters.Add(new Setter(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center));

            var textStyle = new Style(typeof(TextBlock));
            textStyle.Setters.Add(new Setter(TextBlock.TextWrappingProperty, TextWrapping.Wrap));
            textStyle.Setters.Add(new Setter(TextBlock.ForegroundProperty, new DynamicResourceExtension("Brush.TextPrimary")));
            textStyle.Setters.Add(new Setter(FrameworkElement.MarginProperty, new Thickness(8, 6, 8, 6)));
            textStyle.Setters.Add(new Setter(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center));

            dg.Columns.Add(new DataGridTextColumn { Header = "本地时间", Binding = new Binding("Time"), ElementStyle = timeStyle, Width = new DataGridLength(154) });
            dg.Columns.Add(new DataGridTextColumn { Header = "类型", Binding = new Binding("Category"), ElementStyle = catStyle, Width = new DataGridLength(90) });
            dg.Columns.Add(new DataGridTextColumn { Header = "来源", Binding = new Binding("Source"), ElementStyle = textStyle, Width = new DataGridLength(58) });
            dg.Columns.Add(new DataGridTextColumn { Header = "事件说明", Binding = new Binding("Message"), ElementStyle = textStyle, Width = new DataGridLength(1, DataGridLengthUnitType.Star) });
            return dg;
        }

        private void SelectCategory(string cat)
        {
            activeCategory = cat;
            UpdateFilterStyles();
            ApplyFilter();
        }

        private void UpdateFilterStyles()
        {
            for (int i = 0; i < filterButtons.Count; i++)
            {
                Button b = filterButtons[i];
                bool active = String.Equals(b.Tag as string, activeCategory, StringComparison.Ordinal);
                b.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                if (active)
                {
                    b.SetResourceReference(Control.BackgroundProperty, "Brush.CardBg");
                    b.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
                    b.SetResourceReference(Control.BorderBrushProperty, "Brush.Border");
                }
                else
                {
                    b.Background = Brushes.Transparent;
                    b.BorderBrush = Brushes.Transparent;
                    b.SetResourceReference(Control.ForegroundProperty, "Brush.TextSecondary");
                }
            }
        }

        internal void UpdateRefreshInterval(int seconds)
        {
            refreshBadgeText.Text = "每 " + Math.Max(2, Math.Min(60, seconds)) + " 秒自动刷新";
        }

        internal void ReloadIfChanged()
        {
            if (grid.SelectedItems.Count > 0) return;
            try
            {
                DateTime wt = File.GetLastWriteTimeUtc(System.IO.Path.Combine(root, "campus-activity.log"));
                if (wt != lastWrite) Reload(false);
            }
            catch { }
        }

        internal void Reload(bool force)
        {
            try
            {
                lastWrite = File.GetLastWriteTimeUtc(System.IO.Path.Combine(root, "campus-activity.log"));
                rows = ActivityEntry.ReadRecent(root);
                ApplyFilter();
            }
            catch
            {
                summaryText.Text = "暂时无法读取连接记录，请稍后刷新。";
            }
        }

        private void ApplyFilter()
        {
            var filtered = rows.Where(r => activeCategory == "全部" || r.Category == activeCategory).ToList();
            grid.ItemsSource = filtered;
            if (filterButtons.Count > 0)
                filterButtons[0].Content = "全部 (" + rows.Count + ")";
            summaryText.Text = rows.Count == 0
                ? "暂无连接记录。助手运行后会自动记录网络与认证变化。"
                : ("最近 " + rows.Count + " 条中显示 " + filtered.Count + " 条，最新在前。");
        }
    }

    // =========================================================================
    // PAGE 4: IntervalsPageView (Embedded 4 Preset Cards + 17 Controls)
    // =========================================================================
    internal sealed class IntervalsPageView : UserControl
    {
        private readonly string root;
        private readonly Action<string> notifyToast;
        private readonly Action onSaved;
        private readonly Dictionary<string, TextBox> controls = new Dictionary<string, TextBox>();
        private readonly Dictionary<string, RadioButton> presetRadios = new Dictionary<string, RadioButton>();
        private readonly Dictionary<string, string> initialLegacyValues = new Dictionary<string, string>();
        private readonly TextBlock modeHintText;
        private readonly TextBlock errorText;
        private readonly Expander advExpander;
        private readonly Button saveBtn;
        private readonly Button restoreBtn;
        private bool suppressPresetSwitch;
        private bool configLoadedReliably;
        private string initialLoadError;
        internal string SelectedPreset { get; private set; }

        private static readonly HashSet<string> AdvancedKeys = new HashSet<string>
        {
            "wifiEnablePollSeconds", "wifiEnableTimeoutSeconds", "wifiRetryMaxSeconds", "retryMaxSeconds",
            "requestTimeoutSeconds", "networkReadyTimeoutSeconds", "heartbeatIntervalSeconds", "uiRefreshIntervalSeconds"
        };

        public IntervalsPageView(string rootPath, Action<string> toast, Action saved)
        {
            root = rootPath;
            notifyToast = toast;
            onSaved = saved;

            var pageStack = new StackPanel();

            // Header
            var headDock = new DockPanel { Margin = new Thickness(0, 0, 0, 14) };
            var btnPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            restoreBtn = new Button { Content = "恢复默认", Style = ThemeSystem.CompactSecondaryButtonStyle, Margin = new Thickness(0, 0, 8, 0) };
            restoreBtn.Click += (s, e) => RestoreDefaults();
            saveBtn = new Button { Content = "保存更改", Style = ThemeSystem.CompactPrimaryButtonStyle, MinWidth = 90 };
            saveBtn.Click += (s, e) => SaveChanges();
            btnPanel.Children.Add(restoreBtn);
            btnPanel.Children.Add(saveBtn);
            DockPanel.SetDock(btnPanel, Dock.Right);
            headDock.Children.Add(btnPanel);

            var titleStack = new StackPanel();
            titleStack.Children.Add(ThemeSystem.CreatePageTitle("检测频率与超时"));
            titleStack.Children.Add(ThemeSystem.CreatePageSubtitle("选择预设或微调各类检测与重试间隔，保存后即时生效，无需重启助手。"));
            headDock.Children.Add(titleStack);
            pageStack.Children.Add(headDock);

            errorText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10), Visibility = Visibility.Collapsed };
            errorText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.DangerText");
            pageStack.Children.Add(errorText);

            // 4 Preset Cards
            var presetGrid = new Grid { Margin = new Thickness(0, 0, 0, 10) };
            for (int i = 0; i < 4; i++)
            {
                presetGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                if (i < 3) presetGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
            }
            string grpName = "EmbeddedPreset_" + Guid.NewGuid().ToString("N");
            AddPresetCard(presetGrid, 0, grpName, "powerSaving", "节能", "", "校园网 120s · 公共互联网 600s，极低唤醒开销");
            AddPresetCard(presetGrid, 2, grpName, "balanced", "均衡", "默认", "校园网 30s · 公共互联网 180s，速度与低功耗平衡");
            AddPresetCard(presetGrid, 4, grpName, "fast", "快速", "", "校园网 15s · 公共互联网 60s，适合易掉线环境");
            AddPresetCard(presetGrid, 6, grpName, "custom", "自定义", "", "修改下方任意数值后自动切换为此模式");
            pageStack.Children.Add(presetGrid);

            modeHintText = ThemeSystem.CreateHintText("");
            modeHintText.Margin = new Thickness(2, 0, 2, 12);
            pageStack.Children.Add(modeHintText);

            // Group 1: 网络检测
            var netStack = new StackPanel();
            netStack.Children.Add(ThemeSystem.CreateSectionTitle("网络检测"));
            AddRow(netStack, "wifiRadioCheckSeconds", "Wi-Fi 开关检测间隔", "仅本地检查无线开关状态，不顺带请求学校或公共互联网（2–300 秒）", true, false);
            AddRow(netStack, "wifiConnectCheckSeconds", "Wi-Fi 连接检测间隔", "断网时检查无线连接与重连状态的周期（2–300 秒）", true, false);
            AddRow(netStack, "wiredBroadbandCheckSeconds", "有线及宽带检测间隔", "本地检查有线网卡与宽带拨号，避免抢占正在使用的网络（5–600 秒）", true, true);
            pageStack.Children.Add(ThemeSystem.CreateCard(netStack, new Thickness(16, 14, 16, 10), new Thickness(0, 0, 0, 12)));

            // Group 2: 校园网检测
            var campusStack = new StackPanel();
            campusStack.Children.Add(ThemeSystem.CreateSectionTitle("校园网检测"));
            AddRow(campusStack, "checkIntervalSeconds", "校园网认证状态检测间隔", "检查学校认证页是否在线的常规周期（15–3600 秒）", true, false);
            AddRow(campusStack, "internetCheckSeconds", "公共互联网连通性检测间隔", Program.PublicInternetProbeNote + "。网络稳定时复核公共互联网连通性的周期（30–3600 秒）", true, true);
            pageStack.Children.Add(ThemeSystem.CreateCard(campusStack, new Thickness(16, 14, 16, 10), new Thickness(0, 0, 0, 12)));

            // Group 3: 自动恢复
            var recStack = new StackPanel();
            recStack.Children.Add(ThemeSystem.CreateSectionTitle("自动恢复"));
            AddRow(recStack, "networkChangeDebounceSeconds", "网络变化等待时间", "网卡切换或系统唤醒后的合并防抖等待，支持小数（0.5–30 秒）", true, false);
            AddRow(recStack, "autoEnableWifiDelaySeconds", "自动打开 Wi-Fi 延时", "Wi-Fi 关闭且无宽带时等待多久再自动开启，0 为立即开启（0–3600 秒）", true, false);
            AddRow(recStack, "wifiRetryBaseSeconds", "Wi-Fi 首次失败重试间隔", "自动连接校园 Wi-Fi 失败后的首次等待时间（10–1800 秒）", true, false);
            AddRow(recStack, "retryBaseSeconds", "登录首次失败重试间隔", "校园网自动登录未成功后的首次重试等待时间（10–3600 秒）", true, true);
            pageStack.Children.Add(ThemeSystem.CreateCard(recStack, new Thickness(16, 14, 16, 10), new Thickness(0, 0, 0, 12)));

            // Group 4: 高级设置 (default collapsed)
            var advStack = new StackPanel { Margin = new Thickness(0, 10, 0, 0) };
            AddRow(advStack, "wifiEnablePollSeconds", "Wi-Fi 开启确认轮询", "请求打开 Wi-Fi 后确认开关就绪的轮询周期（默认 2 秒，1–10 秒）", false, false);
            AddRow(advStack, "wifiEnableTimeoutSeconds", "Wi-Fi 开启超时", "等待系统确认 Wi-Fi 开启的最长时间（默认 15 秒，5–60 秒）", false, false);
            AddRow(advStack, "wifiRetryMaxSeconds", "Wi-Fi 最大重试间隔", "Wi-Fi 连续失败退避等待上限（默认 240 秒，60–1800 秒）", false, false);
            AddRow(advStack, "retryMaxSeconds", "认证最大重试间隔", "校园网认证连续失败退避上限（默认 900 秒，60–3600 秒）", false, false);
            AddRow(advStack, "requestTimeoutSeconds", "请求超时", "单次校园网检测或登录请求超时上限（默认 10 秒，3–60 秒）", false, false);
            AddRow(advStack, "networkReadyTimeoutSeconds", "开机网络等待", "开机一次登录等待网络就绪的最长时间（默认 120 秒，15–600 秒）", false, false);
            AddRow(advStack, "heartbeatIntervalSeconds", "后台心跳", "后台服务更新独立心跳文件的周期（默认 15 秒，5–60 秒）", false, false);
            AddRow(advStack, "uiRefreshIntervalSeconds", "主界面刷新", "主窗口与托盘自动刷新的周期（默认 5 秒，2–60 秒）", false, true);

            var advHeader = new TextBlock { Text = "高级设置（开启确认、重试上限、超时、心跳与刷新 · 8 项）", FontSize = 13, FontWeight = FontWeights.SemiBold };
            advHeader.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            advExpander = new Expander { Header = advHeader, IsExpanded = false, Content = advStack };
            pageStack.Children.Add(ThemeSystem.CreateCard(advExpander, new Thickness(16, 12, 16, 12), new Thickness(0)));

            Content = pageStack;
            ReloadFromDisk();
        }

        private void AddPresetCard(Grid grid, int col, string groupName, string key, string title, string tag, string desc)
        {
            var stack = new StackPanel();
            var head = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
            if (!String.IsNullOrEmpty(tag))
            {
                TextBlock tagTb;
                var pill = ThemeSystem.CreateStatusPill(tag, StatusTone.Info, out tagTb);
                tagTb.FontSize = 10;
                pill.Padding = new Thickness(6, 1, 6, 1);
                DockPanel.SetDock(pill, Dock.Right);
                head.Children.Add(pill);
            }
            var titleTb = new TextBlock { Text = title, FontSize = 13, FontWeight = FontWeights.Bold };
            titleTb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            head.Children.Add(titleTb);
            stack.Children.Add(head);

            var descTb = new TextBlock { Text = desc, FontSize = 11, TextWrapping = TextWrapping.Wrap, LineHeight = 15.5 };
            descTb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            stack.Children.Add(descTb);

            var rb = new RadioButton
            {
                GroupName = groupName,
                Style = ThemeSystem.FluentPresetCardStyle,
                Content = stack
            };
            rb.Checked += (s, e) =>
            {
                if (suppressPresetSwitch) return;
                SelectedPreset = key;
                if (key == "powerSaving") ApplyPresetValues(IntervalsWindow.PowerSavingPreset, "powerSaving");
                else if (key == "balanced") ApplyPresetValues(IntervalsWindow.BalancedPreset, "balanced");
                else if (key == "fast") ApplyPresetValues(IntervalsWindow.FastPreset, "fast");
                else UpdateModeHint("custom");
            };
            presetRadios[key] = rb;
            Grid.SetColumn(rb, col);
            grid.Children.Add(rb);
        }

        private void AddRow(StackPanel parent, string key, string label, string hint, bool isBasic, bool isLast)
        {
            var rowGrid = new Grid { Margin = new Thickness(0, 7, 0, 7) };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });

            var left = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 14, 0) };
            var lbl = new TextBlock { Text = label, FontSize = 13, FontWeight = FontWeights.Medium, TextWrapping = TextWrapping.Wrap };
            lbl.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            left.Children.Add(lbl);
            var h = ThemeSystem.CreateHintText(hint);
            h.Margin = new Thickness(0, 2, 0, 0);
            left.Children.Add(h);
            Grid.SetColumn(left, 0);
            rowGrid.Children.Add(left);

            var box = new TextBox
            {
                Width = 78,
                HorizontalContentAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };
            ThemeSystem.StyleInputControl(box);
            box.FontFamily = ThemeSystem.MonoFont;
            if (isBasic)
            {
                box.TextChanged += (s, e) =>
                {
                    if (suppressPresetSwitch) return;
                    if (SelectedPreset != "custom")
                    {
                        suppressPresetSwitch = true;
                        try
                        {
                            SelectedPreset = "custom";
                            presetRadios["custom"].IsChecked = true;
                            UpdateModeHint("custom");
                        }
                        finally { suppressPresetSwitch = false; }
                    }
                };
            }
            Grid.SetColumn(box, 1);
            rowGrid.Children.Add(box);
            controls[key] = box;

            var unit = new TextBlock { Text = "秒", FontSize = 12, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
            unit.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            Grid.SetColumn(unit, 2);
            rowGrid.Children.Add(unit);

            parent.Children.Add(rowGrid);
            if (!isLast) parent.Children.Add(ThemeSystem.CreateDivider(new Thickness(0)));
        }

        internal void ReloadFromDisk()
        {
            bool existed;
            Dictionary<string, object> loaded;
            string loadErr;
            configLoadedReliably = SettingsWindow.TryLoadExistingConfig(root, out existed, out loaded, out loadErr);
            initialLoadError = configLoadedReliably ? null : (loadErr + " 为防止默认值覆盖原有设置，已禁止保存。");
            if (!configLoadedReliably) loaded = new Dictionary<string, object>();

            var w = SettingsWindow.EnsureSection(loaded, "worker");
            var app = SettingsWindow.EnsureSection(loaded, "app");

            suppressPresetSwitch = true;
            try
            {
                initialLegacyValues.Clear();
                controls["wifiRadioCheckSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wifiRadioCheckSeconds", 10).ToString(CultureInfo.InvariantCulture);
                controls["wifiConnectCheckSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wifiConnectCheckSeconds", 15).ToString(CultureInfo.InvariantCulture);
                controls["wiredBroadbandCheckSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wiredBroadbandCheckSeconds", 30).ToString(CultureInfo.InvariantCulture);
                controls["checkIntervalSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "checkIntervalSeconds", 30).ToString(CultureInfo.InvariantCulture);
                controls["internetCheckSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "internetCheckSeconds", 180).ToString(CultureInfo.InvariantCulture);
                controls["networkChangeDebounceSeconds"].Text = IntervalsWindow.FormatDouble(IntervalsWindow.ReadDoubleOrDefault(w, "networkChangeDebounceSeconds", 2.5));
                controls["autoEnableWifiDelaySeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "autoEnableWifiDelaySeconds", 0).ToString(CultureInfo.InvariantCulture);
                controls["wifiRetryBaseSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wifiRetryBaseSeconds", 60).ToString(CultureInfo.InvariantCulture);
                string initRetryBase = IntervalsWindow.ReadIntOrDefault(w, "retryBaseSeconds", 60).ToString(CultureInfo.InvariantCulture);
                controls["retryBaseSeconds"].Text = initRetryBase;

                controls["wifiEnablePollSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wifiEnablePollSeconds", 2).ToString(CultureInfo.InvariantCulture);
                controls["wifiEnableTimeoutSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wifiEnableTimeoutSeconds", 15).ToString(CultureInfo.InvariantCulture);
                controls["wifiRetryMaxSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "wifiRetryMaxSeconds", 240).ToString(CultureInfo.InvariantCulture);
                string initRetryMax = IntervalsWindow.ReadIntOrDefault(w, "retryMaxSeconds", 900).ToString(CultureInfo.InvariantCulture);
                controls["retryMaxSeconds"].Text = initRetryMax;
                string initReqTimeout = IntervalsWindow.ReadIntOrDefault(w, "requestTimeoutSeconds", 10).ToString(CultureInfo.InvariantCulture);
                controls["requestTimeoutSeconds"].Text = initReqTimeout;
                string initNetReady = IntervalsWindow.ReadIntOrDefault(w, "networkReadyTimeoutSeconds", 120).ToString(CultureInfo.InvariantCulture);
                controls["networkReadyTimeoutSeconds"].Text = initNetReady;
                controls["heartbeatIntervalSeconds"].Text = IntervalsWindow.ReadIntOrDefault(w, "heartbeatIntervalSeconds", 15).ToString(CultureInfo.InvariantCulture);
                controls["uiRefreshIntervalSeconds"].Text = IntervalsWindow.ReadIntOrDefault(app, "uiRefreshIntervalSeconds", 5).ToString(CultureInfo.InvariantCulture);

                RecordLegacy("retryBaseSeconds", initRetryBase, 10, 3600, 1, 86400);
                RecordLegacy("retryMaxSeconds", initRetryMax, 60, 3600, 1, 86400);
                RecordLegacy("requestTimeoutSeconds", initReqTimeout, 3, 60, 1, 60);
                RecordLegacy("networkReadyTimeoutSeconds", initNetReady, 15, 600, 1, 3600);

                string preset = IntervalsWindow.ResolvePresetFromWorker(w);
                SelectedPreset = preset;
                presetRadios[preset].IsChecked = true;
                UpdateModeHint(preset);
            }
            finally { suppressPresetSwitch = false; }

            saveBtn.IsEnabled = configLoadedReliably;
            restoreBtn.IsEnabled = configLoadedReliably;
            errorText.Text = initialLoadError ?? "";
            errorText.Visibility = String.IsNullOrEmpty(initialLoadError) ? Visibility.Collapsed : Visibility.Visible;
        }

        private void RecordLegacy(string key, string text, int uiMin, int uiMax, int legacyMin, int legacyMax)
        {
            int v;
            if (Int32.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out v) &&
                (v < uiMin || v > uiMax) && v >= legacyMin && v <= legacyMax)
                initialLegacyValues[key] = text;
        }

        private void ApplyPresetValues(IntervalsWindow.PresetValues p, string key)
        {
            suppressPresetSwitch = true;
            try
            {
                SelectedPreset = key;
                controls["wifiRadioCheckSeconds"].Text = p.WifiRadio.ToString(CultureInfo.InvariantCulture);
                controls["wifiConnectCheckSeconds"].Text = p.WifiConnect.ToString(CultureInfo.InvariantCulture);
                controls["wiredBroadbandCheckSeconds"].Text = p.WiredBroadband.ToString(CultureInfo.InvariantCulture);
                controls["checkIntervalSeconds"].Text = p.CampusAuth.ToString(CultureInfo.InvariantCulture);
                controls["internetCheckSeconds"].Text = p.Internet.ToString(CultureInfo.InvariantCulture);
                controls["networkChangeDebounceSeconds"].Text = IntervalsWindow.FormatDouble(p.NetworkDebounce);
                controls["autoEnableWifiDelaySeconds"].Text = p.AutoEnableWifiDelay.ToString(CultureInfo.InvariantCulture);
                controls["wifiRetryBaseSeconds"].Text = p.WifiRetryBase.ToString(CultureInfo.InvariantCulture);
                controls["retryBaseSeconds"].Text = p.AuthRetryBase.ToString(CultureInfo.InvariantCulture);
                presetRadios[key].IsChecked = true;
                UpdateModeHint(key);
                if (configLoadedReliably) errorText.Visibility = Visibility.Collapsed;
            }
            finally { suppressPresetSwitch = false; }
        }

        private void RestoreDefaults()
        {
            suppressPresetSwitch = true;
            try
            {
                ApplyPresetValues(IntervalsWindow.BalancedPreset, "balanced");
                controls["wifiEnablePollSeconds"].Text = "2";
                controls["wifiEnableTimeoutSeconds"].Text = "15";
                controls["wifiRetryMaxSeconds"].Text = "240";
                controls["retryMaxSeconds"].Text = "900";
                controls["requestTimeoutSeconds"].Text = "10";
                controls["networkReadyTimeoutSeconds"].Text = "120";
                controls["heartbeatIntervalSeconds"].Text = "15";
                controls["uiRefreshIntervalSeconds"].Text = "5";
                initialLegacyValues.Clear();
                errorText.Visibility = Visibility.Collapsed;
            }
            finally { suppressPresetSwitch = false; }
            if (notifyToast != null) notifyToast("已恢复均衡默认参数（点击“保存更改”生效）");
        }

        private void UpdateModeHint(string key)
        {
            switch (key)
            {
                case "powerSaving":
                    modeHintText.Text = "节能模式：更低频轮询（Wi-Fi 开关 30 秒 / 校园网 120 秒 / 公共互联网 600 秒），适合注重续航与极低后台开销的场景。";
                    break;
                case "fast":
                    modeHintText.Text = "快速模式：更高频检测与更短重试等待（Wi-Fi 开关 5 秒 / 校园网 15 秒 / 公共互联网 60 秒），适合网络波动较多的环境。";
                    break;
                case "custom":
                    modeHintText.Text = "自定义模式：按下方填写的数值即时调度；也可随时切回预设或点击“恢复默认”。";
                    break;
                default:
                    modeHintText.Text = "均衡模式（默认）：本地 Wi-Fi 10/15 秒独立检测，校园网 30 秒、公共互联网 180 秒，兼顾响应速度与低功耗。";
                    break;
            }
        }

        private void SaveChanges()
        {
            if (!configLoadedReliably) return;
            string badKey;
            string err = IntervalsWindow.Save(root, SelectedPreset, controls, initialLegacyValues, out badKey);
            if (err == null)
            {
                errorText.Visibility = Visibility.Collapsed;
                Program.ApplyUiRefreshInterval(SettingsWindow.LoadConfigDictionaryOrEmpty(root));
                if (onSaved != null) onSaved();
                if (notifyToast != null) notifyToast("检测间隔已保存并即时生效，无需重启");
            }
            else
            {
                errorText.Text = err;
                errorText.Visibility = Visibility.Visible;
                if (!String.IsNullOrEmpty(badKey) && AdvancedKeys.Contains(badKey))
                    advExpander.IsExpanded = true;
                if (!String.IsNullOrEmpty(badKey) && controls.ContainsKey(badKey))
                {
                    controls[badKey].Focus();
                    controls[badKey].BringIntoView();
                }
            }
        }
    }

    // =========================================================================
    // PAGE 5: SettingsPageView (Theme Switcher + Fluent Toggle Switches)
    // =========================================================================
    internal sealed class SettingsPageView : UserControl
    {
        private readonly string root;
        private readonly Action<string> notifyToast;
        private readonly Action<string> navigatePage;
        private readonly Action onSaved;
        private readonly Dictionary<string, Control> controls = new Dictionary<string, Control>();
        private readonly ComboBox profilesCombo;
        private readonly Border wifiBackupPill;
        private readonly TextBlock wifiBackupPillText;
        private readonly TextBlock targetHintText;
        private readonly TextBlock intervalsSummaryText;
        private readonly TextBlock errorText;
        private readonly Expander advExpander;
        private readonly Button saveBtn;
        private readonly Dictionary<ThemePreference, Button> themeButtons = new Dictionary<ThemePreference, Button>();
        private Dictionary<string, object> configValues = new Dictionary<string, object>();
        private bool configLoadedReliably;

        public SettingsPageView(string rootPath, Action<string> toast, Action<string> navigate, Action saved)
        {
            root = rootPath;
            notifyToast = toast;
            navigatePage = navigate;
            onSaved = saved;

            var pageStack = new StackPanel();

            // Header
            var headDock = new DockPanel { Margin = new Thickness(0, 0, 0, 14) };
            saveBtn = new Button { Content = "保存设置", Style = ThemeSystem.CompactPrimaryButtonStyle, MinWidth = 96, VerticalAlignment = VerticalAlignment.Center };
            saveBtn.Click += (s, e) => SaveSettings();
            DockPanel.SetDock(saveBtn, Dock.Right);
            headDock.Children.Add(saveBtn);

            var titleStack = new StackPanel();
            titleStack.Children.Add(ThemeSystem.CreatePageTitle("应用设置"));
            titleStack.Children.Add(ThemeSystem.CreatePageSubtitle("配置外观主题、自动登录策略、校园 Wi-Fi 辅助恢复以及 Windows 启动行为。"));
            headDock.Children.Add(titleStack);
            pageStack.Children.Add(headDock);

            errorText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10), Visibility = Visibility.Collapsed };
            errorText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.DangerText");
            pageStack.Children.Add(errorText);

            // Card 0: 外观与主题
            var themeStack = new StackPanel();
            themeStack.Children.Add(ThemeSystem.CreateSectionTitle("外观与主题"));
            var themeRow = new DockPanel { LastChildFill = true };
            var themeSeg = new StackPanel { Orientation = Orientation.Horizontal };
            AddThemeButton(themeSeg, ThemePreference.System, "跟随系统");
            AddThemeButton(themeSeg, ThemePreference.Light, "Fluent 浅色");
            AddThemeButton(themeSeg, ThemePreference.Dark, "Fluent 深色");
            var themeSegBox = ThemeSystem.CreateSubtleBox(themeSeg, new Thickness(3), new Thickness(12, 0, 0, 0), 8);
            themeSegBox.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(themeSegBox, Dock.Right);
            themeRow.Children.Add(themeSegBox);

            var themeText = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var themeName = new TextBlock { Text = "界面颜色主题", FontSize = 13, FontWeight = FontWeights.Medium };
            themeName.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            themeText.Children.Add(themeName);
            themeText.Children.Add(ThemeSystem.CreateHintText("默认跟随 Windows 系统浅色/深色设置，也可在此或侧边栏随时手动切换。"));
            themeRow.Children.Add(themeText);
            themeStack.Children.Add(themeRow);
            pageStack.Children.Add(ThemeSystem.CreateCard(themeStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // Card 1: 自动登录
            var autoStack = new StackPanel();
            autoStack.Children.Add(ThemeSystem.CreateSectionTitle("自动登录"));
            AddToggleRow(autoStack, "enabled", "开启后台自动登录", "检测到校园网离线且无法访问公共互联网时自动完成网页认证。", false);
            AddToggleRow(autoStack, "checkAfterResume", "电脑唤醒后立即检测校园网", "从睡眠或休眠恢复后主动触发一次防抖复查。", true);

            var ivLinkDock = new DockPanel { Margin = new Thickness(0, 2, 0, 0) };
            var goIvBtn = new Button { Content = "调整检测频率 →", Style = ThemeSystem.GhostButtonStyle, VerticalAlignment = VerticalAlignment.Center };
            goIvBtn.Click += (s, e) => { if (navigatePage != null) navigatePage("intervals"); };
            DockPanel.SetDock(goIvBtn, Dock.Right);
            ivLinkDock.Children.Add(goIvBtn);
            intervalsSummaryText = ThemeSystem.CreateHintText("");
            intervalsSummaryText.VerticalAlignment = VerticalAlignment.Center;
            ivLinkDock.Children.Add(intervalsSummaryText);
            autoStack.Children.Add(ThemeSystem.CreateSubtleBox(ivLinkDock, new Thickness(10, 8, 10, 8), new Thickness(0, 8, 0, 0), 7));
            pageStack.Children.Add(ThemeSystem.CreateCard(autoStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // Card 2: 校园 Wi-Fi 辅助恢复
            var wifiStack = new StackPanel();
            var wifiHead = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            wifiBackupPill = ThemeSystem.CreateStatusPill("未保存副本", StatusTone.Neutral, out wifiBackupPillText);
            DockPanel.SetDock(wifiBackupPill, Dock.Right);
            wifiHead.Children.Add(wifiBackupPill);
            var wifiTitle = ThemeSystem.CreateSectionTitle("校园 Wi-Fi 辅助恢复");
            wifiTitle.Margin = new Thickness(0);
            wifiHead.Children.Add(wifiTitle);
            wifiStack.Children.Add(wifiHead);

            AddToggleRow(wifiStack, "reconnectWifi", "断网时自动尝试连接校园 Wi-Fi", "仅在无有线宽带且无其他有效网络连接时尝试连回目标网络。", false);

            var profileRow = new DockPanel { Margin = new Thickness(0, 8, 0, 8) };
            profilesCombo = new ComboBox { Width = 248, IsEditable = false, VerticalAlignment = VerticalAlignment.Center };
            ThemeSystem.StyleInputControl(profilesCombo);
            profilesCombo.SelectionChanged += (s, e) => RefreshWifiHint();
            DockPanel.SetDock(profilesCombo, Dock.Right);
            profileRow.Children.Add(profilesCombo);

            var profText = new StackPanel { Margin = new Thickness(0, 0, 14, 0), VerticalAlignment = VerticalAlignment.Center };
            var profLbl = new TextBlock { Text = "目标校园 Wi-Fi 名称", FontSize = 13, FontWeight = FontWeights.Medium };
            profLbl.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            targetHintText = ThemeSystem.CreateHintText("");
            targetHintText.Margin = new Thickness(0, 2, 0, 0);
            profText.Children.Add(profLbl);
            profText.Children.Add(targetHintText);
            profileRow.Children.Add(profText);
            wifiStack.Children.Add(profileRow);
            wifiStack.Children.Add(ThemeSystem.CreateDivider(new Thickness(0)));

            AddToggleRow(wifiStack, "autoEnableWifiWhenNoBroadband", "无宽带时自动开启 Wi-Fi 开关", "仅在开启自动重连、已选目标校园 Wi-Fi、未插网线且未开飞行模式时尝试开启。", true);
            pageStack.Children.Add(ThemeSystem.CreateCard(wifiStack, new Thickness(16, 14, 16, 12), new Thickness(0, 0, 0, 12)));

            // Card 3: 启动与桌面通知
            var startStack = new StackPanel();
            startStack.Children.Add(ThemeSystem.CreateSectionTitle("启动与桌面通知"));
            AddToggleRow(startStack, "startWithWindows", "登录 Windows 时自动启动托盘", "开机进入桌面后静默驻留系统托盘（免管理员权限）。", false);
            AddToggleRow(startStack, "loginScriptEnabled", "系统登录时运行一次校园网登录", "仅在登录 Windows 时尝试执行一次校园网登录，不依赖托盘窗口。", false);
            AddToggleRow(startStack, "startWorkerOnLaunch", "打开托盘时自动启动后台持续自动连接", "在后台持续监测断网与休眠唤醒，并按需自动登录校园网。", false);
            AddToggleRow(startStack, "closeToTray", "关闭主窗口时收起到系统托盘", "关闭窗口后可轻点托盘图标打开快捷浮窗或随时唤回主界面。", false);
            AddToggleRow(startStack, "showNotifications", "重要状态变化或异常时显示桌面通知", "如登录成功、认证被拒绝或 Wi-Fi 自动开启受阻时发出提醒。", false);
            AddToggleRow(startStack, "checkForUpdates", "自动检查 GitHub 官方正式版更新", "每日联网检测一次并桌面提醒，仅在确认后才下载或原地升级。", true);
            pageStack.Children.Add(ThemeSystem.CreateCard(startStack, new Thickness(16, 14, 16, 10), new Thickness(0, 0, 0, 12)));

            // Card 4: 高级选项 (default collapsed)
            var advStack = new StackPanel { Margin = new Thickness(0, 10, 0, 0) };
            AddNumberRow(advStack, "retentionDays", "运行日志保留天数", "天", "默认 14 天，范围 1–365 天", false);
            AddNumberRow(advStack, "maxFileSizeMb", "单个日志文件大小上限", "MB", "默认 5 MB，范围 1–100 MB", true);
            var advHeader = new TextBlock { Text = "高级选项（本地日志保留策略）", FontSize = 13, FontWeight = FontWeights.SemiBold };
            advHeader.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            advExpander = new Expander { Header = advHeader, IsExpanded = false, Content = advStack };
            pageStack.Children.Add(ThemeSystem.CreateCard(advExpander, new Thickness(16, 12, 16, 12), new Thickness(0, 0, 0, 12)));

            // Card 5: 卸载应用 (safe launch of unified CampusSetup.exe uninstall wizard)
            var uninstDock = new DockPanel { LastChildFill = true };
            var uninstBtn = new Button
            {
                Content = "打开卸载向导",
                Style = ThemeSystem.DangerSoftButtonStyle,
                MinWidth = 112,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(14, 0, 0, 0)
            };
            uninstBtn.Click += (s, e) => LaunchUninstallWizard();
            DockPanel.SetDock(uninstBtn, Dock.Right);
            uninstDock.Children.Add(uninstBtn);

            var uninstText = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var uninstTitle = new TextBlock { Text = "卸载 AHU 校园网助手", FontSize = 13, FontWeight = FontWeights.SemiBold };
            uninstTitle.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            uninstText.Children.Add(uninstTitle);
            var uninstHint = ThemeSystem.CreateHintText("启动安全卸载向导，可核对安装目录并选择彻底移除或保留账号与日志；取消向导不影响当前运行。");
            uninstHint.Margin = new Thickness(0, 3, 0, 0);
            uninstText.Children.Add(uninstHint);
            uninstDock.Children.Add(uninstText);
            pageStack.Children.Add(ThemeSystem.CreateCard(uninstDock, new Thickness(16, 14, 16, 14), new Thickness(0)));

            Content = pageStack;
            ThemeSystem.ThemeChanged += UpdateThemeButtons;
            ReloadFromDisk();
        }

        private void AddThemeButton(StackPanel parent, ThemePreference pref, string label)
        {
            var btn = new Button
            {
                Content = label,
                Style = ThemeSystem.FluentSegmentedButtonStyle,
                FontSize = 12,
                Padding = new Thickness(10, 4, 10, 4),
                Margin = new Thickness(themeButtons.Count == 0 ? 0 : 2, 0, 0, 0)
            };
            btn.Click += (s, e) =>
            {
                ThemeSystem.SetPreference(pref);
                Program.PersistThemePreferenceQuietly(pref);
                UpdateThemeButtons();
                if (notifyToast != null) notifyToast("外观主题已切换为：" + label);
            };
            themeButtons[pref] = btn;
            parent.Children.Add(btn);
        }

        internal void UpdateThemeButtons()
        {
            foreach (var kv in themeButtons)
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
                    kv.Value.SetResourceReference(Control.ForegroundProperty, "Brush.TextSecondary");
                }
            }
        }

        private void AddToggleRow(StackPanel parent, string key, string label, string hint, bool isLast)
        {
            var row = new DockPanel { Margin = new Thickness(0, 8, 0, 8) };
            var toggle = new CheckBox
            {
                Style = ThemeSystem.FluentToggleSwitchStyle,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(14, 0, 0, 0)
            };
            System.Windows.Automation.AutomationProperties.SetName(toggle, label);
            DockPanel.SetDock(toggle, Dock.Right);
            row.Children.Add(toggle);
            controls[key] = toggle;

            var textStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var name = new TextBlock { Text = label, FontSize = 13, FontWeight = FontWeights.Medium, TextWrapping = TextWrapping.Wrap };
            name.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            textStack.Children.Add(name);
            var h = ThemeSystem.CreateHintText(hint);
            h.Margin = new Thickness(0, 2, 0, 0);
            textStack.Children.Add(h);
            row.Children.Add(textStack);

            parent.Children.Add(row);
            if (!isLast) parent.Children.Add(ThemeSystem.CreateDivider(new Thickness(0)));
        }

        private void AddNumberRow(StackPanel parent, string key, string label, string unit, string hint, bool isLast)
        {
            var row = new Grid { Margin = new Thickness(0, 7, 0, 7) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });

            var textStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            var name = new TextBlock { Text = label, FontSize = 13, FontWeight = FontWeights.Medium };
            name.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            textStack.Children.Add(name);
            textStack.Children.Add(ThemeSystem.CreateHintText(hint));
            Grid.SetColumn(textStack, 0);
            row.Children.Add(textStack);

            var box = new TextBox { Width = 78, HorizontalContentAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            ThemeSystem.StyleInputControl(box);
            box.FontFamily = ThemeSystem.MonoFont;
            Grid.SetColumn(box, 1);
            row.Children.Add(box);
            controls[key] = box;

            var u = new TextBlock { Text = unit, FontSize = 12, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
            u.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            Grid.SetColumn(u, 2);
            row.Children.Add(u);

            parent.Children.Add(row);
            if (!isLast) parent.Children.Add(ThemeSystem.CreateDivider(new Thickness(0)));
        }

        internal void ReloadFromDisk()
        {
            bool existed;
            Dictionary<string, object> loaded;
            string loadErr;
            configLoadedReliably = SettingsWindow.TryLoadExistingConfig(root, out existed, out loaded, out loadErr);
            if (!configLoadedReliably) loaded = new Dictionary<string, object>();
            configValues = loaded;
            if (!configLoadedReliably)
                configValues["__unreliableLoadError"] = loadErr + " 为防止默认值覆盖原有设置，已禁止保存。";

            var w = SettingsWindow.EnsureSection(loaded, "worker");
            var app = SettingsWindow.EnsureSection(loaded, "app");
            var log = SettingsWindow.EnsureSection(loaded, "logging");

            SetBool("enabled", w, true);
            SetBool("checkAfterResume", w, true);
            SetBool("reconnectWifi", w, false);
            SetBool("autoEnableWifiWhenNoBroadband", w, false);

            SetBool("startWithWindows", app, false);
            SetBool("loginScriptEnabled", app, true);
            SetBool("startWorkerOnLaunch", app, true);
            SetBool("closeToTray", app, true);
            SetBool("showNotifications", app, true);
            SetBool("checkForUpdates", app, true);

            ((TextBox)controls["retentionDays"]).Text = IntervalsWindow.ReadIntOrDefault(log, "retentionDays", 14).ToString(CultureInfo.InvariantCulture);
            ((TextBox)controls["maxFileSizeMb"]).Text = IntervalsWindow.ReadIntOrDefault(log, "maxFileSizeMb", 5).ToString(CultureInfo.InvariantCulture);

            string curProf = w.ContainsKey("targetWifiProfile") && w["targetWifiProfile"] != null ? Convert.ToString(w["targetWifiProfile"]) : "";
            SettingsWindow.PopulateCampusWifiProfiles(profilesCombo, root, curProf);

            RefreshWifiHint();
            RefreshIntervalsSummary(w);
            UpdateThemeButtons();

            saveBtn.IsEnabled = configLoadedReliably;
            errorText.Text = configLoadedReliably ? "" : Convert.ToString(configValues["__unreliableLoadError"]);
            errorText.Visibility = configLoadedReliably ? Visibility.Collapsed : Visibility.Visible;
        }

        private void SetBool(string key, Dictionary<string, object> section, bool def)
        {
            bool val = def;
            if (section.ContainsKey(key) && section[key] != null)
            {
                try { val = Convert.ToBoolean(section[key]); } catch { val = def; }
            }
            ((CheckBox)controls[key]).IsChecked = val;
        }

        private void RefreshWifiHint()
        {
            string selected = SettingsWindow.ExtractSelectedProfileName(profilesCombo);
            bool stored = false;
            try { stored = new AHU.CampusNetwork.NativeCampusWlanReconnector(root).HasRememberedTarget(selected); } catch { }
            bool isDot1x = String.Equals(selected, AHU.CampusNetwork.NativeCampusWlanReconnector.AhuDot1xProfileName, StringComparison.OrdinalIgnoreCase);
            bool hasDot1xCred = isDot1x && File.Exists(System.IO.Path.Combine(root, "dot1x-credential.xml"));
            if (isDot1x)
            {
                wifiBackupPillText.Text = hasDot1xCred ? "已配置 802.1X 账号" : (stored ? "已保存配置副本" : "802.1X 无线认证");
                ThemeSystem.ApplyPillTone(wifiBackupPill, wifiBackupPillText, (hasDot1xCred || stored) ? StatusTone.Success : StatusTone.Info);
                targetHintText.Text = hasDot1xCred
                    ? "ahu.dot1x 使用 802.1X 认证（与 ahu.portal 账号独立），连上即直接联网，无需网页登录。"
                    : "ahu.dot1x 使用 802.1X 认证（无需网页登录），可在「账号管理 → ahu.dot1x」单独设置 802.1X 账号密码。";
            }
            else if (String.Equals(selected, AHU.CampusNetwork.NativeCampusWlanReconnector.AhuPortalProfileName, StringComparison.OrdinalIgnoreCase))
            {
                wifiBackupPillText.Text = stored ? "已保存加密配置副本" : "保存后加密保留副本";
                ThemeSystem.ApplyPillTone(wifiBackupPill, wifiBackupPillText, stored ? StatusTone.Success : StatusTone.Neutral);
                targetHintText.Text = stored
                    ? "已加密保留 ahu.portal 副本（系统忘记也可重连），连上后使用「账号管理 → ahu.portal / 有线网」完成网页认证。"
                    : "保存后将加密保留 ahu.portal 连接配置；连上后自动提交网页认证。";
            }
            else
            {
                wifiBackupPillText.Text = String.IsNullOrEmpty(selected) ? "未指定目标" : (stored ? "已保存加密配置副本" : "保存后加密保留副本");
                ThemeSystem.ApplyPillTone(wifiBackupPill, wifiBackupPillText, stored ? StatusTone.Success : StatusTone.Neutral);
                targetHintText.Text = "仅保留校园 Wi-Fi（ahu.portal / ahu.dot1x），已自动过滤家庭 Wi-Fi 与手机热点。";
            }
        }

        private void RefreshIntervalsSummary(Dictionary<string, object> w)
        {
            string label = IntervalsWindow.FormatPresetLabel(IntervalsWindow.ResolvePresetFromWorker(w));
            int campusSec = IntervalsWindow.ReadIntOrDefault(w, "checkIntervalSeconds", 30);
            int netSec = IntervalsWindow.ReadIntOrDefault(w, "internetCheckSeconds", 180);
            intervalsSummaryText.Text = "当前检测频率：" + label + "（校园网 " + campusSec + " 秒 · 公共互联网 " + netSec + " 秒）。公共互联网检测" + Program.PublicInternetProbeNote + "。";
        }

        private void SaveSettings()
        {
            if (!configLoadedReliably) return;
            string badKey;
            string err = SettingsWindow.Save(root, configValues, controls, profilesCombo, true, out badKey);
            if (err == null)
            {
                errorText.Visibility = Visibility.Collapsed;
                RefreshWifiHint();
                string selected = SettingsWindow.ExtractSelectedProfileName(profilesCombo);
                bool retain = ((CheckBox)controls["reconnectWifi"]).IsChecked == true && !String.IsNullOrWhiteSpace(selected);
                bool stored = false;
                try { stored = new AHU.CampusNetwork.NativeCampusWlanReconnector(root).HasRememberedTarget(selected); } catch { }
                bool isDot1xSelected = String.Equals(selected, AHU.CampusNetwork.NativeCampusWlanReconnector.AhuDot1xProfileName, StringComparison.OrdinalIgnoreCase);
                bool hasDot1xCred = isDot1xSelected && File.Exists(System.IO.Path.Combine(root, "dot1x-credential.xml"));
                bool warn = retain ? (!stored && !hasDot1xCred) : File.Exists(System.IO.Path.Combine(root, "wifi-target.bin"));
                string msg = !warn
                    ? (retain
                        ? (isDot1xSelected && !stored ? "设置已保存，断网重连 ahu.dot1x 时将使用已保存的 802.1X 账号配置" : "设置已保存，并已加密保留所选校园 Wi-Fi 配置副本")
                        : "应用设置已保存")
                    : (retain ? "设置已保存，但暂无法读取该 Wi-Fi 配置，请先在 Windows 中连接一次（或在账号管理中保存 ahu.dot1x 账号）后再保存" : "设置已保存，但清理旧 Wi-Fi 副本失败，请稍后重试");
                if (onSaved != null) onSaved();
                if (notifyToast != null) notifyToast(msg);
            }
            else
            {
                errorText.Text = err;
                errorText.Visibility = Visibility.Visible;
                if (badKey == "retentionDays" || badKey == "maxFileSizeMb") advExpander.IsExpanded = true;
                if (!String.IsNullOrEmpty(badKey) && controls.ContainsKey(badKey))
                {
                    controls[badKey].Focus();
                    controls[badKey].BringIntoView();
                }
            }
        }

        private static string QuoteWin32Arg(string value)
        {
            string s = value ?? "";
            var sb = new System.Text.StringBuilder();
            sb.Append('"');
            int backslashes = 0;
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                if (ch == '\\')
                {
                    backslashes++;
                }
                else if (ch == '"')
                {
                    sb.Append('\\', backslashes * 2 + 1);
                    sb.Append('"');
                    backslashes = 0;
                }
                else
                {
                    if (backslashes > 0) { sb.Append('\\', backslashes); backslashes = 0; }
                    sb.Append(ch);
                }
            }
            if (backslashes > 0) sb.Append('\\', backslashes * 2);
            sb.Append('"');
            return sb.ToString();
        }

        private void LaunchUninstallWizard()
        {
            try
            {
                string normRoot = String.IsNullOrWhiteSpace(root) ? "" : System.IO.Path.GetFullPath(root).TrimEnd('\\', '/');
                string setupExe = String.IsNullOrEmpty(normRoot) ? "" : System.IO.Path.Combine(normRoot, "CampusSetup.exe");
                if (!String.IsNullOrEmpty(setupExe) && File.Exists(setupExe) &&
                    (File.GetAttributes(setupExe) & FileAttributes.ReparsePoint) == 0)
                {
                    var psi = new ProcessStartInfo(setupExe, "-Uninstall -InstallRoot " + QuoteWin32Arg(normRoot));
                    psi.UseShellExecute = false;
                    psi.WorkingDirectory = Environment.SystemDirectory;
                    if (!String.IsNullOrWhiteSpace(Program.CleanPsModulePath))
                        psi.EnvironmentVariables["PSModulePath"] = Program.CleanPsModulePath;
                    Process.Start(psi);
                    if (notifyToast != null) notifyToast("已启动安全卸载向导，请在向导窗口中核对并确认");
                    return;
                }

                string uninstallCmd = String.IsNullOrEmpty(normRoot) ? "" : System.IO.Path.Combine(normRoot, "卸载.cmd");
                if (!String.IsNullOrEmpty(uninstallCmd) && File.Exists(uninstallCmd) &&
                    (File.GetAttributes(uninstallCmd) & FileAttributes.ReparsePoint) == 0)
                {
                    var psi = new ProcessStartInfo(uninstallCmd);
                    psi.UseShellExecute = true;
                    psi.WorkingDirectory = Environment.SystemDirectory;
                    Process.Start(psi);
                    if (notifyToast != null) notifyToast("已启动卸载程序");
                    return;
                }

                MessageBox.Show(
                    "当前目录未检测到独立卸载程序（CampusSetup.exe 或 卸载.cmd）。\n\n可通过 Windows“设置 → 应用 → 已安装的应用”或开始菜单中的“卸载 AHU 校园网助手”完成卸载。",
                    "卸载 AHU 校园网助手",
                    MessageBoxButton.OK,
                    MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "启动安全卸载向导失败：" + ex.Message + "\n\n你也可以在 Windows“已安装的应用”或开始菜单“卸载 AHU 校园网助手”中执行卸载。",
                    "卸载 AHU 校园网助手",
                    MessageBoxButton.OK,
                    MessageBoxImage.Warning);
            }
        }
    }

    // =========================================================================
    // PAGE 6: DiagnosticsPageView (KV Runtime Snapshot + Terminal Log Viewer)
    // =========================================================================
    internal sealed class DiagnosticsPageView : UserControl
    {
        private readonly string root;
        private readonly Action<string> notifyToast;
        private readonly Border healthPill;
        private readonly TextBlock healthPillText;
        private readonly Dictionary<string, TextBlock> kvValues = new Dictionary<string, TextBlock>();
        private readonly TextBox logTerminalBox;
        private string lastRenderedLog = "";

        internal TextBlock TechnicalDetailsMirror { get; private set; }

        public DiagnosticsPageView(string rootPath, Action<string> toast)
        {
            root = rootPath;
            notifyToast = toast;
            TechnicalDetailsMirror = new TextBlock();

            var pageStack = new StackPanel();

            // Header
            var headDock = new DockPanel { Margin = new Thickness(0, 0, 0, 14) };
            var btns = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var openDirBtn = new Button { Content = "打开安装目录", Style = ThemeSystem.CompactSecondaryButtonStyle, Margin = new Thickness(0, 0, 8, 0) };
            openDirBtn.Click += (s, e) => { try { Process.Start("explorer.exe", root); if (notifyToast != null) notifyToast("已打开安装与日志目录"); } catch { } };
            var exportBtn = new Button { Content = "导出诊断报告", Style = ThemeSystem.CompactPrimaryButtonStyle };
            exportBtn.Click += (s, e) => ExportDiagnostics();
            btns.Children.Add(openDirBtn);
            btns.Children.Add(exportBtn);
            DockPanel.SetDock(btns, Dock.Right);
            headDock.Children.Add(btns);

            var titleStack = new StackPanel();
            titleStack.Children.Add(ThemeSystem.CreatePageTitle("故障排查与诊断"));
            titleStack.Children.Add(ThemeSystem.CreatePageSubtitle("查看后台服务技术快照、脱敏运行日志或导出诊断包用于问题反馈。"));
            headDock.Children.Add(titleStack);
            pageStack.Children.Add(headDock);

            // Card 1: KV Snapshot
            var snapStack = new StackPanel();
            var snapHead = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
            healthPill = ThemeSystem.CreateStatusPill("等待数据", StatusTone.Neutral, out healthPillText);
            DockPanel.SetDock(healthPill, Dock.Right);
            snapHead.Children.Add(healthPill);
            var snapTitle = ThemeSystem.CreateSectionTitle("后台运行快照");
            snapTitle.Margin = new Thickness(0);
            snapHead.Children.Add(snapTitle);
            snapStack.Children.Add(snapHead);

            var kvGrid = new Grid();
            kvGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            kvGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
            kvGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            for (int r = 0; r < 4; r++) kvGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            AddKvCell(kvGrid, 0, 0, "stage", "网络阶段");
            AddKvCell(kvGrid, 0, 2, "detection", "最近检测类型");
            AddKvCell(kvGrid, 1, 0, "auth", "最近认证结果");
            AddKvCell(kvGrid, 1, 2, "wifi", "Wi-Fi 开关状态");
            AddKvCell(kvGrid, 2, 0, "heartbeat", "最近心跳（本地）");
            AddKvCell(kvGrid, 2, 2, "nextCheck", "下次常规检测");
            AddKvCell(kvGrid, 3, 0, "endpoint", "固定认证端点");
            AddKvCell(kvGrid, 3, 2, "installRoot", "安装目录");

            kvValues["endpoint"].Text = "172.16.253.3（锁定）";
            kvValues["installRoot"].Text = root;

            snapStack.Children.Add(kvGrid);
            pageStack.Children.Add(ThemeSystem.CreateCard(snapStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // Card 2: Terminal Log Viewer
            var logStack = new StackPanel();
            var logHead = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
            var copyBtn = new Button { Content = "复制日志", Style = ThemeSystem.GhostButtonStyle };
            copyBtn.Click += (s, e) =>
            {
                try
                {
                    Clipboard.SetText(logTerminalBox.Text ?? "");
                    if (notifyToast != null) notifyToast("已复制最近运行日志到剪贴板");
                }
                catch { }
            };
            DockPanel.SetDock(copyBtn, Dock.Right);
            logHead.Children.Add(copyBtn);
            var logTitle = ThemeSystem.CreateSectionTitle("最近脱敏运行日志（不含账号密码）");
            logTitle.Margin = new Thickness(0);
            logHead.Children.Add(logTitle);
            logStack.Children.Add(logHead);

            logTerminalBox = new TextBox
            {
                IsReadOnly = true,
                AcceptsReturn = true,
                Height = 230,
                FontFamily = ThemeSystem.MonoFont,
                FontSize = 11.5,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 10, 12, 10),
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
            };
            logTerminalBox.SetResourceReference(Control.BackgroundProperty, "Brush.CodeBg");
            logTerminalBox.SetResourceReference(Control.ForegroundProperty, "Brush.CodeText");
            logTerminalBox.SetResourceReference(Control.BorderBrushProperty, "Brush.CodeBorder");
            logStack.Children.Add(logTerminalBox);

            pageStack.Children.Add(ThemeSystem.CreateCard(logStack, new Thickness(16, 14, 16, 14), new Thickness(0)));
            Content = pageStack;
        }

        private void AddKvCell(Grid grid, int row, int col, string key, string label)
        {
            var dock = new DockPanel { Margin = new Thickness(0, 5, 0, 5) };
            var k = new TextBlock { Text = label, FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
            k.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            DockPanel.SetDock(k, Dock.Left);
            dock.Children.Add(k);

            var v = new TextBlock
            {
                Text = "—",
                FontFamily = ThemeSystem.MonoFont,
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                TextAlignment = TextAlignment.Right,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(10, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            v.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            dock.Children.Add(v);
            kvValues[key] = v;

            var b = new Border { BorderThickness = new Thickness(0, 0, 0, 1), Padding = new Thickness(0, 1, 0, 3), Child = dock };
            b.SetResourceReference(Border.BorderBrushProperty, "Brush.Divider");
            Grid.SetRow(b, row);
            Grid.SetColumn(b, col);
            grid.Children.Add(b);
        }

        internal void ApplyViewModel(StatusViewModel vm)
        {
            if (vm == null) return;
            TechnicalDetailsMirror.Text = vm.TechnicalDetailsText ?? "";
            kvValues["stage"].Text = String.IsNullOrEmpty(vm.RawNetworkStage) ? "无" : vm.RawNetworkStage;
            kvValues["detection"].Text = String.IsNullOrEmpty(vm.RawDetectionKind) ? "无" : vm.RawDetectionKind;
            kvValues["auth"].Text = String.IsNullOrEmpty(vm.RawAuthOutcome) ? "无" : vm.RawAuthOutcome;
            kvValues["wifi"].Text = String.IsNullOrEmpty(vm.RawWlanRadioState) ? "Unknown" : (vm.RawWlanRadioState + (String.IsNullOrEmpty(vm.RawWlanStatus) ? "" : " · " + vm.RawWlanStatus));
            kvValues["heartbeat"].Text = String.IsNullOrEmpty(vm.HeartbeatLocalText) ? "无" : vm.HeartbeatLocalText;
            kvValues["nextCheck"].Text = String.IsNullOrEmpty(vm.NextCheckLocalText) ? "无" : vm.NextCheckLocalText;
            kvValues["installRoot"].Text = root;
            kvValues["installRoot"].ToolTip = root;

            healthPillText.Text = vm.WorkerRunning ? "进程与心跳一致" : "后台服务未运行";
            ThemeSystem.ApplyPillTone(healthPill, healthPillText, vm.WorkerRunning ? StatusTone.Success : StatusTone.Neutral);
        }

        internal void RefreshLogs()
        {
            try
            {
                if (logTerminalBox.SelectionLength > 0) return;
                var lines = new List<string>();
                foreach (string file in Directory.GetFiles(root, "campus-*.log").Where(f => System.IO.Path.GetFileName(f) != "campus-activity.log").OrderByDescending(f => File.GetLastWriteTimeUtc(f)).Take(3))
                {
                    string text = Program.ReadTextShared(file);
                    lines.Add("[" + System.IO.Path.GetFileName(file) + "]");
                    lines.AddRange(text.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries).Reverse().Take(12).Reverse());
                }
                string next = lines.Count > 0 ? String.Join(Environment.NewLine, lines) : "尚无运行日志。";
                if (!String.Equals(next, lastRenderedLog, StringComparison.Ordinal))
                {
                    double offset = logTerminalBox.VerticalOffset;
                    logTerminalBox.Text = next;
                    lastRenderedLog = next;
                    if (offset > 0) logTerminalBox.ScrollToVerticalOffset(offset);
                }
            }
            catch { }
        }

        private void ExportDiagnostics()
        {
            Program.EnterUserInteraction();
            try
            {
                var dialog = new SaveFileDialog { Filter = "JSON 诊断文件|*.json", FileName = "campus-diagnostics.json" };
                Window owner = Window.GetWindow(this);
                if (dialog.ShowDialog(owner) != true) return;
                Runspace rs;
                using (PowerShell ps = Program.CreateSanitizedPowerShell(out rs))
                {
                    try
                    {
                        ps.AddScript("Import-Module " + Program.PsQuote(System.IO.Path.Combine(root, "CampusDiagnostics.psm1")) + " -Force; " +
                            "Export-CampusDiagnostics -OutputPath " + Program.PsQuote(dialog.FileName) + " -StatePath " + Program.PsQuote(System.IO.Path.Combine(root, "worker-state.json")) +
                            " -AuthRecordPath " + Program.PsQuote(System.IO.Path.Combine(root, "auth-record.json")) + " -LogPath " + Program.PsQuote(root));
                        ps.Invoke();
                        if (ps.HadErrors) throw new InvalidOperationException("导出诊断失败");
                    }
                    finally { rs.Dispose(); }
                }
                logTerminalBox.Text = Program.ReadTextShared(dialog.FileName);
                lastRenderedLog = logTerminalBox.Text;
                if (notifyToast != null) notifyToast("已导出脱敏诊断报告：" + System.IO.Path.GetFileName(dialog.FileName));
            }
            catch (Exception ex)
            {
                Window owner = Window.GetWindow(this);
                MessageBox.Show(owner, Program.FormatFriendlyException(ex, "导出诊断报告"), "导出诊断报告", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                Program.LeaveUserInteraction();
            }
        }
    }

    // =========================================================================
    // PAGE 7: UpdatesPageView (Embedded Release Hero + 5-Step Pipeline)
    // =========================================================================
    internal sealed class UpdatesPageView : UserControl
    {
        private readonly Action<string> notifyToast;
        private readonly TextBlock heroTitleText;
        private readonly Border curVerPill;
        private readonly TextBlock curVerPillText;
        private readonly TextBlock transferText;
        private readonly ProgressBar progressBar;
        private readonly Border[] stepChips = new Border[5];
        private readonly TextBlock[] stepLabels = new TextBlock[5];
        private readonly TextBlock notesHeaderText;
        private readonly TextBlock notesText;
        private readonly Button recheckBtn;

        internal string HeroTitleValue { get { return heroTitleText.Text ?? ""; } }
        internal string TransferMessageValue { get { return transferText.Text ?? ""; } }
        internal string NotesHeaderValue { get { return notesHeaderText.Text ?? ""; } }
        private readonly Button skipBtn;
        private readonly Button laterBtn;
        private readonly Button pageBtn;
        private readonly Button downloadBtn;
        private readonly Button upgradeBtn;

        private ReleaseUpdates service;
        private ReleaseInfo release;
        private UpgradeEligibility eligibility;
        private CancellationTokenSource activeCts;
        private bool handoffStarted;
        private string savedFilePath;
        private bool hasCheckedOnce;

        public UpdatesPageView(Action<string> toast)
        {
            notifyToast = toast;
            var pageStack = new StackPanel();

            // Header
            var headDock = new DockPanel { Margin = new Thickness(0, 0, 0, 14) };
            recheckBtn = new Button { Content = "重新检查", Style = ThemeSystem.CompactSecondaryButtonStyle, VerticalAlignment = VerticalAlignment.Center };
            recheckBtn.Click += (s, e) => CheckForUpdatesAsync();
            DockPanel.SetDock(recheckBtn, Dock.Right);
            headDock.Children.Add(recheckBtn);

            var titleStack = new StackPanel();
            titleStack.Children.Add(ThemeSystem.CreatePageTitle("软件更新"));
            titleStack.Children.Add(ThemeSystem.CreatePageSubtitle("来自官方仓库 ZhangShuo-Master/AHU-Campus-Helper-Windows，仅在您确认后才下载或升级。"));
            headDock.Children.Add(titleStack);
            pageStack.Children.Add(headDock);

            // Release Hero Card
            var heroStack = new StackPanel();
            var heroTop = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 6) };
            heroTitleText = new TextBlock { Text = "尚未检查更新", FontSize = 16, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
            heroTitleText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            curVerPill = ThemeSystem.CreateStatusPill("当前 " + ReleaseUpdates.VersionText, StatusTone.Info, out curVerPillText);
            heroTop.Children.Add(heroTitleText);
            heroTop.Children.Add(curVerPill);
            heroStack.Children.Add(heroTop);

            transferText = ThemeSystem.CreateHintText("点击右上角“重新检查”查询 GitHub 官方正式版发布信息。");
            heroStack.Children.Add(transferText);

            progressBar = new ProgressBar
            {
                Style = ThemeSystem.FluentProgressBarStyle,
                Maximum = 100,
                Value = 0,
                Margin = new Thickness(0, 10, 0, 0),
                Visibility = Visibility.Collapsed
            };
            heroStack.Children.Add(progressBar);

            // 5-Step Upgrade Pipeline Chips
            var stepGrid = new Grid { Margin = new Thickness(0, 12, 0, 0) };
            string[] stepNames = new[] { "1. 校验清单", "2. 下载验签", "3. 隔离解压", "4. 原地升级", "5. 恢复运行" };
            for (int i = 0; i < 5; i++)
            {
                stepGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                if (i < 4) stepGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(6) });

                stepLabels[i] = new TextBlock
                {
                    Text = stepNames[i],
                    FontSize = 11,
                    TextAlignment = TextAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Center
                };
                stepChips[i] = new Border
                {
                    CornerRadius = new CornerRadius(6),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(4, 5, 4, 5),
                    Child = stepLabels[i]
                };
                Grid.SetColumn(stepChips[i], i * 2);
                stepGrid.Children.Add(stepChips[i]);
            }
            SetUpgradeStep(-1);
            heroStack.Children.Add(stepGrid);

            var heroCard = ThemeSystem.CreateCard(heroStack, new Thickness(18, 16, 18, 16), new Thickness(0, 0, 0, 12));
            heroCard.SetResourceReference(Border.BorderBrushProperty, "Brush.AccentBorder");
            pageStack.Children.Add(heroCard);

            // Release Notes Card
            var notesStack = new StackPanel();
            notesHeaderText = ThemeSystem.CreateSectionTitle("版本更新说明");
            notesStack.Children.Add(notesHeaderText);
            notesText = new TextBlock { Text = "等待查询发布说明…", TextWrapping = TextWrapping.Wrap, FontSize = 12.5, LineHeight = 20 };
            notesText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            var notesScroll = new ScrollViewer
            {
                Content = notesText,
                MaxHeight = 210,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            };
            notesStack.Children.Add(notesScroll);
            pageStack.Children.Add(ThemeSystem.CreateCard(notesStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 14)));

            // Action Bar
            var actionDock = new DockPanel { LastChildFill = false };
            var leftActions = new StackPanel { Orientation = Orientation.Horizontal };
            skipBtn = new Button { Content = "跳过此版本", Style = ThemeSystem.CompactSecondaryButtonStyle, Margin = new Thickness(0, 0, 6, 0), Visibility = Visibility.Collapsed };
            skipBtn.Click += (s, e) => DecideReminder(true);
            laterBtn = new Button { Content = "明天提醒", Style = ThemeSystem.CompactSecondaryButtonStyle, Margin = new Thickness(0, 0, 6, 0), Visibility = Visibility.Collapsed };
            laterBtn.Click += (s, e) => DecideReminder(false);
            pageBtn = new Button { Content = "打开发布页", Style = ThemeSystem.CompactSecondaryButtonStyle };
            pageBtn.Click += (s, e) =>
            {
                try { Process.Start(new ProcessStartInfo(ReleaseUpdates.Page) { UseShellExecute = true }); }
                catch { if (notifyToast != null) notifyToast("无法启动浏览器，请访问 GitHub 发布页"); }
            };
            leftActions.Children.Add(skipBtn);
            leftActions.Children.Add(laterBtn);
            leftActions.Children.Add(pageBtn);
            DockPanel.SetDock(leftActions, Dock.Left);
            actionDock.Children.Add(leftActions);

            var rightActions = new StackPanel { Orientation = Orientation.Horizontal };
            downloadBtn = new Button { Content = "仅下载安装包", Style = ThemeSystem.SecondaryButtonStyle, Margin = new Thickness(0, 0, 8, 0), Visibility = Visibility.Collapsed };
            downloadBtn.Click += OnDownloadClick;
            upgradeBtn = new Button { Content = "立即一键更新", Style = ThemeSystem.PrimaryButtonStyle, Visibility = Visibility.Collapsed };
            upgradeBtn.Click += OnUpgradeClick;
            rightActions.Children.Add(downloadBtn);
            rightActions.Children.Add(upgradeBtn);
            DockPanel.SetDock(rightActions, Dock.Right);
            actionDock.Children.Add(rightActions);
            pageStack.Children.Add(actionDock);

            Content = pageStack;
        }

        internal void AttachService(ReleaseUpdates updatesService, ReleaseInfo preloaded = null)
        {
            service = updatesService;
            if (service != null)
                curVerPillText.Text = "当前 " + service.InstalledVersionText;
            if (preloaded != null)
            {
                hasCheckedOnce = true;
                DisplayRelease(preloaded);
            }
        }

        internal void EnsureCheckedOnVisit()
        {
            if (!hasCheckedOnce && service != null && activeCts == null)
                CheckForUpdatesAsync();
        }

        private void SetUpgradeStep(int activeIdx)
        {
            for (int i = 0; i < 5; i++)
            {
                if (activeIdx < 0)
                {
                    stepChips[i].SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
                    stepChips[i].SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
                    stepLabels[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    stepLabels[i].FontWeight = FontWeights.Normal;
                }
                else if (i < activeIdx)
                {
                    stepChips[i].SetResourceReference(Border.BackgroundProperty, "Brush.SuccessBg");
                    stepChips[i].SetResourceReference(Border.BorderBrushProperty, "Brush.SuccessBorder");
                    stepLabels[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.SuccessText");
                    stepLabels[i].FontWeight = FontWeights.SemiBold;
                }
                else if (i == activeIdx)
                {
                    stepChips[i].SetResourceReference(Border.BackgroundProperty, "Brush.AccentSoft");
                    stepChips[i].SetResourceReference(Border.BorderBrushProperty, "Brush.AccentBorder");
                    stepLabels[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.InfoText");
                    stepLabels[i].FontWeight = FontWeights.SemiBold;
                }
                else
                {
                    stepChips[i].SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
                    stepChips[i].SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
                    stepLabels[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    stepLabels[i].FontWeight = FontWeights.Normal;
                }
            }
        }

        internal async void CheckForUpdatesAsync()
        {
            if (service == null || activeCts != null) return;
            hasCheckedOnce = true;
            recheckBtn.IsEnabled = false;
            heroTitleText.Text = "正在向 GitHub 查询官方正式版…";
            transferText.Text = "正在连接官方发布源并核验发布标签…";
            progressBar.Visibility = Visibility.Visible;
            progressBar.IsIndeterminate = true;
            SetUpgradeStep(0);
            try
            {
                var result = await service.Check(true);
                DisplayRelease(result);
            }
            catch
            {
                DisplayRelease(null);
            }
            finally
            {
                progressBar.IsIndeterminate = false;
                progressBar.Visibility = Visibility.Collapsed;
                recheckBtn.IsEnabled = true;
            }
        }

        private static string FormatBytes(long value)
        {
            return value >= 1048576 ? (value / 1048576.0).ToString("0.00") + " MB" : (value / 1024.0).ToString("0.0") + " KB";
        }

        internal void DisplayRelease(ReleaseInfo info)
        {
            release = info;
            savedFilePath = null;
            SetUpgradeStep(-1);
            if (info == null)
            {
                notesHeaderText.Text = "版本更新说明";
                heroTitleText.Text = "暂时无法获取更新信息";
                transferText.Text = "请确认当前可以访问公共互联网与 GitHub，稍后可点击“重新检查”。";
                notesText.Text = "也可点击下方“打开发布页”在浏览器中手动查看最新正式版。";
                skipBtn.Visibility = laterBtn.Visibility = downloadBtn.Visibility = upgradeBtn.Visibility = Visibility.Collapsed;
                return;
            }
            bool newer = service.InstalledVersion != null && info.Number > service.InstalledVersion;
            bool ahead = service.InstalledVersion != null && service.InstalledVersion > info.Number;
            heroTitleText.Text = service.InstalledVersion == null
                ? ("官方最新正式版 v" + info.Number)
                : (newer
                    ? ("发现官方正式版 v" + info.Number)
                    : (ahead
                        ? "当前版本高于最新正式版"
                        : ("当前已是最新版本（v" + info.Number + "）")));
            notesHeaderText.Text = ahead
                ? ("GitHub 最新正式版说明（v" + info.Number + "）")
                : ("版本更新说明（v" + info.Number + "）");
            notesText.Text = String.IsNullOrEmpty(info.Notes) ? "此版本未附带更新说明。" : info.Notes;
            skipBtn.Visibility = laterBtn.Visibility = newer ? Visibility.Visible : Visibility.Collapsed;

            if (service.InstalledVersion == null)
            {
                eligibility = ReleasePackage.CheckUpgradeEligibility(service.Root, null, info.Number);
                upgradeBtn.Visibility = Visibility.Visible;
                upgradeBtn.IsEnabled = false;
                downloadBtn.Visibility = Visibility.Collapsed;
                transferText.Text = eligibility.Reason + " 如需正式安装，请打开 GitHub 发布页。";
                return;
            }
            if (!newer)
            {
                upgradeBtn.Visibility = downloadBtn.Visibility = Visibility.Collapsed;
                transferText.Text = ahead
                    ? ("当前运行 v" + service.InstalledVersion + "，高于 GitHub 最新正式版（v" + info.Number + "），无需升级。")
                    : "当前版本与 GitHub 最新正式版一致，无需升级。";
                return;
            }
            if (info.Package == null)
            {
                upgradeBtn.Visibility = downloadBtn.Visibility = Visibility.Collapsed;
                transferText.Text = "此发布缺少符合安全要求的离线安装包或 SHA-256 校验信息，无法在应用内升级。";
                return;
            }

            eligibility = ReleasePackage.CheckUpgradeEligibility(service.Root, service.InstalledVersion, info.Number);
            upgradeBtn.Visibility = Visibility.Visible;
            downloadBtn.Visibility = Visibility.Visible;
            if (eligibility.Allowed)
            {
                upgradeBtn.IsEnabled = true;
                upgradeBtn.Style = ThemeSystem.PrimaryButtonStyle;
                upgradeBtn.Content = "立即一键更新";
                downloadBtn.IsEnabled = true;
                downloadBtn.Style = ThemeSystem.SecondaryButtonStyle;
                downloadBtn.Content = "仅下载安装包";
                transferText.Text = (info.Package.IsSetupExe ? "单文件安装程序 " : "安装包 ") + FormatBytes(info.Package.Size) + " · 升级前严格核验发布者 ID、SHA-256" +
                    (info.Package.Signed ? "、发布签名与包结构" : "与包结构") + "，失败自动无损回滚。";
            }
            else
            {
                upgradeBtn.IsEnabled = false;
                upgradeBtn.Style = ThemeSystem.SecondaryButtonStyle;
                upgradeBtn.Content = "立即一键更新";
                downloadBtn.IsEnabled = true;
                downloadBtn.Style = ThemeSystem.PrimaryButtonStyle;
                downloadBtn.Content = "下载安装包";
                transferText.Text = eligibility.Reason + "（安装包 " + FormatBytes(info.Package.Size) + "）";
            }
        }

        private void DecideReminder(bool skip)
        {
            if (service == null || release == null) return;
            service.Remember(release, skip, !skip);
            if (notifyToast != null)
                notifyToast(skip ? ("已记住跳过 v" + release.Number + " 的提醒") : "将在明天再次提醒您更新");
        }

        private async void OnUpgradeClick(object sender, RoutedEventArgs e)
        {
            if (activeCts != null)
            {
                if (!handoffStarted)
                {
                    upgradeBtn.IsEnabled = false;
                    transferText.Text = "正在取消升级并清理临时文件…";
                    activeCts.Cancel();
                }
                return;
            }
            if (service == null || release == null || release.Package == null) return;
            var pkg = release.Package;
            eligibility = ReleasePackage.CheckUpgradeEligibility(service.Root, service.InstalledVersion, release.Number);
            if (!eligibility.Allowed) { upgradeBtn.IsEnabled = false; transferText.Text = eligibility.Reason; return; }

            string verifyDetail = pkg.Signed ? "、发布签名" : "";
            string confirmMsg =
                "即将从 " + service.InstalledVersionText + " 一键升级到官方正式版 v" + release.Number + "。\n\n" +
                "• 安装位置保持不变：" + service.Root + "\n" +
                "• 将核验官方发布账号、SHA-256" + verifyDetail + "、安装包结构与新包版本\n" +
                "• 移交外部升级程序时会暂时退出托盘与后台服务，完整保留多账号、加密 Wi-Fi 配置与个人设置\n" +
                "• 升级完成后将自动清理临时文件并启动新版；若失败自动无损回滚\n\n是否立即开始？";

            Window owner = Window.GetWindow(this);
            if (MessageBox.Show(owner, confirmMsg, "确认一键升级", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
                return;

            var attempt = new CancellationTokenSource();
            activeCts = attempt;
            handoffStarted = false;
            recheckBtn.IsEnabled = skipBtn.IsEnabled = laterBtn.IsEnabled = downloadBtn.IsEnabled = false;
            upgradeBtn.Content = "取消升级";
            progressBar.Visibility = Visibility.Visible;
            progressBar.IsIndeterminate = true;
            SetUpgradeStep(0);

            var prog = new Progress<UpgradeProgress>(p =>
            {
                if (activeCts != attempt || attempt.IsCancellationRequested || p == null) return;
                switch (p.Stage)
                {
                    case UpgradeStage.CheckingManifest:
                        SetUpgradeStep(0); progressBar.IsIndeterminate = true;
                        transferText.Text = "步骤 1/5：正在检查发布信息与校验清单…"; break;
                    case UpgradeStage.Downloading:
                        SetUpgradeStep(1); progressBar.IsIndeterminate = false;
                        double pct = p.TotalBytes > 0 ? (100.0 * p.BytesReceived / p.TotalBytes) : 0.0;
                        progressBar.Value = Math.Max(0.0, Math.Min(100.0, pct));
                        transferText.Text = String.Format("步骤 2/5：正在下载安装包 {0} / {1}  ({2:0}%)", FormatBytes(p.BytesReceived), FormatBytes(p.TotalBytes), progressBar.Value); break;
                    case UpgradeStage.VerifyingPackage:
                        SetUpgradeStep(1); progressBar.IsIndeterminate = true;
                        transferText.Text = "步骤 3/5：正在核验发布账号、SHA-256" + verifyDetail + "与安装包结构…"; break;
                    case UpgradeStage.ExtractingAndValidating:
                        SetUpgradeStep(2); progressBar.IsIndeterminate = true;
                        transferText.Text = "步骤 4/5：正在解压至隔离目录并核验新包完整性与防降级…"; break;
                    case UpgradeStage.HandingOff:
                        SetUpgradeStep(3); progressBar.IsIndeterminate = true;
                        transferText.Text = "步骤 5/5：正在移交外部升级程序并安全退出当前托盘…"; break;
                }
            });

            StagedRelease staged = null;
            bool handedOff = false;
            try
            {
                await Task.Run(() => ReleasePackage.CleanupStaleStageDirectories());
                attempt.Token.ThrowIfCancellationRequested();
                staged = await Task.Run(() => pkg.DownloadAndStage(service.InstalledVersion, prog, attempt.Token));
                attempt.Token.ThrowIfCancellationRequested();

                handoffStarted = true;
                upgradeBtn.IsEnabled = false;
                SetUpgradeStep(4);
                bool workerRunning = Program.IsWorkerCurrentlyRunning();
                ReleaseUpgrader.LaunchExternalUpgrade(staged, service.Root, workerRunning, true);
                staged = null;
                handedOff = true;
                activeCts = null;
                attempt.Dispose();

                Program.exitRequested = true;
                Program.FinishPendingExit();
            }
            catch (OperationCanceledException) { transferText.Text = "已取消一键升级，并已清理临时暂存文件。"; }
            catch (Exception ex) { transferText.Text = "升级准备未完成：" + ex.Message + "（已清理临时文件，可重试或选择“仅下载安装包”）"; }
            finally
            {
                if (staged != null) ReleasePackage.TryCleanupStageDirectory(staged.StageBase);
                if (!handedOff)
                {
                    activeCts = null;
                    handoffStarted = false;
                    attempt.Dispose();
                    progressBar.IsIndeterminate = false;
                    progressBar.Visibility = Visibility.Collapsed;
                    SetUpgradeStep(-1);
                    upgradeBtn.Content = "重试升级";
                    upgradeBtn.IsEnabled = eligibility != null && eligibility.Allowed;
                    recheckBtn.IsEnabled = skipBtn.IsEnabled = laterBtn.IsEnabled = downloadBtn.IsEnabled = true;
                }
            }
        }

        private async void OnDownloadClick(object sender, RoutedEventArgs e)
        {
            if (activeCts != null)
            {
                downloadBtn.IsEnabled = false;
                transferText.Text = "正在取消下载…";
                activeCts.Cancel();
                return;
            }
            if (savedFilePath != null)
            {
                try
                {
                    if (File.Exists(savedFilePath))
                        Process.Start(new ProcessStartInfo(System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), "/select,\"" + savedFilePath + "\"") { UseShellExecute = false });
                }
                catch { }
                return;
            }
            if (release == null || release.Package == null) return;
            string folder;
            using (var dialog = new WinForms.FolderBrowserDialog
            {
                Description = "选择安装包保存文件夹（不会覆盖同名文件）",
                ShowNewFolderButton = true,
                SelectedPath = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments)
            })
            {
                if (dialog.ShowDialog() != WinForms.DialogResult.OK) return;
                folder = dialog.SelectedPath;
            }

            var pkg = release.Package;
            var attempt = new CancellationTokenSource();
            activeCts = attempt;
            recheckBtn.IsEnabled = skipBtn.IsEnabled = laterBtn.IsEnabled = upgradeBtn.IsEnabled = false;
            downloadBtn.Content = "取消下载";
            progressBar.Visibility = Visibility.Visible;
            progressBar.IsIndeterminate = true;
            SetUpgradeStep(1);

            var report = new Progress<long>(count =>
            {
                if (activeCts != attempt || attempt.IsCancellationRequested) return;
                progressBar.IsIndeterminate = false;
                progressBar.Value = 100.0 * count / pkg.Size;
                transferText.Text = String.Format("正在下载安装包 {0} / {1}  ({2:0}%)", FormatBytes(count), FormatBytes(pkg.Size), progressBar.Value);
            });
            try
            {
                savedFilePath = await Task.Run(() => pkg.Download(folder, report, attempt.Token));
                transferText.Text = (pkg.IsSetupExe
                    ? "安装程序校验通过并已保存，可直接双击运行完成安装或升级：\n"
                    : "安装包校验通过并已保存，请完整解压后运行“安装.cmd”升级：\n") + savedFilePath;
                if (notifyToast != null) notifyToast(pkg.IsSetupExe ? "单文件安装程序已校验并保存完成" : "离线安装包已校验并保存完成");
            }
            catch (OperationCanceledException) { transferText.Text = "已取消下载。"; }
            catch (Exception) { transferText.Text = "下载或校验未完成，请检查网络或更换保存目录后重试。"; }
            finally
            {
                activeCts = null;
                attempt.Dispose();
                progressBar.IsIndeterminate = false;
                progressBar.Visibility = Visibility.Collapsed;
                SetUpgradeStep(-1);
                downloadBtn.Content = savedFilePath == null ? "重试下载" : "打开文件位置";
                downloadBtn.IsEnabled = recheckBtn.IsEnabled = skipBtn.IsEnabled = laterBtn.IsEnabled = true;
                upgradeBtn.IsEnabled = eligibility != null && eligibility.Allowed;
            }
        }
    }
}
