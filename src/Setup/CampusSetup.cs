using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using WinForms = System.Windows.Forms;

namespace AHU.CampusNetwork.Setup
{
    internal enum WizardTone
    {
        Success,
        Info,
        Warning,
        Danger,
        Neutral
    }

    internal enum InstallModeKind
    {
        FreshInstall,
        InPlaceUpgrade,
        MigrateToNewPath,
        LegacyCampusAutoLogin
    }

    internal static class SetupTheme
    {
        private const int DwmwaUseImmersiveDarkModeBefore20H1 = 19;
        private const int DwmwaUseImmersiveDarkMode = 20;

        [DllImport("dwmapi.dll", PreserveSig = true)]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        internal static readonly FontFamily UiFont = new FontFamily("Microsoft YaHei UI, Segoe UI, SimSun");
        internal static readonly FontFamily MonoFont = new FontFamily("Consolas, Cascadia Code, Microsoft YaHei UI");

        private static readonly object syncLock = new object();
        private static readonly List<WeakReference> trackedWindows = new List<WeakReference>();
        private static readonly Dictionary<string, SolidColorBrush> currentBrushes = new Dictionary<string, SolidColorBrush>();
        private static bool isManualOverride;

        internal static bool IsDark { get; private set; }
        internal static event Action ThemeChanged;

        internal static SolidColorBrush WindowBg { get { return GetBrush("Brush.WindowBg"); } }
        internal static SolidColorBrush CardBg { get { return GetBrush("Brush.CardBg"); } }
        internal static SolidColorBrush CardBorder { get { return GetBrush("Brush.Border"); } }
        internal static SolidColorBrush SubtleBg { get { return GetBrush("Brush.CardSubtle"); } }
        internal static SolidColorBrush DividerBrush { get { return GetBrush("Brush.Divider"); } }

        internal static SolidColorBrush TextPrimary { get { return GetBrush("Brush.TextPrimary"); } }
        internal static SolidColorBrush TextSecondary { get { return GetBrush("Brush.TextSecondary"); } }
        internal static SolidColorBrush TextMuted { get { return GetBrush("Brush.TextMuted"); } }

        internal static SolidColorBrush Accent { get { return GetBrush("Brush.Accent"); } }
        internal static SolidColorBrush AccentHover { get { return GetBrush("Brush.AccentHover"); } }
        internal static SolidColorBrush AccentPressed { get { return GetBrush("Brush.AccentPressed"); } }
        internal static SolidColorBrush AccentDisabled { get { return GetBrush("Brush.AccentDisabled"); } }

        internal static SolidColorBrush SecondaryBorder { get { return GetBrush("Brush.BorderStrong"); } }
        internal static SolidColorBrush SecondaryHoverBg { get { return GetBrush("Brush.SecondaryHover"); } }
        internal static SolidColorBrush SecondaryPressedBg { get { return GetBrush("Brush.SecondaryPressed"); } }

        static SetupTheme()
        {
            IsDark = ReadWindowsUsesDark();
            RebuildPalette(IsDark);
            try { SystemEvents.UserPreferenceChanged += OnSystemPreferenceChanged; }
            catch { }
        }

