using System;
using System.Collections.Generic;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace AHU.CampusNetwork.Tray
{
    internal sealed class TrayFlyoutWindow : Window
    {
        private readonly string root;
        private readonly Border shellBorder;
        private readonly Border statusDotHalo;
        private readonly Border statusDot;
        private readonly TextBlock headlineText;
        private readonly TextBlock subtitleText;
        private readonly Border daemonPill;
        private readonly TextBlock daemonPillText;

        private readonly Border busyBanner;
        private readonly TextBlock busyText;

        private readonly Button detectTile;
        private readonly Button loginTile;
        private readonly Button wifiTile;

        private readonly TextBlock accountValueText;
        private readonly TextBlock presetValueText;
        private readonly TextBlock wifiValueText;

        private readonly Button openMainBtn;
        private readonly Button toggleDaemonBtn;
        private readonly Button settingsBtn;
        private readonly Button exitBtn;

        private string currentAutoActionKind = "StartWorker";
        private StatusViewModel lastVm;
        private bool actionInFlight;
        private bool suppressDeactivateHide;
        internal DateTime LastHiddenUtc { get; private set; }

        internal Button OpenMainButton { get { return openMainBtn; } }
        internal TextBlock HeadlineText { get { return headlineText; } }

        public TrayFlyoutWindow(string rootPath)
        {
            root = rootPath;
            LastHiddenUtc = DateTime.MinValue;

            Title = "AHU 校园网助手快捷面板";
            Width = 372;
            SizeToContent = SizeToContent.Height;
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            Topmost = true;
            ResizeMode = ResizeMode.NoResize;
            ShowActivated = true;

            ThemeSystem.RegisterWindow(this, false);
            Background = Brushes.Transparent;

            var cardContent = new StackPanel();

            // 1. Top status header
            var topGrid = new Grid { Margin = new Thickness(0, 0, 0, 12) };
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            statusDot = new Border
            {
                Width = 10,
                Height = 10,
                CornerRadius = new CornerRadius(5),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            statusDotHalo = new Border
            {
                Width = 22,
                Height = 22,
                CornerRadius = new CornerRadius(11),
                Margin = new Thickness(0, 2, 10, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = statusDot
            };
            Grid.SetColumn(statusDotHalo, 0);
            topGrid.Children.Add(statusDotHalo);

            var titleStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) };
            headlineText = new TextBlock
            {
                Text = "正在读取状态...",
                FontSize = 14,
                FontWeight = FontWeights.Bold,
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            headlineText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            subtitleText = new TextBlock
            {
                Text = "尚未检测",
                FontSize = 11.5,
                Margin = new Thickness(0, 2, 0, 0),
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            subtitleText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            titleStack.Children.Add(headlineText);
            titleStack.Children.Add(subtitleText);
            Grid.SetColumn(titleStack, 1);
            topGrid.Children.Add(titleStack);

            daemonPill = ThemeSystem.CreateStatusPill("自动守护中", StatusTone.Success, out daemonPillText);
            Grid.SetColumn(daemonPill, 2);
            topGrid.Children.Add(daemonPill);
            cardContent.Children.Add(topGrid);

            // Inline busy/feedback banner
            busyText = new TextBlock { FontSize = 11.5, TextWrapping = TextWrapping.Wrap };
            busyText.SetResourceReference(TextBlock.ForegroundProperty, "Brush.InfoText");
            busyBanner = new Border
            {
                CornerRadius = new CornerRadius(7),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 6, 10, 6),
                Margin = new Thickness(0, 0, 0, 10),
                Visibility = Visibility.Collapsed,
                Child = busyText
            };
            busyBanner.SetResourceReference(Border.BackgroundProperty, "Brush.InfoBg");
            busyBanner.SetResourceReference(Border.BorderBrushProperty, "Brush.InfoBorder");
            cardContent.Children.Add(busyBanner);

            // 2. Three quick action tiles
            var tileGrid = new Grid { Margin = new Thickness(0, 0, 0, 12) };
            tileGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tileGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
            tileGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tileGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
            tileGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            detectTile = CreateQuickTile("检测", FluentIcons.Search, true);
            detectTile.Click += (s, e) => RunQuickCommand("Detect", "正在检测校园网状态…");
            Grid.SetColumn(detectTile, 0);
            tileGrid.Children.Add(detectTile);

            loginTile = CreateQuickTile("登录", FluentIcons.Login, false);
            loginTile.Click += (s, e) => RunQuickCommand("Authenticate", "正在提交校园网认证…");
            Grid.SetColumn(loginTile, 2);
            tileGrid.Children.Add(loginTile);

            wifiTile = CreateQuickTile("重连 Wi-Fi", FluentIcons.Wifi, false);
            wifiTile.Click += (s, e) => RunQuickCommand("ReconnectWifi", "正在请求重连校园 Wi-Fi…");
            Grid.SetColumn(wifiTile, 4);
            tileGrid.Children.Add(wifiTile);
            cardContent.Children.Add(tileGrid);

            // 3. Compact Meta Card
            var metaStack = new StackPanel();
            accountValueText = AddMetaRow(metaStack, "默认账号", "未设置", true);
            presetValueText = AddMetaRow(metaStack, "检测策略", "均衡 (30s / 180s)", false);
            wifiValueText = AddMetaRow(metaStack, "校园 Wi-Fi", "空闲", false);
            cardContent.Children.Add(ThemeSystem.CreateSubtleBox(metaStack, new Thickness(11, 8, 11, 8), new Thickness(0, 0, 0, 12), 8));

            // 4. Footer Links
            cardContent.Children.Add(ThemeSystem.CreateDivider(new Thickness(0, 0, 0, 9)));
            var footerDock = new DockPanel { LastChildFill = false };

            openMainBtn = new Button
            {
                Content = "打开主界面 →",
                Style = ThemeSystem.GhostButtonStyle,
                FontWeight = FontWeights.SemiBold,
                Padding = new Thickness(6, 4, 6, 4)
            };
            openMainBtn.Click += (s, e) =>
            {
                HideFlyout();
                Program.ShowStatusPage("overview");
            };
            DockPanel.SetDock(openMainBtn, Dock.Left);
            footerDock.Children.Add(openMainBtn);

            var rightLinks = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            toggleDaemonBtn = CreateFooterLink("暂停");
            toggleDaemonBtn.Click += (s, e) =>
            {
                if (currentAutoActionKind == "StartWorker")
                {
                    HideFlyout();
                    Program.StartWorkerInteractive();
                }
                else if (currentAutoActionKind == "Pause")
                {
                    RunQuickCommand("Pause", "正在暂停自动连接…");
                }
                else if (currentAutoActionKind == "Resume")
                {
                    RunQuickCommand("Resume", "正在恢复自动连接…");
                }
            };
            settingsBtn = CreateFooterLink("设置");
            settingsBtn.Click += (s, e) =>
            {
                HideFlyout();
                Program.ShowStatusPage("settings");
            };
            exitBtn = CreateFooterLink("退出");
            exitBtn.Click += (s, e) =>
            {
                HideFlyout();
                Program.RequestExitApplication(true);
            };

            rightLinks.Children.Add(toggleDaemonBtn);
            rightLinks.Children.Add(CreateFootDot());
            rightLinks.Children.Add(settingsBtn);
            rightLinks.Children.Add(CreateFootDot());
            rightLinks.Children.Add(exitBtn);
            DockPanel.SetDock(rightLinks, Dock.Right);
            footerDock.Children.Add(rightLinks);

            cardContent.Children.Add(footerDock);

            shellBorder = new Border
            {
                CornerRadius = new CornerRadius(12),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(15, 14, 15, 12),
                Margin = new Thickness(12),
                Effect = ThemeSystem.CreateSoftShadow(16, 4, 0.16),
                Child = cardContent
            };
            shellBorder.SetResourceReference(Border.BackgroundProperty, "Brush.CardBg");
            shellBorder.SetResourceReference(Border.BorderBrushProperty, "Brush.BorderStrong");

            Content = shellBorder;

            KeyDown += (s, e) =>
            {
                if (e.Key == Key.Escape) HideFlyout();
            };
            Deactivated += (s, e) =>
            {
                if (!suppressDeactivateHide && IsVisible) HideFlyout();
            };
            ThemeSystem.ThemeChanged += OnThemeChanged;
            Closed += (s, e) => ThemeSystem.ThemeChanged -= OnThemeChanged;
        }

        private static Button CreateQuickTile(string label, string iconPath, bool primary)
        {
            var stack = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            var icon = FluentIcons.CreateIconWithBrush(iconPath, 13, primary ? Brushes.White : ThemeSystem.GetBrush("Brush.TextPrimary"), 1.85);
            icon.Margin = new Thickness(0, 0, 5, 0);
            var text = new TextBlock { Text = label, FontSize = 12, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
            stack.Children.Add(icon);
            stack.Children.Add(text);
            return new Button
            {
                Content = stack,
                Style = primary ? ThemeSystem.PrimaryButtonStyle : ThemeSystem.SecondaryButtonStyle,
                Padding = new Thickness(6, 9, 6, 9),
                MinHeight = 36,
                Tag = new object[] { icon, iconPath }
            };
        }

        private static void UpdateTileAppearance(Button tile, bool primary)
        {
            tile.Style = primary ? ThemeSystem.PrimaryButtonStyle : ThemeSystem.SecondaryButtonStyle;
            var tagArr = tile.Tag as object[];
            if (tagArr != null && tagArr.Length == 2)
            {
                var vb = tagArr[0] as Viewbox;
                if (vb != null && vb.Child is System.Windows.Shapes.Path)
                {
                    var p = (System.Windows.Shapes.Path)vb.Child;
                    if (primary) p.Stroke = Brushes.White;
                    else p.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "Brush.TextPrimary");
                }
            }
        }

        private static TextBlock AddMetaRow(StackPanel parent, string key, string value, bool mono)
        {
            var dock = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
            var k = new TextBlock { Text = key, FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center };
            k.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            DockPanel.SetDock(k, Dock.Left);
            dock.Children.Add(k);

            var v = new TextBlock
            {
                Text = value,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                FontFamily = mono ? ThemeSystem.MonoFont : ThemeSystem.UiFont,
                TextAlignment = TextAlignment.Right,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(12, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            v.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            dock.Children.Add(v);
            parent.Children.Add(dock);
            return v;
        }

        private static Button CreateFooterLink(string text)
        {
            var btn = new Button
            {
                Content = text,
                Style = ThemeSystem.GhostButtonStyle,
                FontSize = 11.5,
                FontWeight = FontWeights.Normal,
                Padding = new Thickness(5, 3, 5, 3)
            };
            btn.SetResourceReference(Control.ForegroundProperty, "Brush.TextSecondary");
            return btn;
        }

        private static TextBlock CreateFootDot()
        {
            var tb = new TextBlock { Text = "·", Margin = new Thickness(1, 0, 1, 0), VerticalAlignment = VerticalAlignment.Center };
            tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
            return tb;
        }

        private void OnThemeChanged()
        {
            if (lastVm != null) ApplyStatus(lastVm, null);
            UpdateTileAppearance(detectTile, lastVm == null || !lastVm.HighlightLoginPrimary);
            UpdateTileAppearance(loginTile, lastVm != null && lastVm.HighlightLoginPrimary);
            UpdateTileAppearance(wifiTile, false);
        }

        internal void ApplyStatus(StatusViewModel vm, Dictionary<string, object> config)
        {
            if (vm == null) return;
            lastVm = vm;
            SolidColorBrush accent, softBg, border, text;
            ThemeSystem.GetToneBrushes(vm.Tone, out accent, out softBg, out border, out text);
            statusDot.Background = accent;
            statusDotHalo.Background = softBg;

            headlineText.Text = vm.Headline;
            string sub = vm.LastCheckLocalText == "尚未检测" ? "尚未检测" : vm.LastCheckLocalText;
            string activeLabel = vm.AccessMedium == "Wired" ? "校园有线"
                : (vm.CampusWifiKind == "AhuDot1x" ? "ahu.dot1x"
                : (vm.CampusWifiKind == "AhuPortal" ? "ahu.portal" : vm.TargetWifiName));
            if (!String.IsNullOrEmpty(activeLabel))
                sub = activeLabel + " · " + sub;
            subtitleText.Text = sub;

            string daemonBadge = vm.AutoConnectActionKind == "Pause" ? "自动守护中"
                : (vm.AutoConnectActionKind == "Resume" ? "已暂停" : "未运行");
            daemonPillText.Text = daemonBadge;
            ThemeSystem.ApplyPillTone(daemonPill, daemonPillText, vm.AutoConnectTone);

            currentAutoActionKind = vm.AutoConnectActionKind;
            toggleDaemonBtn.Content = currentAutoActionKind == "Pause" ? "暂停"
                : (currentAutoActionKind == "Resume" ? "继续" : "启动");

            UpdateTileAppearance(loginTile, vm.HighlightLoginPrimary);
            UpdateTileAppearance(detectTile, !vm.HighlightLoginPrimary);
            UpdateTileAppearance(wifiTile, false);

            accountValueText.Text = String.IsNullOrWhiteSpace(vm.DefaultUserName) ? "未设置" : vm.DefaultUserName;
            wifiValueText.Text = vm.WifiStatusText;

            if (config != null)
            {
                var w = config.ContainsKey("worker") ? config["worker"] as Dictionary<string, object> : null;
                if (w != null)
                {
                    string preset = IntervalsWindow.FormatPresetLabel(IntervalsWindow.ResolvePresetFromWorker(w));
                    int campusSec = IntervalsWindow.ReadIntOrDefault(w, "checkIntervalSeconds", 30);
                    int internetSec = IntervalsWindow.ReadIntOrDefault(w, "internetCheckSeconds", 180);
                    presetValueText.Text = preset.Replace("模式", "") + " (" + campusSec + "s / " + internetSec + "s)";
                }
            }
        }

        internal void ShowNearTray()
        {
            if (!actionInFlight)
            {
                busyBanner.Visibility = Visibility.Collapsed;
                busyText.Text = "";
            }
            PositionNearWorkArea();
            if (!IsVisible) Show();
            UpdateLayout();
            PositionNearWorkArea();
            Activate();
            Focus();
            Program.WriteRuntimeDiagnosticSnapshot();
        }

        internal void HideFlyout()
        {
            if (IsVisible)
            {
                Hide();
                LastHiddenUtc = DateTime.UtcNow;
                Program.WriteRuntimeDiagnosticSnapshot();
            }
        }

        private void PositionNearWorkArea()
        {
            Rect work = SystemParameters.WorkArea;
            double w = ActualWidth > 20 ? ActualWidth : Width;
            double h = ActualHeight > 20 ? ActualHeight : 280;
            // shellBorder has 12px transparent shadow margin around the visible card
            double left = work.Right - w + 4;
            double top = work.Bottom - h + 4;

            try
            {
                var pt = System.Windows.Forms.Control.MousePosition;
                var src = PresentationSource.FromVisual(this);
                double dpiX = (src != null && src.CompositionTarget != null) ? src.CompositionTarget.TransformToDevice.M11 : 1.0;
                double dipX = pt.X / (dpiX > 0 ? dpiX : 1.0);
                // Only anchor horizontally near cursor if cursor is along the bottom/right tray band
                if (dipX >= work.Left && dipX <= work.Right && Math.Abs(pt.Y / (dpiX > 0 ? dpiX : 1.0) - work.Bottom) < 120)
                {
                    left = dipX - (w / 2.0);
                }
            }
            catch { }

            if (left + w > work.Right + 4) left = work.Right - w + 4;
            if (left < work.Left - 4) left = work.Left - 4;
            if (top < work.Top - 4) top = work.Top - 4;

            Left = left;
            Top = top;
        }

        private void SetBusy(bool busy, string msg)
        {
            actionInFlight = busy;
            detectTile.IsEnabled = !busy;
            loginTile.IsEnabled = !busy;
            wifiTile.IsEnabled = !busy;
            toggleDaemonBtn.IsEnabled = !busy;
            busyText.Text = msg ?? "";
            busyBanner.Visibility = String.IsNullOrEmpty(msg) ? Visibility.Collapsed : Visibility.Visible;
        }

        private void RunQuickCommand(string action, string message)
        {
            if (actionInFlight) return;
            SetBusy(true, message);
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
                            SetBusy(false, "");
                            Program.Refresh();
                            if (feedback != null)
                            {
                                // Show exact school reply or detailed warning via dialog if needed, or inline status for routine feedback
                                bool isSchoolReply = action == "Authenticate" || feedback.Icon == MessageBoxImage.Warning;
                                if (isSchoolReply)
                                {
                                    suppressDeactivateHide = true;
                                    try
                                    {
                                        MessageBox.Show(this, feedback.Message, feedback.Title, MessageBoxButton.OK, feedback.Icon);
                                    }
                                    finally { suppressDeactivateHide = false; }
                                }
                                else
                                {
                                    busyText.Text = feedback.Message.Replace("\n", " ");
                                    busyBanner.Visibility = Visibility.Visible;
                                }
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
    }
}