        private static bool ReadWindowsUsesDark()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", false))
                {
                    if (key != null)
                    {
                        object v = key.GetValue("AppsUseLightTheme");
                        if (v is int) return ((int)v) == 0;
                    }
                }
            }
            catch { }
            return false;
        }

        private static void OnSystemPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
        {
            if (isManualOverride) return;
            if (e.Category != UserPreferenceCategory.General && e.Category != UserPreferenceCategory.Color) return;
            bool next = ReadWindowsUsesDark();
            if (next == IsDark) return;
            Action apply = () => SetDark(next, false);
            Dispatcher disp = Application.Current != null ? Application.Current.Dispatcher : null;
            if (disp != null && !disp.CheckAccess())
            {
                try { disp.BeginInvoke(apply); } catch { }
            }
            else apply();
        }

        internal static void ToggleDarkMode()
        {
            SetDark(!IsDark, true);
        }

        internal static void SetDark(bool dark, bool manual)
        {
            if (manual) isManualOverride = true;
            IsDark = dark;
            RebuildPalette(IsDark);
            var live = new List<Window>();
            lock (syncLock)
            {
                for (int i = trackedWindows.Count - 1; i >= 0; i--)
                {
                    Window w = trackedWindows[i].Target as Window;
                    if (w == null) trackedWindows.RemoveAt(i);
                    else live.Add(w);
                }
            }
            for (int i = 0; i < live.Count; i++)
            {
                try
                {
                    PopulateResources(live[i].Resources);
                    ApplyDwmDark(live[i], IsDark);
                }
                catch { }
            }
            Action h = ThemeChanged;
            if (h != null)
            {
                try { h(); } catch { }
            }
        }

        private static void RebuildPalette(bool dark)
        {
            currentBrushes.Clear();
            if (!dark)
            {
                currentBrushes["Brush.WindowBg"] = BrushFromHex("#F3F6FA");
                currentBrushes["Brush.StepBg"] = BrushFromHex("#EEF2F8");
                currentBrushes["Brush.CardBg"] = BrushFromHex("#FFFFFF");
                currentBrushes["Brush.CardSubtle"] = BrushFromHex("#F6F8FB");
                currentBrushes["Brush.Border"] = BrushFromHex("#E2E8F0");
                currentBrushes["Brush.BorderStrong"] = BrushFromHex("#CBD5E1");
                currentBrushes["Brush.Divider"] = BrushFromHex("#EDF1F6");
                currentBrushes["Brush.TextPrimary"] = BrushFromHex("#18202C");
                currentBrushes["Brush.TextSecondary"] = BrushFromHex("#475569");
                currentBrushes["Brush.TextMuted"] = BrushFromHex("#64748B");
                currentBrushes["Brush.Accent"] = BrushFromHex("#0067C0");
                currentBrushes["Brush.AccentHover"] = BrushFromHex("#0058A6");
                currentBrushes["Brush.AccentPressed"] = BrushFromHex("#004578");
                currentBrushes["Brush.AccentDisabled"] = BrushFromHex("#93C0E8");
                currentBrushes["Brush.AccentSoft"] = BrushFromHex("#EBF4FF");
                currentBrushes["Brush.AccentBorder"] = BrushFromHex("#BFDBFE");
                currentBrushes["Brush.SecondaryBg"] = BrushFromHex("#FFFFFF");
                currentBrushes["Brush.SecondaryHover"] = BrushFromHex("#F1F5F9");
                currentBrushes["Brush.SecondaryPressed"] = BrushFromHex("#E2E8F0");
                currentBrushes["Brush.InputBg"] = BrushFromHex("#FFFFFF");
                currentBrushes["Brush.ToggleOff"] = BrushFromHex("#CBD5E1");
                currentBrushes["Brush.ToggleOffHover"] = BrushFromHex("#94A3B8");
                currentBrushes["Brush.CodeBg"] = BrushFromHex("#0F172A");
                currentBrushes["Brush.CodeText"] = BrushFromHex("#E2E8F0");
                currentBrushes["Brush.CodeBorder"] = BrushFromHex("#1E293B");
                currentBrushes["Brush.ScrollThumb"] = BrushFromHex("#CBD5E1");
                currentBrushes["Brush.ScrollThumbHover"] = BrushFromHex("#94A3B8");
                currentBrushes["Brush.Success"] = BrushFromHex("#107C10");
                currentBrushes["Brush.SuccessBg"] = BrushFromHex("#ECFDF3");
                currentBrushes["Brush.SuccessBorder"] = BrushFromHex("#ABEFC6");
                currentBrushes["Brush.SuccessText"] = BrushFromHex("#067647");
                currentBrushes["Brush.Info"] = BrushFromHex("#0067C0");
                currentBrushes["Brush.InfoBg"] = BrushFromHex("#EFF8FF");
                currentBrushes["Brush.InfoBorder"] = BrushFromHex("#B2DDFF");
                currentBrushes["Brush.InfoText"] = BrushFromHex("#175CD3");
                currentBrushes["Brush.Warn"] = BrushFromHex("#D97706");
                currentBrushes["Brush.WarnBg"] = BrushFromHex("#FFFAEB");
                currentBrushes["Brush.WarnBorder"] = BrushFromHex("#FEDF89");
                currentBrushes["Brush.WarnText"] = BrushFromHex("#B54708");
                currentBrushes["Brush.Danger"] = BrushFromHex("#D92D20");
                currentBrushes["Brush.DangerBg"] = BrushFromHex("#FEF3F2");
                currentBrushes["Brush.DangerBorder"] = BrushFromHex("#FECDCA");
                currentBrushes["Brush.DangerText"] = BrushFromHex("#B42318");
                currentBrushes["Brush.Neutral"] = BrushFromHex("#526071");
                currentBrushes["Brush.NeutralBg"] = BrushFromHex("#F1F5F9");
                currentBrushes["Brush.NeutralBorder"] = BrushFromHex("#CBD5E1");
                currentBrushes["Brush.NeutralText"] = BrushFromHex("#334155");
            }
            else
            {
                currentBrushes["Brush.WindowBg"] = BrushFromHex("#13171F");
                currentBrushes["Brush.StepBg"] = BrushFromHex("#1B202A");
                currentBrushes["Brush.CardBg"] = BrushFromHex("#1E2430");
                currentBrushes["Brush.CardSubtle"] = BrushFromHex("#252C3B");
                currentBrushes["Brush.Border"] = BrushFromHex("#2C3445");
                currentBrushes["Brush.BorderStrong"] = BrushFromHex("#3B465C");
                currentBrushes["Brush.Divider"] = BrushFromHex("#262E3D");
                currentBrushes["Brush.TextPrimary"] = BrushFromHex("#F1F5F9");
                currentBrushes["Brush.TextSecondary"] = BrushFromHex("#A3B1C6");
                currentBrushes["Brush.TextMuted"] = BrushFromHex("#8594AC");
                currentBrushes["Brush.Accent"] = BrushFromHex("#1A76D2");
                currentBrushes["Brush.AccentHover"] = BrushFromHex("#2B85DF");
                currentBrushes["Brush.AccentPressed"] = BrushFromHex("#145EA8");
                currentBrushes["Brush.AccentDisabled"] = BrushFromHex("#2A4B6E");
                currentBrushes["Brush.AccentSoft"] = BrushFromHex("#1B314C");
                currentBrushes["Brush.AccentBorder"] = BrushFromHex("#2D5B8F");
                currentBrushes["Brush.SecondaryBg"] = BrushFromHex("#252C3B");
                currentBrushes["Brush.SecondaryHover"] = BrushFromHex("#2F384A");
                currentBrushes["Brush.SecondaryPressed"] = BrushFromHex("#39445A");
                currentBrushes["Brush.InputBg"] = BrushFromHex("#151A23");
                currentBrushes["Brush.ToggleOff"] = BrushFromHex("#475569");
                currentBrushes["Brush.ToggleOffHover"] = BrushFromHex("#64748B");
                currentBrushes["Brush.CodeBg"] = BrushFromHex("#0B0F17");
                currentBrushes["Brush.CodeText"] = BrushFromHex("#CBD5E1");
                currentBrushes["Brush.CodeBorder"] = BrushFromHex("#222B3B");
                currentBrushes["Brush.ScrollThumb"] = BrushFromHex("#3B465C");
                currentBrushes["Brush.ScrollThumbHover"] = BrushFromHex("#52607A");
                currentBrushes["Brush.Success"] = BrushFromHex("#34D399");
                currentBrushes["Brush.SuccessBg"] = BrushFromHex("#123128");
                currentBrushes["Brush.SuccessBorder"] = BrushFromHex("#1E5C47");
                currentBrushes["Brush.SuccessText"] = BrushFromHex("#6EE7B7");
                currentBrushes["Brush.Info"] = BrushFromHex("#60A5FA");
                currentBrushes["Brush.InfoBg"] = BrushFromHex("#162B47");
                currentBrushes["Brush.InfoBorder"] = BrushFromHex("#285284");
                currentBrushes["Brush.InfoText"] = BrushFromHex("#93C5FD");
                currentBrushes["Brush.Warn"] = BrushFromHex("#FBBF24");
                currentBrushes["Brush.WarnBg"] = BrushFromHex("#362A13");
                currentBrushes["Brush.WarnBorder"] = BrushFromHex("#6A4F1B");
                currentBrushes["Brush.WarnText"] = BrushFromHex("#FCD34D");
                currentBrushes["Brush.Danger"] = BrushFromHex("#F87171");
                currentBrushes["Brush.DangerBg"] = BrushFromHex("#381B21");
                currentBrushes["Brush.DangerBorder"] = BrushFromHex("#722C36");
                currentBrushes["Brush.DangerText"] = BrushFromHex("#FCA5A5");
                currentBrushes["Brush.Neutral"] = BrushFromHex("#94A3B8");
                currentBrushes["Brush.NeutralBg"] = BrushFromHex("#232A38");
                currentBrushes["Brush.NeutralBorder"] = BrushFromHex("#364154");
                currentBrushes["Brush.NeutralText"] = BrushFromHex("#CBD5E1");
            }
        }

        internal static SolidColorBrush GetBrush(string key)
        {
            SolidColorBrush b;
            return currentBrushes.TryGetValue(key, out b) ? b : Brushes.Transparent;
        }

        internal static SolidColorBrush BrushFromHex(string hex)
        {
            var brush = (SolidColorBrush)new BrushConverter().ConvertFromString(hex);
            if (brush != null && brush.CanFreeze) brush.Freeze();
            return brush;
        }

        private static void PopulateResources(ResourceDictionary dict)
        {
            if (dict == null) return;
            foreach (var kv in currentBrushes) dict[kv.Key] = kv.Value;
            if (!dict.Contains(typeof(ScrollBar))) dict[typeof(ScrollBar)] = CreateSlimScrollBarStyle();
        }

        internal static void RegisterWindow(Window window)
        {
            if (window == null) return;
            PopulateResources(window.Resources);
            window.SetResourceReference(Control.BackgroundProperty, "Brush.WindowBg");
            window.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
            window.FontFamily = UiFont;
            window.FontSize = 13;
            window.UseLayoutRounding = true;
            TextOptions.SetTextFormattingMode(window, TextFormattingMode.Display);

            lock (syncLock)
            {
                trackedWindows.RemoveAll(wr => !wr.IsAlive);
                trackedWindows.Add(new WeakReference(window));
            }
            EventHandler onInit = null;
            onInit = (s, e) => { ApplyDwmDark(window, IsDark); window.SourceInitialized -= onInit; };
            window.SourceInitialized += onInit;
            ApplyDwmDark(window, IsDark);
        }

        private static void ApplyDwmDark(Window window, bool dark)
        {
            try
            {
                IntPtr hwnd = new WindowInteropHelper(window).Handle;
                if (hwnd == IntPtr.Zero) return;
                int v = dark ? 1 : 0;
                if (DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkMode, ref v, sizeof(int)) != 0)
                    DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkModeBefore20H1, ref v, sizeof(int));
            }
            catch { }
        }

        internal static void GetToneBrushes(WizardTone tone, out SolidColorBrush accent, out SolidColorBrush softBg, out SolidColorBrush border, out SolidColorBrush text)
        {
            switch (tone)
            {
                case WizardTone.Success:
                    accent = GetBrush("Brush.Success");
                    softBg = GetBrush("Brush.SuccessBg");
                    border = GetBrush("Brush.SuccessBorder");
                    text = GetBrush("Brush.SuccessText");
                    return;
                case WizardTone.Info:
                    accent = GetBrush("Brush.Info");
                    softBg = GetBrush("Brush.InfoBg");
                    border = GetBrush("Brush.InfoBorder");
                    text = GetBrush("Brush.InfoText");
                    return;
                case WizardTone.Warning:
                    accent = GetBrush("Brush.Warn");
                    softBg = GetBrush("Brush.WarnBg");
                    border = GetBrush("Brush.WarnBorder");
                    text = GetBrush("Brush.WarnText");
                    return;
                case WizardTone.Danger:
                    accent = GetBrush("Brush.Danger");
                    softBg = GetBrush("Brush.DangerBg");
                    border = GetBrush("Brush.DangerBorder");
                    text = GetBrush("Brush.DangerText");
                    return;
                default:
                    accent = GetBrush("Brush.Neutral");
                    softBg = GetBrush("Brush.NeutralBg");
                    border = GetBrush("Brush.NeutralBorder");
                    text = GetBrush("Brush.NeutralText");
                    return;
            }
        }

        internal static Border CreateCard(UIElement child, Thickness padding, Thickness margin)
        {
            var b = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(10),
                Padding = padding,
                Margin = margin,
                Child = child
            };
            b.SetResourceReference(Border.BackgroundProperty, "Brush.CardBg");
            b.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            return b;
        }

        internal static Border CreateFooterSurface()
        {
            var b = new Border
            {
                BorderThickness = new Thickness(0, 1, 0, 0),
                Padding = new Thickness(22, 12, 22, 12)
            };
            b.SetResourceReference(Border.BackgroundProperty, "Brush.CardBg");
            b.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            return b;
        }

        internal static Border CreateBrandHeaderBanner(
            ImageSource icon,
            string title,
            string subtitle,
            string badgeText,
            bool warmUninstallPalette,
            bool compact,
            out TextBlock subtitleOut,
            out TextBlock badgeOut)
        {
            var grad = new LinearGradientBrush { StartPoint = new Point(0, 0.2), EndPoint = new Point(1, 0.8) };
            if (warmUninstallPalette)
            {
                grad.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString("#7C2D12"), 0.0));
                grad.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString("#B45309"), 0.55));
                grad.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString("#D97706"), 1.0));
            }
            else
            {
                grad.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString("#0039D6"), 0.0));
                grad.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString("#0067C0"), 0.55));
                grad.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString("#0089F7"), 1.0));
            }

            var headerGrid = new Grid();
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            if (icon != null)
            {
                var iconImg = new Image
                {
                    Source = icon,
                    Width = compact ? 30 : 34,
                    Height = compact ? 30 : 34
                };
                RenderOptions.SetBitmapScalingMode(iconImg, BitmapScalingMode.HighQuality);
                var iconFrame = new Border
                {
                    Background = new SolidColorBrush(Color.FromArgb(40, 255, 255, 255)),
                    BorderBrush = new SolidColorBrush(Color.FromArgb(70, 255, 255, 255)),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(9),
                    Padding = new Thickness(4),
                    Margin = new Thickness(0, 0, 12, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = iconImg
                };
                Grid.SetColumn(iconFrame, 0);
                headerGrid.Children.Add(iconFrame);
            }

            var titleStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            titleStack.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = compact ? 15.5 : 16.5,
                FontWeight = FontWeights.Bold,
                Foreground = Brushes.White
            });
            subtitleOut = new TextBlock
            {
                Text = subtitle,
                FontSize = compact ? 11.5 : 12,
                Foreground = new SolidColorBrush(Color.FromArgb(232, 255, 255, 255)),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 2, 0, 0)
            };
            titleStack.Children.Add(subtitleOut);
            Grid.SetColumn(titleStack, 1);
            headerGrid.Children.Add(titleStack);

            var rightPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            badgeOut = new TextBlock
            {
                Text = badgeText,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = Brushes.White
            };
            var pill = new Border
            {
                Background = new SolidColorBrush(Color.FromArgb(46, 255, 255, 255)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(95, 255, 255, 255)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(10, 3, 10, 3),
                Margin = new Thickness(0, 0, 8, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = badgeOut
            };
            rightPanel.Children.Add(pill);

            var themeBtn = new Button
            {
                Content = IsDark ? "浅色" : "深色",
                ToolTip = "切换界面浅色 / 深色主题",
                Cursor = System.Windows.Input.Cursors.Hand,
                FontFamily = UiFont,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = Brushes.White,
                Background = new SolidColorBrush(Color.FromArgb(34, 255, 255, 255)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(80, 255, 255, 255)),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(8, 3, 8, 3),
                VerticalAlignment = VerticalAlignment.Center
            };
            var tpl = new ControlTemplate(typeof(Button));
            var bdf = new FrameworkElementFactory(typeof(Border));
            bdf.Name = "tbd";
            bdf.SetValue(Border.CornerRadiusProperty, new CornerRadius(11));
            bdf.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bdf.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bdf.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bdf.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
            var cpf = new FrameworkElementFactory(typeof(ContentPresenter));
            cpf.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cpf.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
            bdf.AppendChild(cpf);
            tpl.VisualTree = bdf;
            var hov = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hov.Setters.Add(new Setter(Border.BackgroundProperty, new SolidColorBrush(Color.FromArgb(65, 255, 255, 255)), "tbd"));
            tpl.Triggers.Add(hov);
            themeBtn.Template = tpl;
            themeBtn.Click += (s, e) => ToggleDarkMode();
            ThemeChanged += () => { themeBtn.Content = IsDark ? "浅色" : "深色"; };
            rightPanel.Children.Add(themeBtn);

            Grid.SetColumn(rightPanel, 2);
            headerGrid.Children.Add(rightPanel);

            return new Border
            {
                Background = grad,
                Padding = compact ? new Thickness(20, 11, 20, 11) : new Thickness(22, 15, 22, 15),
                Child = headerGrid
            };
        }

        internal static Border CreateStepBar(string[] labels, bool compact, out Border[] dots, out TextBlock[] nums, out TextBlock[] texts)
        {
            dots = new Border[labels.Length];
            nums = new TextBlock[labels.Length];
            texts = new TextBlock[labels.Length];

            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            for (int i = 0; i < labels.Length; i++)
            {
                if (i > 0)
                {
                    var line = new Border { Width = 24, Height = 1.5, Margin = new Thickness(10, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
                    line.SetResourceReference(Border.BackgroundProperty, "Brush.BorderStrong");
                    row.Children.Add(line);
                }
                var item = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                nums[i] = new TextBlock
                {
                    Text = (i + 1).ToString(CultureInfo.InvariantCulture),
                    FontSize = 10.5,
                    FontWeight = FontWeights.Bold,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                };
                dots[i] = new Border
                {
                    Width = 19,
                    Height = 19,
                    CornerRadius = new CornerRadius(9.5),
                    BorderThickness = new Thickness(1),
                    Margin = new Thickness(0, 0, 6, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = nums[i]
                };
                texts[i] = new TextBlock
                {
                    Text = labels[i],
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center
                };
                item.Children.Add(dots[i]);
                item.Children.Add(texts[i]);
                row.Children.Add(item);
            }

            var bar = new Border
            {
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = compact ? new Thickness(20, 6, 20, 6) : new Thickness(22, 9, 22, 9),
                Child = row
            };
            bar.SetResourceReference(Border.BackgroundProperty, "Brush.StepBg");
            bar.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            return bar;
        }

        internal static void UpdateStepBar(int activeIdx, bool isError, Border[] dots, TextBlock[] nums, TextBlock[] texts)
        {
            if (dots == null) return;
            for (int i = 0; i < dots.Length; i++)
            {
                if (i < activeIdx)
                {
                    dots[i].SetResourceReference(Border.BackgroundProperty, "Brush.SuccessBg");
                    dots[i].SetResourceReference(Border.BorderBrushProperty, "Brush.SuccessBorder");
                    nums[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.SuccessText");
                    nums[i].Text = "✓";
                    texts[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.SuccessText");
                    texts[i].FontWeight = FontWeights.SemiBold;
                }
                else if (i == activeIdx)
                {
                    string bg = isError ? "Brush.Danger" : "Brush.Accent";
                    string fg = isError ? "Brush.DangerText" : "Brush.InfoText";
                    dots[i].SetResourceReference(Border.BackgroundProperty, bg);
                    dots[i].SetResourceReference(Border.BorderBrushProperty, bg);
                    nums[i].Foreground = Brushes.White;
                    nums[i].Text = isError ? "!" : (i + 1).ToString(CultureInfo.InvariantCulture);
                    texts[i].SetResourceReference(TextBlock.ForegroundProperty, fg);
                    texts[i].FontWeight = FontWeights.Bold;
                }
                else
                {
                    dots[i].SetResourceReference(Border.BackgroundProperty, "Brush.CardBg");
                    dots[i].SetResourceReference(Border.BorderBrushProperty, "Brush.BorderStrong");
                    nums[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    nums[i].Text = (i + 1).ToString(CultureInfo.InvariantCulture);
                    texts[i].SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    texts[i].FontWeight = FontWeights.Normal;
                }
            }
        }

        internal static readonly Style FluentModeCardStyle = CreateModeCardRadioStyle();
        internal static readonly Style FluentToggleCheckStyle = CreateToggleCheckStyle();
        internal static readonly Style FluentProgressBarStyle = CreateProgressBarStyle();

        private static Style CreateModeCardRadioStyle()
        {
            const string xaml =
                "<Style xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" " +
                "xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\" " +
                "xmlns:sys=\"clr-namespace:System;assembly=mscorlib\" TargetType=\"{x:Type RadioButton}\">" +
                "<Setter Property=\"FontFamily\" Value=\"Microsoft YaHei UI, Segoe UI, SimSun\"/>" +
                "<Setter Property=\"FontSize\" Value=\"12.5\"/>" +
                "<Setter Property=\"Foreground\" Value=\"{DynamicResource Brush.TextPrimary}\"/>" +
                "<Setter Property=\"Cursor\" Value=\"Hand\"/>" +
                "<Setter Property=\"Padding\" Value=\"12,9,12,9\"/>" +
                "<Setter Property=\"HorizontalContentAlignment\" Value=\"Stretch\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type RadioButton}\">" +
                "<Border x:Name=\"card\" CornerRadius=\"8\" Background=\"{DynamicResource Brush.CardBg}\" BorderBrush=\"{DynamicResource Brush.Border}\" BorderThickness=\"1.5\" Padding=\"{TemplateBinding Padding}\">" +
                "<Grid>" +
                "<Grid.ColumnDefinitions><ColumnDefinition Width=\"Auto\"/><ColumnDefinition Width=\"*\"/></Grid.ColumnDefinitions>" +
                "<Border x:Name=\"dotOuter\" Grid.Column=\"0\" Width=\"16\" Height=\"16\" CornerRadius=\"8\" BorderThickness=\"1.5\" BorderBrush=\"{DynamicResource Brush.BorderStrong}\" Background=\"{DynamicResource Brush.InputBg}\" Margin=\"0,2,10,0\" VerticalAlignment=\"Top\">" +
                "<Border x:Name=\"dotInner\" Width=\"8\" Height=\"8\" CornerRadius=\"4\" Background=\"{DynamicResource Brush.Accent}\" Visibility=\"Collapsed\"/>" +
                "</Border>" +
                "<ContentPresenter Grid.Column=\"1\" VerticalAlignment=\"Center\" HorizontalAlignment=\"Stretch\" RecognizesAccessKey=\"False\">" +
                "<ContentPresenter.Resources>" +
                "<DataTemplate DataType=\"{x:Type sys:String}\"><TextBlock Text=\"{Binding}\" TextWrapping=\"Wrap\" LineHeight=\"19\"/></DataTemplate>" +
                "</ContentPresenter.Resources>" +
                "</ContentPresenter>" +
                "</Grid></Border>" +
                "<ControlTemplate.Triggers>" +
                "<MultiTrigger><MultiTrigger.Conditions><Condition Property=\"IsMouseOver\" Value=\"True\"/><Condition Property=\"IsChecked\" Value=\"False\"/></MultiTrigger.Conditions>" +
                "<Setter TargetName=\"card\" Property=\"Background\" Value=\"{DynamicResource Brush.CardSubtle}\"/>" +
                "<Setter TargetName=\"card\" Property=\"BorderBrush\" Value=\"{DynamicResource Brush.BorderStrong}\"/>" +
                "</MultiTrigger>" +
                "<Trigger Property=\"IsChecked\" Value=\"True\">" +
                "<Setter TargetName=\"card\" Property=\"Background\" Value=\"{DynamicResource Brush.AccentSoft}\"/>" +
                "<Setter TargetName=\"card\" Property=\"BorderBrush\" Value=\"{DynamicResource Brush.Accent}\"/>" +
                "<Setter TargetName=\"dotOuter\" Property=\"BorderBrush\" Value=\"{DynamicResource Brush.Accent}\"/>" +
                "<Setter TargetName=\"dotInner\" Property=\"Visibility\" Value=\"Visible\"/>" +
                "</Trigger>" +
                "<Trigger Property=\"IsEnabled\" Value=\"False\">" +
                "<Setter TargetName=\"card\" Property=\"Opacity\" Value=\"0.55\"/>" +
                "</Trigger>" +
                "</ControlTemplate.Triggers>" +
                "</ControlTemplate></Setter.Value></Setter></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        private static Style CreateToggleCheckStyle()
        {
            const string xaml =
                "<Style xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" " +
                "xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\" " +
                "xmlns:sys=\"clr-namespace:System;assembly=mscorlib\" TargetType=\"{x:Type CheckBox}\">" +
                "<Setter Property=\"FontFamily\" Value=\"Microsoft YaHei UI, Segoe UI, SimSun\"/>" +
                "<Setter Property=\"FontSize\" Value=\"12.5\"/>" +
                "<Setter Property=\"Foreground\" Value=\"{DynamicResource Brush.TextPrimary}\"/>" +
                "<Setter Property=\"Cursor\" Value=\"Hand\"/>" +
                "<Setter Property=\"HorizontalContentAlignment\" Value=\"Stretch\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type CheckBox}\">" +
                "<Grid Background=\"Transparent\">" +
                "<Grid.ColumnDefinitions><ColumnDefinition Width=\"Auto\"/><ColumnDefinition Width=\"*\"/></Grid.ColumnDefinitions>" +
                "<Border x:Name=\"track\" Grid.Column=\"0\" Width=\"36\" Height=\"20\" CornerRadius=\"10\" Background=\"{DynamicResource Brush.ToggleOff}\" Padding=\"2.5\" Margin=\"0,0,10,0\" VerticalAlignment=\"Top\">" +
                "<Border x:Name=\"knob\" Width=\"15\" Height=\"15\" CornerRadius=\"7.5\" Background=\"White\" HorizontalAlignment=\"Left\"/>" +
                "</Border>" +
                "<ContentPresenter Grid.Column=\"1\" VerticalAlignment=\"Center\" HorizontalAlignment=\"Stretch\" RecognizesAccessKey=\"False\">" +
                "<ContentPresenter.Resources>" +
                "<DataTemplate DataType=\"{x:Type sys:String}\"><TextBlock Text=\"{Binding}\" TextWrapping=\"Wrap\" LineHeight=\"19\"/></DataTemplate>" +
                "</ContentPresenter.Resources>" +
                "</ContentPresenter>" +
                "</Grid>" +
                "<ControlTemplate.Triggers>" +
                "<Trigger Property=\"IsChecked\" Value=\"True\">" +
                "<Setter TargetName=\"track\" Property=\"Background\" Value=\"{DynamicResource Brush.Accent}\"/>" +
                "<Setter TargetName=\"knob\" Property=\"HorizontalAlignment\" Value=\"Right\"/>" +
                "</Trigger>" +
                "<Trigger Property=\"IsEnabled\" Value=\"False\">" +
                "<Setter TargetName=\"track\" Property=\"Opacity\" Value=\"0.55\"/>" +
                "</Trigger>" +
                "</ControlTemplate.Triggers>" +
                "</ControlTemplate></Setter.Value></Setter></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        private static Style CreateProgressBarStyle()
        {
            var style = new Style(typeof(ProgressBar));
            style.Setters.Add(new Setter(FrameworkElement.HeightProperty, 10.0));
            style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.Divider")));
            style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.Accent")));

            var template = new ControlTemplate(typeof(ProgressBar));
            var grid = new FrameworkElementFactory(typeof(Grid));
            var track = new FrameworkElementFactory(typeof(Border));
            track.Name = "PART_Track";
            track.SetValue(Border.CornerRadiusProperty, new CornerRadius(5));
            track.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            grid.AppendChild(track);

            var ind = new FrameworkElementFactory(typeof(Border));
            ind.Name = "PART_Indicator";
            ind.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Left);
            ind.SetValue(Border.CornerRadiusProperty, new CornerRadius(5));
            ind.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.ForegroundProperty));
            grid.AppendChild(ind);

            template.VisualTree = grid;
            style.Setters.Add(new Setter(Control.TemplateProperty, template));
            return style;
        }

        private static Style CreateSlimScrollBarStyle()
        {
            const string xaml =
                "<Style xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" " +
                "xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\" TargetType=\"{x:Type ScrollBar}\">" +
                "<Setter Property=\"Background\" Value=\"Transparent\"/>" +
                "<Setter Property=\"Width\" Value=\"9\"/><Setter Property=\"MinWidth\" Value=\"9\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type ScrollBar}\">" +
                "<Track x:Name=\"PART_Track\" IsDirectionReversed=\"True\">" +
                "<Track.DecreaseRepeatButton><RepeatButton Command=\"ScrollBar.PageUpCommand\" Opacity=\"0\" Focusable=\"False\"/></Track.DecreaseRepeatButton>" +
                "<Track.IncreaseRepeatButton><RepeatButton Command=\"ScrollBar.PageDownCommand\" Opacity=\"0\" Focusable=\"False\"/></Track.IncreaseRepeatButton>" +
                "<Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType=\"{x:Type Thumb}\">" +
                "<Border x:Name=\"tb\" CornerRadius=\"4\" Margin=\"2\" Background=\"{DynamicResource Brush.ScrollThumb}\"/>" +
                "<ControlTemplate.Triggers><Trigger Property=\"IsMouseOver\" Value=\"True\">" +
                "<Setter TargetName=\"tb\" Property=\"Background\" Value=\"{DynamicResource Brush.ScrollThumbHover}\"/>" +
                "</Trigger></ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>" +
                "</Track></ControlTemplate></Setter.Value></Setter></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        internal static void StyleInputBox(TextBox box)
        {
            box.SetResourceReference(Control.BackgroundProperty, "Brush.InputBg");
            box.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
            box.SetResourceReference(Control.BorderBrushProperty, "Brush.BorderStrong");
            box.SetResourceReference(TextBoxBase.CaretBrushProperty, "Brush.TextPrimary");
            box.BorderThickness = new Thickness(1);
            var tpl = new ControlTemplate(typeof(TextBox));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "bd";
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(7));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            var sv = new FrameworkElementFactory(typeof(ScrollViewer));
            sv.Name = "PART_ContentHost";
            bd.AppendChild(sv);
            tpl.VisualTree = bd;
            var foc = new Trigger { Property = UIElement.IsKeyboardFocusedProperty, Value = true };
            foc.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.Accent"), "bd"));
            tpl.Triggers.Add(foc);
            box.Template = tpl;
        }

        internal static void StyleTerminalBox(TextBox box)
        {
            box.SetResourceReference(Control.BackgroundProperty, "Brush.CodeBg");
            box.SetResourceReference(Control.ForegroundProperty, "Brush.CodeText");
            box.SetResourceReference(Control.BorderBrushProperty, "Brush.CodeBorder");
            box.BorderThickness = new Thickness(1);
            box.FontFamily = MonoFont;
        }

        internal static void ApplyToneDynamic(Border banner, TextBlock textBlock, WizardTone tone, string text)
        {
            string bgKey, borderKey, fgKey;
            switch (tone)
            {
                case WizardTone.Success: bgKey = "Brush.SuccessBg"; borderKey = "Brush.SuccessBorder"; fgKey = "Brush.SuccessText"; break;
                case WizardTone.Info: bgKey = "Brush.InfoBg"; borderKey = "Brush.InfoBorder"; fgKey = "Brush.InfoText"; break;
                case WizardTone.Warning: bgKey = "Brush.WarnBg"; borderKey = "Brush.WarnBorder"; fgKey = "Brush.WarnText"; break;
                case WizardTone.Danger: bgKey = "Brush.DangerBg"; borderKey = "Brush.DangerBorder"; fgKey = "Brush.DangerText"; break;
                default: bgKey = "Brush.NeutralBg"; borderKey = "Brush.NeutralBorder"; fgKey = "Brush.NeutralText"; break;
            }
            if (banner != null)
            {
                banner.SetResourceReference(Border.BackgroundProperty, bgKey);
                banner.SetResourceReference(Border.BorderBrushProperty, borderKey);
            }
            if (textBlock != null)
            {
                textBlock.SetResourceReference(TextBlock.ForegroundProperty, fgKey);
                if (text != null) textBlock.Text = text;
            }
        }

        internal static void BindDynamicTree(DependencyObject root)
        {
            if (root == null) return;
            foreach (object childObj in LogicalTreeHelper.GetChildren(root))
            {
                var child = childObj as DependencyObject;
                if (child == null) continue;
                var tb = child as TextBlock;
                if (tb != null && tb.Foreground is SolidColorBrush)
                {
                    Color c = ((SolidColorBrush)tb.Foreground).Color;
                    if (c == Color.FromRgb(0x18, 0x20, 0x2C) || c == Color.FromRgb(0x1F, 0x23, 0x28) || c == Color.FromRgb(0xF1, 0xF5, 0xF9))
                        tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
                    else if (c == Color.FromRgb(0x47, 0x55, 0x69) || c == Color.FromRgb(0x57, 0x60, 0x6A) || c == Color.FromRgb(0xA3, 0xB1, 0xC6))
                        tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
                    else if (c == Color.FromRgb(0x64, 0x74, 0x8B) || c == Color.FromRgb(0x6E, 0x77, 0x81) || c == Color.FromRgb(0x85, 0x94, 0xAC))
                        tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextMuted");
                    else if (c == Color.FromRgb(0x00, 0x67, 0xC0) || c == Color.FromRgb(0x17, 0x5C, 0xD3) || c == Color.FromRgb(0x1A, 0x76, 0xD2) || c == Color.FromRgb(0x93, 0xC5, 0xFD))
                        tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.InfoText");
                    else if (c == Color.FromRgb(0x06, 0x76, 0x47) || c == Color.FromRgb(0x6E, 0xE7, 0xB7))
                        tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.SuccessText");
                    else if (c == Color.FromRgb(0xB5, 0x47, 0x08) || c == Color.FromRgb(0xFC, 0xD3, 0x4D))
                        tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.WarnText");
                }
                var tbox = child as TextBox;
                if (tbox != null && tbox.IsReadOnly && tbox.Background is SolidColorBrush)
                {
                    Color bg = ((SolidColorBrush)tbox.Background).Color;
                    if (bg == Color.FromRgb(0xF6, 0xF8, 0xFB) || bg == Color.FromRgb(0xFF, 0xFF, 0xFF) ||
                        bg == Color.FromRgb(0x25, 0x2C, 0x3B) || bg == Color.FromRgb(0x1E, 0x24, 0x30))
                        StyleReadOnlyBox(tbox);
                }
                var bd = child as Border;
                if (bd != null && bd.Background is SolidColorBrush)
                {
                    Color bg = ((SolidColorBrush)bd.Background).Color;
                    if (bg == Color.FromRgb(0xF6, 0xF8, 0xFB) || bg == Color.FromRgb(0x25, 0x2C, 0x3B))
                    {
                        bd.SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
                        bd.SetResourceReference(Border.BorderBrushProperty, "Brush.Divider");
                    }
                    else if (bg == Color.FromRgb(0xEC, 0xFD, 0xF3) || bg == Color.FromRgb(0x12, 0x31, 0x28))
                    {
                        bd.SetResourceReference(Border.BackgroundProperty, "Brush.SuccessBg");
                        bd.SetResourceReference(Border.BorderBrushProperty, "Brush.SuccessBorder");
                    }
                    else if (bg == Color.FromRgb(0xEF, 0xF8, 0xFF) || bg == Color.FromRgb(0x16, 0x2B, 0x47))
                    {
                        bd.SetResourceReference(Border.BackgroundProperty, "Brush.InfoBg");
                        bd.SetResourceReference(Border.BorderBrushProperty, "Brush.InfoBorder");
                    }
                    else if (bg == Color.FromRgb(0xFF, 0xFA, 0xEB) || bg == Color.FromRgb(0x36, 0x2A, 0x13))
                    {
                        bd.SetResourceReference(Border.BackgroundProperty, "Brush.WarnBg");
                        bd.SetResourceReference(Border.BorderBrushProperty, "Brush.WarnBorder");
                    }
                }
                BindDynamicTree(child);
            }
        }

        internal static void StyleReadOnlyBox(TextBox box)
        {
            box.SetResourceReference(Control.BackgroundProperty, "Brush.CardSubtle");
            box.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
            box.SetResourceReference(Control.BorderBrushProperty, "Brush.Border");
            box.BorderThickness = new Thickness(1);
        }

        internal static Button CreateButton(string text, bool isPrimary, double minWidth)
        {
            var btn = new Button
            {
                Content = text,
                MinWidth = minWidth,
                Height = 34,
                Padding = new Thickness(16, 5, 16, 5),
                FontFamily = UiFont,
                FontSize = 13,
                FontWeight = isPrimary ? FontWeights.SemiBold : FontWeights.Medium,
                Cursor = System.Windows.Input.Cursors.Hand,
                BorderThickness = new Thickness(1)
            };
            if (isPrimary)
            {
                btn.Foreground = Brushes.White;
                btn.SetResourceReference(Control.BackgroundProperty, "Brush.Accent");
                btn.SetResourceReference(Control.BorderBrushProperty, "Brush.Accent");
            }
            else
            {
                btn.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
                btn.SetResourceReference(Control.BackgroundProperty, "Brush.SecondaryBg");
                btn.SetResourceReference(Control.BorderBrushProperty, "Brush.BorderStrong");
            }

            var template = new ControlTemplate(typeof(Button));
            var borderFactory = new FrameworkElementFactory(typeof(Border));
            borderFactory.Name = "BtnBorder";
            borderFactory.SetValue(Border.CornerRadiusProperty, new CornerRadius(7));
            borderFactory.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            borderFactory.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            borderFactory.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            borderFactory.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));

            var contentFactory = new FrameworkElementFactory(typeof(ContentPresenter));
            contentFactory.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            contentFactory.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            borderFactory.AppendChild(contentFactory);
            template.VisualTree = borderFactory;

            var hoverTrigger = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension(isPrimary ? "Brush.AccentHover" : "Brush.SecondaryHover"), "BtnBorder"));
            if (isPrimary) hoverTrigger.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.AccentHover"), "BtnBorder"));
            template.Triggers.Add(hoverTrigger);

            var pressTrigger = new Trigger { Property = ButtonBase.IsPressedProperty, Value = true };
            pressTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension(isPrimary ? "Brush.AccentPressed" : "Brush.SecondaryPressed"), "BtnBorder"));
            if (isPrimary) pressTrigger.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.AccentPressed"), "BtnBorder"));
            template.Triggers.Add(pressTrigger);

            var disableTrigger = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            disableTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension(isPrimary ? "Brush.AccentDisabled" : "Brush.CardSubtle"), "BtnBorder"));
            if (isPrimary) disableTrigger.Setters.Add(new Setter(Control.ForegroundProperty, Brushes.White));
            else disableTrigger.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.TextMuted")));
            template.Triggers.Add(disableTrigger);

            btn.Template = template;
            return btn;
        }
    }

    internal sealed class DiscoveredInstallInfo
    {
        public string RootPath;
        public string DiscoverySource;
        public bool IsLegacyCampusAutoLogin;
        public bool RequiresExplicitConfirmation;
        public string TaskName;
        public string RunValueName;
        public string AppVersion;
        public bool HasSavedCredential;
        public string DefaultUserName;
        public int AccountCount;
        public bool HasWifiTarget;
        public bool HasConfig;
        public bool HasAuthRecord;
        public bool HasDesktopShortcut;
        public bool HasStartMenuShortcut;
        public bool HasLoginTask;
        public bool HasRunStartup;
        public bool HasUninstallRegistry;
        public bool PreferredDesktopShortcut;
        public bool PreferredStartMenuShortcut;
        public bool PreferredLoginTask;
        public bool PreferredRunStartup;
    }

    internal sealed class PackagePrecheckResult
    {
        public bool IsValid;
        public int ExitCode;
        public string ErrorCode;
        public string Headline;
        public string DetailMessage;
        public string PackageRoot;
        public string PayloadRoot;
    }

    internal sealed class PathEvaluationResult
    {
        public bool Valid;
        public string ErrorCode;
        public string TargetRoot;
        public string Reason;
        public long AvailableBytes;
        public bool IsExistingOwned;
    }

    internal sealed class InstallExecutionOutcome
    {
        public bool Succeeded;
        public bool Cancelled;
        public int ExitCode;
        public string ErrorCode;
        public string ErrorMessage;
        public string RootPath;
        public string MigratedFrom;
        public bool IsMigration;
        public string OldRootCleanupStatus;
        public string AppVersion;
        public string DesktopShortcutStatus;
        public string DesktopShortcutPath;
        public string StartMenuShortcutStatus;
        public string StartMenuShortcutPath;
        public string StartMenuUninstallShortcutStatus;
        public string StartMenuUninstallShortcutPath;
        public string UninstallRegistryStatus;
        public bool RegisteredTask;
        public bool StartedWithWindows;
        public bool HadTrayRunning;
        public bool HadWorkerRunning;
        public string[] PreservedNotices;

        public InstallExecutionOutcome()
        {
            PreservedNotices = new string[0];
        }
    }

    internal sealed class UpgradeTargetPlanInfo
    {
        public bool CanUpgrade;
        public string Code;
        public string Reason;
        public string NormalizedRoot;
        public string TaskName;
        public string RunValueName;
        public string UninstallKeyName;
        public string ManifestVersion;
        public string BinaryVersion;
        public string AppVersion;
        public bool HasDesktopShortcut;
        public bool HasStartMenuShortcut;
        public bool HasStartMenuUninstallShortcut;
        public bool HasLoginTask;
        public bool HasRunStartup;
        public bool HasUninstallRegistry;
    }

    public sealed class WizardProgressBridge
    {
        private readonly Action<int, string, bool> onProgress;
        private int cancelRequested;

        internal WizardProgressBridge(Action<int, string, bool> callback)
        {
            onProgress = callback;
            cancelRequested = 0;
        }

        internal void RequestCancel()
        {
            Interlocked.Exchange(ref cancelRequested, 1);
        }

        internal bool IsCancelRequested
        {
            get { return Interlocked.CompareExchange(ref cancelRequested, 0, 0) != 0; }
        }

        public bool Report(int percent, string message, bool allowCancel)
        {
            if (onProgress != null)
            {
                onProgress(percent, message ?? "", allowCancel);
            }
            if (allowCancel && IsCancelRequested)
            {
                return false;
            }
            return true;
        }
    }

    internal sealed class UninstallResidualItemInfo
    {
        public string Path;
        public string Name;
        public string Category;
        public string Reason;
    }

    internal sealed class UninstallInspectionInfo
    {
        public bool CanUninstall;
        public string BlockCode;
        public string BlockReason;
        public string NormalizedRoot;
        public bool DirectoryExists;
        public bool RootConfirmed;
        public string OwnershipBasis;
        public string ManifestStatus;
        public string AppVersion;
        public bool HasSavedCredential;
        public int AccountCount;
        public string DefaultUserName;
        public bool HasWifiTarget;
        public bool HasConfig;
        public int LogFileCount;
        public int BackupDirectoryCount;
        public bool HasCache;
        public int RunningProcessCount;
        public string TaskName;
        public string RunValueName;
        public bool TaskOwned;
        public bool TaskForeign;
        public bool RunOwned;
        public bool RunForeign;
        public bool UninstallRegOwned;
        public bool UninstallRegForeign;
        public bool DesktopShortcutOwned;
        public bool DesktopShortcutForeign;
        public bool StartMenuShortcutOwned;
        public bool StartMenuShortcutForeign;
        public bool StartMenuUninstallOwned;
        public bool StartMenuUninstallForeign;
    }

    internal sealed class UninstallExecutionOutcome
    {
        public bool Succeeded;
        public bool Cancelled;
        public int ExitCode;
        public string ErrorCode;
        public string ErrorMessage;
        public string RootPath;
        public bool AlreadyRemoved;
        public string OwnershipBasis;
        public string ManifestStatus;
        public bool KeptAccountAndSettings;
        public bool KeptLogs;
        public int DeletedFileCount;
        public int CleanedBackupCount;
        public bool CleanedCache;
        public bool RemovedEmptyRootDirectory;
        public string TaskStatus;
        public string RunStatus;
        public string UninstallRegistryStatus;
        public string DesktopShortcutStatus;
        public string StartMenuShortcutStatus;
        public string StartMenuUninstallShortcutStatus;
        public string[] PreservedEntries;
        public UninstallResidualItemInfo[] ResidualItems;

        public UninstallExecutionOutcome()
        {
            PreservedEntries = new string[0];
            ResidualItems = new UninstallResidualItemInfo[0];
        }
    }

    internal sealed class SetupOptionsContext
    {
        public string PackageRoot;
        public bool HasExplicitPackageRoot;
        public string InstallRoot;
        public string ModuleRoot;
        public string SelfCleanBootstrapDir;
        public bool SkipSelfSetupExe;
        public bool IsUninstall;
        public string TaskName;
        public string RunValueName;
        public string UninstallKeyName;
        public bool NoShortcuts;
        public bool NoUninstallEntry;
        public bool RemoveUninstallEntry;
        public string DesktopDirectory;
        public string StartMenuDirectory;
        public string MockStateDirectory;
        public bool ForceNoLaunch;
        public string SelfTestReportPath;
        public bool IsSelfTest;
        public string AutomateScriptPath;
        public bool IsOneClickUpgrade;
        public string UpgradeTarget;
        public string ExpectedVersion;
        public int WaitPid;
        public long WaitProcessStartTicks;
        public bool HasRestoreWorkerRunning;
        public bool RestoreWorkerRunning;
        public bool PreserveExistingSystemEntries;
        public string CleanupStageDir;
        public bool ShowWindowAfterUpgrade;
    }

    internal static class PackageGuard
    {
        internal const string OfficialReleaseUrl = "https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest";

        private static readonly string[] RequiredPackageRelatives = new[]
        {
            "卸载.cmd",
            "使用说明.txt",
            "scripts\\Install-Release.ps1",
            "scripts\\Uninstall-Release.ps1",
            "scripts\\启动托盘.cmd"
        };

        private static readonly string[] RequiredPayloadRelatives = new[]
        {
            "Tray\\CampusTray.exe",
            "Tray\\CampusNetwork.Core.dll",
            "CampusNetwork.psm1",
            "CampusStorage.psm1",
            "CampusConfig.psm1",
            "CampusDetection.psm1",
            "CampusAuthentication.psm1",
            "CampusCommands.psm1",
            "CampusWorker.psm1",
            "CampusDiagnostics.psm1",
            "CampusInstall.psm1",
            "Login.ps1",
            "Worker.ps1",
            "Invoke-CampusAuthentication.ps1",
            "Runtime.ps1",
            "Set-CampusCredential.ps1",
            "bin\\CampusPortal.exe",
            "bin\\Microsoft.Web.WebView2.Core.dll",
            "bin\\WebView2-LICENSE.txt",
            "bin\\x86\\WebView2Loader.dll",
            "bin\\x64\\WebView2Loader.dll",
            "bin\\arm64\\WebView2Loader.dll",
            "bin\\CampusNetwork.Core.dll"
        };

        internal static string ResolveDefaultPackageRoot()
        {
            string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
            string leaf = Path.GetFileName(exeDir);
            if (String.Equals(leaf, "scripts", StringComparison.OrdinalIgnoreCase))
            {
                DirectoryInfo parent = Directory.GetParent(exeDir);
                if (parent != null) return parent.FullName;
            }
            return exeDir;
        }

        internal static PackagePrecheckResult CheckPackage(string packageRoot)
        {
            var result = new PackagePrecheckResult();
            if (String.IsNullOrWhiteSpace(packageRoot))
            {
                packageRoot = ResolveDefaultPackageRoot();
            }
            string fullPkg;
            try
            {
                fullPkg = Path.GetFullPath(packageRoot.Trim().Trim('"')).TrimEnd('\\', '/');
            }
            catch
            {
                result.IsValid = false;
                result.ExitCode = 11;
                result.ErrorCode = "INCOMPLETE_RELEASE_PACKAGE";
                result.Headline = "安装包目录路径无效";
                result.DetailMessage = "无法解析当前安装包所在目录，请将正式离线 ZIP 完整解压到本地普通文件夹后再运行。";
                return result;
            }

            string payloadRoot = Path.Combine(fullPkg, "payload");
            result.PackageRoot = fullPkg;
            result.PayloadRoot = payloadRoot;

            var missing = new List<string>();
            foreach (string rel in RequiredPackageRelatives)
            {
                if (!File.Exists(Path.Combine(fullPkg, rel))) missing.Add(rel);
            }
            foreach (string rel in RequiredPayloadRelatives)
            {
                if (!File.Exists(Path.Combine(payloadRoot, rel))) missing.Add("payload\\" + rel);
            }

            if (missing.Count == 0)
            {
                result.IsValid = true;
                result.ExitCode = 0;
                result.ErrorCode = "";
                return result;
            }

            string pkgLeaf = Path.GetFileName(fullPkg);
            DirectoryInfo parentInfo = Directory.GetParent(fullPkg);
            string parentPath = parentInfo != null ? parentInfo.FullName : "";
            bool parentHasSource = !String.IsNullOrEmpty(parentPath) && (
                File.Exists(Path.Combine(parentPath, "Package-Release.ps1")) ||
                File.Exists(Path.Combine(parentPath, "Build-All.ps1")) ||
                Directory.Exists(Path.Combine(parentPath, "src\\Tray")) ||
                Directory.Exists(Path.Combine(parentPath, ".git")));
            bool selfHasSource =
                File.Exists(Path.Combine(fullPkg, "Package-Release.ps1")) ||
                File.Exists(Path.Combine(fullPkg, "Build-All.ps1")) ||
                Directory.Exists(Path.Combine(fullPkg, "src\\Tray")) ||
                Directory.Exists(Path.Combine(fullPkg, ".git"));

            bool isSourceTree = !Directory.Exists(payloadRoot) &&
                ((String.Equals(pkgLeaf, "release", StringComparison.OrdinalIgnoreCase) && parentHasSource) || selfHasSource);

            if (isSourceTree)
            {
                result.IsValid = false;
                result.ExitCode = 10;
                result.ErrorCode = "SOURCE_TREE_DETECTED";
                result.Headline = "检测到当前为源码目录，不能直接作为正式安装包运行";
                result.DetailMessage =
                    "您当前打开的是 GitHub 源码仓库或源码压缩包（如点击了绿色的 Code -> Download ZIP，或下载了 Release 底部的 Source code），其中不含已编译好的 Windows 程序文件（payload\\）。\r\n\r\n" +
                    "请按以下步骤获取正式 Windows 安装程序：\r\n" +
                    "1. 打开官方最新发布页：\r\n   " + OfficialReleaseUrl + "\r\n" +
                    "2. 在页面下方“Assets”中直接下载单文件安装程序 AHU-Campus-Helper-Windows-v版本号-Setup.exe 并双击安装（切勿下载 Code -> Download ZIP 或 Source code）。\r\n" +
                    "3. 如需使用离线压缩包 AHU-Campus-Helper-Windows-v版本号.zip，请完整解压到本地普通文件夹后再运行。";
                return result;
            }

            string sample = String.Join(", ", missing.Take(5).ToArray());
            result.IsValid = false;
            result.ExitCode = 11;
            result.ErrorCode = "INCOMPLETE_RELEASE_PACKAGE";
            result.Headline = "安装包未完整解压或程序文件缺失，已停止安装";
            result.DetailMessage =
                "缺失必需文件（示例）：" + sample + "\r\n\r\n" +
                "可能原因与解决方法：\r\n" +
                "1. 推荐直接下载单文件安装程序 AHU-Campus-Helper-Windows-v版本号-Setup.exe 双击安装，无需手动解压。\r\n" +
                "2. 若使用的是离线 ZIP 包，请先将整个 ZIP 压缩包【完整解压】到本地普通文件夹后再运行，切勿在压缩包预览窗口中直接双击。\r\n" +
                "3. 若杀毒软件误隔离了 payload\\ 目录下的组件，请核对官方同版本 .sha256 校验值后恢复并重试。\r\n" +
                "4. 官方正式安装包获取地址：\r\n   " + OfficialReleaseUrl;
            return result;
        }
    }

    internal static class PowerShellInstallBridge
    {
        internal static void SanitizePs51ModulePath()
        {
            string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string docs = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
            string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string clean = String.Join(Path.PathSeparator.ToString(), new[]
            {
                Path.Combine(docs, "WindowsPowerShell\\Modules"),
                Path.Combine(pf, "WindowsPowerShell\\Modules"),
                Path.Combine(winDir, "System32\\WindowsPowerShell\\v1.0\\Modules")
            });
            Environment.SetEnvironmentVariable("PSModulePath", clean);
        }

        private static Runspace CreateModuleRunspace(string payloadRoot)
        {
            SanitizePs51ModulePath();
            var iss = InitialSessionState.CreateDefault();
            iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
            Runspace rs = RunspaceFactory.CreateRunspace(iss);
            rs.Open();
            using (PowerShell ps = PowerShell.Create())
            {
                ps.Runspace = rs;
                string runtimePs1 = Path.Combine(payloadRoot, "Runtime.ps1");
                if (File.Exists(runtimePs1))
                {
                    ps.AddScript(". $args[0]").AddArgument(runtimePs1);
                    ps.Invoke();
                    ps.Commands.Clear();
                }
                ps.AddCommand("Import-Module")
                    .AddParameter("Name", Path.Combine(payloadRoot, "CampusInstall.psm1"))
                    .AddParameter("Force", true);
                ps.Invoke();
                if (ps.HadErrors)
                {
                    string errText = ps.Streams.Error.Count > 0 ? ps.Streams.Error[0].ToString() : "无法加载安装模块 CampusInstall.psm1";
                    rs.Dispose();
                    throw new InvalidOperationException(errText);
                }
            }
            return rs;
        }

        private static string GetPropString(PSObject obj, string name)
        {
            if (obj == null) return "";
            PSPropertyInfo p = obj.Properties[name];
            if (p == null || p.Value == null) return "";
            return Convert.ToString(p.Value, CultureInfo.InvariantCulture) ?? "";
        }

        private static bool GetPropBool(PSObject obj, string name)
        {
            if (obj == null) return false;
            PSPropertyInfo p = obj.Properties[name];
            if (p == null || p.Value == null) return false;
            if (p.Value is bool) return (bool)p.Value;
            bool parsed;
            return Boolean.TryParse(Convert.ToString(p.Value, CultureInfo.InvariantCulture), out parsed) && parsed;
        }

        private static int GetPropInt(PSObject obj, string name)
        {
            if (obj == null) return 0;
            PSPropertyInfo p = obj.Properties[name];
            if (p == null || p.Value == null) return 0;
            int parsed;
            return Int32.TryParse(Convert.ToString(p.Value, CultureInfo.InvariantCulture), out parsed) ? parsed : 0;
        }

        private static long GetPropLong(PSObject obj, string name)
        {
            if (obj == null) return 0L;
            PSPropertyInfo p = obj.Properties[name];
            if (p == null || p.Value == null) return 0L;
            long parsed;
            return Int64.TryParse(Convert.ToString(p.Value, CultureInfo.InvariantCulture), out parsed) ? parsed : 0L;
        }

        internal static string QueryAppVersion(string payloadRoot)
        {
            using (Runspace rs = CreateModuleRunspace(payloadRoot))
            using (PowerShell ps = PowerShell.Create())
            {
                ps.Runspace = rs;
                ps.AddCommand("Get-CampusAppVersion");
                var res = ps.Invoke();
                if (res != null && res.Count > 0 && res[0] != null)
                {
                    return Convert.ToString(res[0].BaseObject, CultureInfo.InvariantCulture) ?? "1.0.24";
                }
                return "1.0.24";
            }
        }

        internal static List<DiscoveredInstallInfo> DiscoverInstallations(string payloadRoot, string desktopDir, string startMenuDir)
        {
            var list = new List<DiscoveredInstallInfo>();
            using (Runspace rs = CreateModuleRunspace(payloadRoot))
            using (PowerShell ps = PowerShell.Create())
            {
                ps.Runspace = rs;
                ps.AddCommand("Find-CampusExistingInstallations");
                if (!String.IsNullOrWhiteSpace(desktopDir)) ps.AddParameter("DesktopDirectory", desktopDir);
                if (!String.IsNullOrWhiteSpace(startMenuDir)) ps.AddParameter("StartMenuDirectory", startMenuDir);
                var results = ps.Invoke();
                if (results != null)
                {
                    foreach (PSObject item in results)
                    {
                        if (item == null) continue;
                        if (item.BaseObject is object[])
                        {
                            foreach (object sub in (object[])item.BaseObject)
                            {
                                PSObject subPs = sub as PSObject ?? (sub != null ? new PSObject(sub) : null);
                                if (subPs != null) list.Add(ParseDiscovered(subPs));
                            }
                        }
                        else
                        {
                            list.Add(ParseDiscovered(item));
                        }
                    }
                }
            }
            return list;
        }

        private static DiscoveredInstallInfo ParseDiscovered(PSObject item)
        {
            var info = new DiscoveredInstallInfo();
            info.RootPath = GetPropString(item, "RootPath");
            info.DiscoverySource = GetPropString(item, "DiscoverySource");
            info.IsLegacyCampusAutoLogin = GetPropBool(item, "IsLegacyCampusAutoLogin");
            info.RequiresExplicitConfirmation = GetPropBool(item, "RequiresExplicitConfirmation");
            info.TaskName = GetPropString(item, "TaskName");
            info.RunValueName = GetPropString(item, "RunValueName");
            info.AppVersion = GetPropString(item, "AppVersion");
            info.HasSavedCredential = GetPropBool(item, "HasSavedCredential");
            info.DefaultUserName = GetPropString(item, "DefaultUserName");
            info.AccountCount = GetPropInt(item, "AccountCount");
            info.HasWifiTarget = GetPropBool(item, "HasWifiTarget");
            info.HasConfig = GetPropBool(item, "HasConfig");
            info.HasAuthRecord = GetPropBool(item, "HasAuthRecord");
            info.HasDesktopShortcut = GetPropBool(item, "HasDesktopShortcut");
            info.HasStartMenuShortcut = GetPropBool(item, "HasStartMenuShortcut");
            info.HasLoginTask = GetPropBool(item, "HasLoginTask");
            info.HasRunStartup = GetPropBool(item, "HasRunStartup");
            info.HasUninstallRegistry = GetPropBool(item, "HasUninstallRegistry");
            info.PreferredDesktopShortcut = GetPropBool(item, "PreferredDesktopShortcut");
            info.PreferredStartMenuShortcut = GetPropBool(item, "PreferredStartMenuShortcut");
            info.PreferredLoginTask = GetPropBool(item, "PreferredLoginTask");
            info.PreferredRunStartup = GetPropBool(item, "PreferredRunStartup");
            return info;
        }

        internal static PathEvaluationResult EvaluatePath(
            string payloadRoot,
            string packageRoot,
            string selectedInput,
            string existingOwnedRoot,
            bool isInPlaceUpgrade,
            string migrateFromRoot)
        {
            var eval = new PathEvaluationResult();
            using (Runspace rs = CreateModuleRunspace(payloadRoot))
            using (PowerShell ps = PowerShell.Create())
            {
                ps.Runspace = rs;
                ps.AddCommand("Resolve-CampusInstallTargetPath");
                ps.AddParameter("SelectedPath", selectedInput ?? "");
                if (!String.IsNullOrWhiteSpace(existingOwnedRoot))
                {
                    ps.AddParameter("ExistingOwnedRoot", existingOwnedRoot);
                }
                if (isInPlaceUpgrade)
                {
                    ps.AddParameter("IsInPlaceUpgrade", true);
                }
                var resolvedCol = ps.Invoke();
                string resolvedTarget = (resolvedCol != null && resolvedCol.Count > 0 && resolvedCol[0] != null)
                    ? Convert.ToString(resolvedCol[0].BaseObject, CultureInfo.InvariantCulture)
                    : "";

                ps.Commands.Clear();
                string pathToCheck = !String.IsNullOrWhiteSpace(resolvedTarget) ? resolvedTarget : (selectedInput ?? "");
                ps.AddCommand("Test-CampusInstallPathSafety")
                    .AddParameter("RootPath", pathToCheck)
                    .AddParameter("SourceRoot", payloadRoot)
                    .AddParameter("PackageRoot", packageRoot)
                    .AddParameter("MigrateFromRoot", migrateFromRoot ?? "")
                    .AddParameter("ProbeWriteAccess", true);
                var safetyCol = ps.Invoke();
                if (safetyCol == null || safetyCol.Count == 0 || safetyCol[0] == null)
                {
                    eval.Valid = false;
                    eval.ErrorCode = "INVALID_PARAMETER_OR_CONFLICT";
                    eval.TargetRoot = resolvedTarget ?? "";
                    eval.Reason = "无法校验所选安装目录。";
                    return eval;
                }

                PSObject safety = safetyCol[0];
                eval.Valid = GetPropBool(safety, "Valid");
                eval.ErrorCode = GetPropString(safety, "Code");
                string norm = GetPropString(safety, "NormalizedRoot");
                eval.TargetRoot = !String.IsNullOrWhiteSpace(resolvedTarget) ? resolvedTarget : norm;
                eval.Reason = GetPropString(safety, "Reason");
                eval.AvailableBytes = GetPropLong(safety, "AvailableBytes");
                PSPropertyInfo existProp = safety.Properties["ExistingState"];
                if (existProp != null && existProp.Value != null)
                {
                    PSObject existPs = existProp.Value as PSObject ?? new PSObject(existProp.Value);
                    eval.IsExistingOwned = GetPropBool(existPs, "IsExistingInstall") && GetPropBool(existPs, "Adoptable");
                }
                return eval;
            }
        }

        internal static int MapErrorCodeToExitCode(string code)
        {
            switch (code ?? "")
            {
                case "USER_CANCELLED": return 0;
                case "SOURCE_TREE_DETECTED": return 10;
                case "INCOMPLETE_RELEASE_PACKAGE": return 11;
                case "INVALID_PARAMETER_OR_CONFLICT":
                case "OWNERSHIP_CONFLICT": return 12;
                case "PROCESS_OR_FILE_IN_USE":
                case "INSTALL_CONCURRENT_BUSY": return 13;
                case "ACCESS_DENIED_OR_ELEVATED": return 14;
                case "PREREQUISITE_OR_CREDENTIAL_ERROR": return 15;
                default: return 1;
            }
        }

        internal static InstallExecutionOutcome ExecuteInstall(
            string payloadRoot,
            string packageRoot,
            string targetRoot,
            string migrateFromRoot,
            string migrateFromTaskName,
            string migrateFromRunName,
            string taskName,
            string runValueName,
            bool createDesktop,
            bool createStartMenu,
            bool registerTask,
            bool startWithWindows,
            bool registerUninstallEntry,
            bool syncSystemEntries,
            string desktopDir,
            string startMenuDir,
            WizardProgressBridge progressBridge,
            string uninstallKeyName = null,
            string appVersion = null,
            bool? createStartMenuUninstall = null,
            bool restoreRunningOnFailure = true)
        {
            var outcome = new InstallExecutionOutcome();
            using (Runspace rs = CreateModuleRunspace(payloadRoot))
            {
                rs.SessionStateProxy.SetVariable("CampusWizardBridge", progressBridge);
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    string script = @"
param($Params)
$cb = {
    param([int]$Pct, [string]$Msg, [bool]$CanCancel)
    if ($null -ne $CampusWizardBridge) {
        return $CampusWizardBridge.Report($Pct, $Msg, $CanCancel)
    }
    return $true
}
$Params['ProgressCallback'] = $cb
Install-CampusAutoLogin @Params
";
                    var table = new Hashtable(StringComparer.OrdinalIgnoreCase);
                    table["SourceRoot"] = payloadRoot;
                    table["RootPath"] = targetRoot;
                    table["PackageRoot"] = packageRoot;
                    table["TaskName"] = taskName;
                    table["RunValueName"] = runValueName;
                    if (!String.IsNullOrWhiteSpace(uninstallKeyName)) table["UninstallKeyName"] = uninstallKeyName;
                    if (!String.IsNullOrWhiteSpace(appVersion)) table["AppVersion"] = appVersion;
                    table["RestoreRunningOnFailure"] = restoreRunningOnFailure;
                    if (!String.IsNullOrWhiteSpace(migrateFromRoot))
                    {
                        table["MigrateFrom"] = migrateFromRoot;
                        if (!String.IsNullOrWhiteSpace(migrateFromTaskName)) table["MigrateFromTaskName"] = migrateFromTaskName;
                        if (!String.IsNullOrWhiteSpace(migrateFromRunName)) table["MigrateFromRunValueName"] = migrateFromRunName;
                    }
                    if (createDesktop) table["CreateDesktopShortcut"] = true;
                    if (createStartMenu)
                    {
                        table["CreateStartMenuShortcut"] = true;
                    }
                    if (createStartMenuUninstall.HasValue)
                    {
                        table["CreateStartMenuUninstallShortcut"] = createStartMenuUninstall.Value;
                    }
                    else if (createStartMenu)
                    {
                        table["CreateStartMenuUninstallShortcut"] = true;
                    }
                    if (registerTask) table["RegisterTask"] = true;
                    if (startWithWindows) table["StartWithWindows"] = true;
                    if (registerUninstallEntry) table["RegisterUninstallEntry"] = true;
                    if (syncSystemEntries) table["SyncSystemEntries"] = true;
                    if (!String.IsNullOrWhiteSpace(desktopDir)) table["DesktopDirectory"] = desktopDir;
                    if (!String.IsNullOrWhiteSpace(startMenuDir)) table["StartMenuDirectory"] = startMenuDir;

                    try
                    {
                        ps.AddScript(script).AddArgument(table);
                        var resCol = ps.Invoke();
                        if (ps.HadErrors && ps.Streams.Error.Count > 0)
                        {
                            ErrorRecord errRec = ps.Streams.Error[0];
                            PopulateOutcomeError(rs, outcome, errRec.Exception);
                            return outcome;
                        }
                        PSObject res = (resCol != null && resCol.Count > 0) ? resCol[0] : null;
                        outcome.Succeeded = true;
                        outcome.ExitCode = 0;
                        outcome.RootPath = GetPropString(res, "RootPath");
                        outcome.MigratedFrom = GetPropString(res, "MigratedFrom");
                        outcome.IsMigration = GetPropBool(res, "IsMigration");
                        outcome.OldRootCleanupStatus = GetPropString(res, "OldRootCleanupStatus");
                        outcome.AppVersion = GetPropString(res, "AppVersion");
                        outcome.DesktopShortcutStatus = GetPropString(res, "DesktopShortcutStatus");
                        outcome.DesktopShortcutPath = GetPropString(res, "DesktopShortcutPath");
                        outcome.StartMenuShortcutStatus = GetPropString(res, "StartMenuShortcutStatus");
                        outcome.StartMenuShortcutPath = GetPropString(res, "StartMenuShortcutPath");
                        outcome.StartMenuUninstallShortcutStatus = GetPropString(res, "StartMenuUninstallShortcutStatus");
                        outcome.StartMenuUninstallShortcutPath = GetPropString(res, "StartMenuUninstallShortcutPath");
                        outcome.UninstallRegistryStatus = GetPropString(res, "UninstallRegistryStatus");
                        outcome.RegisteredTask = registerTask;
                        outcome.StartedWithWindows = startWithWindows;
                        outcome.HadTrayRunning = GetPropBool(res, "HadTrayRunning");
                        outcome.HadWorkerRunning = GetPropBool(res, "HadWorkerRunning");

                        PSPropertyInfo noticesProp = res != null ? res.Properties["PreservedNotices"] : null;
                        if (noticesProp != null && noticesProp.Value is IEnumerable && !(noticesProp.Value is string))
                        {
                            var nList = new List<string>();
                            foreach (object n in (IEnumerable)noticesProp.Value)
                            {
                                if (n != null) nList.Add(Convert.ToString(n, CultureInfo.InvariantCulture));
                            }
                            outcome.PreservedNotices = nList.ToArray();
                        }
                        return outcome;
                    }
                    catch (Exception ex)
                    {
                        Exception actual = ex;
                        if (ex is RuntimeException && ex.InnerException != null)
                        {
                            actual = ex;
                        }
                        PopulateOutcomeError(rs, outcome, actual);
                        return outcome;
                    }
                }
            }
        }

        internal static UpgradeTargetPlanInfo QueryUpgradeTargetPlan(
            string payloadRoot,
            string targetRoot,
            string taskName,
            string runValueName,
            string uninstallKeyName,
            string desktopDir,
            string startMenuDir)
        {
            var plan = new UpgradeTargetPlanInfo();
            using (Runspace rs = CreateModuleRunspace(payloadRoot))
            using (PowerShell ps = PowerShell.Create())
            {
                ps.Runspace = rs;
                ps.AddCommand("Get-CampusUpgradeTargetPlan")
                    .AddParameter("RootPath", targetRoot ?? "");
                if (!String.IsNullOrWhiteSpace(taskName)) ps.AddParameter("TaskName", taskName);
                if (!String.IsNullOrWhiteSpace(runValueName)) ps.AddParameter("RunValueName", runValueName);
                if (!String.IsNullOrWhiteSpace(uninstallKeyName)) ps.AddParameter("UninstallKeyName", uninstallKeyName);
                if (!String.IsNullOrWhiteSpace(desktopDir)) ps.AddParameter("DesktopDirectory", desktopDir);
                if (!String.IsNullOrWhiteSpace(startMenuDir)) ps.AddParameter("StartMenuDirectory", startMenuDir);

                var col = ps.Invoke();
                if (ps.HadErrors || col == null || col.Count == 0 || col[0] == null)
                {
                    plan.CanUpgrade = false;
                    plan.Code = "INVALID_PARAMETER_OR_CONFLICT";
                    plan.Reason = ps.Streams.Error.Count > 0 ? ps.Streams.Error[0].ToString() : "无法核验待升级目标目录。";
                    return plan;
                }
                PSObject obj = col[0];
                plan.CanUpgrade = GetPropBool(obj, "CanUpgrade");
                plan.Code = GetPropString(obj, "Code");
                plan.Reason = GetPropString(obj, "Reason");
                plan.NormalizedRoot = GetPropString(obj, "NormalizedRoot");
                plan.TaskName = GetPropString(obj, "TaskName");
                plan.RunValueName = GetPropString(obj, "RunValueName");
                plan.UninstallKeyName = GetPropString(obj, "UninstallKeyName");
                plan.ManifestVersion = GetPropString(obj, "ManifestVersion");
                plan.BinaryVersion = GetPropString(obj, "BinaryVersion");
                plan.AppVersion = GetPropString(obj, "AppVersion");
                plan.HasDesktopShortcut = GetPropBool(obj, "HasDesktopShortcut");
                plan.HasStartMenuShortcut = GetPropBool(obj, "HasStartMenuShortcut");
                plan.HasStartMenuUninstallShortcut = GetPropBool(obj, "HasStartMenuUninstallShortcut");
                plan.HasLoginTask = GetPropBool(obj, "HasLoginTask");
                plan.HasRunStartup = GetPropBool(obj, "HasRunStartup");
                plan.HasUninstallRegistry = GetPropBool(obj, "HasUninstallRegistry");
                return plan;
            }
        }

        private static void PopulateOutcomeError(Runspace rs, InstallExecutionOutcome outcome, Exception ex)
        {
            string code = "";
            Exception walk = ex;
            while (walk != null)
            {
                if (walk.Data != null && walk.Data.Contains("CampusErrorCode") && walk.Data["CampusErrorCode"] != null)
                {
                    code = Convert.ToString(walk.Data["CampusErrorCode"], CultureInfo.InvariantCulture);
                    if (!String.IsNullOrWhiteSpace(code)) break;
                }
                if (walk is RuntimeException)
                {
                    var rt = (RuntimeException)walk;
                    if (rt.ErrorRecord != null && rt.ErrorRecord.Exception != null && rt.ErrorRecord.Exception != walk)
                    {
                        walk = rt.ErrorRecord.Exception;
                        continue;
                    }
                }
                walk = walk.InnerException;
            }
            if (String.IsNullOrWhiteSpace(code)) code = "INSTALL_FAILED";

            string msg = ex != null ? ex.Message : "发生未知安装错误。";
            if (ex is RuntimeException)
            {
                var rtEx = (RuntimeException)ex;
                if (rtEx.ErrorRecord != null && rtEx.ErrorRecord.Exception != null)
                {
                    msg = rtEx.ErrorRecord.Exception.Message;
                }
            }

            outcome.Succeeded = false;
            outcome.Cancelled = String.Equals(code, "USER_CANCELLED", StringComparison.OrdinalIgnoreCase);
            outcome.ErrorCode = code;
            outcome.ExitCode = MapErrorCodeToExitCode(code);
            outcome.ErrorMessage = msg;
        }

        internal static UninstallInspectionInfo InspectUninstall(
            string moduleRoot,
            string targetRoot,
            string taskName,
            string runValueName,
            string uninstallKeyName,
            string desktopDir,
            string startMenuDir)
        {
            var info = new UninstallInspectionInfo();
            using (Runspace rs = CreateModuleRunspace(moduleRoot))
            using (PowerShell ps = PowerShell.Create())
            {
                ps.Runspace = rs;
                ps.AddCommand("Get-CampusUninstallInspection")
                    .AddParameter("RootPath", targetRoot ?? "");
                if (!String.IsNullOrWhiteSpace(taskName)) ps.AddParameter("TaskName", taskName);
                if (!String.IsNullOrWhiteSpace(runValueName)) ps.AddParameter("RunValueName", runValueName);
                if (!String.IsNullOrWhiteSpace(uninstallKeyName)) ps.AddParameter("UninstallKeyName", uninstallKeyName);
                if (!String.IsNullOrWhiteSpace(desktopDir)) ps.AddParameter("DesktopDirectory", desktopDir);
                if (!String.IsNullOrWhiteSpace(startMenuDir)) ps.AddParameter("StartMenuDirectory", startMenuDir);

                var col = ps.Invoke();
                if (ps.HadErrors || col == null || col.Count == 0 || col[0] == null)
                {
                    info.CanUninstall = false;
                    info.BlockCode = "INVALID_PARAMETER_OR_CONFLICT";
                    info.BlockReason = ps.Streams.Error.Count > 0 ? ps.Streams.Error[0].ToString() : "无法检验所选卸载目录。";
                    return info;
                }
                PSObject obj = col[0];
                info.CanUninstall = GetPropBool(obj, "CanUninstall");
                info.BlockCode = GetPropString(obj, "BlockCode");
                info.BlockReason = GetPropString(obj, "BlockReason");
                info.NormalizedRoot = GetPropString(obj, "NormalizedRoot");
                info.DirectoryExists = GetPropBool(obj, "DirectoryExists");
                info.RootConfirmed = GetPropBool(obj, "RootConfirmed");
                info.OwnershipBasis = GetPropString(obj, "OwnershipBasis");
                info.ManifestStatus = GetPropString(obj, "ManifestStatus");
                info.AppVersion = GetPropString(obj, "AppVersion");
                info.HasSavedCredential = GetPropBool(obj, "HasSavedCredential");
                info.AccountCount = GetPropInt(obj, "AccountCount");
                info.DefaultUserName = GetPropString(obj, "DefaultUserName");
                info.HasWifiTarget = GetPropBool(obj, "HasWifiTarget");
                info.HasConfig = GetPropBool(obj, "HasConfig");
                info.LogFileCount = GetPropInt(obj, "LogFileCount");
                info.BackupDirectoryCount = GetPropInt(obj, "BackupDirectoryCount");
                info.HasCache = GetPropBool(obj, "HasCache");
                info.RunningProcessCount = GetPropInt(obj, "RunningProcessCount");
                info.TaskName = GetPropString(obj, "TaskName");
                info.RunValueName = GetPropString(obj, "RunValueName");
                info.TaskOwned = GetPropBool(obj, "TaskOwned");
                info.TaskForeign = GetPropBool(obj, "TaskForeign");
                info.RunOwned = GetPropBool(obj, "RunOwned");
                info.RunForeign = GetPropBool(obj, "RunForeign");
                info.UninstallRegOwned = GetPropBool(obj, "UninstallRegOwned");
                info.UninstallRegForeign = GetPropBool(obj, "UninstallRegForeign");
                info.DesktopShortcutOwned = GetPropBool(obj, "DesktopShortcutOwned");
                info.DesktopShortcutForeign = GetPropBool(obj, "DesktopShortcutForeign");
                info.StartMenuShortcutOwned = GetPropBool(obj, "StartMenuShortcutOwned");
                info.StartMenuShortcutForeign = GetPropBool(obj, "StartMenuShortcutForeign");
                info.StartMenuUninstallOwned = GetPropBool(obj, "StartMenuUninstallOwned");
                info.StartMenuUninstallForeign = GetPropBool(obj, "StartMenuUninstallForeign");
                return info;
            }
        }

        internal static UninstallExecutionOutcome ExecuteUninstall(
            string moduleRoot,
            string targetRoot,
            string taskName,
            string runValueName,
            string uninstallKeyName,
            bool completeRemoval,
            bool keepAccountAndSettings,
            bool keepLogs,
            bool noShortcuts,
            bool removeUninstallEntry,
            bool noUninstallEntry,
            string desktopDir,
            string startMenuDir,
            bool skipSelfSetupExe,
            WizardProgressBridge progressBridge)
        {
            var outcome = new UninstallExecutionOutcome();
            using (Runspace rs = CreateModuleRunspace(moduleRoot))
            {
                rs.SessionStateProxy.SetVariable("CampusWizardBridge", progressBridge);
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    string script = @"
param($Params)
$cb = {
    param([int]$Pct, [string]$Msg, [bool]$CanCancel)
    if ($null -ne $CampusWizardBridge) {
        return $CampusWizardBridge.Report($Pct, $Msg, $CanCancel)
    }
    return $true
}
$Params['ProgressCallback'] = $cb
Uninstall-CampusAutoLogin @Params
";
                    var table = new Hashtable(StringComparer.OrdinalIgnoreCase);
                    table["RootPath"] = targetRoot;
                    table["TaskName"] = taskName;
                    table["RunValueName"] = runValueName;
                    table["UninstallKeyName"] = String.IsNullOrWhiteSpace(uninstallKeyName) ? "AHUCampusHelper" : uninstallKeyName;
                    table["RegisterTask"] = true;
                    table["PreserveUnownedSystemEntries"] = true;
                    table["PassThru"] = true;

                    if (completeRemoval)
                    {
                        table["Complete"] = true;
                    }
                    else
                    {
                        if (keepAccountAndSettings) table["KeepAccountAndSettings"] = true;
                        if (keepLogs) table["KeepLogs"] = true;
                        else table["RemoveLogs"] = true;
                    }
                    if (noShortcuts) table["NoShortcuts"] = true;
                    if (noUninstallEntry) table["NoUninstallEntry"] = true;
                    else if (removeUninstallEntry) table["RemoveUninstallEntry"] = true;
                    if (!String.IsNullOrWhiteSpace(desktopDir)) table["DesktopDirectory"] = desktopDir;
                    if (!String.IsNullOrWhiteSpace(startMenuDir)) table["StartMenuDirectory"] = startMenuDir;
                    if (IsMatchingCmdWrapperTarget(targetRoot)) table["SkipUninstallCmd"] = true;
                    if (skipSelfSetupExe) table["SkipCampusSetupExe"] = true;

                    try
                    {
                        ps.AddScript(script).AddArgument(table);
                        var resCol = ps.Invoke();
                        if (ps.HadErrors && ps.Streams.Error.Count > 0)
                        {
                            PopulateUninstallOutcomeError(outcome, ps.Streams.Error[0].Exception);
                            return outcome;
                        }
                        PSObject res = (resCol != null && resCol.Count > 0) ? resCol[0] : null;
                        outcome.Succeeded = true;
                        outcome.ExitCode = 0;
                        outcome.RootPath = GetPropString(res, "RootPath");
                        outcome.AlreadyRemoved = GetPropBool(res, "AlreadyRemoved");
                        outcome.OwnershipBasis = GetPropString(res, "OwnershipBasis");
                        outcome.ManifestStatus = GetPropString(res, "ManifestStatus");
                        outcome.KeptAccountAndSettings = GetPropBool(res, "KeptAccountAndSettings");
                        outcome.KeptLogs = GetPropBool(res, "KeptLogs");
                        outcome.DeletedFileCount = GetPropInt(res, "DeletedFileCount");
                        outcome.CleanedBackupCount = GetPropInt(res, "CleanedBackupCount");
                        outcome.CleanedCache = GetPropBool(res, "CleanedCache");
                        outcome.RemovedEmptyRootDirectory = GetPropBool(res, "RemovedEmptyRootDirectory");
                        outcome.TaskStatus = GetPropString(res, "TaskStatus");
                        outcome.RunStatus = GetPropString(res, "RunStatus");
                        outcome.UninstallRegistryStatus = GetPropString(res, "UninstallRegistryStatus");
                        outcome.DesktopShortcutStatus = GetPropString(res, "DesktopShortcutStatus");
                        outcome.StartMenuShortcutStatus = GetPropString(res, "StartMenuShortcutStatus");
                        outcome.StartMenuUninstallShortcutStatus = GetPropString(res, "StartMenuUninstallShortcutStatus");

                        PSPropertyInfo pProp = res != null ? res.Properties["PreservedEntries"] : null;
                        if (pProp != null && pProp.Value is IEnumerable && !(pProp.Value is string))
                        {
                            var pList = new List<string>();
                            foreach (object n in (IEnumerable)pProp.Value)
                            {
                                if (n != null) pList.Add(Convert.ToString(n, CultureInfo.InvariantCulture));
                            }
                            outcome.PreservedEntries = pList.ToArray();
                        }

                        PSPropertyInfo rProp = res != null ? res.Properties["ResidualItems"] : null;
                        if (rProp != null && rProp.Value is IEnumerable && !(rProp.Value is string))
                        {
                            var rList = new List<UninstallResidualItemInfo>();
                            foreach (object rObj in (IEnumerable)rProp.Value)
                            {
                                if (rObj == null) continue;
                                PSObject rPs = rObj as PSObject ?? new PSObject(rObj);
                                var ri = new UninstallResidualItemInfo();
                                ri.Path = GetPropString(rPs, "Path");
                                ri.Name = GetPropString(rPs, "Name");
                                ri.Category = GetPropString(rPs, "Category");
                                ri.Reason = GetPropString(rPs, "Reason");
                                rList.Add(ri);
                            }
                            outcome.ResidualItems = rList.ToArray();
                        }
                        return outcome;
                    }
                    catch (Exception ex)
                    {
                        PopulateUninstallOutcomeError(outcome, ex);
                        return outcome;
                    }
                }
            }
        }

        internal static bool IsMatchingCmdWrapperTarget(string targetRoot)
        {
            if (!String.Equals(Environment.GetEnvironmentVariable("CAMPUS_UNINSTALL_FROM_CMD"), "1", StringComparison.Ordinal))
                return false;
            string cmdRoot = Environment.GetEnvironmentVariable("CAMPUS_UNINSTALL_CMD_ROOT");
            if (String.IsNullOrWhiteSpace(cmdRoot) || String.IsNullOrWhiteSpace(targetRoot))
                return false;
            try
            {
                string normCmd = Path.GetFullPath(cmdRoot).TrimEnd('\\', '/');
                string normTarget = Path.GetFullPath(targetRoot).TrimEnd('\\', '/');
                return String.Equals(normCmd, normTarget, StringComparison.OrdinalIgnoreCase);
            }
            catch
            {
                return false;
            }
        }

        private static void PopulateUninstallOutcomeError(UninstallExecutionOutcome outcome, Exception ex)
        {
            string code = "";
            Exception walk = ex;
            while (walk != null)
            {
                if (walk.Data != null && walk.Data.Contains("CampusErrorCode") && walk.Data["CampusErrorCode"] != null)
                {
                    code = Convert.ToString(walk.Data["CampusErrorCode"], CultureInfo.InvariantCulture);
                    if (!String.IsNullOrWhiteSpace(code)) break;
                }
                if (walk is RuntimeException)
                {
                    var rt = (RuntimeException)walk;
                    if (rt.ErrorRecord != null && rt.ErrorRecord.Exception != null && rt.ErrorRecord.Exception != walk)
                    {
                        walk = rt.ErrorRecord.Exception;
                        continue;
                    }
                }
                walk = walk.InnerException;
            }
            if (String.IsNullOrWhiteSpace(code)) code = "UNINSTALL_FAILED";

            string msg = ex != null ? ex.Message : "发生未知卸载错误。";
            if (ex is RuntimeException)
            {
                var rtEx = (RuntimeException)ex;
                if (rtEx.ErrorRecord != null && rtEx.ErrorRecord.Exception != null)
                {
                    msg = rtEx.ErrorRecord.Exception.Message;
                }
            }

            outcome.Succeeded = false;
            outcome.Cancelled = String.Equals(code, "USER_CANCELLED", StringComparison.OrdinalIgnoreCase);
            outcome.ErrorCode = code;
            outcome.ExitCode = MapErrorCodeToExitCode(code);
            outcome.ErrorMessage = msg;
        }
    }

    internal sealed class SetupWizardWindow : Window
    {
        private readonly SetupOptionsContext options;
        private readonly PackagePrecheckResult precheck;
        private string appVersion;
        private List<DiscoveredInstallInfo> discoveredInstalls;
        private DiscoveredInstallInfo primaryModernInstall;
        private DiscoveredInstallInfo legacyInstall;

        private TextBlock HeaderSubtitleText;
        private TextBlock VersionBadgeText;
        private Border[] StepDots;
        private TextBlock[] StepNums;
        private TextBlock[] StepTexts;

        private Grid ConfigPage;
        private Grid ProgressPage;
        private Grid ErrorPage;
        private Grid FinishPage;

        internal Border ExistingInstallCard;
        internal TextBlock ExistingSummaryText;
        internal RadioButton ModeInPlaceRadio;
        internal RadioButton ModeMigrateRadio;
        internal RadioButton ModeFreshRadio;
        internal RadioButton ModeLegacyRadio;
        internal StackPanel LegacySubPanel;
        internal RadioButton LegacyInPlaceSubRadio;
        internal RadioButton LegacyMigrateSubRadio;
        internal CheckBox LegacyConfirmCheckBox;

        internal Border MigrationPreviewBanner;
        internal TextBlock MigrationFromToText;

        internal TextBox ParentPathTextBox;
        internal Button BrowseButton;
        internal TextBlock PreviewPathText;
        internal Border PathStatusBanner;
        internal TextBlock PathStatusText;

        internal CheckBox DesktopShortcutCheckBox;
        internal CheckBox StartMenuShortcutCheckBox;
        internal CheckBox RegisterTaskCheckBox;
        internal CheckBox StartWithWindowsCheckBox;
        internal CheckBox LaunchAfterFinishCheckBox;

        internal Button OpenUninstallWizardButton;
        internal Button ConfigCancelButton;
        internal Button StartInstallButton;

        internal TextBlock ProgressTitleText;
        internal ProgressBar InstallProgressBar;
        internal TextBlock ProgressPercentText;
        internal TextBlock ProgressStageText;
        internal TextBox ProgressLogBox;
        internal Button ProgressCancelButton;

        internal Border ErrorBannerCard;
        internal TextBlock ErrorHeadlineText;
        internal TextBlock ErrorCodeBadgeText;
        internal TextBox ErrorDetailBox;
        internal Button OpenReleaseUrlButton;
        internal Button BackToConfigButton;
        internal Button ErrorCloseButton;

        internal TextBlock FinishHeadlineText;
        internal TextBox FinishSummaryBox;
        internal Border FinishNoticesBanner;
        internal TextBlock FinishNoticesText;
        internal CheckBox FinishLaunchCheckBox;
        internal Button OpenFolderButton;
        internal Button FinishCloseButton;

        private PathEvaluationResult currentPathEval;
        private WizardProgressBridge activeProgressBridge;
        private bool isInstalling;
        private bool canCancelCurrentStep;
        private bool suppressControlEvents;
        internal string CurrentPageName;
        internal int FinalExitCode;
        internal InstallExecutionOutcome LastOutcome;
        internal UninstallExecutionOutcome LastUninstallOutcome;

        internal SetupWizardWindow(SetupOptionsContext ctx, PackagePrecheckResult pkgCheck)
        {
            options = ctx;
            precheck = pkgCheck;
            appVersion = "1.0.24";
            discoveredInstalls = new List<DiscoveredInstallInfo>();
            CurrentPageName = "Config";
            FinalExitCode = 0;

            Title = "AHU 校园网助手 安装与升级向导";
            Width = 680;
            Height = 660;
            MinWidth = 600;
            MinHeight = 540;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            SetupTheme.RegisterWindow(this);

            TryApplyWindowIcon();
            BuildVisualTree();

            Closing += OnWindowClosing;

            if (!precheck.IsValid)
            {
                FinalExitCode = precheck.ExitCode;
                ShowPackagePrecheckError();
            }
            else
            {
                InitializeFromEnvironment();
            }
        }

        private void TryApplyWindowIcon()
        {
            try
            {
                string exePath = Assembly.GetExecutingAssembly().Location;
                if (!String.IsNullOrEmpty(exePath) && File.Exists(exePath))
                {
                    using (System.Drawing.Icon ico = System.Drawing.Icon.ExtractAssociatedIcon(exePath))
                    {
                        if (ico != null)
                        {
                            ImageSource img = Imaging.CreateBitmapSourceFromHIcon(
                                ico.Handle,
                                Int32Rect.Empty,
                                BitmapSizeOptions.FromEmptyOptions());
                            if (img.CanFreeze) img.Freeze();
                            Icon = img;
                        }
                    }
                }
            }
            catch { }
        }

        private void BuildVisualTree()
        {
            var rootGrid = new Grid();
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var headerBorder = SetupTheme.CreateBrandHeaderBanner(
                Icon,
                "AHU 校园网助手 安装与升级向导",
                "当前用户免管理员权限安装 · 支持自选路径、安全升级与无损迁移",
                "v" + appVersion,
                false,
                false,
                out HeaderSubtitleText,
                out VersionBadgeText);
            Grid.SetRow(headerBorder, 0);
            rootGrid.Children.Add(headerBorder);

            var stepBar = SetupTheme.CreateStepBar(
                new[] { "方式与目录", "执行安装", "完成启动" },
                false,
                out StepDots,
                out StepNums,
                out StepTexts);
            Grid.SetRow(stepBar, 1);
            rootGrid.Children.Add(stepBar);

            var pageHost = new Grid();
            ConfigPage = BuildConfigPage();
            ProgressPage = BuildProgressPage();
            ErrorPage = BuildErrorPage();
            FinishPage = BuildFinishPage();

            pageHost.Children.Add(ConfigPage);
            pageHost.Children.Add(ProgressPage);
            pageHost.Children.Add(ErrorPage);
            pageHost.Children.Add(FinishPage);
            Grid.SetRow(pageHost, 2);
            rootGrid.Children.Add(pageHost);

            Content = rootGrid;
            SetupTheme.BindDynamicTree(rootGrid);
            SwitchToPage("Config");
        }

        private Grid BuildConfigPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Padding = new Thickness(22, 16, 22, 12)
            };
            var stack = new StackPanel();

            // 1. Existing installation card
            var existStack = new StackPanel();
            existStack.Children.Add(new TextBlock
            {
                Text = "检测到现有安装与操作方式",
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 6)
            });
            ExistingSummaryText = new TextBlock
            {
                Text = "",
                FontSize = 12.5,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 10)
            };
            existStack.Children.Add(ExistingSummaryText);

            ModeInPlaceRadio = new RadioButton
            {
                GroupName = "InstallMode",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "原地升级现有安装（推荐，保留原安装位置、已存账号与当前选项）",
                Margin = new Thickness(0, 3, 0, 6),
                FontWeight = FontWeights.SemiBold
            };
            ModeMigrateRadio = new RadioButton
            {
                GroupName = "InstallMode",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "迁移现有安装到新位置（保留多账号、Wi-Fi 目标、配置与日志，验证后切换入口）",
                Margin = new Thickness(0, 3, 0, 6)
            };
            ModeFreshRadio = new RadioButton
            {
                GroupName = "InstallMode",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "全新安装到下方所选位置",
                Margin = new Thickness(0, 3, 0, 6)
            };
            ModeLegacyRadio = new RadioButton
            {
                GroupName = "InstallMode",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "升级或迁移更早旧版 CampusAutoLogin（需明确确认后才操作旧版）",
                Margin = new Thickness(0, 3, 0, 4)
            };

            LegacySubPanel = new StackPanel { Margin = new Thickness(18, 6, 0, 6), Visibility = Visibility.Collapsed };
            LegacyInPlaceSubRadio = new RadioButton
            {
                GroupName = "LegacySubMode",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "原地升级旧版 %LOCALAPPDATA%\\CampusAutoLogin 目录",
                IsChecked = true,
                Margin = new Thickness(0, 2, 0, 5)
            };
            LegacyMigrateSubRadio = new RadioButton
            {
                GroupName = "LegacySubMode",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "将旧版 CampusAutoLogin 迁移到下方新专属目录（自动切换旧任务与自启项）",
                Margin = new Thickness(0, 2, 0, 6)
            };
            LegacyConfirmCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "我已确认要升级或迁移旧版 CampusAutoLogin 的账号、配置与计划任务",
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 4, 0, 2)
            };
            LegacyConfirmCheckBox.SetResourceReference(Control.ForegroundProperty, "Brush.WarnText");
            LegacySubPanel.Children.Add(LegacyInPlaceSubRadio);
            LegacySubPanel.Children.Add(LegacyMigrateSubRadio);
            LegacySubPanel.Children.Add(LegacyConfirmCheckBox);

            existStack.Children.Add(ModeInPlaceRadio);
            existStack.Children.Add(ModeMigrateRadio);
            existStack.Children.Add(ModeFreshRadio);
            existStack.Children.Add(ModeLegacyRadio);
            existStack.Children.Add(LegacySubPanel);

            ExistingInstallCard = SetupTheme.CreateCard(existStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12));
            stack.Children.Add(ExistingInstallCard);

            // 2. Location & Actual Target Preview card
            var pathStack = new StackPanel();
            pathStack.Children.Add(new TextBlock
            {
                Text = "安装位置与实际路径预览",
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 4)
            });
            pathStack.Children.Add(new TextBlock
            {
                Text = "可选择 D 盘等任意本地可写父目录（支持中文与空格），向导会自动创建专属子目录 AHU-Campus-Helper-Windows，不会修改父目录权限或覆盖无关文件。",
                FontSize = 12,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 10)
            });

            var inputGrid = new Grid();
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            ParentPathTextBox = new TextBox
            {
                Height = 34,
                VerticalContentAlignment = VerticalAlignment.Center,
                Padding = new Thickness(10, 4, 10, 4),
                FontFamily = SetupTheme.MonoFont,
                FontSize = 12.5
            };
            SetupTheme.StyleInputBox(ParentPathTextBox);
            Grid.SetColumn(ParentPathTextBox, 0);
            inputGrid.Children.Add(ParentPathTextBox);

            BrowseButton = SetupTheme.CreateButton("浏览...", false, 84);
            BrowseButton.Height = 32;
            BrowseButton.Margin = new Thickness(8, 0, 0, 0);
            BrowseButton.Click += OnBrowseClicked;
            Grid.SetColumn(BrowseButton, 1);
            inputGrid.Children.Add(BrowseButton);
            pathStack.Children.Add(inputGrid);

            var previewBox = new Border
            {
                Background = SetupTheme.SubtleBg,
                BorderBrush = SetupTheme.DividerBrush,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 10, 0, 0)
            };
            var previewInner = new StackPanel();
            previewInner.Children.Add(new TextBlock
            {
                Text = "实际安装目录预览（程序、配置、DPAPI 凭据、缓存与备份同根存放）：",
                FontSize = 11.5,
                Foreground = SetupTheme.TextMuted
            });
            PreviewPathText = new TextBlock
            {
                Text = "",
                FontFamily = SetupTheme.MonoFont,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 3, 0, 0)
            };
            previewInner.Children.Add(PreviewPathText);
            previewBox.Child = previewInner;
            pathStack.Children.Add(previewBox);

            MigrationFromToText = new TextBlock
            {
                Text = "",
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap
            };
            SolidColorBrush migAcc, migBg, migBorder, migText;
            SetupTheme.GetToneBrushes(WizardTone.Info, out migAcc, out migBg, out migBorder, out migText);
            MigrationFromToText.Foreground = migText;
            MigrationPreviewBanner = new Border
            {
                Background = migBg,
                BorderBrush = migBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 8, 0, 0),
                Visibility = Visibility.Collapsed,
                Child = MigrationFromToText
            };
            pathStack.Children.Add(MigrationPreviewBanner);

            PathStatusText = new TextBlock
            {
                Text = "",
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap
            };
            PathStatusBanner = new Border
            {
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 8, 0, 0),
                Child = PathStatusText
            };
            pathStack.Children.Add(PathStatusBanner);

            stack.Children.Add(SetupTheme.CreateCard(pathStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // 3. Options card
            var optStack = new StackPanel();
            optStack.Children.Add(new TextBlock
            {
                Text = "快捷方式与启动选项",
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 8)
            });

            DesktopShortcutCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "创建桌面快捷方式（默认勾选，使用高清校标图标直接打开主窗口）",
                IsChecked = true,
                Margin = new Thickness(0, 4, 0, 8)
            };
            StartMenuShortcutCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "创建开始菜单入口（含“AHU 校园网助手”与“卸载 AHU 校园网助手”）",
                IsChecked = true,
                Margin = new Thickness(0, 4, 0, 8)
            };
            RegisterTaskCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "注册系统登录时运行一次校园网认证的计划任务",
                IsChecked = true,
                Margin = new Thickness(0, 4, 0, 8)
            };
            StartWithWindowsCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "登录 Windows 时自动启动托盘界面（静默驻留任务栏托盘，不弹窗）",
                IsChecked = false,
                Margin = new Thickness(0, 4, 0, 8)
            };
            LaunchAfterFinishCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "安装完成后立即启动并打开校园网助手主窗口",
                IsChecked = !options.ForceNoLaunch,
                Margin = new Thickness(0, 4, 0, 2)
            };

            optStack.Children.Add(DesktopShortcutCheckBox);
            optStack.Children.Add(StartMenuShortcutCheckBox);
            optStack.Children.Add(RegisterTaskCheckBox);
            optStack.Children.Add(StartWithWindowsCheckBox);
            optStack.Children.Add(LaunchAfterFinishCheckBox);

            stack.Children.Add(SetupTheme.CreateCard(optStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 4)));

            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            // Footer
            var footer = CreateFooterBar();
            var footerGrid = new Grid();
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            OpenUninstallWizardButton = SetupTheme.CreateButton("卸载已安装版本", false, 128);
            OpenUninstallWizardButton.HorizontalAlignment = HorizontalAlignment.Left;
            OpenUninstallWizardButton.ToolTip = "打开安全卸载向导，可彻底清理或保留当前账号与设置";
            OpenUninstallWizardButton.Visibility = Visibility.Collapsed;
            OpenUninstallWizardButton.Click += (s, e) => OpenUninstallWizard(null);
            Grid.SetColumn(OpenUninstallWizardButton, 0);
            footerGrid.Children.Add(OpenUninstallWizardButton);

            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            ConfigCancelButton = SetupTheme.CreateButton("取消", false, 92);
            ConfigCancelButton.Margin = new Thickness(0, 0, 10, 0);
            ConfigCancelButton.Click += (s, e) =>
            {
                FinalExitCode = 0;
                Close();
            };
            StartInstallButton = SetupTheme.CreateButton("开始安装", true, 128);
            StartInstallButton.Click += OnStartInstallClicked;
            footerPanel.Children.Add(ConfigCancelButton);
            footerPanel.Children.Add(StartInstallButton);
            Grid.SetColumn(footerPanel, 1);
            footerGrid.Children.Add(footerPanel);

            footer.Child = footerGrid;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);

            // Wire change events
            ModeInPlaceRadio.Checked += OnModeChanged;
            ModeMigrateRadio.Checked += OnModeChanged;
            ModeFreshRadio.Checked += OnModeChanged;
            ModeLegacyRadio.Checked += OnModeChanged;
            LegacyInPlaceSubRadio.Checked += OnModeChanged;
            LegacyMigrateSubRadio.Checked += OnModeChanged;
            LegacyConfirmCheckBox.Checked += OnModeChanged;
            LegacyConfirmCheckBox.Unchecked += OnModeChanged;
            ParentPathTextBox.TextChanged += (s, e) =>
            {
                if (!suppressControlEvents) RefreshPathEvaluation();
            };

            return page;
        }

        private Grid BuildProgressPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel { Margin = new Thickness(22, 20, 22, 16) };
            var cardInner = new StackPanel();

            ProgressTitleText = new TextBlock
            {
                Text = "正在安装 AHU 校园网助手...",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 12)
            };
            cardInner.Children.Add(ProgressTitleText);

            var barGrid = new Grid { Margin = new Thickness(0, 0, 0, 8) };
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            InstallProgressBar = new ProgressBar
            {
                Style = SetupTheme.FluentProgressBarStyle,
                Minimum = 0,
                Maximum = 100,
                Value = 0,
                Height = 10
            };
            Grid.SetColumn(InstallProgressBar, 0);
            barGrid.Children.Add(InstallProgressBar);

            ProgressPercentText = new TextBlock
            {
                Text = "0%",
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(12, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(ProgressPercentText, 1);
            barGrid.Children.Add(ProgressPercentText);
            cardInner.Children.Add(barGrid);

            ProgressStageText = new TextBlock
            {
                Text = "准备就绪...",
                FontSize = 12.5,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 12)
            };
            cardInner.Children.Add(ProgressStageText);

            ProgressLogBox = new TextBox
            {
                IsReadOnly = true,
                Height = 220,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(12, 10, 12, 10),
                FontSize = 11.5
            };
            SetupTheme.StyleTerminalBox(ProgressLogBox);
            cardInner.Children.Add(ProgressLogBox);

            stack.Children.Add(SetupTheme.CreateCard(cardInner, new Thickness(18, 16, 18, 16), new Thickness(0)));
            Grid.SetRow(stack, 0);
            page.Children.Add(stack);

            var footer = CreateFooterBar();
            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            ProgressCancelButton = SetupTheme.CreateButton("取消安装", false, 106);
            ProgressCancelButton.Click += OnProgressCancelClicked;
            footerPanel.Children.Add(ProgressCancelButton);
            footer.Child = footerPanel;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);

            return page;
        }

        private Grid BuildErrorPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(22, 20, 22, 16)
            };
            var stack = new StackPanel();

            var bannerInner = new StackPanel();
            ErrorHeadlineText = new TextBlock
            {
                Text = "安装未完成",
                FontSize = 15.5,
                FontWeight = FontWeights.SemiBold,
                TextWrapping = TextWrapping.Wrap
            };
            ErrorCodeBadgeText = new TextBlock
            {
                Text = "",
                FontFamily = SetupTheme.MonoFont,
                FontSize = 12,
                Margin = new Thickness(0, 4, 0, 0)
            };
            bannerInner.Children.Add(ErrorHeadlineText);
            bannerInner.Children.Add(ErrorCodeBadgeText);

            ErrorBannerCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16, 12, 16, 12),
                Margin = new Thickness(0, 0, 0, 12),
                Child = bannerInner
            };
            stack.Children.Add(ErrorBannerCard);

            var detailInner = new StackPanel();
            detailInner.Children.Add(new TextBlock
            {
                Text = "详细原因与处理建议（可选中复制）：",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 0, 0, 8)
            });
            ErrorDetailBox = new TextBox
            {
                IsReadOnly = true,
                MinHeight = 190,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Background = SetupTheme.SubtleBg,
                BorderBrush = SetupTheme.DividerBrush,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                FontSize = 12.5
            };
            detailInner.Children.Add(ErrorDetailBox);
            detailInner.Children.Add(new TextBlock
            {
                Text = "安全保护提示：原有程序文件、已保存的校园网账号配置、计划任务与快捷方式均保持完整或已自动无损回滚，未删除任何用户数据。",
                FontSize = 12,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 10, 0, 0)
            });
            stack.Children.Add(SetupTheme.CreateCard(detailInner, new Thickness(16, 14, 16, 14), new Thickness(0)));

            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            var footer = CreateFooterBar();
            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            OpenReleaseUrlButton = SetupTheme.CreateButton("打开官方发布页", false, 126);
            OpenReleaseUrlButton.Margin = new Thickness(0, 0, 10, 0);
            OpenReleaseUrlButton.Visibility = Visibility.Collapsed;
            OpenReleaseUrlButton.Click += (s, e) =>
            {
                try { Process.Start(new ProcessStartInfo(PackageGuard.OfficialReleaseUrl) { UseShellExecute = true }); }
                catch { }
            };

            BackToConfigButton = SetupTheme.CreateButton("返回修改", false, 104);
            BackToConfigButton.Margin = new Thickness(0, 0, 10, 0);
            BackToConfigButton.Click += (s, e) =>
            {
                FinalExitCode = 0;
                InitializeFromEnvironment();
                SwitchToPage("Config");
            };

            ErrorCloseButton = SetupTheme.CreateButton("关闭", true, 96);
            ErrorCloseButton.Click += (s, e) => Close();

            footerPanel.Children.Add(OpenReleaseUrlButton);
            footerPanel.Children.Add(BackToConfigButton);
            footerPanel.Children.Add(ErrorCloseButton);
            footer.Child = footerPanel;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);

            return page;
        }

        private Grid BuildFinishPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(22, 20, 22, 16)
            };
            var stack = new StackPanel();

            SolidColorBrush okAcc, okBg, okBorder, okText;
            SetupTheme.GetToneBrushes(WizardTone.Success, out okAcc, out okBg, out okBorder, out okText);
            FinishHeadlineText = new TextBlock
            {
                Text = "AHU 校园网助手已完成安装",
                FontSize = 15.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = okText
            };
            var okBanner = new Border
            {
                Background = okBg,
                BorderBrush = okBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16, 12, 16, 12),
                Margin = new Thickness(0, 0, 0, 12),
                Child = FinishHeadlineText
            };
            stack.Children.Add(okBanner);

            var summaryInner = new StackPanel();
            summaryInner.Children.Add(new TextBlock
            {
                Text = "安装摘要与入口状态：",
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 0, 0, 8)
            });
            FinishSummaryBox = new TextBox
            {
                IsReadOnly = true,
                MinHeight = 165,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Background = SetupTheme.SubtleBg,
                BorderBrush = SetupTheme.DividerBrush,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                FontSize = 12.5
            };
            summaryInner.Children.Add(FinishSummaryBox);

            SolidColorBrush warnAcc, warnBg, warnBorder, warnText;
            SetupTheme.GetToneBrushes(WizardTone.Warning, out warnAcc, out warnBg, out warnBorder, out warnText);
            FinishNoticesText = new TextBlock
            {
                Text = "",
                FontSize = 12,
                Foreground = warnText,
                TextWrapping = TextWrapping.Wrap
            };
            FinishNoticesBanner = new Border
            {
                Background = warnBg,
                BorderBrush = warnBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 10, 0, 0),
                Visibility = Visibility.Collapsed,
                Child = FinishNoticesText
            };
            summaryInner.Children.Add(FinishNoticesBanner);

            FinishLaunchCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "关闭向导时立即打开校园网助手主窗口（可在“账号管理”中保存或检查校园网账号）",
                IsChecked = !options.ForceNoLaunch,
                Margin = new Thickness(0, 12, 0, 2),
                FontWeight = FontWeights.SemiBold
            };
            summaryInner.Children.Add(FinishLaunchCheckBox);

            stack.Children.Add(SetupTheme.CreateCard(summaryInner, new Thickness(16, 14, 16, 14), new Thickness(0)));
            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            var footer = CreateFooterBar();
            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            OpenFolderButton = SetupTheme.CreateButton("打开安装目录", false, 118);
            OpenFolderButton.Margin = new Thickness(0, 0, 10, 0);
            OpenFolderButton.Click += (s, e) =>
            {
                if (LastOutcome != null && !String.IsNullOrWhiteSpace(LastOutcome.RootPath) && Directory.Exists(LastOutcome.RootPath))
                {
                    try { Process.Start(new ProcessStartInfo("explorer.exe", "\"" + LastOutcome.RootPath + "\"") { UseShellExecute = true }); }
                    catch { }
                }
            };

            FinishCloseButton = SetupTheme.CreateButton("完成", true, 108);
            FinishCloseButton.Click += OnFinishClicked;
            footerPanel.Children.Add(OpenFolderButton);
            footerPanel.Children.Add(FinishCloseButton);
            footer.Child = footerPanel;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);

            return page;
        }

        private static Border CreateFooterBar()
        {
            return SetupTheme.CreateFooterSurface();
        }

        private void SwitchToPage(string pageName)
        {
            CurrentPageName = pageName;
            ConfigPage.Visibility = pageName == "Config" ? Visibility.Visible : Visibility.Collapsed;
            ProgressPage.Visibility = pageName == "Progress" ? Visibility.Visible : Visibility.Collapsed;
            ErrorPage.Visibility = pageName == "Error" ? Visibility.Visible : Visibility.Collapsed;
            FinishPage.Visibility = pageName == "Finish" ? Visibility.Visible : Visibility.Collapsed;
            int stepIdx = pageName == "Config" ? 0 : (pageName == "Finish" ? 2 : 1);
            SetupTheme.UpdateStepBar(stepIdx, pageName == "Error", StepDots, StepNums, StepTexts);
        }

        private void ShowPackagePrecheckError()
        {
            HeaderSubtitleText.Text = "安装包完整性校验未通过 · 未对系统做任何更改";
            ShowErrorState(
                WizardTone.Danger,
                precheck.Headline,
                "[ERROR_CODE: " + precheck.ErrorCode + "] (ExitCode=" + precheck.ExitCode + ")",
                precheck.DetailMessage,
                false,
                true);
        }

        private void InitializeFromEnvironment()
        {
            suppressControlEvents = true;
            try
            {
                appVersion = PowerShellInstallBridge.QueryAppVersion(precheck.PayloadRoot);
                VersionBadgeText.Text = "v" + appVersion;

                discoveredInstalls = PowerShellInstallBridge.DiscoverInstallations(
                    precheck.PayloadRoot,
                    options.DesktopDirectory,
                    options.StartMenuDirectory);

                primaryModernInstall = discoveredInstalls.FirstOrDefault(x => !x.IsLegacyCampusAutoLogin);
                legacyInstall = discoveredInstalls.FirstOrDefault(x => x.IsLegacyCampusAutoLogin);

                string defaultParent = Environment.GetEnvironmentVariable("LOCALAPPDATA");
                if (String.IsNullOrWhiteSpace(defaultParent))
                {
                    defaultParent = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                }

                if (primaryModernInstall == null && legacyInstall == null)
                {
                    ExistingInstallCard.Visibility = Visibility.Collapsed;
                    if (OpenUninstallWizardButton != null) OpenUninstallWizardButton.Visibility = Visibility.Collapsed;
                    ModeInPlaceRadio.Visibility = Visibility.Collapsed;
                    ModeMigrateRadio.Visibility = Visibility.Collapsed;
                    ModeLegacyRadio.Visibility = Visibility.Collapsed;
                    LegacySubPanel.Visibility = Visibility.Collapsed;
                    ModeFreshRadio.Visibility = Visibility.Collapsed;
                    ModeFreshRadio.IsChecked = true;
                    ParentPathTextBox.Text = defaultParent;
                    DesktopShortcutCheckBox.IsChecked = true;
                    StartMenuShortcutCheckBox.IsChecked = true;
                    RegisterTaskCheckBox.IsChecked = true;
                    StartWithWindowsCheckBox.IsChecked = false;
                }
                else
                {
                    ExistingInstallCard.Visibility = Visibility.Visible;
                    if (OpenUninstallWizardButton != null) OpenUninstallWizardButton.Visibility = Visibility.Visible;
                    var summarySb = new StringBuilder();
                    if (primaryModernInstall != null)
                    {
                        summarySb.Append("已识别当前安装位置：").Append(primaryModernInstall.RootPath);
                        if (!String.IsNullOrWhiteSpace(primaryModernInstall.AppVersion))
                            summarySb.Append("（v").Append(primaryModernInstall.AppVersion).Append("）");
                        if (primaryModernInstall.HasSavedCredential)
                            summarySb.Append("；已保存 ").Append(primaryModernInstall.AccountCount).Append(" 个校园网账号（默认：").Append(primaryModernInstall.DefaultUserName).Append("）");
                        if (primaryModernInstall.HasWifiTarget)
                            summarySb.Append("；含加密校园 Wi-Fi 配置");
                    }
                    if (legacyInstall != null)
                    {
                        if (summarySb.Length > 0) summarySb.Append("\r\n");
                        summarySb.Append("另检测到早期旧版目录：").Append(legacyInstall.RootPath)
                            .Append("（默认保持隔离不改动，仅在您明确选择并勾选确认后才迁移）。");
                    }
                    ExistingSummaryText.Text = summarySb.ToString();

                    ModeInPlaceRadio.Visibility = primaryModernInstall != null ? Visibility.Visible : Visibility.Collapsed;
                    ModeMigrateRadio.Visibility = primaryModernInstall != null ? Visibility.Visible : Visibility.Collapsed;
                    ModeLegacyRadio.Visibility = legacyInstall != null ? Visibility.Visible : Visibility.Collapsed;

                    if (primaryModernInstall != null)
                    {
                        ModeFreshRadio.Visibility = Visibility.Collapsed;
                        ModeInPlaceRadio.IsChecked = true;
                        ParentPathTextBox.Text = defaultParent;
                        ApplyOptionsFromExisting(primaryModernInstall);
                    }
                    else
                    {
                        ModeFreshRadio.Visibility = Visibility.Visible;
                        ModeFreshRadio.IsChecked = true;
                        ParentPathTextBox.Text = defaultParent;
                        DesktopShortcutCheckBox.IsChecked = true;
                        StartMenuShortcutCheckBox.IsChecked = true;
                        RegisterTaskCheckBox.IsChecked = true;
                        StartWithWindowsCheckBox.IsChecked = false;
                    }
                    LegacyConfirmCheckBox.IsChecked = false;
                }
            }
            finally
            {
                suppressControlEvents = false;
            }
            UpdateModeUiAndEvaluate();
        }

        private void ApplyOptionsFromExisting(DiscoveredInstallInfo inst)
        {
            if (inst == null) return;
            DesktopShortcutCheckBox.IsChecked = inst.PreferredDesktopShortcut;
            StartMenuShortcutCheckBox.IsChecked = inst.PreferredStartMenuShortcut;
            RegisterTaskCheckBox.IsChecked = inst.PreferredLoginTask;
            StartWithWindowsCheckBox.IsChecked = inst.PreferredRunStartup;
        }

        internal InstallModeKind GetSelectedMode()
        {
            if (ExistingInstallCard.Visibility != Visibility.Visible)
                return InstallModeKind.FreshInstall;
            if (ModeInPlaceRadio.Visibility == Visibility.Visible && ModeInPlaceRadio.IsChecked == true)
                return InstallModeKind.InPlaceUpgrade;
            if (ModeMigrateRadio.Visibility == Visibility.Visible && ModeMigrateRadio.IsChecked == true)
                return InstallModeKind.MigrateToNewPath;
            if (ModeLegacyRadio.Visibility == Visibility.Visible && ModeLegacyRadio.IsChecked == true)
                return InstallModeKind.LegacyCampusAutoLogin;
            return InstallModeKind.FreshInstall;
        }

        private void OnModeChanged(object sender, RoutedEventArgs e)
        {
            if (suppressControlEvents) return;
            InstallModeKind mode = GetSelectedMode();
            if (mode == InstallModeKind.InPlaceUpgrade || mode == InstallModeKind.MigrateToNewPath)
            {
                if (primaryModernInstall != null) ApplyOptionsFromExisting(primaryModernInstall);
            }
            else if (mode == InstallModeKind.LegacyCampusAutoLogin)
            {
                if (legacyInstall != null) ApplyOptionsFromExisting(legacyInstall);
            }
            UpdateModeUiAndEvaluate();
        }

        private void UpdateModeUiAndEvaluate()
        {
            InstallModeKind mode = GetSelectedMode();
            LegacySubPanel.Visibility = mode == InstallModeKind.LegacyCampusAutoLogin ? Visibility.Visible : Visibility.Collapsed;

            bool isLockedInPlace =
                (mode == InstallModeKind.InPlaceUpgrade && primaryModernInstall != null) ||
                (mode == InstallModeKind.LegacyCampusAutoLogin && LegacyInPlaceSubRadio.IsChecked == true && legacyInstall != null);

            ParentPathTextBox.IsEnabled = !isLockedInPlace;
            BrowseButton.IsEnabled = !isLockedInPlace;

            if (mode == InstallModeKind.InPlaceUpgrade)
            {
                StartInstallButton.Content = "开始升级";
            }
            else if (mode == InstallModeKind.MigrateToNewPath ||
                     (mode == InstallModeKind.LegacyCampusAutoLogin && LegacyMigrateSubRadio.IsChecked == true))
            {
                StartInstallButton.Content = "确认迁移并安装";
            }
            else if (mode == InstallModeKind.LegacyCampusAutoLogin)
            {
                StartInstallButton.Content = "确认升级旧版";
            }
            else
            {
                StartInstallButton.Content = "开始安装";
            }

            RefreshPathEvaluation();
        }

        internal void RefreshPathEvaluation()
        {
            if (!precheck.IsValid) return;

            InstallModeKind mode = GetSelectedMode();
            string existingRoot = "";
            string migrateFrom = "";
            bool isInPlace = false;

            if (mode == InstallModeKind.InPlaceUpgrade && primaryModernInstall != null)
            {
                existingRoot = primaryModernInstall.RootPath;
                isInPlace = true;
            }
            else if (mode == InstallModeKind.MigrateToNewPath && primaryModernInstall != null)
            {
                migrateFrom = primaryModernInstall.RootPath;
            }
            else if (mode == InstallModeKind.LegacyCampusAutoLogin && legacyInstall != null)
            {
                if (LegacyInPlaceSubRadio.IsChecked == true)
                {
                    existingRoot = legacyInstall.RootPath;
                    isInPlace = true;
                }
                else
                {
                    migrateFrom = legacyInstall.RootPath;
                }
            }

            currentPathEval = PowerShellInstallBridge.EvaluatePath(
                precheck.PayloadRoot,
                precheck.PackageRoot,
                ParentPathTextBox.Text,
                existingRoot,
                isInPlace,
                migrateFrom);

            PreviewPathText.Text = !String.IsNullOrWhiteSpace(currentPathEval.TargetRoot)
                ? currentPathEval.TargetRoot
                : "（请输入有效的本地磁盘目录，例如 D:\\Apps）";

            if (!String.IsNullOrWhiteSpace(migrateFrom))
            {
                MigrationPreviewBanner.Visibility = Visibility.Visible;
                MigrationFromToText.Text =
                    "迁移核对预览：\r\n" +
                    "• 原安装位置：" + migrateFrom + "\r\n" +
                    "• 新目标位置：" + (currentPathEval.TargetRoot ?? "") + "\r\n" +
                    "迁移前将先停止旧目录进程并校验 DPAPI 多账号、Wi-Fi 配置与日志完整性，验证通过后再切换系统入口并仅清理旧目录中确认归属的程序文件（保留无关个人文件）。";
            }
            else
            {
                MigrationPreviewBanner.Visibility = Visibility.Collapsed;
            }

            bool legacyGateBlocked = (mode == InstallModeKind.LegacyCampusAutoLogin && LegacyConfirmCheckBox.IsChecked != true);

            if (!currentPathEval.Valid)
            {
                ApplyBannerTone(PathStatusBanner, PathStatusText, WizardTone.Danger, "路径不可用：" + currentPathEval.Reason);
                StartInstallButton.IsEnabled = false;
                return;
            }

            if (!String.IsNullOrWhiteSpace(migrateFrom) &&
                String.Equals(currentPathEval.TargetRoot, migrateFrom, StringComparison.OrdinalIgnoreCase))
            {
                ApplyBannerTone(PathStatusBanner, PathStatusText, WizardTone.Warning, "迁移目标目录与原安装目录相同。若希望保留原位置升级，请在上方选择“原地升级现有安装”；若需迁移请选择其他目录。");
                StartInstallButton.IsEnabled = false;
                return;
            }

            if (legacyGateBlocked)
            {
                ApplyBannerTone(PathStatusBanner, PathStatusText, WizardTone.Warning, "请先勾选上方“我已确认要升级或迁移旧版 CampusAutoLogin”确认框后再继续。");
                StartInstallButton.IsEnabled = false;
                return;
            }

            double availMb = Math.Round(currentPathEval.AvailableBytes / (1024.0 * 1024.0), 0);
            string availDisplay = availMb >= 1024
                ? (Math.Round(availMb / 1024.0, 1).ToString(CultureInfo.InvariantCulture) + " GB")
                : (availMb.ToString(CultureInfo.InvariantCulture) + " MB");

            string okNote = isInPlace
                ? ("路径校验通过（原地覆盖升级，保留全部账号与个人文件；可用磁盘空间 " + availDisplay + "）。")
                : (currentPathEval.IsExistingOwned
                    ? ("路径校验通过（检测到同目录已有本程序安装，将执行覆盖升级；可用磁盘空间 " + availDisplay + "）。")
                    : ("路径校验通过（将使用专属子目录并配置当前用户私有访问权限；可用磁盘空间 " + availDisplay + "）。"));

            ApplyBannerTone(PathStatusBanner, PathStatusText, WizardTone.Success, okNote);
            StartInstallButton.IsEnabled = true;
        }

        private static void ApplyBannerTone(Border border, TextBlock label, WizardTone tone, string message)
        {
            SetupTheme.ApplyToneDynamic(border, label, tone, message);
        }

        internal void OpenUninstallWizard(Action<UninstallWizardWindow> onChildRendered)
        {
            if (isInstalling || precheck == null || !precheck.IsValid) return;
            string targetRoot = "";
            if (primaryModernInstall != null && !String.IsNullOrWhiteSpace(primaryModernInstall.RootPath))
                targetRoot = primaryModernInstall.RootPath;
            else if (legacyInstall != null && !String.IsNullOrWhiteSpace(legacyInstall.RootPath))
                targetRoot = legacyInstall.RootPath;
            if (String.IsNullOrWhiteSpace(targetRoot)) return;

            var uCtx = new SetupOptionsContext();
            uCtx.IsUninstall = true;
            uCtx.InstallRoot = targetRoot;
            uCtx.ModuleRoot = precheck.PayloadRoot;
            uCtx.PackageRoot = precheck.PackageRoot;
            uCtx.DesktopDirectory = options.DesktopDirectory;
            uCtx.StartMenuDirectory = options.StartMenuDirectory;
            uCtx.MockStateDirectory = options.MockStateDirectory;
            uCtx.TaskName = options.TaskName;
            uCtx.RunValueName = options.RunValueName;
            uCtx.UninstallKeyName = String.IsNullOrWhiteSpace(options.UninstallKeyName) ? "AHUCampusHelper" : options.UninstallKeyName;
            uCtx.NoShortcuts = options.NoShortcuts;
            uCtx.NoUninstallEntry = options.NoUninstallEntry;
            uCtx.RemoveUninstallEntry = options.RemoveUninstallEntry;

            var uninstWin = new UninstallWizardWindow(uCtx, precheck.PayloadRoot, true, "");
            if (onChildRendered != null)
            {
                uninstWin.ContentRendered += (cs, ce) =>
                {
                    uninstWin.Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(() => onChildRendered(uninstWin)));
                };
            }

            Hide();
            try
            {
                uninstWin.ShowDialog();
            }
            catch
            {
                Show();
                throw;
            }

            LastUninstallOutcome = uninstWin.LastOutcome;
            if (uninstWin.LastOutcome != null && uninstWin.LastOutcome.Succeeded)
            {
                FinalExitCode = uninstWin.FinalExitCode;
                Close();
                return;
            }

            if (onChildRendered != null)
            {
                FinalExitCode = uninstWin.FinalExitCode;
                Close();
                return;
            }

            InitializeFromEnvironment();
            Show();
            Activate();
        }

        private void OnBrowseClicked(object sender, RoutedEventArgs e)
        {
            using (var dlg = new WinForms.FolderBrowserDialog())
            {
                dlg.Description = "请选择安装父目录（向导将自动在其下创建 AHU-Campus-Helper-Windows 专属文件夹）";
                dlg.ShowNewFolderButton = true;
                string cur = (ParentPathTextBox.Text ?? "").Trim();
                if (!String.IsNullOrEmpty(cur) && Directory.Exists(cur))
                {
                    dlg.SelectedPath = cur;
                }
                if (dlg.ShowDialog() == WinForms.DialogResult.OK && !String.IsNullOrWhiteSpace(dlg.SelectedPath))
                {
                    ParentPathTextBox.Text = dlg.SelectedPath;
                }
            }
        }

        internal void OnStartInstallClicked(object sender, RoutedEventArgs e)
        {
            RefreshPathEvaluation();
            if (!StartInstallButton.IsEnabled || currentPathEval == null || !currentPathEval.Valid) return;

            InstallModeKind mode = GetSelectedMode();
            string targetRoot = currentPathEval.TargetRoot;
            string migrateFrom = "";
            string migrateFromTask = "";
            string migrateFromRun = "";
            string taskName = "AHUCampusHelper";
            string runName = "AHUCampusHelperTray";

            if (mode == InstallModeKind.MigrateToNewPath && primaryModernInstall != null)
            {
                migrateFrom = primaryModernInstall.RootPath;
                migrateFromTask = primaryModernInstall.TaskName;
                migrateFromRun = primaryModernInstall.RunValueName;
            }
            else if (mode == InstallModeKind.LegacyCampusAutoLogin && legacyInstall != null)
            {
                if (LegacyInPlaceSubRadio.IsChecked == true)
                {
                    taskName = "CampusAutoLogin";
                    runName = "CampusAutoLoginTray";
                }
                else
                {
                    migrateFrom = legacyInstall.RootPath;
                    migrateFromTask = "CampusAutoLogin";
                    migrateFromRun = "CampusAutoLoginTray";
                }
            }

            bool wantDesktop = DesktopShortcutCheckBox.IsChecked == true;
            bool wantStartMenu = StartMenuShortcutCheckBox.IsChecked == true;
            bool wantTask = RegisterTaskCheckBox.IsChecked == true;
            bool wantRun = StartWithWindowsCheckBox.IsChecked == true;
            bool wantLaunch = LaunchAfterFinishCheckBox.IsChecked == true && !options.ForceNoLaunch;
            FinishLaunchCheckBox.IsChecked = wantLaunch;

            // Register HKCU Uninstall entry during formal wizard install, or when mock state dir is active
            bool hasMockDir = !String.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("CAMPUS_INSTALL_MOCK_STATE_DIR"));
            bool hasCustomTestDirs = !String.IsNullOrWhiteSpace(options.DesktopDirectory) || !String.IsNullOrWhiteSpace(options.StartMenuDirectory);
            bool registerUninstall = hasMockDir || !hasCustomTestDirs;

            ProgressLogBox.Clear();
            InstallProgressBar.Value = 0;
            ProgressPercentText.Text = "0%";
            ProgressStageText.Text = "正在初始化安装事务...";
            ProgressTitleText.Text = !String.IsNullOrEmpty(migrateFrom)
                ? "正在安全迁移并升级 AHU 校园网助手..."
                : "正在安装 AHU 校园网助手...";
            canCancelCurrentStep = true;
            ProgressCancelButton.IsEnabled = true;
            isInstalling = true;
            HeaderSubtitleText.Text = "正在执行安全安装事务 · 失败或取消将自动无损回滚";
            SwitchToPage("Progress");

            activeProgressBridge = new WizardProgressBridge((pct, msg, allowCancel) =>
            {
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    InstallProgressBar.Value = Math.Max(0, Math.Min(100, pct));
                    ProgressPercentText.Text = pct.ToString(CultureInfo.InvariantCulture) + "%";
                    ProgressStageText.Text = msg;
                    canCancelCurrentStep = allowCancel;
                    ProgressCancelButton.IsEnabled = allowCancel && !activeProgressBridge.IsCancelRequested;
                    if (!String.IsNullOrWhiteSpace(msg))
                    {
                        ProgressLogBox.AppendText("[" + DateTime.Now.ToString("HH:mm:ss") + "] " + msg + "\r\n");
                        ProgressLogBox.ScrollToEnd();
                    }
                }));
            });

            string payloadRoot = precheck.PayloadRoot;
            string packageRoot = precheck.PackageRoot;
            string deskDir = options.DesktopDirectory;
            string startDir = options.StartMenuDirectory;
            WizardProgressBridge bridge = activeProgressBridge;

            var workerThread = new Thread(() =>
            {
                InstallExecutionOutcome res = PowerShellInstallBridge.ExecuteInstall(
                    payloadRoot,
                    packageRoot,
                    targetRoot,
                    migrateFrom,
                    migrateFromTask,
                    migrateFromRun,
                    taskName,
                    runName,
                    wantDesktop,
                    wantStartMenu,
                    wantTask,
                    wantRun,
                    registerUninstall,
                    true,
                    deskDir,
                    startDir,
                    bridge);

                Dispatcher.BeginInvoke(new Action(() => OnInstallCompleted(res)));
            });
            workerThread.SetApartmentState(ApartmentState.STA);
            workerThread.IsBackground = true;
            workerThread.Start();
        }

        internal void OnProgressCancelClicked(object sender, RoutedEventArgs e)
        {
            if (activeProgressBridge != null && canCancelCurrentStep)
            {
                activeProgressBridge.RequestCancel();
                ProgressCancelButton.IsEnabled = false;
                ProgressStageText.Text = "正在安全取消并回滚已执行的临时变更，请稍候...";
                ProgressLogBox.AppendText("[" + DateTime.Now.ToString("HH:mm:ss") + "] 用户请求取消，正在无损恢复原状态...\r\n");
            }
        }

        private void OnInstallCompleted(InstallExecutionOutcome res)
        {
            isInstalling = false;
            LastOutcome = res;
            FinalExitCode = res.ExitCode;

            if (!res.Succeeded)
            {
                WizardTone tone = res.Cancelled ? WizardTone.Warning : WizardTone.Danger;
                string head = res.Cancelled
                    ? "已取消安装，原有状态已完整保留"
                    : "安装或迁移未完成（已自动无损回滚）";
                HeaderSubtitleText.Text = head;
                ShowErrorState(
                    tone,
                    head,
                    "[ERROR_CODE: " + res.ErrorCode + "] (ExitCode=" + res.ExitCode + ")",
                    res.ErrorMessage,
                    true,
                    false);
                return;
            }

            HeaderSubtitleText.Text = "安装已完成 · 版本 v" + (String.IsNullOrEmpty(res.AppVersion) ? appVersion : res.AppVersion);
            FinishHeadlineText.Text = res.IsMigration
                ? "已完成安全迁移与版本升级"
                : "AHU 校园网助手已完成安装";

            var sb = new StringBuilder();
            sb.AppendLine("程序目录：" + res.RootPath);
            if (res.IsMigration && !String.IsNullOrEmpty(res.MigratedFrom))
            {
                sb.AppendLine("原迁移目录：" + res.MigratedFrom + "（" + FormatOldRootCleanup(res.OldRootCleanupStatus) + "）");
            }
            sb.AppendLine("桌面快捷方式：" + FormatEntryStatus(res.DesktopShortcutStatus, res.DesktopShortcutPath));
            sb.AppendLine("开始菜单入口：" + FormatEntryStatus(res.StartMenuShortcutStatus, res.StartMenuShortcutPath));
            sb.AppendLine("开始菜单卸载入口：" + FormatEntryStatus(res.StartMenuUninstallShortcutStatus, res.StartMenuUninstallShortcutPath));
            sb.AppendLine("Windows 应用管理注册：" + FormatRegistryStatus(res.UninstallRegistryStatus));
            sb.AppendLine("系统登录计划任务：" + (res.RegisteredTask ? "已启用" : "未启用"));
            sb.Append("登录 Windows 托盘自启：" + (res.StartedWithWindows ? "已启用（静默驻留托盘）" : "未启用"));
            FinishSummaryBox.Text = sb.ToString();

            if (res.PreservedNotices != null && res.PreservedNotices.Length > 0)
            {
                FinishNoticesBanner.Visibility = Visibility.Visible;
                FinishNoticesText.Text = "归属保护提示：\r\n• " + String.Join("\r\n• ", res.PreservedNotices);
            }
            else
            {
                FinishNoticesBanner.Visibility = Visibility.Collapsed;
            }

            SwitchToPage("Finish");
        }

        private static string FormatEntryStatus(string status, string path)
        {
            switch (status ?? "")
            {
                case "Created": return "已创建 (" + path + ")";
                case "Updated": return "已更新 (" + path + ")";
                case "RemovedOwned":
                case "RemovedMigrated": return "已按选项移除旧快捷方式";
                case "SkippedUnowned": return "检测到同名非本安装快捷方式，已保留原文件未覆盖";
                default: return "未创建";
            }
        }

        private static string FormatRegistryStatus(string status)
        {
            switch (status ?? "")
            {
                case "Created": return "已注册到当前用户“已安装的应用”";
                case "Updated": return "已更新版本、图标与卸载入口";
                case "SkippedUnowned": return "检测到无法确认归属的同名项，已安全保留";
                default: return "隔离模式未写入系统注册表";
            }
        }

        private static string FormatOldRootCleanup(string status)
        {
            switch (status ?? "")
            {
                case "RemovedEmptyOldRoot": return "已清理归属程序文件并移除空旧目录";
                case "CleanedOwnedFilesPreservedPersonal": return "已清理归属程序文件，并保留目录内个人文件";
                default: return "已收尾";
            }
        }

        private void ShowErrorState(WizardTone tone, string headline, string badge, string detail, bool canGoBack, bool showReleaseLink)
        {
            SetupTheme.ApplyToneDynamic(ErrorBannerCard, ErrorHeadlineText, tone, headline);
            SetupTheme.ApplyToneDynamic(null, ErrorCodeBadgeText, tone, badge);
            ErrorDetailBox.Text = detail;
            BackToConfigButton.Visibility = canGoBack ? Visibility.Visible : Visibility.Collapsed;
            OpenReleaseUrlButton.Visibility = showReleaseLink ? Visibility.Visible : Visibility.Collapsed;
            SwitchToPage("Error");
        }

        internal void OnFinishClicked(object sender, RoutedEventArgs e)
        {
            if (!options.ForceNoLaunch && FinishLaunchCheckBox.IsChecked == true &&
                LastOutcome != null && !String.IsNullOrWhiteSpace(LastOutcome.RootPath))
            {
                string trayExe = Path.Combine(LastOutcome.RootPath, "Tray\\CampusTray.exe");
                if (File.Exists(trayExe))
                {
                    try
                    {
                        var psi = new ProcessStartInfo(trayExe, "-ShowWindow");
                        psi.WorkingDirectory = LastOutcome.RootPath;
                        psi.UseShellExecute = false;
                        Process.Start(psi);
                    }
                    catch { }
                }
            }
            FinalExitCode = 0;
            Close();
        }

        private void OnWindowClosing(object sender, System.ComponentModel.CancelEventArgs e)
        {
            if (isInstalling)
            {
                e.Cancel = true;
                if (canCancelCurrentStep && activeProgressBridge != null && !activeProgressBridge.IsCancelRequested)
                {
                    OnProgressCancelClicked(this, new RoutedEventArgs());
                }
            }
        }
    }

    internal sealed class UninstallWizardWindow : Window
    {
        private readonly SetupOptionsContext options;
        private readonly string moduleRoot;
        private readonly bool moduleAvailable;
        private readonly string moduleError;
        private string resolvedTargetRoot;
        internal UninstallInspectionInfo currentInspection;

        private TextBlock HeaderSubtitleText;
        private TextBlock VersionBadgeText;
        private Border[] StepDots;
        private TextBlock[] StepNums;
        private TextBlock[] StepTexts;

        private Grid ConfigPage;
        private Grid ProgressPage;
        private Grid ErrorPage;
        private Grid FinishPage;

        internal ComboBox DiscoveredRootsCombo;
        internal Border MultiInstanceRow;
        internal TextBlock TargetRootText;
        internal Border OwnershipBanner;
        internal TextBlock OwnershipStatusText;
        internal TextBlock DetectedSummaryText;

        internal RadioButton ModeCompleteRadio;
        internal RadioButton ModeRetainRadio;
        internal StackPanel RetainOptionsPanel;
        internal CheckBox KeepAccountCheckBox;
        internal CheckBox KeepLogsCheckBox;

        internal Border BackupSensitivityBanner;
        internal TextBlock BackupSensitivityText;
        internal Border ScopePreviewBanner;
        internal TextBlock ScopeDynamicText;
        internal CheckBox ConfirmUninstallCheckBox;

        internal Button ConfigCancelButton;
        internal Button StartUninstallButton;

        internal ProgressBar UninstallProgressBar;
        internal TextBlock ProgressPercentText;
        internal TextBlock ProgressStageText;
        internal TextBox ProgressLogBox;
        internal Button ProgressCancelButton;

        internal Border ErrorBannerCard;
        internal TextBlock ErrorHeadlineText;
        internal TextBlock ErrorCodeBadgeText;
        internal TextBox ErrorDetailBox;
        internal Button RetryFromErrorButton;
        internal Button ErrorCloseButton;

        internal TextBlock FinishHeadlineText;
        internal TextBox FinishSummaryBox;
        internal Border FinishResidualsBanner;
        internal TextBlock FinishResidualsText;
        internal Button FinishCloseButton;

        private WizardProgressBridge activeProgressBridge;
        private bool isUninstalling;
        private bool canCancelCurrentStep;
        private bool suppressEvents;
        internal string CurrentPageName;
        internal int FinalExitCode;
        internal UninstallExecutionOutcome LastOutcome;

        internal UninstallWizardWindow(SetupOptionsContext ctx, string modRoot, bool modOk, string modErr)
        {
            options = ctx;
            moduleRoot = modRoot ?? "";
            moduleAvailable = modOk;
            moduleError = modErr ?? "";
            resolvedTargetRoot = ctx.InstallRoot ?? "";
            CurrentPageName = "Config";
            FinalExitCode = 0;

            Title = "卸载 AHU 校园网助手";
            Width = 680;
            Height = 670;
            MinWidth = 600;
            MinHeight = 540;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            SetupTheme.RegisterWindow(this);

            TryApplyIcon();
            BuildUninstallVisualTree();
            Closing += OnWindowClosing;

            if (!moduleAvailable)
            {
                FinalExitCode = 11;
                ShowUninstallErrorState(
                    "未找到卸载核心模块，无法启动安全卸载",
                    "[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)",
                    moduleError,
                    false);
            }
            else
            {
                InitializeUninstallEnvironment();
            }
        }

        private void TryApplyIcon()
        {
            try
            {
                string exePath = Assembly.GetExecutingAssembly().Location;
                if (!String.IsNullOrEmpty(exePath) && File.Exists(exePath))
                {
                    using (System.Drawing.Icon ico = System.Drawing.Icon.ExtractAssociatedIcon(exePath))
                    {
                        if (ico != null)
                        {
                            ImageSource img = Imaging.CreateBitmapSourceFromHIcon(
                                ico.Handle,
                                Int32Rect.Empty,
                                BitmapSizeOptions.FromEmptyOptions());
                            if (img.CanFreeze) img.Freeze();
                            Icon = img;
                        }
                    }
                }
            }
            catch { }
        }

        private void BuildUninstallVisualTree()
        {
            var rootGrid = new Grid();
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var headerBorder = SetupTheme.CreateBrandHeaderBanner(
                Icon,
                "卸载 AHU 校园网助手",
                "精确核验归属后清理应用文件、缓存、备份与注册信息 · 绝不误删无关文件",
                "安全卸载",
                true,
                false,
                out HeaderSubtitleText,
                out VersionBadgeText);
            Grid.SetRow(headerBorder, 0);
            rootGrid.Children.Add(headerBorder);

            var stepBar = SetupTheme.CreateStepBar(
                new[] { "核验与选项", "执行卸载", "卸载完成" },
                false,
                out StepDots,
                out StepNums,
                out StepTexts);
            Grid.SetRow(stepBar, 1);
            rootGrid.Children.Add(stepBar);

            var pageHost = new Grid();
            ConfigPage = BuildConfigPage();
            ProgressPage = BuildProgressPage();
            ErrorPage = BuildErrorPage();
            FinishPage = BuildFinishPage();

            pageHost.Children.Add(ConfigPage);
            pageHost.Children.Add(ProgressPage);
            pageHost.Children.Add(ErrorPage);
            pageHost.Children.Add(FinishPage);
            Grid.SetRow(pageHost, 2);
            rootGrid.Children.Add(pageHost);

            Content = rootGrid;
            SetupTheme.BindDynamicTree(rootGrid);
            SwitchPage("Config");
        }

        private static Border CreateFooter()
        {
            return SetupTheme.CreateFooterSurface();
        }

        private static void ApplyTone(Border banner, TextBlock textBlock, WizardTone tone, string text)
        {
            SetupTheme.ApplyToneDynamic(banner, textBlock, tone, text);
        }

        private Grid BuildConfigPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Padding = new Thickness(22, 16, 22, 12)
            };
            var stack = new StackPanel();

            // Card 1: Actual Target Path & Ownership Verification
            var targetStack = new StackPanel();
            targetStack.Children.Add(new TextBlock
            {
                Text = "实际卸载位置与归属核验",
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 6)
            });

            var comboPanel = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
            comboPanel.Children.Add(new TextBlock
            {
                Text = "检测到多个已安装实例，请选择要卸载的目标位置：",
                FontSize = 12,
                Foreground = SetupTheme.TextSecondary,
                Margin = new Thickness(0, 0, 0, 4)
            });
            DiscoveredRootsCombo = new ComboBox
            {
                Height = 30,
                FontFamily = SetupTheme.MonoFont,
                FontSize = 12
            };
            DiscoveredRootsCombo.SelectionChanged += (s, e) =>
            {
                if (suppressEvents) return;
                string sel = DiscoveredRootsCombo.SelectedItem as string;
                if (!String.IsNullOrWhiteSpace(sel))
                {
                    resolvedTargetRoot = sel;
                    RefreshInspectionAndUi();
                }
            };
            comboPanel.Children.Add(DiscoveredRootsCombo);
            MultiInstanceRow = new Border { Child = comboPanel, Visibility = Visibility.Collapsed };
            targetStack.Children.Add(MultiInstanceRow);

            var pathBox = new Border
            {
                Background = SetupTheme.SubtleBg,
                BorderBrush = SetupTheme.CardBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 0, 0, 8)
            };
            var pathInner = new StackPanel();
            pathInner.Children.Add(new TextBlock
            {
                Text = "实际卸载目录：",
                FontSize = 11.5,
                Foreground = SetupTheme.TextMuted
            });
            TargetRootText = new TextBlock
            {
                FontFamily = SetupTheme.MonoFont,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 2, 0, 0)
            };
            pathInner.Children.Add(TargetRootText);
            pathBox.Child = pathInner;
            targetStack.Children.Add(pathBox);

            OwnershipStatusText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap };
            OwnershipBanner = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 0, 0, 8),
                Child = OwnershipStatusText
            };
            targetStack.Children.Add(OwnershipBanner);

            DetectedSummaryText = new TextBlock
            {
                FontSize = 12,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap
            };
            targetStack.Children.Add(DetectedSummaryText);
            stack.Children.Add(SetupTheme.CreateCard(targetStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 12)));

            // Card 2: Removal Mode, Optional Data Retention & Backup Sensitivity Notice
            var optStack = new StackPanel();
            optStack.Children.Add(new TextBlock
            {
                Text = "卸载方式与个人数据选项",
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 8)
            });

            ModeCompleteRadio = new RadioButton
            {
                GroupName = "UninstallModeGroup",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "完整彻底卸载（推荐）— 清除全部程序文件、缓存、回滚备份、校园网账号密码、Wi-Fi 加密副本、设置、日志与本实例系统入口",
                IsChecked = true,
                Margin = new Thickness(0, 0, 0, 8),
                VerticalContentAlignment = VerticalAlignment.Top
            };
            ModeCompleteRadio.Checked += OnOptionChanged;
            optStack.Children.Add(ModeCompleteRadio);

            ModeRetainRadio = new RadioButton
            {
                GroupName = "UninstallModeGroup",
                Style = SetupTheme.FluentModeCardStyle,
                Content = "移除程序与系统入口，但按下方勾选保留个人账号/设置或诊断日志（供日后重装直接沿用）",
                IsChecked = false,
                Margin = new Thickness(0, 0, 0, 6),
                VerticalContentAlignment = VerticalAlignment.Top
            };
            ModeRetainRadio.Checked += OnOptionChanged;
            optStack.Children.Add(ModeRetainRadio);

            RetainOptionsPanel = new StackPanel
            {
                Margin = new Thickness(18, 4, 0, 8),
                Visibility = Visibility.Collapsed
            };
            KeepAccountCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "保留校园网账号密码（DPAPI 加密凭据）、校园 Wi-Fi 加密副本与个性化设置（credential.xml / dot1x-credential.xml / wifi-target.bin / config.json）",
                IsChecked = true,
                Margin = new Thickness(0, 2, 0, 6)
            };
            KeepAccountCheckBox.Checked += OnOptionChanged;
            KeepAccountCheckBox.Unchecked += OnOptionChanged;
            RetainOptionsPanel.Children.Add(KeepAccountCheckBox);

            KeepLogsCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "保留连接记录与诊断日志（campus-*.log*）",
                IsChecked = true,
                Margin = new Thickness(0, 0, 0, 4)
            };
            KeepLogsCheckBox.Checked += OnOptionChanged;
            KeepLogsCheckBox.Unchecked += OnOptionChanged;
            RetainOptionsPanel.Children.Add(KeepLogsCheckBox);
            optStack.Children.Add(RetainOptionsPanel);

            BackupSensitivityText = new TextBlock
            {
                FontSize = 11.5,
                TextWrapping = TextWrapping.Wrap,
                Text = "备份敏感信息与安全边界说明：历史升级回滚备份（campus-backup-*，含紧凑备份）内可能包含旧版 DPAPI 加密密码与 Wi-Fi 配置副本，卸载时将始终清除所有经核实备份内的程序与敏感凭据副本，绝不在备份目录残留密码；Windows 系统已保存的 Wi-Fi、其他安装实例、同名无关系统入口以及您放入目录的个人文件一律安全保护。"
            };
            BackupSensitivityBanner = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 4, 0, 8),
                Child = BackupSensitivityText
            };
            ApplyTone(BackupSensitivityBanner, BackupSensitivityText, WizardTone.Warning, BackupSensitivityText.Text);
            optStack.Children.Add(BackupSensitivityBanner);

            ScopeDynamicText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap };
            ScopePreviewBanner = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 0, 0, 10),
                Child = ScopeDynamicText
            };
            optStack.Children.Add(ScopePreviewBanner);

            ConfirmUninstallCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "我已核对上方实际卸载目录与删除范围，确认执行安全卸载",
                FontWeight = FontWeights.SemiBold,
                IsChecked = false,
                Margin = new Thickness(0, 2, 0, 0)
            };
            ConfirmUninstallCheckBox.Checked += OnOptionChanged;
            ConfirmUninstallCheckBox.Unchecked += OnOptionChanged;
            optStack.Children.Add(ConfirmUninstallCheckBox);

            stack.Children.Add(SetupTheme.CreateCard(optStack, new Thickness(16, 14, 16, 14), new Thickness(0, 0, 0, 6)));

            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            var footer = CreateFooter();
            var footerGrid = new Grid();
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            ConfigCancelButton = SetupTheme.CreateButton("取消", false, 96);
            ConfigCancelButton.Margin = new Thickness(0, 0, 10, 0);
            ConfigCancelButton.Click += (s, e) =>
            {
                FinalExitCode = 0;
                Close();
            };
            Grid.SetColumn(ConfigCancelButton, 1);
            footerGrid.Children.Add(ConfigCancelButton);

            StartUninstallButton = SetupTheme.CreateButton("确认卸载", true, 128);
            StartUninstallButton.IsEnabled = false;
            StartUninstallButton.Click += OnStartUninstallClicked;
            Grid.SetColumn(StartUninstallButton, 2);
            footerGrid.Children.Add(StartUninstallButton);

            footer.Child = footerGrid;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);
            return page;
        }

        private Grid BuildProgressPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel { Margin = new Thickness(22, 22, 22, 16) };
            var cardStack = new StackPanel();
            cardStack.Children.Add(new TextBlock
            {
                Text = "正在安全卸载 AHU 校园网助手...",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary
            });

            var pctRow = new Grid { Margin = new Thickness(0, 14, 0, 6) };
            pctRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pctRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            ProgressStageText = new TextBlock
            {
                Text = "正在准备安全预检...",
                FontSize = 12.5,
                Foreground = SetupTheme.TextSecondary,
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            Grid.SetColumn(ProgressStageText, 0);
            pctRow.Children.Add(ProgressStageText);

            ProgressPercentText = new TextBlock
            {
                Text = "0%",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.Accent
            };
            Grid.SetColumn(ProgressPercentText, 1);
            pctRow.Children.Add(ProgressPercentText);
            cardStack.Children.Add(pctRow);

            UninstallProgressBar = new ProgressBar
            {
                Style = SetupTheme.FluentProgressBarStyle,
                Minimum = 0,
                Maximum = 100,
                Value = 0,
                Height = 10
            };
            cardStack.Children.Add(UninstallProgressBar);

            ProgressLogBox = new TextBox
            {
                Margin = new Thickness(0, 14, 0, 0),
                Height = 220,
                IsReadOnly = true,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                FontSize = 11.5,
                Padding = new Thickness(12, 10, 12, 10)
            };
            SetupTheme.StyleTerminalBox(ProgressLogBox);
            cardStack.Children.Add(ProgressLogBox);

            stack.Children.Add(SetupTheme.CreateCard(cardStack, new Thickness(18, 16, 18, 16), new Thickness(0)));
            Grid.SetRow(stack, 0);
            page.Children.Add(stack);

            var footer = CreateFooter();
            var footerGrid = new Grid();
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            ProgressCancelButton = SetupTheme.CreateButton("取消卸载", false, 110);
            ProgressCancelButton.Click += OnProgressCancelClicked;
            Grid.SetColumn(ProgressCancelButton, 1);
            footerGrid.Children.Add(ProgressCancelButton);
            footer.Child = footerGrid;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);
            return page;
        }

        private Grid BuildErrorPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel { Margin = new Thickness(22, 20, 22, 14) };
            var errHeaderStack = new StackPanel();
            ErrorHeadlineText = new TextBlock
            {
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                TextWrapping = TextWrapping.Wrap
            };
            errHeaderStack.Children.Add(ErrorHeadlineText);
            ErrorCodeBadgeText = new TextBlock
            {
                FontFamily = SetupTheme.MonoFont,
                FontSize = 11.5,
                Margin = new Thickness(0, 4, 0, 0)
            };
            errHeaderStack.Children.Add(ErrorCodeBadgeText);
            ErrorBannerCard = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16, 12, 16, 12),
                Margin = new Thickness(0, 0, 0, 12),
                Child = errHeaderStack
            };
            stack.Children.Add(ErrorBannerCard);

            ErrorDetailBox = new TextBox
            {
                Height = 250,
                IsReadOnly = true,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                FontFamily = SetupTheme.UiFont,
                FontSize = 12.5,
                Background = SetupTheme.CardBg,
                BorderBrush = SetupTheme.CardBorder,
                Padding = new Thickness(12, 10, 12, 10)
            };
            stack.Children.Add(ErrorDetailBox);
            Grid.SetRow(stack, 0);
            page.Children.Add(stack);

            var footer = CreateFooter();
            var footerGrid = new Grid();
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            RetryFromErrorButton = SetupTheme.CreateButton("返回并重试", false, 118);
            RetryFromErrorButton.Margin = new Thickness(0, 0, 10, 0);
            RetryFromErrorButton.Click += (s, e) =>
            {
                FinalExitCode = 0;
                SwitchPage("Config");
                RefreshInspectionAndUi();
            };
            Grid.SetColumn(RetryFromErrorButton, 1);
            footerGrid.Children.Add(RetryFromErrorButton);

            ErrorCloseButton = SetupTheme.CreateButton("关闭", true, 96);
            ErrorCloseButton.Click += (s, e) => Close();
            Grid.SetColumn(ErrorCloseButton, 2);
            footerGrid.Children.Add(ErrorCloseButton);

            footer.Child = footerGrid;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);
            return page;
        }

        private Grid BuildFinishPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(22, 18, 22, 12)
            };
            var stack = new StackPanel();

            SolidColorBrush okAccent, okBg, okBorder, okText;
            SetupTheme.GetToneBrushes(WizardTone.Success, out okAccent, out okBg, out okBorder, out okText);
            FinishHeadlineText = new TextBlock
            {
                Text = "AHU 校园网助手已完成安全卸载",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = okText,
                TextWrapping = TextWrapping.Wrap
            };
            stack.Children.Add(new Border
            {
                Background = okBg,
                BorderBrush = okBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16, 12, 16, 12),
                Margin = new Thickness(0, 0, 0, 12),
                Child = FinishHeadlineText
            });

            FinishSummaryBox = new TextBox
            {
                Height = 200,
                IsReadOnly = true,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                FontFamily = SetupTheme.UiFont,
                FontSize = 12.5,
                Background = SetupTheme.CardBg,
                BorderBrush = SetupTheme.CardBorder,
                Padding = new Thickness(12, 10, 12, 10),
                Margin = new Thickness(0, 0, 0, 12)
            };
            stack.Children.Add(FinishSummaryBox);

            FinishResidualsText = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap };
            FinishResidualsBanner = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(12, 10, 12, 10),
                Visibility = Visibility.Collapsed,
                Child = FinishResidualsText
            };
            stack.Children.Add(FinishResidualsBanner);

            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            var footer = CreateFooter();
            var footerGrid = new Grid();
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            FinishCloseButton = SetupTheme.CreateButton("完成", true, 112);
            FinishCloseButton.Click += (s, e) =>
            {
                FinalExitCode = 0;
                Close();
            };
            Grid.SetColumn(FinishCloseButton, 1);
            footerGrid.Children.Add(FinishCloseButton);
            footer.Child = footerGrid;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);
            return page;
        }

        private void SwitchPage(string name)
        {
            CurrentPageName = name;
            ConfigPage.Visibility = name == "Config" ? Visibility.Visible : Visibility.Collapsed;
            ProgressPage.Visibility = name == "Progress" ? Visibility.Visible : Visibility.Collapsed;
            ErrorPage.Visibility = name == "Error" ? Visibility.Visible : Visibility.Collapsed;
            FinishPage.Visibility = name == "Finish" ? Visibility.Visible : Visibility.Collapsed;
            int stepIdx = name == "Config" ? 0 : (name == "Finish" ? 2 : 1);
            SetupTheme.UpdateStepBar(stepIdx, name == "Error", StepDots, StepNums, StepTexts);
        }

        private void InitializeUninstallEnvironment()
        {
            suppressEvents = true;
            try
            {
                string ver = PowerShellInstallBridge.QueryAppVersion(moduleRoot);
                VersionBadgeText.Text = "v" + ver + " · 安全卸载";

                var discovered = PowerShellInstallBridge.DiscoverInstallations(
                    moduleRoot,
                    options.DesktopDirectory,
                    options.StartMenuDirectory);

                DiscoveredRootsCombo.Items.Clear();
                foreach (DiscoveredInstallInfo d in discovered)
                {
                    if (!String.IsNullOrWhiteSpace(d.RootPath))
                    {
                        DiscoveredRootsCombo.Items.Add(d.RootPath);
                    }
                }

                if (String.IsNullOrWhiteSpace(resolvedTargetRoot))
                {
                    DiscoveredInstallInfo modern = discovered.FirstOrDefault(x => !x.IsLegacyCampusAutoLogin);
                    if (modern != null)
                    {
                        resolvedTargetRoot = modern.RootPath;
                    }
                    else if (discovered.Count > 0)
                    {
                        resolvedTargetRoot = discovered[0].RootPath;
                    }
                    else
                    {
                        string lad = Environment.GetEnvironmentVariable("LOCALAPPDATA");
                        if (String.IsNullOrWhiteSpace(lad))
                        {
                            lad = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                        }
                        resolvedTargetRoot = Path.Combine(lad, "AHUCampusHelper");
                    }
                    MultiInstanceRow.Visibility = DiscoveredRootsCombo.Items.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
                    if (DiscoveredRootsCombo.Items.Count > 0)
                    {
                        DiscoveredRootsCombo.SelectedItem = resolvedTargetRoot;
                    }
                }
                else
                {
                    MultiInstanceRow.Visibility = Visibility.Collapsed;
                }
            }
            finally
            {
                suppressEvents = false;
            }
            RefreshInspectionAndUi();
        }

        private void OnOptionChanged(object sender, RoutedEventArgs e)
        {
            if (suppressEvents) return;
            UpdateOptionScopeUi();
        }

        internal void RefreshInspectionAndUi()
        {
            if (!moduleAvailable) return;
            currentInspection = PowerShellInstallBridge.InspectUninstall(
                moduleRoot,
                resolvedTargetRoot,
                options.TaskName,
                options.RunValueName,
                options.UninstallKeyName,
                options.DesktopDirectory,
                options.StartMenuDirectory);

            TargetRootText.Text = !String.IsNullOrWhiteSpace(currentInspection.NormalizedRoot)
                ? currentInspection.NormalizedRoot
                : (resolvedTargetRoot ?? "");

            if (!currentInspection.CanUninstall)
            {
                ApplyTone(OwnershipBanner, OwnershipStatusText, WizardTone.Danger, "安全预检未通过：" + currentInspection.BlockReason);
                DetectedSummaryText.Text = "未对任何文件、进程或系统注册信息做更改。";
                UpdateOptionScopeUi();
                return;
            }

            if (!currentInspection.DirectoryExists)
            {
                ApplyTone(OwnershipBanner, OwnershipStatusText, WizardTone.Info, "目标安装目录此前已移除；您仍可继续执行以幂等核查并清理残余的本实例系统入口。");
                DetectedSummaryText.Text = BuildSystemEntriesLine(currentInspection);
            }
            else
            {
                string basisDesc = "已核验归属清单与当前用户 SID";
                WizardTone tone = WizardTone.Success;
                if (currentInspection.ManifestStatus != null && currentInspection.ManifestStatus.StartsWith("Anomalous:", StringComparison.OrdinalIgnoreCase))
                {
                    basisDesc = "归属清单存在异常（" + currentInspection.ManifestStatus + "），已自动拒绝盲信清单并改按本程序内置受控白名单与独立组件特征安全卸载";
                    tone = WizardTone.Warning;
                }
                else if (!String.Equals(currentInspection.OwnershipBasis, "ValidManifest", StringComparison.OrdinalIgnoreCase))
                {
                    basisDesc = "已通过独立程序组件/DPAPI 数据/系统入口特征确认归属（" + currentInspection.OwnershipBasis + "）";
                }
                ApplyTone(OwnershipBanner, OwnershipStatusText, tone, "归属确认通过：" + basisDesc);

                var sb = new StringBuilder();
                sb.Append("检测摘要：");
                if (currentInspection.RunningProcessCount > 0)
                    sb.Append("运行中实例进程 ").Append(currentInspection.RunningProcessCount).Append(" 个（卸载前自动有序停止）；");
                else
                    sb.Append("当前无运行中实例进程；");

                if (currentInspection.HasSavedCredential)
                    sb.Append("已保存 ").Append(currentInspection.AccountCount).Append(" 个加密账号；");
                else
                    sb.Append("无已保存账号；");

                sb.Append(currentInspection.HasWifiTarget ? "含加密 Wi-Fi 配置副本；" : "无加密 Wi-Fi 副本；");
                sb.Append("诊断日志 ").Append(currentInspection.LogFileCount).Append(" 个；");
                sb.Append("升级备份目录 ").Append(currentInspection.BackupDirectoryCount).Append(" 个。\r\n");
                sb.Append(BuildSystemEntriesLine(currentInspection));
                DetectedSummaryText.Text = sb.ToString();
            }

            UpdateOptionScopeUi();
        }

        private static string BuildSystemEntriesLine(UninstallInspectionInfo info)
        {
            var owned = new List<string>();
            var foreign = new List<string>();
            if (info.TaskOwned) owned.Add("计划任务(" + info.TaskName + ")");
            if (info.TaskForeign) foreign.Add("同名无关计划任务(" + info.TaskName + ")");
            if (info.RunOwned) owned.Add("开机自启项(" + info.RunValueName + ")");
            if (info.RunForeign) foreign.Add("同名无关自启项(" + info.RunValueName + ")");
            if (info.UninstallRegOwned) owned.Add("Windows 已安装的应用注册项");
            if (info.UninstallRegForeign) foreign.Add("其他位置的应用注册项");
            if (info.DesktopShortcutOwned) owned.Add("桌面快捷方式");
            if (info.DesktopShortcutForeign) foreign.Add("外部桌面快捷方式");
            if (info.StartMenuShortcutOwned || info.StartMenuUninstallOwned) owned.Add("开始菜单入口");
            if (info.StartMenuShortcutForeign || info.StartMenuUninstallForeign) foreign.Add("外部开始菜单快捷方式");

            string s = "本实例关联系统入口：" + (owned.Count > 0 ? String.Join("、", owned.ToArray()) : "无");
            if (foreign.Count > 0)
            {
                s += "；检测到外部非归属同名项（将严格保护不删除）：" + String.Join("、", foreign.ToArray());
            }
            return s;
        }

        private void UpdateOptionScopeUi()
        {
            bool retainMode = ModeRetainRadio.IsChecked == true;
            RetainOptionsPanel.Visibility = retainMode ? Visibility.Visible : Visibility.Collapsed;

            bool keepAcct = retainMode && KeepAccountCheckBox.IsChecked == true;
            bool keepLogs = retainMode && KeepLogsCheckBox.IsChecked == true;

            var sb = new StringBuilder();
            sb.Append("本次删除范围预览：\r\n");
            sb.Append("• 清理：程序文件与私有依赖、WebView2 同根认证缓存（cache\\）、运行状态与命令账本、临时文件、所有升级备份内的程序及敏感密码副本、本实例经核验的系统入口与卸载器自身。\r\n");
            if (!keepAcct && !keepLogs)
            {
                sb.Append("• 用户数据与日志：一并彻底清除已保存的 DPAPI 校园网账号、加密 Wi-Fi 配置、设置（config.json）与全部诊断日志；若目录内无其他个人文件则自动移除空安装目录。");
                ApplyTone(ScopePreviewBanner, ScopeDynamicText, WizardTone.Info, sb.ToString());
            }
            else
            {
                var keptParts = new List<string>();
                if (keepAcct) keptParts.Add("当前生效的校园网加密账号（credential.xml）、加密 Wi-Fi 副本（wifi-target.bin）与设置（config.json）");
                if (keepLogs) keptParts.Add("运行与连接记录日志（campus-*.log*）");
                sb.Append("• 按您选择保留：").Append(String.Join("、", keptParts.ToArray()))
                    .Append("（安装目录将安全保留，不会被间接清空；历史备份中的旧凭据副本仍会被彻底清除）。");
                ApplyTone(ScopePreviewBanner, ScopeDynamicText, WizardTone.Success, sb.ToString());
            }

            bool canStart = moduleAvailable &&
                currentInspection != null &&
                currentInspection.CanUninstall &&
                ConfirmUninstallCheckBox.IsChecked == true;
            StartUninstallButton.IsEnabled = canStart;
        }

        private void ShowUninstallErrorState(string headline, string codeBadge, string detail, bool allowRetry)
        {
            SetupTheme.ApplyToneDynamic(ErrorBannerCard, ErrorHeadlineText, WizardTone.Danger, headline ?? "卸载未完成");
            SetupTheme.ApplyToneDynamic(null, ErrorCodeBadgeText, WizardTone.Danger, codeBadge ?? "");
            ErrorDetailBox.Text = detail ?? "";
            RetryFromErrorButton.Visibility = allowRetry ? Visibility.Visible : Visibility.Collapsed;
            SwitchPage("Error");
        }

        private void OnStartUninstallClicked(object sender, RoutedEventArgs e)
        {
            if (isUninstalling || currentInspection == null || !currentInspection.CanUninstall) return;
            if (ConfirmUninstallCheckBox.IsChecked != true) return;

            string targetRoot = currentInspection.NormalizedRoot;
            string taskName = !String.IsNullOrWhiteSpace(options.TaskName) ? options.TaskName : currentInspection.TaskName;
            string runName = !String.IsNullOrWhiteSpace(options.RunValueName) ? options.RunValueName : currentInspection.RunValueName;
            bool retainMode = ModeRetainRadio.IsChecked == true;
            bool keepAcct = retainMode && KeepAccountCheckBox.IsChecked == true;
            bool keepLogs = retainMode && KeepLogsCheckBox.IsChecked == true;
            bool completeRemoval = !keepAcct && !keepLogs;

            bool wantRemoveUninstallReg = !options.NoUninstallEntry && (
                options.RemoveUninstallEntry ||
                !String.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("CAMPUS_INSTALL_MOCK_STATE_DIR")) ||
                (String.IsNullOrWhiteSpace(options.DesktopDirectory) && String.IsNullOrWhiteSpace(options.StartMenuDirectory) && !options.NoShortcuts));

            isUninstalling = true;
            canCancelCurrentStep = true;
            UninstallProgressBar.Value = 4;
            ProgressPercentText.Text = "4%";
            ProgressStageText.Text = "正在初始化安全卸载事务...";
            ProgressLogBox.Text = "[" + DateTime.Now.ToString("HH:mm:ss") + "] 开始卸载目录：" + targetRoot + "\r\n";
            ProgressCancelButton.IsEnabled = true;
            ProgressCancelButton.Content = "取消卸载";
            SwitchPage("Progress");

            activeProgressBridge = new WizardProgressBridge((pct, msg, allowCancel) =>
            {
                Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(() =>
                {
                    int clamped = Math.Max(0, Math.Min(100, pct));
                    UninstallProgressBar.Value = clamped;
                    ProgressPercentText.Text = clamped.ToString(CultureInfo.InvariantCulture) + "%";
                    ProgressStageText.Text = msg;
                    canCancelCurrentStep = allowCancel;
                    if (!allowCancel)
                    {
                        ProgressCancelButton.IsEnabled = false;
                    }
                    else if (!activeProgressBridge.IsCancelRequested)
                    {
                        ProgressCancelButton.IsEnabled = true;
                    }
                    ProgressLogBox.AppendText("[" + DateTime.Now.ToString("HH:mm:ss") + "] " + msg + "\r\n");
                    ProgressLogBox.ScrollToEnd();
                }));
            });

            WizardProgressBridge bridgeRef = activeProgressBridge;
            Thread worker = new Thread(() =>
            {
                UninstallExecutionOutcome outcome = PowerShellInstallBridge.ExecuteUninstall(
                    moduleRoot,
                    targetRoot,
                    taskName,
                    runName,
                    options.UninstallKeyName,
                    completeRemoval,
                    keepAcct,
                    keepLogs,
                    options.NoShortcuts,
                    wantRemoveUninstallReg,
                    options.NoUninstallEntry,
                    options.DesktopDirectory,
                    options.StartMenuDirectory,
                    options.SkipSelfSetupExe,
                    bridgeRef);

                Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(() =>
                {
                    OnUninstallFinished(outcome);
                }));
            });
            worker.SetApartmentState(ApartmentState.STA);
            worker.IsBackground = true;
            worker.Start();
        }

        private void OnProgressCancelClicked(object sender, RoutedEventArgs e)
        {
            if (activeProgressBridge != null && canCancelCurrentStep)
            {
                activeProgressBridge.RequestCancel();
                ProgressCancelButton.IsEnabled = false;
                ProgressCancelButton.Content = "正在取消...";
                ProgressStageText.Text = "正在安全中止卸载操作，保持现有文件与系统入口原状...";
            }
        }

        private void OnUninstallFinished(UninstallExecutionOutcome outcome)
        {
            isUninstalling = false;
            canCancelCurrentStep = false;
            LastOutcome = outcome;

            if (outcome.Cancelled)
            {
                FinalExitCode = 0;
                HeaderSubtitleText.Text = "操作已安全取消 · 原有文件与系统入口保持原状";
                SwitchPage("Config");
                RefreshInspectionAndUi();
                ApplyTone(OwnershipBanner, OwnershipStatusText, WizardTone.Info, "您已取消本次卸载操作，原有程序文件、账号数据与卸载入口均未删除。");
                return;
            }

            if (!outcome.Succeeded)
            {
                FinalExitCode = outcome.ExitCode;
                HeaderSubtitleText.Text = "卸载未完成 · 未半途破坏卸载重试入口";
                ShowUninstallErrorState(
                    "卸载遇到占用或权限限制，已安全中止",
                    "[ERROR_CODE: " + outcome.ErrorCode + "] (ExitCode=" + outcome.ExitCode + ")",
                    outcome.ErrorMessage + "\r\n\r\n处理后可直接点击下方“返回并重试”，或稍后通过 Windows“已安装的应用”、开始菜单及安装目录重试卸载。",
                    true);
                return;
            }

            FinalExitCode = 0;
            bool hasResiduals = (outcome.ResidualItems != null && outcome.ResidualItems.Length > 0) ||
                                (outcome.PreservedEntries != null && outcome.PreservedEntries.Length > 0);
            bool deferredCmdSelfDelete = !outcome.RemovedEmptyRootDirectory &&
                                         !outcome.AlreadyRemoved &&
                                         (outcome.ResidualItems == null || outcome.ResidualItems.Length == 0) &&
                                         (PowerShellInstallBridge.IsMatchingCmdWrapperTarget(outcome.RootPath) || options.SkipSelfSetupExe);
            bool effectivelyRemovedRoot = outcome.RemovedEmptyRootDirectory || deferredCmdSelfDelete;
            HeaderSubtitleText.Text = "安全卸载已完成 · 无关内容与系统环境零误删";
            FinishHeadlineText.Text = effectivelyRemovedRoot
                ? "AHU 校园网助手已完整彻底卸载"
                : (outcome.AlreadyRemoved
                    ? "目标目录此前已移除，已完成系统入口幂等清理"
                    : "AHU 校园网助手已完成安全卸载（保留项已列出原因）");

            var sb = new StringBuilder();
            sb.Append("目标卸载目录：").Append(outcome.RootPath).Append("\r\n");
            sb.Append("目录最终状态：").Append(
                outcome.RemovedEmptyRootDirectory ? "已确认归属并完整移除空目录"
                : (deferredCmdSelfDelete ? "已确认归属，关闭本窗口后将随卸载程序一并自动移除空目录"
                : (outcome.AlreadyRemoved ? "此前已移除（本次重复执行幂等完成）" : "目录内存在按选择保留或受保护的文件，目录已保留"))).Append("\r\n");
            sb.Append("已清理归属文件数：").Append(outcome.DeletedFileCount).Append(" 项");
            if (outcome.CleanedBackupCount > 0)
                sb.Append("；已清除升级备份目录（含旧凭据副本）：").Append(outcome.CleanedBackupCount).Append(" 个");
            if (outcome.CleanedCache)
                sb.Append("；已清理同根认证缓存（cache\\）");
            sb.Append("\r\n");
            sb.Append("账号与设置处理：").Append(outcome.KeptAccountAndSettings ? "按您选择保留当前账号凭据与设置（历史备份内旧凭据已清除）" : "已彻底清除 DPAPI 账号、加密 Wi-Fi 副本与设置").Append("\r\n");
            sb.Append("运行与诊断日志：").Append(outcome.KeptLogs ? "已保留" : "已清理本程序归属日志").Append("\r\n");
            sb.Append("系统入口状态：计划任务=").Append(outcome.TaskStatus)
                .Append("，自启项=").Append(outcome.RunStatus)
                .Append("，应用注册=").Append(outcome.UninstallRegistryStatus)
                .Append("，桌面快捷方式=").Append(outcome.DesktopShortcutStatus)
                .Append("，开始菜单=").Append(outcome.StartMenuShortcutStatus);
            FinishSummaryBox.Text = sb.ToString();

            if (hasResiduals)
            {
                var rSb = new StringBuilder();
                rSb.Append("保留与保护明细（零误删说明）：\r\n");
                if (outcome.ResidualItems != null)
                {
                    foreach (UninstallResidualItemInfo ri in outcome.ResidualItems)
                    {
                        rSb.Append("• ").Append(ri.Name).Append("：").Append(ri.Reason).Append("\r\n");
                    }
                }
                if (outcome.PreservedEntries != null)
                {
                    foreach (string pe in outcome.PreservedEntries)
                    {
                        rSb.Append("• ").Append(pe).Append("\r\n");
                    }
                }
                FinishResidualsBanner.Visibility = Visibility.Visible;
                ApplyTone(FinishResidualsBanner, FinishResidualsText, WizardTone.Info, rSb.ToString().TrimEnd());
            }
            else
            {
                FinishResidualsBanner.Visibility = Visibility.Collapsed;
            }

            SwitchPage("Finish");
        }

        private void OnWindowClosing(object sender, System.ComponentModel.CancelEventArgs e)
        {
            if (isUninstalling)
            {
                e.Cancel = true;
                if (canCancelCurrentStep && activeProgressBridge != null && !activeProgressBridge.IsCancelRequested)
                {
                    OnProgressCancelClicked(this, new RoutedEventArgs());
                }
            }
        }
    }

    internal static class UpgradeStageGuard
    {
        private static readonly Regex SemVerPattern = new Regex(@"\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z", RegexOptions.Compiled);
        private static readonly Regex StageLeafPattern = new Regex(@"\AAHU-UpdateStage-[0-9a-f]{32}\z", RegexOptions.Compiled);

        internal static bool IsReparsePoint(string path)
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

        internal static Version TryParseSemVer(string text)
        {
            string s = (text ?? "").Trim();
            if (!SemVerPattern.IsMatch(s)) return null;
            Version v;
            return Version.TryParse(s, out v) ? v : null;
        }

        internal static Version ReadBinaryReleaseVersion(string exePath)
        {
            if (String.IsNullOrWhiteSpace(exePath) || !File.Exists(exePath) || IsReparsePoint(exePath)) return null;
            try
            {
                using (var fs = new FileStream(exePath, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    if (fs.Length < 256 || fs.Length > 64L * 1024 * 1024) return null;
                    using (var br = new BinaryReader(fs, Encoding.ASCII, true))
                    {
                        if (br.ReadUInt16() != 0x5A4D) return null;
                        fs.Seek(0x3C, SeekOrigin.Begin);
                        int peOffset = br.ReadInt32();
                        if (peOffset < 0x40 || peOffset > fs.Length - 248) return null;
                        fs.Seek(peOffset, SeekOrigin.Begin);
                        if (br.ReadUInt32() != 0x00004550) return null;
                    }
                }
                return TryParseSemVer(FileVersionInfo.GetVersionInfo(exePath).ProductVersion);
            }
            catch { return null; }
        }

        private static bool PathsOverlap(string a, string b)
        {
            if (String.IsNullOrWhiteSpace(a) || String.IsNullOrWhiteSpace(b)) return false;
            try
            {
                string na = Path.GetFullPath(a).TrimEnd('\\', '/');
                string nb = Path.GetFullPath(b).TrimEnd('\\', '/');
                return String.Equals(na, nb, StringComparison.OrdinalIgnoreCase) ||
                    na.StartsWith(nb + "\\", StringComparison.OrdinalIgnoreCase) ||
                    nb.StartsWith(na + "\\", StringComparison.OrdinalIgnoreCase);
            }
            catch { return true; }
        }

        private const string SelfCleanStageScript =
            "$ErrorActionPreference='SilentlyContinue';" +
            "$rawPid=$env:CAMPUS_STAGE_WAIT_PID;" +
            "$rawDir=$env:CAMPUS_STAGE_CLEAN_DIR;" +
            "if([string]::IsNullOrWhiteSpace($rawDir)){exit 0};" +
            "$p=0;" +
            "if([int]::TryParse($rawPid,[ref]$p) -and $p -gt 0){" +
            "for($i=0;$i -lt 100;$i++){if(-not (Get-Process -Id $p -ErrorAction SilentlyContinue)){break};Start-Sleep -Milliseconds 100}};" +
            "try{$t=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\\','/');$s=[IO.Path]::GetFullPath($rawDir).TrimEnd('\\','/')}catch{exit 0};" +
            "$par=[IO.Path]::GetDirectoryName($s);" +
            "$leaf=[IO.Path]::GetFileName($s);" +
            "if([string]::IsNullOrEmpty($par) -or -not [string]::Equals($par.TrimEnd('\\','/'),$t,[StringComparison]::OrdinalIgnoreCase)){exit 0};" +
            "if([string]::IsNullOrEmpty($leaf) -or $leaf -cnotmatch '\\AAHU-UpdateStage-[0-9a-f]{32}\\z'){exit 0};" +
            "function Test-NoReparse([string]$path){try{" +
            "$full=[IO.Path]::GetFullPath($path).TrimEnd('\\','/');" +
            "$root=[IO.Path]::GetPathRoot($full);" +
            "if([string]::IsNullOrEmpty($root)){return $false};" +
            "$rel=$full.Substring($root.Length).Trim('\\','/');" +
            "$cur=$root.TrimEnd('\\','/')+'\\';" +
            "if(-not [string]::IsNullOrEmpty($rel)){" +
            "foreach($seg in $rel.Split([char[]]@('\\','/'),[StringSplitOptions]::RemoveEmptyEntries)){" +
            "$cur=[IO.Path]::Combine($cur,$seg);" +
            "if(([IO.File]::Exists($cur) -or [IO.Directory]::Exists($cur)) -and (([IO.File]::GetAttributes($cur) -band [IO.FileAttributes]::ReparsePoint) -ne 0)){return $false}" +
            "}};" +
            "return $true}catch{return $false}};" +
            "function Clear-Safe([string]$d){" +
            "if(-not [IO.Directory]::Exists($d)){return};" +
            "if(-not (Test-NoReparse $d)){return};" +
            "foreach($f in [IO.Directory]::GetFiles($d)){" +
            "$a=[IO.File]::GetAttributes($f);" +
            "if(($a -band [IO.FileAttributes]::ReparsePoint) -eq 0){" +
            "if(($a -band [IO.FileAttributes]::ReadOnly) -ne 0){[IO.File]::SetAttributes($f,$a -band (-bnot [IO.FileAttributes]::ReadOnly))};" +
            "[IO.File]::Delete($f)}};" +
            "foreach($c in [IO.Directory]::GetDirectories($d)){Clear-Safe $c};" +
            "if((Test-NoReparse $d) -and [IO.Directory]::GetFileSystemEntries($d).Length -eq 0){[IO.Directory]::Delete($d,$false)}};" +
            "for($i=0;$i -lt 30;$i++){" +
            "if(-not [IO.Directory]::Exists($s)){break};" +
            "if(-not (Test-NoReparse $s)){break};" +
            "Clear-Safe $s;" +
            "if(-not [IO.Directory]::Exists($s)){break};" +
            "Start-Sleep -Milliseconds 120}";

        internal static bool IsOwnedStageDirectoryPath(string stageDir, string upgradeTarget)
        {
            if (String.IsNullOrWhiteSpace(stageDir)) return false;
            try
            {
                string tempRoot = Path.GetFullPath(Path.GetTempPath()).TrimEnd('\\', '/');
                string norm = Path.GetFullPath(stageDir).TrimEnd('\\', '/');
                if (norm.Length <= tempRoot.Length + 1) return false;
                string parentDir = Path.GetDirectoryName(norm);
                if (String.IsNullOrEmpty(parentDir) ||
                    !String.Equals(parentDir.TrimEnd('\\', '/'), tempRoot, StringComparison.OrdinalIgnoreCase))
                    return false;
                string leaf = Path.GetFileName(norm);
                if (String.IsNullOrEmpty(leaf) || !StageLeafPattern.IsMatch(leaf)) return false;
                if (File.Exists(norm)) return false;
                if (Directory.Exists(norm) && IsReparsePoint(norm)) return false;
                if (HasReparsePointInPath(norm)) return false;
                if (!String.IsNullOrWhiteSpace(upgradeTarget) && PathsOverlap(norm, upgradeTarget)) return false;
                return true;
            }
            catch { return false; }
        }

        private static void DeleteUnlockedContents(string dir)
        {
            if (!Directory.Exists(dir) || HasReparsePointInPath(dir)) return;
            try
            {
                foreach (string file in Directory.GetFiles(dir))
                {
                    if (IsReparsePoint(file)) continue;
                    try
                    {
                        FileAttributes attrs = File.GetAttributes(file);
                        if ((attrs & FileAttributes.ReadOnly) != 0)
                            File.SetAttributes(file, attrs & ~FileAttributes.ReadOnly);
                        File.Delete(file);
                    }
                    catch { }
                }
                foreach (string sub in Directory.GetDirectories(dir))
                {
                    if (IsReparsePoint(sub)) continue;
                    DeleteUnlockedContents(sub);
                }
                try
                {
                    if (!HasReparsePointInPath(dir) && Directory.GetFileSystemEntries(dir).Length == 0)
                        Directory.Delete(dir, false);
                }
                catch { }
            }
            catch { }
        }

        internal static string CleanupStageDirectory(string stageDir, string upgradeTarget, string selfExePath)
        {
            if (String.IsNullOrWhiteSpace(stageDir)) return "NotRequested";
            if (!IsOwnedStageDirectoryPath(stageDir, upgradeTarget)) return "SkippedUnowned";
            string normStage = Path.GetFullPath(stageDir).TrimEnd('\\', '/');
            if (!Directory.Exists(normStage)) return "Cleaned";

            DeleteUnlockedContents(normStage);
            if (!Directory.Exists(normStage)) return "Cleaned";

            if (!String.IsNullOrWhiteSpace(selfExePath))
            {
                string normExe = Path.GetFullPath(selfExePath);
                if (normExe.StartsWith(normStage + "\\", StringComparison.OrdinalIgnoreCase))
                {
                    int selfPid = Process.GetCurrentProcess().Id;
                    string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(SelfCleanStageScript));
                    string ps51 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32\\WindowsPowerShell\\v1.0\\powershell.exe");
                    if (File.Exists(ps51))
                    {
                        try
                        {
                            PowerShellInstallBridge.SanitizePs51ModulePath();
                            var psi = new ProcessStartInfo(ps51, "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + encoded);
                            psi.UseShellExecute = false;
                            psi.CreateNoWindow = true;
                            psi.WorkingDirectory = Environment.SystemDirectory;
                            psi.EnvironmentVariables["CAMPUS_STAGE_CLEAN_DIR"] = normStage;
                            psi.EnvironmentVariables["CAMPUS_STAGE_WAIT_PID"] = selfPid.ToString(CultureInfo.InvariantCulture);
                            Process.Start(psi);
                            return "ScheduledSelfClean";
                        }
                        catch { }
                    }
                }
            }
            return Directory.Exists(normStage) ? "PartialCleanup" : "Cleaned";
        }
    }

    internal sealed class OneClickUpgradeWindow : Window
    {
        private readonly SetupOptionsContext options;
        private readonly PackagePrecheckResult precheck;

        internal TextBlock HeaderSubtitleText;
        private TextBlock VersionBadgeText;
        private Border[] StepDots;
        private TextBlock[] StepNums;
        private TextBlock[] StepTexts;

        private Grid ProgressPage;
        private Grid ErrorPage;
        private Grid FinishPage;

        internal TextBlock ProgressTitleText;
        internal ProgressBar UpgradeProgressBar;
        internal TextBlock ProgressPercentText;
        internal TextBlock ProgressStageText;
        internal TextBox ProgressLogBox;
        internal Border ProgressFooterBar;
        internal Button ProgressCancelButton;

        internal Border ErrorBannerCard;
        internal TextBlock ErrorHeadlineText;
        internal TextBlock ErrorCodeBadgeText;
        internal TextBox ErrorDetailBox;
        internal CheckBox RestoreOldTrayCheckBox;
        internal Button RetryUpgradeButton;
        internal Button ErrorCloseButton;

        internal TextBlock FinishHeadlineText;
        internal TextBox FinishSummaryBox;
        internal Border FinishNoticesBanner;
        internal TextBlock FinishNoticesText;
        internal Button FinishCloseButton;

        private WizardProgressBridge activeProgressBridge;
        private bool isUpgrading;
        private bool canCancelCurrentStep;
        internal string CurrentPageName;
        internal int FinalExitCode;
        internal InstallExecutionOutcome LastOutcome;
        internal UpgradeTargetPlanInfo LastPlan;
        internal string PreviousVersionText;
        internal string NewVersionText;
        internal bool EffectiveRestoreWorker;
        internal bool LaunchedNewTray;
        internal bool RestoredOldTray;

        internal OneClickUpgradeWindow(SetupOptionsContext ctx, PackagePrecheckResult pkgCheck)
        {
            options = ctx;
            precheck = pkgCheck;
            CurrentPageName = "Progress";
            FinalExitCode = 0;
            PreviousVersionText = "";
            NewVersionText = "";

            Title = "AHU 校园网助手 一键升级";
            Width = 640;
            Height = 560;
            MinWidth = 560;
            MinHeight = 460;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            SetupTheme.RegisterWindow(this);

            TryApplyIcon();
            BuildVisualTree();
            Closing += OnWindowClosing;

            if (!precheck.IsValid)
            {
                FinalExitCode = precheck.ExitCode;
                ShowErrorState(
                    WizardTone.Danger,
                    precheck.Headline,
                    "[ERROR_CODE: " + precheck.ErrorCode + "] (ExitCode=" + precheck.ExitCode + ")",
                    precheck.DetailMessage,
                    false);
            }
            else
            {
                Loaded += OnWindowLoaded;
            }
        }

        private void TryApplyIcon()
        {
            try
            {
                string exePath = Assembly.GetExecutingAssembly().Location;
                if (!String.IsNullOrEmpty(exePath) && File.Exists(exePath))
                {
                    using (System.Drawing.Icon ico = System.Drawing.Icon.ExtractAssociatedIcon(exePath))
                    {
                        if (ico != null)
                        {
                            ImageSource img = Imaging.CreateBitmapSourceFromHIcon(
                                ico.Handle,
                                Int32Rect.Empty,
                                BitmapSizeOptions.FromEmptyOptions());
                            if (img.CanFreeze) img.Freeze();
                            Icon = img;
                        }
                    }
                }
            }
            catch { }
        }

        private static Border CreateFooterBar()
        {
            return SetupTheme.CreateFooterSurface();
        }

        private void BuildVisualTree()
        {
            var rootGrid = new Grid();
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var headerBorder = SetupTheme.CreateBrandHeaderBanner(
                Icon,
                "AHU 校园网助手 一键原地升级",
                "保留原安装位置、多账号凭据、加密 Wi-Fi 配置、设置与系统入口 · 失败自动无损回滚",
                String.IsNullOrWhiteSpace(options.ExpectedVersion) ? "一键升级" : ("v" + options.ExpectedVersion),
                false,
                true,
                out HeaderSubtitleText,
                out VersionBadgeText);
            Grid.SetRow(headerBorder, 0);
            rootGrid.Children.Add(headerBorder);

            var stepBar = SetupTheme.CreateStepBar(
                new[] { "核验备妥", "原地升级", "恢复运行" },
                true,
                out StepDots,
                out StepNums,
                out StepTexts);
            Grid.SetRow(stepBar, 1);
            rootGrid.Children.Add(stepBar);

            var pageHost = new Grid();
            ProgressPage = BuildProgressPage();
            ErrorPage = BuildErrorPage();
            FinishPage = BuildFinishPage();

            pageHost.Children.Add(ProgressPage);
            pageHost.Children.Add(ErrorPage);
            pageHost.Children.Add(FinishPage);
            Grid.SetRow(pageHost, 2);
            rootGrid.Children.Add(pageHost);

            Content = rootGrid;
            SetupTheme.BindDynamicTree(rootGrid);
            SwitchToPage("Progress");
        }

        private Grid BuildProgressPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var cardInner = new Grid();
            cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            cardInner.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            cardInner.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            ProgressTitleText = new TextBlock
            {
                Text = "正在执行一键原地升级...",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = SetupTheme.TextPrimary,
                Margin = new Thickness(0, 0, 0, 12)
            };
            Grid.SetRow(ProgressTitleText, 0);
            cardInner.Children.Add(ProgressTitleText);

            var barGrid = new Grid { Margin = new Thickness(0, 0, 0, 8) };
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            UpgradeProgressBar = new ProgressBar
            {
                Style = SetupTheme.FluentProgressBarStyle,
                Minimum = 0,
                Maximum = 100,
                Value = 0,
                Height = 10
            };
            Grid.SetColumn(UpgradeProgressBar, 0);
            barGrid.Children.Add(UpgradeProgressBar);

            ProgressPercentText = new TextBlock
            {
                Text = "0%",
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(12, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(ProgressPercentText, 1);
            barGrid.Children.Add(ProgressPercentText);
            Grid.SetRow(barGrid, 1);
            cardInner.Children.Add(barGrid);

            ProgressStageText = new TextBlock
            {
                Text = "正在准备升级环境...",
                FontSize = 12,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 8)
            };
            Grid.SetRow(ProgressStageText, 2);
            cardInner.Children.Add(ProgressStageText);

            ProgressLogBox = new TextBox
            {
                IsReadOnly = true,
                MinHeight = 90,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(10, 8, 10, 8),
                FontSize = 11.5
            };
            SetupTheme.StyleTerminalBox(ProgressLogBox);
            Grid.SetRow(ProgressLogBox, 3);
            cardInner.Children.Add(ProgressLogBox);

            var card = SetupTheme.CreateCard(cardInner, new Thickness(16, 12, 16, 12), new Thickness(18, 12, 18, 10));
            Grid.SetRow(card, 0);
            page.Children.Add(card);

            ProgressFooterBar = CreateFooterBar();
            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            ProgressCancelButton = SetupTheme.CreateButton("取消升级", false, 106);
            ProgressCancelButton.Click += OnProgressCancelClicked;
            footerPanel.Children.Add(ProgressCancelButton);
            ProgressFooterBar.Child = footerPanel;
            Grid.SetRow(ProgressFooterBar, 1);
            page.Children.Add(ProgressFooterBar);

            return page;
        }

        private Grid BuildErrorPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(22, 20, 22, 16)
            };
            var stack = new StackPanel();

            var bannerInner = new StackPanel();
            ErrorHeadlineText = new TextBlock
            {
                Text = "一键升级未完成",
                FontSize = 15.5,
                FontWeight = FontWeights.SemiBold,
                TextWrapping = TextWrapping.Wrap
            };
            ErrorCodeBadgeText = new TextBlock
            {
                Text = "",
                FontFamily = SetupTheme.MonoFont,
                FontSize = 12,
                Margin = new Thickness(0, 4, 0, 0)
            };
            bannerInner.Children.Add(ErrorHeadlineText);
            bannerInner.Children.Add(ErrorCodeBadgeText);

            ErrorBannerCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16, 12, 16, 12),
                Margin = new Thickness(0, 0, 0, 12),
                Child = bannerInner
            };
            stack.Children.Add(ErrorBannerCard);

            var detailInner = new StackPanel();
            detailInner.Children.Add(new TextBlock
            {
                Text = "详细原因与处理建议（可选中复制）：",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 0, 0, 8)
            });
            ErrorDetailBox = new TextBox
            {
                IsReadOnly = true,
                MinHeight = 165,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Background = SetupTheme.SubtleBg,
                BorderBrush = SetupTheme.DividerBrush,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                FontSize = 12.5
            };
            detailInner.Children.Add(ErrorDetailBox);
            detailInner.Children.Add(new TextBlock
            {
                Text = "安全保护提示：原有版本程序、多账号凭据、加密 Wi-Fi 配置、个人设置、日志及系统入口已保持完整或已自动无损回滚，临时升级文件将在关闭后安全清理。",
                FontSize = 12,
                Foreground = SetupTheme.TextSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 10, 0, 0)
            });

            RestoreOldTrayCheckBox = new CheckBox
            {
                Style = SetupTheme.FluentToggleCheckStyle,
                Content = "关闭时恢复启动旧版校园网助手（保持升级前的后台自动连接状态）",
                IsChecked = !options.ForceNoLaunch,
                Visibility = Visibility.Collapsed,
                Margin = new Thickness(0, 12, 0, 2),
                FontWeight = FontWeights.SemiBold
            };
            detailInner.Children.Add(RestoreOldTrayCheckBox);
            stack.Children.Add(SetupTheme.CreateCard(detailInner, new Thickness(16, 14, 16, 14), new Thickness(0)));

            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            var footer = CreateFooterBar();
            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            RetryUpgradeButton = SetupTheme.CreateButton("重试升级", false, 104);
            RetryUpgradeButton.Margin = new Thickness(0, 0, 10, 0);
            RetryUpgradeButton.Visibility = Visibility.Collapsed;
            RetryUpgradeButton.Click += (s, e) => BeginUpgradeExecution();

            ErrorCloseButton = SetupTheme.CreateButton("关闭", true, 96);
            ErrorCloseButton.Click += OnErrorCloseClicked;

            footerPanel.Children.Add(RetryUpgradeButton);
            footerPanel.Children.Add(ErrorCloseButton);
            footer.Child = footerPanel;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);

            return page;
        }

        private Grid BuildFinishPage()
        {
            var page = new Grid();
            page.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(22, 20, 22, 16)
            };
            var stack = new StackPanel();

            SolidColorBrush okAcc, okBg, okBorder, okText;
            SetupTheme.GetToneBrushes(WizardTone.Success, out okAcc, out okBg, out okBorder, out okText);
            FinishHeadlineText = new TextBlock
            {
                Text = "已完成一键升级",
                FontSize = 15.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = okText
            };
            var okBanner = new Border
            {
                Background = okBg,
                BorderBrush = okBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16, 12, 16, 12),
                Margin = new Thickness(0, 0, 0, 12),
                Child = FinishHeadlineText
            };
            stack.Children.Add(okBanner);

            var summaryInner = new StackPanel();
            summaryInner.Children.Add(new TextBlock
            {
                Text = "升级结果与保留摘要：",
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 0, 0, 8)
            });
            FinishSummaryBox = new TextBox
            {
                IsReadOnly = true,
                MinHeight = 185,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Background = SetupTheme.SubtleBg,
                BorderBrush = SetupTheme.DividerBrush,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                FontSize = 12.5
            };
            summaryInner.Children.Add(FinishSummaryBox);

            SolidColorBrush warnAcc, warnBg, warnBorder, warnText;
            SetupTheme.GetToneBrushes(WizardTone.Warning, out warnAcc, out warnBg, out warnBorder, out warnText);
            FinishNoticesText = new TextBlock
            {
                Text = "",
                FontSize = 12,
                Foreground = warnText,
                TextWrapping = TextWrapping.Wrap
            };
            FinishNoticesBanner = new Border
            {
                Background = warnBg,
                BorderBrush = warnBorder,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 10, 0, 0),
                Visibility = Visibility.Collapsed,
                Child = FinishNoticesText
            };
            summaryInner.Children.Add(FinishNoticesBanner);

            stack.Children.Add(SetupTheme.CreateCard(summaryInner, new Thickness(16, 14, 16, 14), new Thickness(0)));
            scroll.Content = stack;
            Grid.SetRow(scroll, 0);
            page.Children.Add(scroll);

            var footer = CreateFooterBar();
            var footerPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            FinishCloseButton = SetupTheme.CreateButton("完成", true, 108);
            FinishCloseButton.Click += (s, e) =>
            {
                FinalExitCode = 0;
                Close();
            };
            footerPanel.Children.Add(FinishCloseButton);
            footer.Child = footerPanel;
            Grid.SetRow(footer, 1);
            page.Children.Add(footer);

            return page;
        }

        private void SwitchToPage(string pageName)
        {
            CurrentPageName = pageName;
            ProgressPage.Visibility = pageName == "Progress" ? Visibility.Visible : Visibility.Collapsed;
            ErrorPage.Visibility = pageName == "Error" ? Visibility.Visible : Visibility.Collapsed;
            FinishPage.Visibility = pageName == "Finish" ? Visibility.Visible : Visibility.Collapsed;
            int stepIdx = pageName == "Finish" ? 2 : 1;
            SetupTheme.UpdateStepBar(stepIdx, pageName == "Error", StepDots, StepNums, StepTexts);
        }

        private void AppendLog(int pct, string msg, bool allowCancel)
        {
            Dispatcher.BeginInvoke(new Action(() =>
            {
                UpgradeProgressBar.Value = Math.Max(0, Math.Min(100, pct));
                ProgressPercentText.Text = pct.ToString(CultureInfo.InvariantCulture) + "%";
                ProgressStageText.Text = msg;
                canCancelCurrentStep = allowCancel;
                ProgressCancelButton.IsEnabled = allowCancel && (activeProgressBridge == null || !activeProgressBridge.IsCancelRequested);
                if (!String.IsNullOrWhiteSpace(msg))
                {
                    ProgressLogBox.AppendText("[" + DateTime.Now.ToString("HH:mm:ss") + "] " + msg + "\r\n");
                    ProgressLogBox.ScrollToEnd();
                }
            }));
        }

        private void OnWindowLoaded(object sender, RoutedEventArgs e)
        {
            Loaded -= OnWindowLoaded;
            BeginUpgradeExecution();
        }

        internal void BeginUpgradeExecution()
        {
            if (isUpgrading) return;
            isUpgrading = true;
            canCancelCurrentStep = true;
            FinalExitCode = 0;
            ProgressLogBox.Clear();
            UpgradeProgressBar.Value = 0;
            ProgressPercentText.Text = "0%";
            ProgressStageText.Text = "正在核验新版本安装包与目标目录归属...";
            ProgressCancelButton.IsEnabled = true;
            HeaderSubtitleText.Text = "正在执行一键原地升级 · 失败或取消将自动无损回滚";
            SwitchToPage("Progress");

            activeProgressBridge = new WizardProgressBridge((pct, msg, allowCancel) =>
            {
                int mapped = 25 + (int)Math.Round(Math.Max(0, Math.Min(100, pct)) * 0.70);
                AppendLog(mapped, msg, allowCancel);
            });

            WizardProgressBridge bridge = activeProgressBridge;
            var worker = new Thread(() => RunUpgradeBackground(bridge));
            worker.SetApartmentState(ApartmentState.STA);
            worker.IsBackground = true;
            worker.Start();
        }

        private void WaitForOldTrayExit(int pid, long expectedStartTicks, WizardProgressBridge bridge)
        {
            if (pid <= 0) return;
            AppendLog(18, "正在等待旧版托盘程序安全退出（PID " + pid.ToString(CultureInfo.InvariantCulture) + "）...", true);
            DateTime deadline = DateTime.UtcNow.AddSeconds(12);
            while (DateTime.UtcNow < deadline)
            {
                if (bridge != null && bridge.IsCancelRequested) return;
                Process proc = null;
                try
                {
                    proc = Process.GetProcessById(pid);
                    if (proc.HasExited) return;
                    if (expectedStartTicks > 0)
                    {
                        long actualTicks = proc.StartTime.ToUniversalTime().Ticks;
                        if (Math.Abs(actualTicks - expectedStartTicks) > TimeSpan.TicksPerSecond * 2)
                        {
                            // PID was already recycled by Windows; original Tray has exited.
                            return;
                        }
                    }
                }
                catch (ArgumentException) { return; }
                catch (InvalidOperationException) { return; }
                catch { return; }
                finally
                {
                    if (proc != null) proc.Dispose();
                }
                Thread.Sleep(100);
            }
        }

        private void RunUpgradeBackground(WizardProgressBridge bridge)
        {
            var outcome = new InstallExecutionOutcome();
            try
            {
                AppendLog(5, "正在校验安装包二进制版本与完整性...", true);
                if (String.IsNullOrWhiteSpace(options.UpgradeTarget))
                {
                    FailOutcome(outcome, "INVALID_PARAMETER_OR_CONFLICT", "未指定待升级的目标安装目录（-UpgradeTarget）。");
                    DispatchCompleted(outcome, null, false);
                    return;
                }

                string newTrayPath = Path.Combine(precheck.PayloadRoot, "Tray\\CampusTray.exe");
                Version newVer = UpgradeStageGuard.ReadBinaryReleaseVersion(newTrayPath);
                if (newVer == null)
                {
                    FailOutcome(outcome, "INCOMPLETE_RELEASE_PACKAGE", "新安装包中的 payload\\Tray\\CampusTray.exe 缺少有效正式版本号，已中止一键升级。");
                    DispatchCompleted(outcome, null, false);
                    return;
                }
                NewVersionText = newVer.ToString();
                if (!String.IsNullOrWhiteSpace(options.ExpectedVersion))
                {
                    Version expectedVer = UpgradeStageGuard.TryParseSemVer(options.ExpectedVersion);
                    if (expectedVer == null || expectedVer != newVer)
                    {
                        FailOutcome(outcome, "INCOMPLETE_RELEASE_PACKAGE",
                            "新安装包版本（v" + newVer + "）与预期升级版本（v" + options.ExpectedVersion + "）不一致，已中止一键升级。");
                        DispatchCompleted(outcome, null, false);
                        return;
                    }
                }

                AppendLog(12, "正在检查目标安装目录归属与已启用系统入口...", true);
                UpgradeTargetPlanInfo plan = PowerShellInstallBridge.QueryUpgradeTargetPlan(
                    precheck.PayloadRoot,
                    options.UpgradeTarget,
                    options.TaskName,
                    options.RunValueName,
                    options.UninstallKeyName,
                    options.DesktopDirectory,
                    options.StartMenuDirectory);
                LastPlan = plan;

                if (!plan.CanUpgrade)
                {
                    FailOutcome(outcome, String.IsNullOrWhiteSpace(plan.Code) ? "OWNERSHIP_CONFLICT" : plan.Code, plan.Reason);
                    DispatchCompleted(outcome, plan, false);
                    return;
                }

                Version existingVer = UpgradeStageGuard.TryParseSemVer(plan.BinaryVersion);
                if (existingVer == null) existingVer = UpgradeStageGuard.TryParseSemVer(plan.ManifestVersion);
                PreviousVersionText = existingVer != null ? existingVer.ToString() : "";
                if (existingVer == null)
                {
                    FailOutcome(outcome, "INVALID_PARAMETER_OR_CONFLICT",
                        "目标目录（" + plan.NormalizedRoot + "）未检测到正式版本号（可能为开发构建），已禁用一键原地升级。");
                    DispatchCompleted(outcome, plan, false);
                    return;
                }
                if (newVer <= existingVer)
                {
                    FailOutcome(outcome, "INVALID_PARAMETER_OR_CONFLICT",
                        "目标升级版本（v" + newVer + "）不高于当前已安装版本（v" + existingVer + "），已拦截降级或重复升级。");
                    DispatchCompleted(outcome, plan, false);
                    return;
                }

                if (bridge.IsCancelRequested)
                {
                    FailOutcome(outcome, "USER_CANCELLED", "用户已取消一键升级，原有程序与数据保持不变。");
                    DispatchCompleted(outcome, plan, true);
                    return;
                }

                WaitForOldTrayExit(options.WaitPid, options.WaitProcessStartTicks, bridge);
                if (bridge.IsCancelRequested)
                {
                    FailOutcome(outcome, "USER_CANCELLED", "用户已取消一键升级，原有程序与数据保持不变。");
                    DispatchCompleted(outcome, plan, true);
                    return;
                }

                AppendLog(24, "开始原地升级：v" + existingVer + " -> v" + newVer + "（目标：" + plan.NormalizedRoot + "）", true);

                outcome = PowerShellInstallBridge.ExecuteInstall(
                    precheck.PayloadRoot,
                    precheck.PackageRoot,
                    plan.NormalizedRoot,
                    "",
                    "",
                    "",
                    plan.TaskName,
                    plan.RunValueName,
                    plan.HasDesktopShortcut,
                    plan.HasStartMenuShortcut,
                    plan.HasLoginTask,
                    plan.HasRunStartup,
                    plan.HasUninstallRegistry,
                    false,
                    options.DesktopDirectory,
                    options.StartMenuDirectory,
                    bridge,
                    plan.UninstallKeyName,
                    newVer.ToString(),
                    plan.HasStartMenuUninstallShortcut,
                    false);

                DispatchCompleted(outcome, plan, true);
            }
            catch (Exception ex)
            {
                FailOutcome(outcome, "INSTALL_FAILED", ex.Message);
                DispatchCompleted(outcome, LastPlan, LastPlan != null && LastPlan.CanUpgrade);
            }
        }

        private static void FailOutcome(InstallExecutionOutcome outcome, string code, string message)
        {
            outcome.Succeeded = false;
            outcome.Cancelled = String.Equals(code, "USER_CANCELLED", StringComparison.OrdinalIgnoreCase);
            outcome.ErrorCode = code;
            outcome.ExitCode = PowerShellInstallBridge.MapErrorCodeToExitCode(code);
            outcome.ErrorMessage = message;
        }

        private void DispatchCompleted(InstallExecutionOutcome res, UpgradeTargetPlanInfo plan, bool allowRetry)
        {
            Dispatcher.BeginInvoke(new Action(() => OnUpgradeCompleted(res, plan, allowRetry)));
        }

        private static bool LaunchInstalledTray(string installRoot, bool restoreWorker, bool showWindow, bool alsoStartWorkerDirectly)
        {
            if (String.IsNullOrWhiteSpace(installRoot)) return false;
            string cleanPsPath = String.Join(Path.PathSeparator.ToString(), new[]
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "WindowsPowerShell\\Modules"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WindowsPowerShell\\Modules"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32\\WindowsPowerShell\\v1.0\\Modules")
            });

            if (alsoStartWorkerDirectly && restoreWorker)
            {
                string workerScript = Path.Combine(installRoot, "Worker.ps1");
                string ps51 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32\\WindowsPowerShell\\v1.0\\powershell.exe");
                if (File.Exists(workerScript) && File.Exists(ps51))
                {
                    try
                    {
                        var wPsi = new ProcessStartInfo(ps51, "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + workerScript + "\"");
                        wPsi.UseShellExecute = false;
                        wPsi.CreateNoWindow = true;
                        wPsi.WorkingDirectory = installRoot;
                        wPsi.EnvironmentVariables["PSModulePath"] = cleanPsPath;
                        Process.Start(wPsi);
                    }
                    catch { }
                }
            }

            string trayExe = Path.Combine(installRoot, "Tray\\CampusTray.exe");
            if (!File.Exists(trayExe)) return false;
            try
            {
                var argList = new List<string>();
                if (showWindow) argList.Add("-ShowWindow");
                if (restoreWorker) argList.Add("-StartWorker");
                else argList.Add("-NoAutoStartWorker");
                var psi = new ProcessStartInfo(trayExe, String.Join(" ", argList.ToArray()));
                psi.UseShellExecute = false;
                psi.WorkingDirectory = installRoot;
                psi.EnvironmentVariables["PSModulePath"] = cleanPsPath;
                Process.Start(psi);
                return true;
            }
            catch { return false; }
        }

        private void OnUpgradeCompleted(InstallExecutionOutcome res, UpgradeTargetPlanInfo plan, bool allowRetry)
        {
            isUpgrading = false;
            LastOutcome = res;
            FinalExitCode = res.ExitCode;

            if (!String.IsNullOrEmpty(NewVersionText))
                VersionBadgeText.Text = "v" + NewVersionText;

            EffectiveRestoreWorker = EffectiveRestoreWorker || res.HadWorkerRunning || (options.HasRestoreWorkerRunning && options.RestoreWorkerRunning);

            if (!res.Succeeded)
            {
                WizardTone tone = res.Cancelled ? WizardTone.Warning : WizardTone.Danger;
                string headline = res.Cancelled
                    ? "已取消一键升级，原版本与数据完整保留"
                    : (allowRetry ? "一键升级未完成（已自动无损回滚至原版本）" : "一键升级预检未通过，未改动原安装");
                HeaderSubtitleText.Text = headline;
                bool canOfferOldTray = !options.ForceNoLaunch && plan != null && !String.IsNullOrWhiteSpace(plan.NormalizedRoot) &&
                    File.Exists(Path.Combine(plan.NormalizedRoot, "Tray\\CampusTray.exe"));
                RestoreOldTrayCheckBox.Visibility = canOfferOldTray ? Visibility.Visible : Visibility.Collapsed;
                RestoreOldTrayCheckBox.IsChecked = canOfferOldTray;
                ShowErrorState(
                    tone,
                    headline,
                    "[ERROR_CODE: " + res.ErrorCode + "] (ExitCode=" + res.ExitCode + ")",
                    res.ErrorMessage,
                    allowRetry);
                return;
            }

            AppendLog(100, "升级部署完成，正在恢复运行状态...", false);

            if (!options.ForceNoLaunch && !String.IsNullOrWhiteSpace(res.RootPath))
            {
                LaunchedNewTray = LaunchInstalledTray(res.RootPath, EffectiveRestoreWorker, options.ShowWindowAfterUpgrade, false);
            }

            string verSummary = !String.IsNullOrEmpty(PreviousVersionText)
                ? ("v" + PreviousVersionText + " → v" + (String.IsNullOrEmpty(res.AppVersion) ? NewVersionText : res.AppVersion))
                : ("v" + (String.IsNullOrEmpty(res.AppVersion) ? NewVersionText : res.AppVersion));
            HeaderSubtitleText.Text = "一键升级已完成 · " + verSummary;
            FinishHeadlineText.Text = "已完成一键原地升级（" + verSummary + "）";

            var sb = new StringBuilder();
            sb.AppendLine("安装位置（保持原路径）：" + res.RootPath);
            sb.AppendLine("版本变更：" + verSummary);
            sb.AppendLine("用户数据：已完整保留多账号 DPAPI 凭据、加密 Wi-Fi 配置、个人设置、连接日志与认证账本");
            sb.AppendLine("桌面快捷方式：" + (plan != null && plan.HasDesktopShortcut ? "已保留并更新" : "保持原状（未启用）"));
            string startMenuSummary = (plan != null && plan.HasStartMenuShortcut)
                ? "已保留并更新"
                : ((plan != null && plan.HasStartMenuUninstallShortcut) ? "已保留并更新卸载入口（应用入口保持未启用）" : "保持原状（未启用）");
            sb.AppendLine("开始菜单入口：" + startMenuSummary);
            sb.AppendLine("系统登录计划任务：" + (res.RegisteredTask ? "已保留并更新" : "保持原状（未启用）"));
            sb.AppendLine("登录 Windows 托盘自启：" + (res.StartedWithWindows ? "已保留并更新" : "保持原状（未启用）"));
            sb.AppendLine("Windows 应用管理注册：" + (plan != null && plan.HasUninstallRegistry ? "已更新版本号" : "保持原状（未注册）"));
            if (options.ForceNoLaunch)
            {
                sb.Append("运行状态：已按测试/无启动模式跳过自动拉起（升级前后台自动连接：" + (EffectiveRestoreWorker ? "运行中" : "已停止") + "）");
            }
            else if (LaunchedNewTray)
            {
                sb.Append("运行状态：已自动启动新版托盘界面，" + (EffectiveRestoreWorker ? "并已恢复后台自动连接运行" : "并保持升级前后台自动连接已停止状态"));
            }
            else
            {
                sb.Append("运行状态：请从桌面或开始菜单手动启动新版校园网助手");
            }
            FinishSummaryBox.Text = sb.ToString();

            if (res.PreservedNotices != null && res.PreservedNotices.Length > 0)
            {
                FinishNoticesBanner.Visibility = Visibility.Visible;
                FinishNoticesText.Text = "归属保护提示：\r\n• " + String.Join("\r\n• ", res.PreservedNotices);
            }
            else
            {
                FinishNoticesBanner.Visibility = Visibility.Collapsed;
            }

            SwitchToPage("Finish");
        }

        private void ShowErrorState(WizardTone tone, string headline, string badge, string detail, bool allowRetry)
        {
            SetupTheme.ApplyToneDynamic(ErrorBannerCard, ErrorHeadlineText, tone, headline);
            SetupTheme.ApplyToneDynamic(null, ErrorCodeBadgeText, tone, badge);
            ErrorDetailBox.Text = detail;
            RetryUpgradeButton.Visibility = allowRetry ? Visibility.Visible : Visibility.Collapsed;
            SwitchToPage("Error");
        }

        internal void OnProgressCancelClicked(object sender, RoutedEventArgs e)
        {
            if (activeProgressBridge != null && canCancelCurrentStep)
            {
                activeProgressBridge.RequestCancel();
                ProgressCancelButton.IsEnabled = false;
                ProgressStageText.Text = "正在安全取消并回滚已执行的变更，请稍候...";
                ProgressLogBox.AppendText("[" + DateTime.Now.ToString("HH:mm:ss") + "] 用户请求取消，正在无损恢复原状态...\r\n");
            }
        }

        private void OnErrorCloseClicked(object sender, RoutedEventArgs e)
        {
            if (!options.ForceNoLaunch &&
                RestoreOldTrayCheckBox.Visibility == Visibility.Visible &&
                RestoreOldTrayCheckBox.IsChecked == true &&
                LastPlan != null && !String.IsNullOrWhiteSpace(LastPlan.NormalizedRoot))
            {
                RestoredOldTray = LaunchInstalledTray(LastPlan.NormalizedRoot, EffectiveRestoreWorker, options.ShowWindowAfterUpgrade, EffectiveRestoreWorker);
            }
            Close();
        }

        private void OnWindowClosing(object sender, System.ComponentModel.CancelEventArgs e)
        {
            if (isUpgrading)
            {
                e.Cancel = true;
                if (canCancelCurrentStep && activeProgressBridge != null && !activeProgressBridge.IsCancelRequested)
                {
                    OnProgressCancelClicked(this, new RoutedEventArgs());
                }
            }
        }
    }

    internal static class Program
    {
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
            var ctx = ParseArgs(safeArgs);
            if (!String.IsNullOrWhiteSpace(ctx.MockStateDirectory))
            {
                Environment.SetEnvironmentVariable("CAMPUS_INSTALL_MOCK_STATE_DIR", ctx.MockStateDirectory);
            }

            // Auto-detect Uninstall mode if CampusSetup.exe was launched directly inside an installed root
            // (where CampusInstall.psm1 sits alongside CampusSetup.exe and payload\CampusInstall.psm1 does not exist)
            string exePath = Assembly.GetExecutingAssembly().Location;
            string exeDir = !String.IsNullOrEmpty(exePath) ? Path.GetDirectoryName(exePath) : AppDomain.CurrentDomain.BaseDirectory;
            if (!String.IsNullOrEmpty(exeDir)) exeDir = exeDir.TrimEnd('\\', '/');

            if (ctx.IsOneClickUpgrade && ctx.IsUninstall)
            {
                Console.WriteLine("[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)");
                Console.WriteLine("参数冲突：不能同时指定 -OneClickUpgrade 与 -Uninstall。");
                return 12;
            }

            if (!ctx.IsOneClickUpgrade &&
                !ctx.HasExplicitPackageRoot &&
                String.IsNullOrWhiteSpace(ctx.SelfCleanBootstrapDir) &&
                !ctx.SkipSelfSetupExe &&
                !String.IsNullOrEmpty(exeDir) &&
                File.Exists(Path.Combine(exeDir, "CampusInstall.psm1")) &&
                File.Exists(Path.Combine(exeDir, "Uninstall-Release.ps1")) &&
                !Directory.Exists(Path.Combine(exeDir, "payload")) &&
                !File.Exists(Path.Combine(exeDir, "Package-Release.ps1")))
            {
                ctx.IsUninstall = true;
                if (String.IsNullOrWhiteSpace(ctx.InstallRoot))
                {
                    ctx.InstallRoot = exeDir;
                }
            }

            if (ctx.IsUninstall)
            {
                return RunUninstallEntry(ctx, safeArgs, exePath, exeDir);
            }

            if (ctx.IsOneClickUpgrade)
            {
                return RunOneClickUpgradeEntry(ctx, exePath);
            }

            PackagePrecheckResult precheck = PackageGuard.CheckPackage(ctx.PackageRoot);

            if (ctx.IsSelfTest)
            {
                return RunSelfTest(ctx, precheck);
            }

            if (!String.IsNullOrWhiteSpace(ctx.AutomateScriptPath))
            {
                return RunAutomatedWizard(ctx, precheck);
            }

            if (!precheck.IsValid)
            {
                Console.WriteLine("[ERROR_CODE: " + precheck.ErrorCode + "] (ExitCode=" + precheck.ExitCode + ")");
                Console.WriteLine(precheck.Headline);
                Console.WriteLine(precheck.DetailMessage);
            }

            var app = new Application();
            var win = new SetupWizardWindow(ctx, precheck);
            app.Run(win);
            return win.FinalExitCode;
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

        private static bool PathIsInside(string candidateFile, string rootDir)
        {
            if (String.IsNullOrWhiteSpace(candidateFile) || String.IsNullOrWhiteSpace(rootDir)) return false;
            try
            {
                string fullFile = Path.GetFullPath(candidateFile).TrimEnd('\\', '/');
                string fullRoot = Path.GetFullPath(rootDir).TrimEnd('\\', '/');
                return String.Equals(fullFile, fullRoot, StringComparison.OrdinalIgnoreCase) ||
                       fullFile.StartsWith(fullRoot + "\\", StringComparison.OrdinalIgnoreCase);
            }
            catch
            {
                return false;
            }
        }

        private static int RunUninstallEntry(SetupOptionsContext ctx, string[] originalArgs, string exePath, string exeDir)
        {
            try
            {
                string sysDir = Environment.SystemDirectory;
                if (!String.IsNullOrWhiteSpace(sysDir) && Directory.Exists(sysDir))
                {
                    Environment.CurrentDirectory = sysDir;
                }
            }
            catch { }

            // Support CLI/scripted callers invoking UninstallString or StartMenu uninstall shortcut with -NoWizard / -Quiet
            bool cliUninstallRequested = false;
            bool cliQuietRequested = false;
            for (int i = 0; i < originalArgs.Length; i++)
            {
                string tok = (originalArgs[i] ?? "").Trim();
                if (String.Equals(tok, "-Quiet", StringComparison.OrdinalIgnoreCase))
                {
                    cliUninstallRequested = true;
                    cliQuietRequested = true;
                }
                else if (String.Equals(tok, "-NoWizard", StringComparison.OrdinalIgnoreCase))
                {
                    cliUninstallRequested = true;
                }
            }
            if (cliUninstallRequested)
            {
                string scriptSrc = "";
                if (!String.IsNullOrEmpty(exeDir) && File.Exists(Path.Combine(exeDir, "Uninstall-Release.ps1")))
                    scriptSrc = Path.Combine(exeDir, "Uninstall-Release.ps1");
                else if (!String.IsNullOrWhiteSpace(ctx.PackageRoot) && File.Exists(Path.Combine(ctx.PackageRoot, "scripts\\Uninstall-Release.ps1")))
                    scriptSrc = Path.Combine(ctx.PackageRoot, "scripts\\Uninstall-Release.ps1");
                else if (!String.IsNullOrWhiteSpace(ctx.InstallRoot) && File.Exists(Path.Combine(ctx.InstallRoot, "Uninstall-Release.ps1")))
                    scriptSrc = Path.Combine(ctx.InstallRoot, "Uninstall-Release.ps1");

                if (String.IsNullOrEmpty(scriptSrc))
                {
                    Console.WriteLine("[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)");
                    Console.WriteLine("未找到命令行卸载脚本 Uninstall-Release.ps1。");
                    return 11;
                }

                bool selfInsideTarget = !String.IsNullOrWhiteSpace(ctx.InstallRoot) && PathIsInside(exePath, ctx.InstallRoot);
                string ps51 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    "System32\\WindowsPowerShell\\v1.0\\powershell.exe");
                var cliArgBuilder = new StringBuilder();
                cliArgBuilder.Append("-NoProfile -ExecutionPolicy Bypass -File ").Append(QuoteWin32Arg(scriptSrc));
                for (int i = 0; i < originalArgs.Length; i++)
                {
                    string tok = originalArgs[i] ?? "";
                    if (String.Equals(tok.Trim(), "-Uninstall", StringComparison.OrdinalIgnoreCase)) continue;
                    cliArgBuilder.Append(' ').Append(QuoteWin32Arg(tok));
                }

                PowerShellInstallBridge.SanitizePs51ModulePath();
                var cliPsi = new ProcessStartInfo(ps51, cliArgBuilder.ToString());
                cliPsi.UseShellExecute = false;
                cliPsi.CreateNoWindow = cliQuietRequested || HasRealRedirectedStdHandle(-10) || HasRealRedirectedStdHandle(-11);
                cliPsi.WorkingDirectory = Environment.SystemDirectory;
                if (selfInsideTarget)
                {
                    cliPsi.EnvironmentVariables["CAMPUS_UNINSTALL_FROM_SETUP_EXE"] = "1";
                    cliPsi.EnvironmentVariables["CAMPUS_UNINSTALL_SETUP_ROOT"] = exeDir;
                }

                int cliExit = RunProcessWithStdioForwarding(cliPsi);

                if (selfInsideTarget && cliExit == 0 && !File.Exists(Path.Combine(ctx.InstallRoot, "Uninstall-Release.ps1")))
                {
                    string fullSelfExe = Path.GetFullPath(exePath);
                    string fullTargetDir = Path.GetFullPath(ctx.InstallRoot).TrimEnd('\\', '/');
                    string selfDelArgs = "/d /c \"for /L %i in (1,1,20) do @(del /f /q \"%AHU_SELF_EXE%\" >nul 2>&1 & rmdir \"%AHU_TARGET_DIR%\" >nul 2>&1 & if not exist \"%AHU_SELF_EXE%\" exit /b 0 & ping 127.0.0.1 -n 2 >nul)\"";
                    var delPsi = new ProcessStartInfo("cmd.exe", selfDelArgs);
                    delPsi.UseShellExecute = false;
                    delPsi.CreateNoWindow = true;
                    delPsi.RedirectStandardInput = true;
                    delPsi.RedirectStandardOutput = true;
                    delPsi.RedirectStandardError = true;
                    delPsi.WorkingDirectory = Environment.SystemDirectory;
                    delPsi.EnvironmentVariables["AHU_SELF_EXE"] = fullSelfExe;
                    delPsi.EnvironmentVariables["AHU_TARGET_DIR"] = fullTargetDir;
                    using (Process delProc = Process.Start(delPsi))
                    {
                        try { delProc.StandardInput.Close(); } catch { }
                    }
                }
                return cliExit;
            }

            // If CampusSetup.exe was launched directly from inside TargetInstallRoot,
            // clone EXE + CampusInstall.psm1 + Runtime.ps1 to %TEMP%\ahu-uninst-<8hex> so self-deletion works cleanly.
            if (String.IsNullOrWhiteSpace(ctx.SelfCleanBootstrapDir) &&
                !ctx.SkipSelfSetupExe &&
                !ctx.IsSelfTest &&
                !String.IsNullOrWhiteSpace(ctx.InstallRoot) &&
                PathIsInside(exePath, ctx.InstallRoot) &&
                File.Exists(Path.Combine(exeDir, "CampusInstall.psm1")))
            {
                string cloneDir = Path.Combine(Path.GetTempPath(), "ahu-uninst-" + Guid.NewGuid().ToString("N").Substring(0, 8));
                try
                {
                    Directory.CreateDirectory(cloneDir);
                    string clonedExe = Path.Combine(cloneDir, "CampusSetup.exe");
                    File.Copy(exePath, clonedExe, true);
                    File.Copy(Path.Combine(exeDir, "CampusInstall.psm1"), Path.Combine(cloneDir, "CampusInstall.psm1"), true);
                    string rtSrc = Path.Combine(exeDir, "Runtime.ps1");
                    if (File.Exists(rtSrc)) File.Copy(rtSrc, Path.Combine(cloneDir, "Runtime.ps1"), true);

                    var argBuilder = new StringBuilder();
                    argBuilder.Append("-Uninstall -ModuleRoot ").Append(QuoteWin32Arg(cloneDir));
                    argBuilder.Append(" -SkipSelfSetupExe");

                    for (int i = 0; i < originalArgs.Length; i++)
                    {
                        string tok = originalArgs[i] ?? "";
                        if (String.Equals(tok, "-Uninstall", StringComparison.OrdinalIgnoreCase)) continue;
                        argBuilder.Append(' ').Append(QuoteWin32Arg(tok));
                    }
                    if (String.IsNullOrWhiteSpace(ctx.InstallRoot) || originalArgs.All(x => !String.Equals(x, "-InstallRoot", StringComparison.OrdinalIgnoreCase)))
                    {
                        argBuilder.Append(" -InstallRoot ").Append(QuoteWin32Arg(ctx.InstallRoot));
                    }
                    var psi = new ProcessStartInfo(clonedExe, argBuilder.ToString());
                    psi.UseShellExecute = false;
                    psi.WorkingDirectory = Environment.SystemDirectory;
                    Process childProc = Process.Start(psi);

                    childProc.WaitForExit();
                    int childExit = childProc.ExitCode;
                    try
                    {
                        foreach (string cfn in new[] { "CampusSetup.exe", "CampusInstall.psm1", "Runtime.ps1" })
                        {
                            string cfp = Path.Combine(cloneDir, cfn);
                            if (File.Exists(cfp)) File.Delete(cfp);
                        }
                        if (Directory.Exists(cloneDir) && Directory.GetFileSystemEntries(cloneDir).Length == 0)
                            Directory.Delete(cloneDir, false);
                    }
                    catch { }

                    if (childExit == 0 && !File.Exists(Path.Combine(ctx.InstallRoot, "Uninstall-Release.ps1")))
                    {
                        string fullSelfExe = Path.GetFullPath(exePath);
                        string fullTargetDir = Path.GetFullPath(ctx.InstallRoot).TrimEnd('\\', '/');
                        string selfDelArgs = "/d /c \"for /L %i in (1,1,20) do @(del /f /q \"%AHU_SELF_EXE%\" >nul 2>&1 & rmdir \"%AHU_TARGET_DIR%\" >nul 2>&1 & if not exist \"%AHU_SELF_EXE%\" exit /b 0 & ping 127.0.0.1 -n 2 >nul)\"";
                        var delPsi = new ProcessStartInfo("cmd.exe", selfDelArgs);
                        delPsi.UseShellExecute = false;
                        delPsi.CreateNoWindow = true;
                        delPsi.WorkingDirectory = Environment.SystemDirectory;
                        delPsi.EnvironmentVariables["AHU_SELF_EXE"] = fullSelfExe;
                        delPsi.EnvironmentVariables["AHU_TARGET_DIR"] = fullTargetDir;
                        Process.Start(delPsi);
                    }
                    return childExit;
                }
                catch { }
            }

            string tempModuleCopyDir = null;
            string modRoot = "";
            string modErr = "";
            bool modOk = false;

            try
            {
                if (!String.IsNullOrWhiteSpace(ctx.ModuleRoot) && File.Exists(Path.Combine(ctx.ModuleRoot, "CampusInstall.psm1")))
                {
                    modRoot = ctx.ModuleRoot;
                    modOk = true;
                }
                else if (!String.IsNullOrEmpty(exeDir) &&
                         File.Exists(Path.Combine(exeDir, "CampusInstall.psm1")) &&
                         !PathIsInside(exeDir, ctx.InstallRoot))
                {
                    modRoot = exeDir;
                    modOk = true;
                }
                else if (!String.IsNullOrWhiteSpace(ctx.PackageRoot) &&
                         File.Exists(Path.Combine(ctx.PackageRoot, "payload\\CampusInstall.psm1")))
                {
                    modRoot = Path.Combine(ctx.PackageRoot, "payload");
                    modOk = true;
                }
                else if (!String.IsNullOrWhiteSpace(ctx.InstallRoot) &&
                         File.Exists(Path.Combine(ctx.InstallRoot, "CampusInstall.psm1")))
                {
                    tempModuleCopyDir = Path.Combine(Path.GetTempPath(), "ahu-umod-" + Guid.NewGuid().ToString("N").Substring(0, 8));
                    Directory.CreateDirectory(tempModuleCopyDir);
                    File.Copy(Path.Combine(ctx.InstallRoot, "CampusInstall.psm1"), Path.Combine(tempModuleCopyDir, "CampusInstall.psm1"), true);
                    string rtInTarget = Path.Combine(ctx.InstallRoot, "Runtime.ps1");
                    if (File.Exists(rtInTarget))
                    {
                        File.Copy(rtInTarget, Path.Combine(tempModuleCopyDir, "Runtime.ps1"), true);
                    }
                    modRoot = tempModuleCopyDir;
                    modOk = true;
                }
                else
                {
                    modOk = false;
                    modErr = "未找到卸载所需的 CampusInstall.psm1 模块。请确认在已安装目录、Windows“已安装的应用”、开始菜单或完整解压后的正式发布包中运行卸载。";
                }

                if (ctx.IsSelfTest)
                {
                    return RunUninstallSelfTest(ctx, modRoot, modOk, modErr);
                }
                if (!String.IsNullOrWhiteSpace(ctx.AutomateScriptPath))
                {
                    return RunAutomatedUninstallWizard(ctx, modRoot, modOk, modErr);
                }

                var app = new Application();
                var win = new UninstallWizardWindow(ctx, modRoot, modOk, modErr);
                app.Run(win);
                return win.FinalExitCode;
            }
            finally
            {
                if (!String.IsNullOrWhiteSpace(tempModuleCopyDir) && Directory.Exists(tempModuleCopyDir))
                {
                    try
                    {
                        foreach (string fn in new[] { "CampusInstall.psm1", "Runtime.ps1" })
                        {
                            string fp = Path.Combine(tempModuleCopyDir, fn);
                            if (File.Exists(fp)) File.Delete(fp);
                        }
                        if (Directory.GetFileSystemEntries(tempModuleCopyDir).Length == 0)
                        {
                            Directory.Delete(tempModuleCopyDir, false);
                        }
                    }
                    catch { }
                }
                if (!String.IsNullOrWhiteSpace(ctx.SelfCleanBootstrapDir) && Directory.Exists(ctx.SelfCleanBootstrapDir))
                {
                    try
                    {
                        string bd = Path.GetFullPath(ctx.SelfCleanBootstrapDir).TrimEnd('\\', '/');
                        string cmdArgs = "/d /c \"ping 127.0.0.1 -n 2 >nul & del /f /q \"%AHU_BOOT_EXE%\" \"%AHU_BOOT_MOD%\" \"%AHU_BOOT_RT%\" >nul 2>&1 & rmdir \"%AHU_BOOT_DIR%\" >nul 2>&1\"";
                        var cleanPsi = new ProcessStartInfo("cmd.exe", cmdArgs);
                        cleanPsi.UseShellExecute = false;
                        cleanPsi.CreateNoWindow = true;
                        cleanPsi.WorkingDirectory = Environment.SystemDirectory;
                        cleanPsi.EnvironmentVariables["AHU_BOOT_DIR"] = bd;
                        cleanPsi.EnvironmentVariables["AHU_BOOT_EXE"] = Path.Combine(bd, "CampusSetup.exe");
                        cleanPsi.EnvironmentVariables["AHU_BOOT_MOD"] = Path.Combine(bd, "CampusInstall.psm1");
                        cleanPsi.EnvironmentVariables["AHU_BOOT_RT"] = Path.Combine(bd, "Runtime.ps1");
                        Process.Start(cleanPsi);
                    }
                    catch { }
                }
            }
        }

        private static SetupOptionsContext ParseArgs(string[] args)
        {
            var ctx = new SetupOptionsContext();
            ctx.PackageRoot = PackageGuard.ResolveDefaultPackageRoot();
            ctx.UninstallKeyName = "AHUCampusHelper";
            for (int i = 0; i < args.Length; i++)
            {
                string a = (args[i] ?? "").Trim();
                if (String.Equals(a, "-Uninstall", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.IsUninstall = true;
                }
                else if (String.Equals(a, "-InstallRoot", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.InstallRoot = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-ModuleRoot", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.ModuleRoot = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-SelfCleanBootstrap", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.SelfCleanBootstrapDir = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-SkipSelfSetupExe", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.SkipSelfSetupExe = true;
                }
                else if (String.Equals(a, "-TaskName", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.TaskName = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-RunValueName", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.RunValueName = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-UninstallKeyName", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.UninstallKeyName = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-NoShortcuts", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.NoShortcuts = true;
                }
                else if (String.Equals(a, "-NoUninstallEntry", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.NoUninstallEntry = true;
                }
                else if (String.Equals(a, "-RemoveUninstallEntry", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.RemoveUninstallEntry = true;
                }
                else if (String.Equals(a, "-PackageRoot", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.PackageRoot = (args[++i] ?? "").Trim();
                    ctx.HasExplicitPackageRoot = true;
                }
                else if (String.Equals(a, "-DesktopDirectory", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.DesktopDirectory = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-StartMenuDirectory", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.StartMenuDirectory = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-MockStateDirectory", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.MockStateDirectory = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-NoLaunch", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.ForceNoLaunch = true;
                }
                else if (String.Equals(a, "-SelfTest", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.IsSelfTest = true;
                }
                else if (String.Equals(a, "-ReportPath", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.SelfTestReportPath = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-AutomateScript", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.AutomateScriptPath = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-OneClickUpgrade", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.IsOneClickUpgrade = true;
                    ctx.PreserveExistingSystemEntries = true;
                }
                else if (String.Equals(a, "-UpgradeTarget", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.UpgradeTarget = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-ExpectedVersion", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.ExpectedVersion = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-WaitPid", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    int parsedPid;
                    if (Int32.TryParse((args[++i] ?? "").Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out parsedPid))
                        ctx.WaitPid = parsedPid;
                }
                else if (String.Equals(a, "-WaitProcessStartTicks", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    long parsedTicks;
                    if (Int64.TryParse((args[++i] ?? "").Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out parsedTicks))
                        ctx.WaitProcessStartTicks = parsedTicks;
                }
                else if (String.Equals(a, "-RestoreWorkerRunning", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    string rawFlag = (args[++i] ?? "").Trim();
                    bool parsedBool;
                    if (Boolean.TryParse(rawFlag, out parsedBool))
                    {
                        ctx.HasRestoreWorkerRunning = true;
                        ctx.RestoreWorkerRunning = parsedBool;
                    }
                    else if (rawFlag == "1" || rawFlag == "0")
                    {
                        ctx.HasRestoreWorkerRunning = true;
                        ctx.RestoreWorkerRunning = rawFlag == "1";
                    }
                }
                else if (String.Equals(a, "-PreserveExistingSystemEntries", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.PreserveExistingSystemEntries = true;
                }
                else if (String.Equals(a, "-CleanupStageDir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    ctx.CleanupStageDir = (args[++i] ?? "").Trim();
                }
                else if (String.Equals(a, "-ShowWindowAfterUpgrade", StringComparison.OrdinalIgnoreCase))
                {
                    ctx.ShowWindowAfterUpgrade = true;
                }
            }
            return ctx;
        }

        private static int RunOneClickUpgradeEntry(SetupOptionsContext ctx, string exePath)
        {
            try
            {
                string sysDir = Environment.SystemDirectory;
                if (!String.IsNullOrWhiteSpace(sysDir) && Directory.Exists(sysDir))
                {
                    Environment.CurrentDirectory = sysDir;
                }
            }
            catch { }

            PackagePrecheckResult precheck = PackageGuard.CheckPackage(ctx.PackageRoot);
            if (ctx.IsSelfTest)
            {
                return RunOneClickSelfTest(ctx, precheck);
            }
            if (!String.IsNullOrWhiteSpace(ctx.AutomateScriptPath))
            {
                return RunAutomatedOneClickUpgrade(ctx, precheck, exePath);
            }

            int exitCode = precheck.IsValid ? 0 : precheck.ExitCode;
            try
            {
                var app = new Application();
                var win = new OneClickUpgradeWindow(ctx, precheck);
                app.Run(win);
                exitCode = win.FinalExitCode;
                return exitCode;
            }
            finally
            {
                UpgradeStageGuard.CleanupStageDirectory(ctx.CleanupStageDir, ctx.UpgradeTarget, exePath);
            }
        }

        private static void MeasureOneClickProgressLayout(
            OneClickUpgradeWindow win,
            double width,
            double height,
            double fontSize,
            out double logBottom,
            out double footerTop,
            out double logHeight)
        {
            win.FontSize = fontSize;
            var rootContent = win.Content as FrameworkElement;
            if (rootContent != null)
            {
                rootContent.Measure(new Size(width, height));
                rootContent.Arrange(new Rect(0, 0, width, height));
                rootContent.UpdateLayout();
                Point logTopLeft = win.ProgressLogBox.TransformToAncestor(rootContent).Transform(new Point(0, 0));
                Point footerTopLeft = win.ProgressFooterBar.TransformToAncestor(rootContent).Transform(new Point(0, 0));
                logHeight = win.ProgressLogBox.ActualHeight;
                logBottom = logTopLeft.Y + logHeight;
                footerTop = footerTopLeft.Y;
            }
            else
            {
                logBottom = 0;
                footerTop = 0;
                logHeight = 0;
            }
        }

        private static int RunOneClickSelfTest(SetupOptionsContext ctx, PackagePrecheckResult precheck)
        {
            var app = new Application();
            var win = new OneClickUpgradeWindow(ctx, precheck);

            double minLogBottom, minFooterTop, minLogHeight;
            MeasureOneClickProgressLayout(win, 560, 421, 13.0, out minLogBottom, out minFooterTop, out minLogHeight);

            double hiLogBottom, hiFooterTop, hiLogHeight;
            MeasureOneClickProgressLayout(win, 560, 421, 19.5, out hiLogBottom, out hiFooterTop, out hiLogHeight);

            var report = new Dictionary<string, object>();
            report["packageValid"] = precheck.IsValid;
            report["initialPage"] = win.CurrentPageName;
            report["headerSubtitleWraps"] = win.HeaderSubtitleText.TextWrapping == TextWrapping.Wrap;
            report["minSizeLogHeight"] = Math.Round(minLogHeight, 1);
            report["minSizeLogBottom"] = Math.Round(minLogBottom, 1);
            report["minSizeFooterTop"] = Math.Round(minFooterTop, 1);
            report["minSizeLogFitsAboveFooter"] = minLogHeight >= 90.0 && minLogBottom <= minFooterTop;
            report["highDpiLogHeight"] = Math.Round(hiLogHeight, 1);
            report["highDpiLogBottom"] = Math.Round(hiLogBottom, 1);
            report["highDpiFooterTop"] = Math.Round(hiFooterTop, 1);
            report["highDpiLogFitsAboveFooter"] = hiLogHeight >= 90.0 && hiLogBottom <= hiFooterTop;

            if (!String.IsNullOrWhiteSpace(ctx.SelfTestReportPath))
            {
                File.WriteAllText(ctx.SelfTestReportPath, new JavaScriptSerializer().Serialize(report), new UTF8Encoding(false));
            }
            return precheck.IsValid ? 0 : precheck.ExitCode;
        }

        private static int RunAutomatedOneClickUpgrade(SetupOptionsContext ctx, PackagePrecheckResult precheck, string exePath)
        {
            var serializer = new JavaScriptSerializer();
            var spec = serializer.Deserialize<Dictionary<string, object>>(File.ReadAllText(ctx.AutomateScriptPath, Encoding.UTF8));

            var app = new Application();
            var win = new OneClickUpgradeWindow(ctx, precheck);
            var trace = new List<string>();
            var report = new Dictionary<string, object>();
            report["mode"] = "OneClickUpgrade";

            win.ContentRendered += (s, e) =>
            {
                win.Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(() =>
                {
                    DriveOneClickUpgradeAutomation(win, spec, trace, report);
                }));
            };

            app.Run(win);

            string cleanupStatus = UpgradeStageGuard.CleanupStageDirectory(ctx.CleanupStageDir, ctx.UpgradeTarget, exePath);

            report["finalPage"] = win.CurrentPageName;
            report["finalExitCode"] = win.FinalExitCode;
            report["trace"] = trace.ToArray();
            report["upgradeTarget"] = ctx.UpgradeTarget ?? "";
            report["previousVersion"] = win.PreviousVersionText ?? "";
            report["newVersion"] = win.NewVersionText ?? "";
            report["effectiveRestoreWorker"] = win.EffectiveRestoreWorker;
            report["launchedNewTray"] = win.LaunchedNewTray;
            report["restoredOldTray"] = win.RestoredOldTray;
            report["stageCleanupStatus"] = cleanupStatus;

            if (win.LastPlan != null)
            {
                report["preservedDesktop"] = win.LastPlan.HasDesktopShortcut;
                report["preservedStartMenu"] = win.LastPlan.HasStartMenuShortcut;
                report["preservedStartMenuUninstall"] = win.LastPlan.HasStartMenuUninstallShortcut;
                report["preservedTask"] = win.LastPlan.HasLoginTask;
                report["preservedRun"] = win.LastPlan.HasRunStartup;
                report["preservedUninstallRegistry"] = win.LastPlan.HasUninstallRegistry;
            }
            if (win.LastOutcome != null)
            {
                report["succeeded"] = win.LastOutcome.Succeeded;
                report["cancelled"] = win.LastOutcome.Cancelled;
                report["errorCode"] = win.LastOutcome.ErrorCode ?? "";
                report["errorMessage"] = win.LastOutcome.ErrorMessage ?? "";
                report["installedRoot"] = win.LastOutcome.RootPath ?? "";
                report["appVersion"] = win.LastOutcome.AppVersion ?? "";
                report["hadTrayRunning"] = win.LastOutcome.HadTrayRunning;
                report["hadWorkerRunning"] = win.LastOutcome.HadWorkerRunning;
                report["desktopShortcutStatus"] = win.LastOutcome.DesktopShortcutStatus ?? "";
                report["startMenuShortcutStatus"] = win.LastOutcome.StartMenuShortcutStatus ?? "";
                report["uninstallRegistryStatus"] = win.LastOutcome.UninstallRegistryStatus ?? "";
                report["registeredTask"] = win.LastOutcome.RegisteredTask;
                report["startedWithWindows"] = win.LastOutcome.StartedWithWindows;
                report["preservedNotices"] = win.LastOutcome.PreservedNotices ?? new string[0];
            }

            if (!String.IsNullOrWhiteSpace(ctx.SelfTestReportPath))
            {
                File.WriteAllText(ctx.SelfTestReportPath, serializer.Serialize(report), new UTF8Encoding(false));
            }
            return win.FinalExitCode;
        }

        private static void DriveOneClickUpgradeAutomation(
            OneClickUpgradeWindow win,
            Dictionary<string, object> spec,
            List<string> trace,
            Dictionary<string, object> report)
        {
            trace.Add("Opened:" + win.CurrentPageName);
            string action = spec != null && spec.ContainsKey("action") && spec["action"] != null
                ? Convert.ToString(spec["action"]) : "Upgrade";
            bool cancelDuringProgress = String.Equals(action, "CancelDuringProgress", StringComparison.OrdinalIgnoreCase);
            bool retryAfterError = spec != null && spec.ContainsKey("retryAfterError") && spec["retryAfterError"] is bool && (bool)spec["retryAfterError"];
            string errorSignalFile = spec != null && spec.ContainsKey("errorReachedSignalFile") && spec["errorReachedSignalFile"] != null
                ? Convert.ToString(spec["errorReachedSignalFile"]) : "";
            string retryReadyFile = spec != null && spec.ContainsKey("retryReadyAckFile") && spec["retryReadyAckFile"] != null
                ? Convert.ToString(spec["retryReadyAckFile"]) : "";
            bool hasRestoreOverride = spec != null && spec.ContainsKey("restoreOldTrayOnError") && spec["restoreOldTrayOnError"] is bool;
            bool restoreOldTrayOnError = hasRestoreOverride && (bool)spec["restoreOldTrayOnError"];

            bool retriedOnce = false;
            bool signaledError = false;

            var poll = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(40) };
            poll.Tick += (ts, te) =>
            {
                if (win.CurrentPageName == "Progress")
                {
                    if (cancelDuringProgress && win.ProgressCancelButton.IsEnabled)
                    {
                        cancelDuringProgress = false;
                        trace.Add("ClickProgressCancel");
                        win.ProgressCancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    }
                    return;
                }

                if (win.CurrentPageName == "Error")
                {
                    report["errorHeadline"] = win.ErrorHeadlineText.Text;
                    report["errorBadge"] = win.ErrorCodeBadgeText.Text;
                    report["errorDetail"] = win.ErrorDetailBox.Text;
                    report["retryButtonVisible"] = win.RetryUpgradeButton.Visibility == Visibility.Visible;
                    report["restoreOldTrayVisible"] = win.RestoreOldTrayCheckBox.Visibility == Visibility.Visible;

                    if (retryAfterError && !retriedOnce && win.RetryUpgradeButton.Visibility == Visibility.Visible)
                    {
                        if (!signaledError)
                        {
                            signaledError = true;
                            trace.Add("ReachedError:" + win.ErrorCodeBadgeText.Text);
                            if (!String.IsNullOrWhiteSpace(errorSignalFile))
                            {
                                try { File.WriteAllText(errorSignalFile, win.ErrorCodeBadgeText.Text ?? "ERROR", new UTF8Encoding(false)); } catch { }
                            }
                        }
                        if (!String.IsNullOrWhiteSpace(retryReadyFile) && !File.Exists(retryReadyFile))
                        {
                            return;
                        }
                        retriedOnce = true;
                        Environment.SetEnvironmentVariable("CAMPUS_INSTALL_MOCK_FAULT_STAGE", null);
                        trace.Add("ClickRetryUpgrade");
                        win.RetryUpgradeButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        return;
                    }

                    poll.Stop();
                    if (hasRestoreOverride)
                    {
                        win.RestoreOldTrayCheckBox.IsChecked = restoreOldTrayOnError;
                    }
                    trace.Add("CloseOnError:" + win.ErrorCodeBadgeText.Text);
                    win.ErrorCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    return;
                }

                if (win.CurrentPageName == "Finish")
                {
                    poll.Stop();
                    trace.Add("ReachedFinish");
                    report["finishHeadline"] = win.FinishHeadlineText.Text;
                    report["finishSummary"] = win.FinishSummaryBox.Text;
                    report["finishNoticesVisible"] = win.FinishNoticesBanner.Visibility == Visibility.Visible;
                    report["finishNoticesText"] = win.FinishNoticesText.Text;
                    win.FinishCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                }
            };
            poll.Start();
        }

        private static int RunUninstallSelfTest(SetupOptionsContext ctx, string modRoot, bool modOk, string modErr)
        {
            var app = new Application();
            var win = new UninstallWizardWindow(ctx, modRoot, modOk, modErr);
            win.Measure(new Size(660, 650));
            win.Arrange(new Rect(0, 0, 660, 650));
            win.UpdateLayout();

            var report = new Dictionary<string, object>();
            report["moduleValid"] = modOk;
            report["hasIcon"] = win.Icon != null;
            report["initialPage"] = win.CurrentPageName;
            report["defaultModeComplete"] = win.ModeCompleteRadio.IsChecked == true;
            report["completeDefaultChecked"] = win.ModeCompleteRadio.IsChecked == true;
            report["confirmDefaultUnchecked"] = win.ConfirmUninstallCheckBox.IsChecked == false;
            report["startDefaultDisabled"] = !win.StartUninstallButton.IsEnabled;
            report["startDisabledBeforeConfirm"] = !win.StartUninstallButton.IsEnabled;
            report["backupSensitivityShown"] = win.BackupSensitivityText.Text.Contains("campus-backup-*");
            report["targetRoot"] = win.TargetRootText.Text ?? "";
            if (win.currentInspection != null)
            {
                report["rootConfirmed"] = win.currentInspection.RootConfirmed;
                report["ownershipBasis"] = win.currentInspection.OwnershipBasis ?? "";
                report["accountCount"] = win.currentInspection.AccountCount;
                report["backupCount"] = win.currentInspection.BackupDirectoryCount;
                report["logFileCount"] = win.currentInspection.LogFileCount;
                report["hasWifiTarget"] = win.currentInspection.HasWifiTarget;
                report["hasCache"] = win.currentInspection.HasCache;
            }

            if (!String.IsNullOrWhiteSpace(ctx.SelfTestReportPath))
            {
                File.WriteAllText(ctx.SelfTestReportPath, new JavaScriptSerializer().Serialize(report), new UTF8Encoding(false));
            }
            return modOk ? 0 : 11;
        }

        private static int RunAutomatedUninstallWizard(SetupOptionsContext ctx, string modRoot, bool modOk, string modErr)
        {
            var serializer = new JavaScriptSerializer();
            var spec = serializer.Deserialize<Dictionary<string, object>>(File.ReadAllText(ctx.AutomateScriptPath, Encoding.UTF8));

            var app = new Application();
            var win = new UninstallWizardWindow(ctx, modRoot, modOk, modErr);
            var trace = new List<string>();
            var report = new Dictionary<string, object>();

            win.ContentRendered += (s, e) =>
            {
                win.Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(() =>
                {
                    DriveUninstallAutomationSteps(win, spec, trace, report);
                }));
            };

            app.Run(win);

            report["finalPage"] = win.CurrentPageName;
            report["finalExitCode"] = win.FinalExitCode;
            report["trace"] = trace.ToArray();
            if (win.LastOutcome != null)
            {
                report["succeeded"] = win.LastOutcome.Succeeded;
                report["cancelled"] = win.LastOutcome.Cancelled;
                report["errorCode"] = win.LastOutcome.ErrorCode ?? "";
                report["errorMessage"] = win.LastOutcome.ErrorMessage ?? "";
                report["rootPath"] = win.LastOutcome.RootPath ?? "";
                report["alreadyRemoved"] = win.LastOutcome.AlreadyRemoved;
                report["ownershipBasis"] = win.LastOutcome.OwnershipBasis ?? "";
                report["manifestStatus"] = win.LastOutcome.ManifestStatus ?? "";
                report["keptAccountAndSettings"] = win.LastOutcome.KeptAccountAndSettings;
                report["keptLogs"] = win.LastOutcome.KeptLogs;
                report["deletedFileCount"] = win.LastOutcome.DeletedFileCount;
                report["cleanedBackupCount"] = win.LastOutcome.CleanedBackupCount;
                report["cleanedCache"] = win.LastOutcome.CleanedCache;
                report["removedEmptyRootDirectory"] = win.LastOutcome.RemovedEmptyRootDirectory;
                report["preservedEntries"] = win.LastOutcome.PreservedEntries ?? new string[0];
                var resArr = new List<Dictionary<string, object>>();
                if (win.LastOutcome.ResidualItems != null)
                {
                    foreach (UninstallResidualItemInfo ri in win.LastOutcome.ResidualItems)
                    {
                        var d = new Dictionary<string, object>();
                        d["path"] = ri.Path ?? "";
                        d["name"] = ri.Name ?? "";
                        d["category"] = ri.Category ?? "";
                        d["reason"] = ri.Reason ?? "";
                        resArr.Add(d);
                    }
                }
                report["residualItems"] = resArr.ToArray();
                report["residualCount"] = resArr.Count;
            }

            if (!String.IsNullOrWhiteSpace(ctx.SelfTestReportPath))
            {
                File.WriteAllText(ctx.SelfTestReportPath, serializer.Serialize(report), new UTF8Encoding(false));
            }
            return win.FinalExitCode;
        }

        private static void DriveUninstallAutomationSteps(
            UninstallWizardWindow win,
            Dictionary<string, object> spec,
            List<string> trace,
            Dictionary<string, object> report)
        {
            trace.Add("Opened:" + win.CurrentPageName);
            report["initialTargetRoot"] = win.TargetRootText.Text ?? "";
            report["initialCompleteChecked"] = win.ModeCompleteRadio.IsChecked == true;
            report["initialConfirmChecked"] = win.ConfirmUninstallCheckBox.IsChecked == true;
            report["initialStartEnabledBeforeConfirm"] = win.StartUninstallButton.IsEnabled;
            report["backupSensitivityText"] = win.BackupSensitivityText.Text ?? "";

            if (win.CurrentPageName == "Error")
            {
                report["errorBadge"] = win.ErrorCodeBadgeText.Text;
                report["errorDetail"] = win.ErrorDetailBox.Text;
                win.ErrorCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                return;
            }

            string mode = spec.ContainsKey("mode") && spec["mode"] != null ? Convert.ToString(spec["mode"]) : "Complete";
            if (String.Equals(mode, "Retain", StringComparison.OrdinalIgnoreCase))
            {
                win.ModeRetainRadio.IsChecked = true;
                if (spec.ContainsKey("keepAccountAndSettings") && spec["keepAccountAndSettings"] is bool)
                    win.KeepAccountCheckBox.IsChecked = (bool)spec["keepAccountAndSettings"];
                if (spec.ContainsKey("keepLogs") && spec["keepLogs"] is bool)
                    win.KeepLogsCheckBox.IsChecked = (bool)spec["keepLogs"];
            }
            else
            {
                win.ModeCompleteRadio.IsChecked = true;
            }

            bool confirmVal = true;
            if (spec.ContainsKey("confirmUninstall") && spec["confirmUninstall"] is bool)
            {
                confirmVal = (bool)spec["confirmUninstall"];
            }
            win.ConfirmUninstallCheckBox.IsChecked = confirmVal;

            report["configuredOwnershipStatus"] = win.OwnershipStatusText.Text ?? "";
            report["configuredScopeText"] = win.ScopeDynamicText.Text ?? "";
            report["startButtonEnabled"] = win.StartUninstallButton.IsEnabled;

            string action = spec.ContainsKey("action") && spec["action"] != null ? Convert.ToString(spec["action"]) : "Uninstall";
            if (String.Equals(action, "ValidateOnly", StringComparison.OrdinalIgnoreCase) ||
                String.Equals(action, "CancelOnConfig", StringComparison.OrdinalIgnoreCase))
            {
                trace.Add("ConfigCancel");
                win.ConfigCancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                return;
            }

            if (!win.StartUninstallButton.IsEnabled)
            {
                trace.Add("BlockedOnConfig");
                win.FinalExitCode = 12;
                win.Close();
                return;
            }

            bool cancelDuringProgress = String.Equals(action, "CancelDuringProgress", StringComparison.OrdinalIgnoreCase);
            bool retryAfterError = spec.ContainsKey("retryAfterError") && spec["retryAfterError"] is bool && (bool)spec["retryAfterError"];
            string errorSignalFile = spec.ContainsKey("errorReachedSignalFile") && spec["errorReachedSignalFile"] != null
                ? Convert.ToString(spec["errorReachedSignalFile"])
                : (spec.ContainsKey("errorReadySignalFile") && spec["errorReadySignalFile"] != null ? Convert.ToString(spec["errorReadySignalFile"]) : "");
            string retryReadyFile = spec.ContainsKey("retryReadyAckFile") && spec["retryReadyAckFile"] != null
                ? Convert.ToString(spec["retryReadyAckFile"])
                : (spec.ContainsKey("unlockWaitSignalFile") && spec["unlockWaitSignalFile"] != null ? Convert.ToString(spec["unlockWaitSignalFile"]) : "");
            bool retriedOnce = false;
            bool signaledError = false;

            trace.Add("ClickStartUninstall");
            win.StartUninstallButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));

            var poll = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(40) };
            poll.Tick += (ts, te) =>
            {
                if (win.CurrentPageName == "Progress")
                {
                    if (cancelDuringProgress && win.ProgressCancelButton.IsEnabled)
                    {
                        cancelDuringProgress = false;
                        trace.Add("ClickProgressCancel");
                        win.ProgressCancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    }
                    return;
                }

                if (win.CurrentPageName == "Error")
                {
                    report["errorHeadline"] = win.ErrorHeadlineText.Text;
                    report["errorBadge"] = win.ErrorCodeBadgeText.Text;
                    report["errorDetail"] = win.ErrorDetailBox.Text;

                    if (retryAfterError && !retriedOnce && win.RetryFromErrorButton.Visibility == Visibility.Visible)
                    {
                        if (!signaledError)
                        {
                            signaledError = true;
                            trace.Add("ReachedError:" + win.ErrorCodeBadgeText.Text);
                            if (!String.IsNullOrWhiteSpace(errorSignalFile))
                            {
                                try { File.WriteAllText(errorSignalFile, win.ErrorCodeBadgeText.Text ?? "ERROR", new UTF8Encoding(false)); } catch { }
                            }
                        }
                        if (!String.IsNullOrWhiteSpace(retryReadyFile) && !File.Exists(retryReadyFile))
                        {
                            return;
                        }
                        retriedOnce = true;
                        Environment.SetEnvironmentVariable("CAMPUS_UNINSTALL_MOCK_FAULT_STAGE", null);
                        trace.Add("ClickRetryFromError");
                        win.RetryFromErrorButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        win.ConfirmUninstallCheckBox.IsChecked = true;
                        win.StartUninstallButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        return;
                    }

                    poll.Stop();
                    trace.Add("CloseOnError:" + win.ErrorCodeBadgeText.Text);
                    win.ErrorCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    return;
                }

                if (win.CurrentPageName == "Finish")
                {
                    poll.Stop();
                    trace.Add("ReachedFinish");
                    report["finishHeadline"] = win.FinishHeadlineText.Text;
                    report["finishSummary"] = win.FinishSummaryBox.Text;
                    report["finishResidualsVisible"] = win.FinishResidualsBanner.Visibility == Visibility.Visible;
                    report["finishResidualsText"] = win.FinishResidualsText.Text;
                    win.FinishCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    return;
                }

                if (win.CurrentPageName == "Config" && win.LastOutcome != null && win.LastOutcome.Cancelled)
                {
                    poll.Stop();
                    trace.Add("ReturnedToConfigAfterCancel");
                    win.ConfigCancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                }
            };
            poll.Start();
        }

        private static int RunSelfTest(SetupOptionsContext ctx, PackagePrecheckResult precheck)
        {
            var app = new Application();
            var win = new SetupWizardWindow(ctx, precheck);
            win.Measure(new Size(660, 640));
            win.Arrange(new Rect(0, 0, 660, 640));
            win.UpdateLayout();

            var report = new Dictionary<string, object>();
            report["packageValid"] = precheck.IsValid;
            report["packageErrorCode"] = precheck.ErrorCode ?? "";
            report["exitCode"] = precheck.IsValid ? 0 : precheck.ExitCode;
            report["hasIcon"] = win.Icon != null;
            report["hasUninstallSwitchButton"] = win.OpenUninstallWizardButton != null;
            report["uninstallSwitchVisible"] = win.OpenUninstallWizardButton != null && win.OpenUninstallWizardButton.Visibility == Visibility.Visible;
            report["initialPage"] = win.CurrentPageName;
            report["desktopDefaultChecked"] = win.DesktopShortcutCheckBox.IsChecked == true;
            report["startMenuDefaultChecked"] = win.StartMenuShortcutCheckBox.IsChecked == true;
            report["taskDefaultChecked"] = win.RegisterTaskCheckBox.IsChecked == true;
            report["runDefaultChecked"] = win.StartWithWindowsCheckBox.IsChecked == true;

            if (precheck.IsValid)
            {
                string tempParent = Path.Combine(Path.GetTempPath(), "AHU-WizSelfTest-中文 空格");
                win.ModeFreshRadio.IsChecked = true;
                win.ParentPathTextBox.Text = tempParent;
                string previewFromParent = win.PreviewPathText.Text;

                win.ParentPathTextBox.Text = Path.Combine(tempParent, "AHU-Campus-Helper-Windows");
                string previewFromDedicated = win.PreviewPathText.Text;

                report["previewFromParent"] = previewFromParent;
                report["previewFromDedicated"] = previewFromDedicated;
                report["noDoubleNesting"] = String.Equals(previewFromParent, previewFromDedicated, StringComparison.OrdinalIgnoreCase)
                    && previewFromParent.EndsWith("\\AHU-Campus-Helper-Windows", StringComparison.OrdinalIgnoreCase)
                    && previewFromParent.IndexOf("AHU-Campus-Helper-Windows\\AHU-Campus-Helper-Windows", StringComparison.OrdinalIgnoreCase) < 0;
            }

            if (win.LastUninstallOutcome != null)
            {
                report["uninstallSucceeded"] = win.LastUninstallOutcome.Succeeded;
                report["uninstallRoot"] = win.LastUninstallOutcome.RootPath ?? "";
                report["uninstallRemovedEmptyRoot"] = win.LastUninstallOutcome.RemovedEmptyRootDirectory;
                report["uninstallKeptAccount"] = win.LastUninstallOutcome.KeptAccountAndSettings;
            }

            if (!String.IsNullOrWhiteSpace(ctx.SelfTestReportPath))
            {
                string json = new JavaScriptSerializer().Serialize(report);
                File.WriteAllText(ctx.SelfTestReportPath, json, new UTF8Encoding(false));
            }
            return precheck.IsValid ? 0 : precheck.ExitCode;
        }

        private static int RunAutomatedWizard(SetupOptionsContext ctx, PackagePrecheckResult precheck)
        {
            var serializer = new JavaScriptSerializer();
            var spec = serializer.Deserialize<Dictionary<string, object>>(File.ReadAllText(ctx.AutomateScriptPath, Encoding.UTF8));

            var app = new Application();
            var win = new SetupWizardWindow(ctx, precheck);
            var trace = new List<string>();
            var report = new Dictionary<string, object>();

            win.ContentRendered += (s, e) =>
            {
                win.Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(() =>
                {
                    DriveAutomationSteps(win, spec, trace, report, ctx.SelfTestReportPath);
                }));
            };

            app.Run(win);

            report["finalPage"] = win.CurrentPageName;
            report["finalExitCode"] = win.FinalExitCode;
            report["trace"] = trace.ToArray();
            if (win.LastOutcome != null)
            {
                report["succeeded"] = win.LastOutcome.Succeeded;
                report["cancelled"] = win.LastOutcome.Cancelled;
                report["errorCode"] = win.LastOutcome.ErrorCode ?? "";
                report["errorMessage"] = win.LastOutcome.ErrorMessage ?? "";
                report["installedRoot"] = win.LastOutcome.RootPath ?? "";
                report["migratedFrom"] = win.LastOutcome.MigratedFrom ?? "";
                report["isMigration"] = win.LastOutcome.IsMigration;
                report["oldRootCleanupStatus"] = win.LastOutcome.OldRootCleanupStatus ?? "";
                report["uninstallRegistryStatus"] = win.LastOutcome.UninstallRegistryStatus ?? "";
                report["preservedNotices"] = win.LastOutcome.PreservedNotices ?? new string[0];
            }

            if (win.LastUninstallOutcome != null)
            {
                report["uninstallSucceeded"] = win.LastUninstallOutcome.Succeeded;
                report["uninstallRoot"] = win.LastUninstallOutcome.RootPath ?? "";
                report["uninstallRemovedEmptyRoot"] = win.LastUninstallOutcome.RemovedEmptyRootDirectory;
                report["uninstallKeptAccount"] = win.LastUninstallOutcome.KeptAccountAndSettings;
            }

            if (!String.IsNullOrWhiteSpace(ctx.SelfTestReportPath))
            {
                File.WriteAllText(ctx.SelfTestReportPath, serializer.Serialize(report), new UTF8Encoding(false));
            }
            return win.FinalExitCode;
        }

        private static void DriveAutomationSteps(
            SetupWizardWindow win,
            Dictionary<string, object> spec,
            List<string> trace,
            Dictionary<string, object> report,
            string reportPath)
        {
            trace.Add("Opened:" + win.CurrentPageName);
            report["initialDetectedInPlaceVisible"] = win.ModeInPlaceRadio.Visibility == Visibility.Visible;
            report["initialDetectedLegacyVisible"] = win.ModeLegacyRadio.Visibility == Visibility.Visible;
            report["initialPreviewPath"] = win.PreviewPathText.Text;
            report["initialDesktopChecked"] = win.DesktopShortcutCheckBox.IsChecked == true;
            report["initialTaskChecked"] = win.RegisterTaskCheckBox.IsChecked == true;
            report["initialRunChecked"] = win.StartWithWindowsCheckBox.IsChecked == true;

            if (win.CurrentPageName == "Error")
            {
                report["precheckErrorBadge"] = win.ErrorCodeBadgeText.Text;
                report["precheckErrorDetail"] = win.ErrorDetailBox.Text;
                win.ErrorCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                return;
            }

            string mode = spec.ContainsKey("mode") && spec["mode"] != null ? Convert.ToString(spec["mode"]) : "";
            if (String.Equals(mode, "Fresh", StringComparison.OrdinalIgnoreCase))
                win.ModeFreshRadio.IsChecked = true;
            else if (String.Equals(mode, "InPlace", StringComparison.OrdinalIgnoreCase))
                win.ModeInPlaceRadio.IsChecked = true;
            else if (String.Equals(mode, "Migrate", StringComparison.OrdinalIgnoreCase))
                win.ModeMigrateRadio.IsChecked = true;
            else if (String.Equals(mode, "LegacyInPlace", StringComparison.OrdinalIgnoreCase))
            {
                win.ModeLegacyRadio.IsChecked = true;
                win.LegacyInPlaceSubRadio.IsChecked = true;
            }
            else if (String.Equals(mode, "LegacyMigrate", StringComparison.OrdinalIgnoreCase))
            {
                win.ModeLegacyRadio.IsChecked = true;
                win.LegacyMigrateSubRadio.IsChecked = true;
            }

            if (spec.ContainsKey("legacyConfirm") && spec["legacyConfirm"] is bool)
                win.LegacyConfirmCheckBox.IsChecked = (bool)spec["legacyConfirm"];

            if (spec.ContainsKey("parentPath") && spec["parentPath"] != null)
                win.ParentPathTextBox.Text = Convert.ToString(spec["parentPath"]);

            if (spec.ContainsKey("desktopShortcut") && spec["desktopShortcut"] is bool)
                win.DesktopShortcutCheckBox.IsChecked = (bool)spec["desktopShortcut"];
            if (spec.ContainsKey("startMenuShortcut") && spec["startMenuShortcut"] is bool)
                win.StartMenuShortcutCheckBox.IsChecked = (bool)spec["startMenuShortcut"];
            if (spec.ContainsKey("registerTask") && spec["registerTask"] is bool)
                win.RegisterTaskCheckBox.IsChecked = (bool)spec["registerTask"];
            if (spec.ContainsKey("startWithWindows") && spec["startWithWindows"] is bool)
                win.StartWithWindowsCheckBox.IsChecked = (bool)spec["startWithWindows"];
            if (spec.ContainsKey("launchAfterFinish") && spec["launchAfterFinish"] is bool)
                win.LaunchAfterFinishCheckBox.IsChecked = (bool)spec["launchAfterFinish"];

            win.RefreshPathEvaluation();
            report["configuredPreviewPath"] = win.PreviewPathText.Text;
            report["configuredStatusText"] = win.PathStatusText.Text;
            report["startButtonEnabled"] = win.StartInstallButton.IsEnabled;
            report["migrationBannerVisible"] = win.MigrationPreviewBanner.Visibility == Visibility.Visible;
            report["migrationBannerText"] = win.MigrationFromToText.Text;

            string action = spec.ContainsKey("action") && spec["action"] != null ? Convert.ToString(spec["action"]) : "Install";
            report["uninstallSwitchVisible"] = win.OpenUninstallWizardButton != null && win.OpenUninstallWizardButton.Visibility == Visibility.Visible;
            if (String.Equals(action, "SwitchToUninstall", StringComparison.OrdinalIgnoreCase))
            {
                if (win.OpenUninstallWizardButton == null || win.OpenUninstallWizardButton.Visibility != Visibility.Visible)
                {
                    trace.Add("UninstallSwitchUnavailable");
                    win.FinalExitCode = 12;
                    win.Close();
                    return;
                }
                trace.Add("ClickOpenUninstallWizard");
                var uSpec = spec.ContainsKey("uninstallSpec") && spec["uninstallSpec"] is Dictionary<string, object>
                    ? (Dictionary<string, object>)spec["uninstallSpec"]
                    : new Dictionary<string, object>();
                var uReport = new Dictionary<string, object>();
                var uTrace = new List<string>();
                win.OpenUninstallWizard(uWin =>
                {
                    DriveUninstallAutomationSteps(uWin, uSpec, uTrace, uReport);
                });
                report["uninstallTrace"] = uTrace.ToArray();
                report["uninstallReport"] = uReport;
                return;
            }
            if (String.Equals(action, "ValidateOnly", StringComparison.OrdinalIgnoreCase) ||
                String.Equals(action, "CancelOnConfig", StringComparison.OrdinalIgnoreCase))
            {
                trace.Add("ConfigCancel");
                win.ConfigCancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                return;
            }

            if (!win.StartInstallButton.IsEnabled)
            {
                trace.Add("BlockedOnConfig");
                win.FinalExitCode = 12;
                win.Close();
                return;
            }

            bool cancelDuringProgress = String.Equals(action, "CancelDuringProgress", StringComparison.OrdinalIgnoreCase);
            string retryParentAfterError = spec.ContainsKey("retryParentAfterError") && spec["retryParentAfterError"] != null
                ? Convert.ToString(spec["retryParentAfterError"])
                : "";
            bool retriedOnce = false;

            trace.Add("ClickStartInstall");
            win.StartInstallButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));

            var pollTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(40) };
            pollTimer.Tick += (ts, te) =>
            {
                if (win.CurrentPageName == "Progress")
                {
                    if (cancelDuringProgress && win.ProgressCancelButton.IsEnabled)
                    {
                        cancelDuringProgress = false;
                        trace.Add("ClickProgressCancel");
                        win.ProgressCancelButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    }
                    return;
                }

                if (win.CurrentPageName == "Error")
                {
                    trace.Add("ReachedError:" + win.ErrorCodeBadgeText.Text);
                    report["errorHeadline"] = win.ErrorHeadlineText.Text;
                    report["errorBadge"] = win.ErrorCodeBadgeText.Text;
                    report["errorDetail"] = win.ErrorDetailBox.Text;

                    if (!retriedOnce && !String.IsNullOrWhiteSpace(retryParentAfterError) && win.BackToConfigButton.Visibility == Visibility.Visible)
                    {
                        retriedOnce = true;
                        Environment.SetEnvironmentVariable("CAMPUS_INSTALL_MOCK_FAULT_STAGE", null);
                        trace.Add("ClickBackToConfigAndRetry");
                        win.BackToConfigButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        if (String.Equals(mode, "Fresh", StringComparison.OrdinalIgnoreCase)) win.ModeFreshRadio.IsChecked = true;
                        else if (String.Equals(mode, "Migrate", StringComparison.OrdinalIgnoreCase)) win.ModeMigrateRadio.IsChecked = true;
                        win.ParentPathTextBox.Text = retryParentAfterError;
                        win.RefreshPathEvaluation();
                        win.StartInstallButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        return;
                    }

                    pollTimer.Stop();
                    win.ErrorCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    return;
                }

                if (win.CurrentPageName == "Finish")
                {
                    pollTimer.Stop();
                    trace.Add("ReachedFinish");
                    report["finishHeadline"] = win.FinishHeadlineText.Text;
                    report["finishSummary"] = win.FinishSummaryBox.Text;
                    report["finishNoticesVisible"] = win.FinishNoticesBanner.Visibility == Visibility.Visible;
                    report["finishNoticesText"] = win.FinishNoticesText.Text;
                    win.FinishCloseButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                }
            };
            pollTimer.Start();
        }
    }
}
