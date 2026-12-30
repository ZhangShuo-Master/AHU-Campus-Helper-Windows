using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;

namespace AHU.CampusNetwork.Tray
{
    internal enum ThemePreference
    {
        System,
        Light,
        Dark
    }

    internal static class ThemeSystem
    {
        private const int DwmwaUseImmersiveDarkModeBefore20H1 = 19;
        private const int DwmwaUseImmersiveDarkMode = 20;
        private const int DwmwaWindowCornerPreference = 33;
        private const int DwmwcpRound = 2;

        [DllImport("dwmapi.dll", PreserveSig = true)]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        private static readonly object syncLock = new object();
        private static readonly List<WeakReference> trackedWindows = new List<WeakReference>();
        private static readonly Dictionary<string, SolidColorBrush> currentBrushes = new Dictionary<string, SolidColorBrush>();
        private static bool initialized;
        private static bool systemEventsHooked;
        private static Dispatcher uiDispatcher;

        internal static ThemePreference CurrentPreference { get; private set; }
        internal static bool IsDark { get; private set; }

        internal static event Action ThemeChanged;

        internal static readonly FontFamily UiFont = new FontFamily("Microsoft YaHei UI, Segoe UI, SimSun");
        internal static readonly FontFamily MonoFont = new FontFamily("Consolas, Cascadia Code, Microsoft YaHei UI");

        static ThemeSystem()
        {
            CurrentPreference = ThemePreference.System;
            IsDark = ResolveEffectiveIsDark(ThemePreference.System);
            RebuildPalette(IsDark);
        }

        internal static void EnsureInitialized()
        {
            lock (syncLock)
            {
                if (uiDispatcher == null && Application.Current != null)
                    uiDispatcher = Application.Current.Dispatcher;
                if (!systemEventsHooked)
                {
                    try
                    {
                        SystemEvents.UserPreferenceChanged += OnSystemPreferenceChanged;
                        systemEventsHooked = true;
                    }
                    catch { }
                }
                if (!initialized)
                {
                    initialized = true;
                    ApplyToApplicationResources();
                }
            }
        }

        internal static void Shutdown()
        {
            lock (syncLock)
            {
                if (systemEventsHooked)
                {
                    try { SystemEvents.UserPreferenceChanged -= OnSystemPreferenceChanged; }
                    catch { }
                    systemEventsHooked = false;
                }
            }
        }

        private static void OnSystemPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
        {
            if (e.Category != UserPreferenceCategory.General && e.Category != UserPreferenceCategory.Color)
                return;
            if (CurrentPreference != ThemePreference.System)
                return;

            Dispatcher disp = uiDispatcher ?? (Application.Current != null ? Application.Current.Dispatcher : null);
            Action update = () => SetPreference(ThemePreference.System, false);
            if (disp != null && !disp.CheckAccess())
            {
                try { disp.BeginInvoke(update); }
                catch { }
            }
            else
            {
                update();
            }
        }

        internal static bool ReadWindowsSystemUsesDarkTheme()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", false))
                {
                    if (key != null)
                    {
                        object val = key.GetValue("AppsUseLightTheme");
                        if (val is int)
                            return ((int)val) == 0;
                    }
                }
            }
            catch { }
            return false; // Default to polished Fluent Light
        }

        internal static bool ResolveEffectiveIsDark(ThemePreference pref)
        {
            if (pref == ThemePreference.Dark) return true;
            if (pref == ThemePreference.Light) return false;
            return ReadWindowsSystemUsesDarkTheme();
        }

        internal static ThemePreference ParsePreference(string raw)
        {
            if (String.Equals(raw, "light", StringComparison.OrdinalIgnoreCase)) return ThemePreference.Light;
            if (String.Equals(raw, "dark", StringComparison.OrdinalIgnoreCase)) return ThemePreference.Dark;
            return ThemePreference.System;
        }

        internal static string FormatPreferenceKey(ThemePreference pref)
        {
            if (pref == ThemePreference.Light) return "light";
            if (pref == ThemePreference.Dark) return "dark";
            return "system";
        }

        internal static string FormatPreferenceLabel(ThemePreference pref)
        {
            if (pref == ThemePreference.Light) return "浅色";
            if (pref == ThemePreference.Dark) return "深色";
            return "跟随系统";
        }

        internal static void SetPreference(ThemePreference pref, bool forceNotify = false)
        {
            EnsureInitialized();
            bool nextDark = ResolveEffectiveIsDark(pref);
            bool prefChanged = CurrentPreference != pref;
            bool darkChanged = IsDark != nextDark;
            CurrentPreference = pref;
            IsDark = nextDark;

            if (darkChanged || forceNotify)
            {
                RebuildPalette(IsDark);
                ApplyToApplicationResources();
                RefreshAllTrackedWindows();
            }

            if (prefChanged || darkChanged || forceNotify)
            {
                Action handler = ThemeChanged;
                if (handler != null)
                {
                    try { handler(); }
                    catch { }
                }
            }
        }

        internal static SolidColorBrush FreezeBrush(string hex)
        {
            var brush = (SolidColorBrush)new BrushConverter().ConvertFromString(hex);
            if (brush != null && brush.CanFreeze) brush.Freeze();
            return brush;
        }

        private static void RebuildPalette(bool dark)
        {
            currentBrushes.Clear();
            if (!dark)
            {
                // Polished Default Fluent Light Palette (WCAG AA >= 4.5:1)
                currentBrushes["Brush.WindowBg"] = FreezeBrush("#F3F6FA");
                currentBrushes["Brush.SidebarBg"] = FreezeBrush("#EEF2F8");
                currentBrushes["Brush.ContentBg"] = FreezeBrush("#F7F9FC");
                currentBrushes["Brush.CardBg"] = FreezeBrush("#FFFFFF");
                currentBrushes["Brush.CardSubtle"] = FreezeBrush("#F6F8FB");
                currentBrushes["Brush.Border"] = FreezeBrush("#E2E8F0");
                currentBrushes["Brush.BorderStrong"] = FreezeBrush("#CBD5E1");
                currentBrushes["Brush.Divider"] = FreezeBrush("#EDF1F6");

                currentBrushes["Brush.TextPrimary"] = FreezeBrush("#18202C");
                currentBrushes["Brush.TextSecondary"] = FreezeBrush("#475569");
                currentBrushes["Brush.TextMuted"] = FreezeBrush("#64748B");

                currentBrushes["Brush.Accent"] = FreezeBrush("#0067C0");
                currentBrushes["Brush.AccentHover"] = FreezeBrush("#0058A6");
                currentBrushes["Brush.AccentPressed"] = FreezeBrush("#004578");
                currentBrushes["Brush.AccentDisabled"] = FreezeBrush("#93C0E8");
                currentBrushes["Brush.AccentSoft"] = FreezeBrush("#EBF4FF");
                currentBrushes["Brush.AccentBorder"] = FreezeBrush("#BFDBFE");

                currentBrushes["Brush.SecondaryBg"] = FreezeBrush("#FFFFFF");
                currentBrushes["Brush.SecondaryHover"] = FreezeBrush("#F1F5F9");
                currentBrushes["Brush.SecondaryPressed"] = FreezeBrush("#E2E8F0");

                currentBrushes["Brush.NavHover"] = FreezeBrush("#E4EAF3");
                currentBrushes["Brush.NavActiveBg"] = FreezeBrush("#FFFFFF");
                currentBrushes["Brush.NavActiveBorder"] = FreezeBrush("#DCE4EE");

                currentBrushes["Brush.InputBg"] = FreezeBrush("#FFFFFF");
                currentBrushes["Brush.ToggleOff"] = FreezeBrush("#CBD5E1");
                currentBrushes["Brush.ToggleOffHover"] = FreezeBrush("#94A3B8");
                currentBrushes["Brush.CodeBg"] = FreezeBrush("#0F172A");
                currentBrushes["Brush.CodeText"] = FreezeBrush("#E2E8F0");
                currentBrushes["Brush.CodeBorder"] = FreezeBrush("#1E293B");
                currentBrushes["Brush.ToastBg"] = FreezeBrush("#1E293B");
                currentBrushes["Brush.ToastText"] = FreezeBrush("#F8FAFC");
                currentBrushes["Brush.ScrollThumb"] = FreezeBrush("#CBD5E1");
                currentBrushes["Brush.ScrollThumbHover"] = FreezeBrush("#94A3B8");

                // Semantic Tones (Light)
                currentBrushes["Brush.Success"] = FreezeBrush("#107C10");
                currentBrushes["Brush.SuccessBg"] = FreezeBrush("#ECFDF3");
                currentBrushes["Brush.SuccessBorder"] = FreezeBrush("#ABEFC6");
                currentBrushes["Brush.SuccessText"] = FreezeBrush("#067647");

                currentBrushes["Brush.Info"] = FreezeBrush("#0067C0");
                currentBrushes["Brush.InfoBg"] = FreezeBrush("#EFF8FF");
                currentBrushes["Brush.InfoBorder"] = FreezeBrush("#B2DDFF");
                currentBrushes["Brush.InfoText"] = FreezeBrush("#175CD3");

                currentBrushes["Brush.Warn"] = FreezeBrush("#D97706");
                currentBrushes["Brush.WarnBg"] = FreezeBrush("#FFFAEB");
                currentBrushes["Brush.WarnBorder"] = FreezeBrush("#FEDF89");
                currentBrushes["Brush.WarnText"] = FreezeBrush("#B54708");

                currentBrushes["Brush.Danger"] = FreezeBrush("#D92D20");
                currentBrushes["Brush.DangerBg"] = FreezeBrush("#FEF3F2");
                currentBrushes["Brush.DangerBorder"] = FreezeBrush("#FECDCA");
                currentBrushes["Brush.DangerText"] = FreezeBrush("#B42318");

                currentBrushes["Brush.Neutral"] = FreezeBrush("#526071");
                currentBrushes["Brush.NeutralBg"] = FreezeBrush("#F1F5F9");
                currentBrushes["Brush.NeutralBorder"] = FreezeBrush("#CBD5E1");
                currentBrushes["Brush.NeutralText"] = FreezeBrush("#334155");
            }
            else
            {
                // Fluent Dark Palette (Accessible contrast on dark slate)
                currentBrushes["Brush.WindowBg"] = FreezeBrush("#161A22");
                currentBrushes["Brush.SidebarBg"] = FreezeBrush("#1B202A");
                currentBrushes["Brush.ContentBg"] = FreezeBrush("#13171F");
                currentBrushes["Brush.CardBg"] = FreezeBrush("#1E2430");
                currentBrushes["Brush.CardSubtle"] = FreezeBrush("#252C3B");
                currentBrushes["Brush.Border"] = FreezeBrush("#2C3445");
                currentBrushes["Brush.BorderStrong"] = FreezeBrush("#3B465C");
                currentBrushes["Brush.Divider"] = FreezeBrush("#262E3D");

                currentBrushes["Brush.TextPrimary"] = FreezeBrush("#F1F5F9");
                currentBrushes["Brush.TextSecondary"] = FreezeBrush("#A3B1C6");
                currentBrushes["Brush.TextMuted"] = FreezeBrush("#8594AC");

                currentBrushes["Brush.Accent"] = FreezeBrush("#1A76D2");
                currentBrushes["Brush.AccentHover"] = FreezeBrush("#2B85DF");
                currentBrushes["Brush.AccentPressed"] = FreezeBrush("#145EA8");
                currentBrushes["Brush.AccentDisabled"] = FreezeBrush("#2A4B6E");
                currentBrushes["Brush.AccentSoft"] = FreezeBrush("#1B314C");
                currentBrushes["Brush.AccentBorder"] = FreezeBrush("#2D5B8F");

                currentBrushes["Brush.SecondaryBg"] = FreezeBrush("#252C3B");
                currentBrushes["Brush.SecondaryHover"] = FreezeBrush("#2F384A");
                currentBrushes["Brush.SecondaryPressed"] = FreezeBrush("#39445A");

                currentBrushes["Brush.NavHover"] = FreezeBrush("#232A38");
                currentBrushes["Brush.NavActiveBg"] = FreezeBrush("#273041");
                currentBrushes["Brush.NavActiveBorder"] = FreezeBrush("#344056");

                currentBrushes["Brush.InputBg"] = FreezeBrush("#151A23");
                currentBrushes["Brush.ToggleOff"] = FreezeBrush("#475569");
                currentBrushes["Brush.ToggleOffHover"] = FreezeBrush("#64748B");
                currentBrushes["Brush.CodeBg"] = FreezeBrush("#0B0F17");
                currentBrushes["Brush.CodeText"] = FreezeBrush("#CBD5E1");
                currentBrushes["Brush.CodeBorder"] = FreezeBrush("#222B3B");
                currentBrushes["Brush.ToastBg"] = FreezeBrush("#273244");
                currentBrushes["Brush.ToastText"] = FreezeBrush("#F8FAFC");
                currentBrushes["Brush.ScrollThumb"] = FreezeBrush("#3B465C");
                currentBrushes["Brush.ScrollThumbHover"] = FreezeBrush("#52607A");

                // Semantic Tones (Dark)
                currentBrushes["Brush.Success"] = FreezeBrush("#34D399");
                currentBrushes["Brush.SuccessBg"] = FreezeBrush("#123128");
                currentBrushes["Brush.SuccessBorder"] = FreezeBrush("#1E5C47");
                currentBrushes["Brush.SuccessText"] = FreezeBrush("#6EE7B7");

                currentBrushes["Brush.Info"] = FreezeBrush("#60A5FA");
                currentBrushes["Brush.InfoBg"] = FreezeBrush("#162B47");
                currentBrushes["Brush.InfoBorder"] = FreezeBrush("#285284");
                currentBrushes["Brush.InfoText"] = FreezeBrush("#93C5FD");

                currentBrushes["Brush.Warn"] = FreezeBrush("#FBBF24");
                currentBrushes["Brush.WarnBg"] = FreezeBrush("#362A13");
                currentBrushes["Brush.WarnBorder"] = FreezeBrush("#6A4F1B");
                currentBrushes["Brush.WarnText"] = FreezeBrush("#FCD34D");

                currentBrushes["Brush.Danger"] = FreezeBrush("#F87171");
                currentBrushes["Brush.DangerBg"] = FreezeBrush("#381B21");
                currentBrushes["Brush.DangerBorder"] = FreezeBrush("#722C36");
                currentBrushes["Brush.DangerText"] = FreezeBrush("#FCA5A5");

                currentBrushes["Brush.Neutral"] = FreezeBrush("#94A3B8");
                currentBrushes["Brush.NeutralBg"] = FreezeBrush("#232A38");
                currentBrushes["Brush.NeutralBorder"] = FreezeBrush("#364154");
                currentBrushes["Brush.NeutralText"] = FreezeBrush("#CBD5E1");
            }
        }

        internal static SolidColorBrush GetBrush(string key)
        {
            SolidColorBrush b;
            if (currentBrushes.TryGetValue(key, out b)) return b;
            return Brushes.Transparent;
        }

        internal static void GetToneBrushes(StatusTone tone, out SolidColorBrush accent, out SolidColorBrush softBg, out SolidColorBrush border, out SolidColorBrush text)
        {
            switch (tone)
            {
                case StatusTone.Success:
                    accent = GetBrush("Brush.Success");
                    softBg = GetBrush("Brush.SuccessBg");
                    border = GetBrush("Brush.SuccessBorder");
                    text = GetBrush("Brush.SuccessText");
                    return;
                case StatusTone.Info:
                    accent = GetBrush("Brush.Info");
                    softBg = GetBrush("Brush.InfoBg");
                    border = GetBrush("Brush.InfoBorder");
                    text = GetBrush("Brush.InfoText");
                    return;
                case StatusTone.Warning:
                    accent = GetBrush("Brush.Warn");
                    softBg = GetBrush("Brush.WarnBg");
                    border = GetBrush("Brush.WarnBorder");
                    text = GetBrush("Brush.WarnText");
                    return;
                case StatusTone.Danger:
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

        private static void PopulateResources(ResourceDictionary dict)
        {
            if (dict == null) return;
            foreach (var kv in currentBrushes)
                dict[kv.Key] = kv.Value;
        }

        private static void ApplyToApplicationResources()
        {
            try
            {
                if (Application.Current != null)
                {
                    PopulateResources(Application.Current.Resources);
                    EnsureGlobalControlStyles(Application.Current.Resources);
                }
            }
            catch { }
        }

        private static void EnsureGlobalControlStyles(ResourceDictionary dict)
        {
            if (dict == null) return;
            if (!dict.Contains(typeof(ScrollBar)))
                dict[typeof(ScrollBar)] = CreateSlimScrollBarStyle();
            if (!dict.Contains(typeof(ToolTip)))
                dict[typeof(ToolTip)] = CreateFluentToolTipStyle();
        }

        internal static void RegisterWindow(Window window, bool requestWin11RoundCorners = false)
        {
            if (window == null) return;
            EnsureInitialized();
            PopulateResources(window.Resources);
            EnsureGlobalControlStyles(window.Resources);
            window.SetResourceReference(Control.BackgroundProperty, "Brush.WindowBg");
            window.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
            window.FontFamily = UiFont;
            window.FontSize = 13;
            window.UseLayoutRounding = true;
            TextOptions.SetTextFormattingMode(window, TextFormattingMode.Display);

            lock (syncLock)
            {
                trackedWindows.RemoveAll(wr => !wr.IsAlive);
                bool exists = false;
                for (int i = 0; i < trackedWindows.Count; i++)
                {
                    if (ReferenceEquals(trackedWindows[i].Target, window)) { exists = true; break; }
                }
                if (!exists) trackedWindows.Add(new WeakReference(window));
            }

            EventHandler onInit = null;
            onInit = (s, e) =>
            {
                ApplyDwmAttributes(window, IsDark, requestWin11RoundCorners);
                window.SourceInitialized -= onInit;
            };
            window.SourceInitialized += onInit;
            ApplyDwmAttributes(window, IsDark, requestWin11RoundCorners);
        }

        private static void RefreshAllTrackedWindows()
        {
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
                    ApplyDwmAttributes(live[i], IsDark, !live[i].AllowsTransparency && live[i].WindowStyle == WindowStyle.None);
                }
                catch { }
            }
        }

        internal static void ApplyDwmAttributes(Window window, bool dark, bool roundCorners)
        {
            if (window == null) return;
            try
            {
                // Never ask Windows 11 DWM to round a WPF AllowsTransparency=True layered window,
                // otherwise DWM draws a ghost rounded border around the outer transparent shadow margin.
                if (window.AllowsTransparency) return;
                IntPtr hwnd = new WindowInteropHelper(window).Handle;
                ApplyDwmAttributesToHandle(hwnd, dark, roundCorners);
            }
            catch { }
        }

        internal static void ApplyDwmAttributesToHandle(IntPtr hwnd, bool dark, bool roundCorners)
        {
            if (hwnd == IntPtr.Zero) return;
            try
            {
                int darkVal = dark ? 1 : 0;
                int hr = DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkMode, ref darkVal, sizeof(int));
                if (hr != 0)
                    DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkModeBefore20H1, ref darkVal, sizeof(int));
                if (roundCorners)
                {
                    int pref = DwmwcpRound;
                    DwmSetWindowAttribute(hwnd, DwmwaWindowCornerPreference, ref pref, sizeof(int));
                }
            }
            catch { }
        }

        internal static Style CreateButtonStyle(string kind, bool compact)
        {
            bool isPrimary = kind == "primary";
            bool isGhost = kind == "ghost";
            bool isDangerSoft = kind == "dangerSoft";

            var style = new Style(typeof(Button));
            style.Setters.Add(new Setter(Control.FontFamilyProperty, UiFont));
            style.Setters.Add(new Setter(Control.FontSizeProperty, compact ? 12.0 : 13.0));
            style.Setters.Add(new Setter(Control.FontWeightProperty, isPrimary ? FontWeights.SemiBold : FontWeights.Medium));
            style.Setters.Add(new Setter(Control.PaddingProperty, compact ? new Thickness(10, 4, 10, 4) : new Thickness(14, 7, 14, 7)));
            style.Setters.Add(new Setter(FrameworkElement.CursorProperty, Cursors.Hand));
            style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Center));
            style.Setters.Add(new Setter(Control.VerticalContentAlignmentProperty, VerticalAlignment.Center));
            style.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(1)));

            if (isPrimary)
            {
                style.Setters.Add(new Setter(Control.ForegroundProperty, Brushes.White));
                style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.Accent")));
                style.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("Brush.Accent")));
            }
            else if (isGhost)
            {
                style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.InfoText")));
                style.Setters.Add(new Setter(Control.BackgroundProperty, Brushes.Transparent));
                style.Setters.Add(new Setter(Control.BorderBrushProperty, Brushes.Transparent));
            }
            else if (isDangerSoft)
            {
                style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.DangerText")));
                style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.DangerBg")));
                style.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("Brush.DangerBorder")));
            }
            else
            {
                style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.TextPrimary")));
                style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.SecondaryBg")));
                style.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("Brush.BorderStrong")));
            }

            var template = new ControlTemplate(typeof(Button));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "bd";
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(compact ? 6 : 7));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));

            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(FrameworkElement.HorizontalAlignmentProperty, new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
            cp.SetValue(FrameworkElement.VerticalAlignmentProperty, new TemplateBindingExtension(Control.VerticalContentAlignmentProperty));
            cp.SetValue(ContentPresenter.RecognizesAccessKeyProperty, true);
            bd.AppendChild(cp);
            template.VisualTree = bd;

            var hover = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            if (isPrimary)
            {
                hover.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.AccentHover"), "bd"));
                hover.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.AccentHover"), "bd"));
            }
            else if (isGhost)
            {
                hover.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.AccentSoft"), "bd"));
            }
            else if (isDangerSoft)
            {
                hover.Setters.Add(new Setter(UIElement.OpacityProperty, 0.88, "bd"));
            }
            else
            {
                hover.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.SecondaryHover"), "bd"));
            }
            template.Triggers.Add(hover);

            var pressed = new Trigger { Property = ButtonBase.IsPressedProperty, Value = true };
            if (isPrimary)
            {
                pressed.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.AccentPressed"), "bd"));
                pressed.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.AccentPressed"), "bd"));
            }
            else if (isGhost)
            {
                pressed.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.AccentBorder"), "bd"));
            }
            else
            {
                pressed.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.SecondaryPressed"), "bd"));
            }
            template.Triggers.Add(pressed);

            var disabled = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            if (isPrimary)
            {
                disabled.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.AccentDisabled"), "bd"));
                disabled.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.AccentDisabled"), "bd"));
                disabled.Setters.Add(new Setter(Control.ForegroundProperty, Brushes.White));
            }
            else
            {
                disabled.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.CardSubtle"), "bd"));
                disabled.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.TextMuted")));
                disabled.Setters.Add(new Setter(UIElement.OpacityProperty, 0.7, "bd"));
            }
            template.Triggers.Add(disabled);

            style.Setters.Add(new Setter(Control.TemplateProperty, template));
            return style;
        }

        internal static readonly Style PrimaryButtonStyle = CreateButtonStyle("primary", false);
        internal static readonly Style SecondaryButtonStyle = CreateButtonStyle("secondary", false);
        internal static readonly Style CompactPrimaryButtonStyle = CreateButtonStyle("primary", true);
        internal static readonly Style CompactSecondaryButtonStyle = CreateButtonStyle("secondary", true);
        internal static readonly Style GhostButtonStyle = CreateButtonStyle("ghost", true);
        internal static readonly Style DangerSoftButtonStyle = CreateButtonStyle("dangerSoft", true);
        internal static readonly Style FluentToggleSwitchStyle = CreateToggleSwitchStyle();
        internal static readonly Style FluentPresetCardStyle = CreatePresetCardRadioStyle();
        internal static readonly Style FluentProgressBarStyle = CreateFluentProgressBarStyle();
        internal static readonly Style FluentSegmentedButtonStyle = CreateSegmentedButtonStyle();
        internal static readonly Style FluentComboBoxStyle = CreateFluentComboBoxStyle();

        private static Style CreateSegmentedButtonStyle()
        {
            var style = new Style(typeof(Button));
            style.Setters.Add(new Setter(Control.FontFamilyProperty, UiFont));
            style.Setters.Add(new Setter(FrameworkElement.CursorProperty, Cursors.Hand));
            style.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(1)));
            style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Center));
            style.Setters.Add(new Setter(Control.VerticalContentAlignmentProperty, VerticalAlignment.Center));

            var tpl = new ControlTemplate(typeof(Button));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "sbd";
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(6));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(FrameworkElement.HorizontalAlignmentProperty, new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
            cp.SetValue(FrameworkElement.VerticalAlignmentProperty, new TemplateBindingExtension(Control.VerticalContentAlignmentProperty));
            bd.AppendChild(cp);
            tpl.VisualTree = bd;

            var hov = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hov.Setters.Add(new Setter(UIElement.OpacityProperty, 0.9, "sbd"));
            tpl.Triggers.Add(hov);

            style.Setters.Add(new Setter(Control.TemplateProperty, tpl));
            return style;
        }

        private static Style CreateFluentComboBoxStyle()
        {
            const string xaml =
                "<Style xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" " +
                "xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\" TargetType=\"{x:Type ComboBox}\">" +
                "<Setter Property=\"Background\" Value=\"{DynamicResource Brush.InputBg}\"/>" +
                "<Setter Property=\"Foreground\" Value=\"{DynamicResource Brush.TextPrimary}\"/>" +
                "<Setter Property=\"BorderBrush\" Value=\"{DynamicResource Brush.BorderStrong}\"/>" +
                "<Setter Property=\"BorderThickness\" Value=\"1\"/>" +
                "<Setter Property=\"Padding\" Value=\"10,5,28,5\"/>" +
                "<Setter Property=\"MinHeight\" Value=\"32\"/>" +
                "<Setter Property=\"Cursor\" Value=\"Hand\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type ComboBox}\">" +
                "<Grid>" +
                "<ToggleButton Name=\"ToggleButton\" Focusable=\"False\" IsChecked=\"{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}\" ClickMode=\"Press\">" +
                "<ToggleButton.Template><ControlTemplate TargetType=\"{x:Type ToggleButton}\">" +
                "<Border x:Name=\"tbd\" CornerRadius=\"7\" Background=\"{DynamicResource Brush.InputBg}\" BorderBrush=\"{DynamicResource Brush.BorderStrong}\" BorderThickness=\"1\">" +
                "<Grid><Grid.ColumnDefinitions><ColumnDefinition Width=\"*\"/><ColumnDefinition Width=\"26\"/></Grid.ColumnDefinitions>" +
                "<Path Grid.Column=\"1\" Data=\"M0,0 L4,4 L8,0\" Stroke=\"{DynamicResource Brush.TextSecondary}\" StrokeThickness=\"1.6\" StrokeStartLineCap=\"Round\" StrokeEndLineCap=\"Round\" HorizontalAlignment=\"Center\" VerticalAlignment=\"Center\"/>" +
                "</Grid></Border>" +
                "<ControlTemplate.Triggers>" +
                "<Trigger Property=\"IsMouseOver\" Value=\"True\"><Setter TargetName=\"tbd\" Property=\"BorderBrush\" Value=\"{DynamicResource Brush.Accent}\"/></Trigger>" +
                "<Trigger Property=\"IsChecked\" Value=\"True\"><Setter TargetName=\"tbd\" Property=\"BorderBrush\" Value=\"{DynamicResource Brush.Accent}\"/></Trigger>" +
                "</ControlTemplate.Triggers></ControlTemplate></ToggleButton.Template></ToggleButton>" +
                "<ContentPresenter Name=\"ContentSite\" IsHitTestVisible=\"False\" Content=\"{TemplateBinding SelectionBoxItem}\" ContentTemplate=\"{TemplateBinding SelectionBoxItemTemplate}\" Margin=\"10,5,28,5\" VerticalAlignment=\"Center\" HorizontalAlignment=\"Left\"/>" +
                "<Popup Name=\"Popup\" Placement=\"Bottom\" IsOpen=\"{TemplateBinding IsDropDownOpen}\" AllowsTransparency=\"True\" Focusable=\"False\" PopupAnimation=\"Slide\">" +
                "<Border Margin=\"0,4,0,4\" MinWidth=\"{TemplateBinding ActualWidth}\" MaxHeight=\"{TemplateBinding MaxDropDownHeight}\" CornerRadius=\"8\" Background=\"{DynamicResource Brush.CardBg}\" BorderBrush=\"{DynamicResource Brush.BorderStrong}\" BorderThickness=\"1\" Padding=\"4\">" +
                "<ScrollViewer VerticalScrollBarVisibility=\"Auto\"><StackPanel IsItemsHost=\"True\"/></ScrollViewer>" +
                "</Border></Popup>" +
                "</Grid></ControlTemplate></Setter.Value></Setter>" +
                "<Setter Property=\"ItemContainerStyle\"><Setter.Value><Style TargetType=\"{x:Type ComboBoxItem}\">" +
                "<Setter Property=\"Foreground\" Value=\"{DynamicResource Brush.TextPrimary}\"/>" +
                "<Setter Property=\"Background\" Value=\"Transparent\"/>" +
                "<Setter Property=\"Padding\" Value=\"8,6,8,6\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type ComboBoxItem}\">" +
                "<Border x:Name=\"ibd\" CornerRadius=\"5\" Background=\"{TemplateBinding Background}\" Padding=\"{TemplateBinding Padding}\"><ContentPresenter/></Border>" +
                "<ControlTemplate.Triggers>" +
                "<Trigger Property=\"IsHighlighted\" Value=\"True\"><Setter TargetName=\"ibd\" Property=\"Background\" Value=\"{DynamicResource Brush.AccentSoft}\"/></Trigger>" +
                "<Trigger Property=\"IsSelected\" Value=\"True\"><Setter TargetName=\"ibd\" Property=\"Background\" Value=\"{DynamicResource Brush.AccentSoft}\"/><Setter Property=\"FontWeight\" Value=\"SemiBold\"/></Trigger>" +
                "</ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>" +
                "</Style></Setter.Value></Setter></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        // Styles a real CheckBox as a modern Windows 11 pill toggle switch (content on left or optional, switch track on right/left)
        private static Style CreateToggleSwitchStyle()
        {
            const string xaml =
                "<Style xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" " +
                "xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\" " +
                "xmlns:sys=\"clr-namespace:System;assembly=mscorlib\" TargetType=\"{x:Type CheckBox}\">" +
                "<Setter Property=\"FontFamily\" Value=\"Microsoft YaHei UI, Segoe UI, SimSun\"/>" +
                "<Setter Property=\"FontSize\" Value=\"13\"/>" +
                "<Setter Property=\"Foreground\" Value=\"{DynamicResource Brush.TextPrimary}\"/>" +
                "<Setter Property=\"Cursor\" Value=\"Hand\"/>" +
                "<Setter Property=\"VerticalContentAlignment\" Value=\"Center\"/>" +
                "<Setter Property=\"HorizontalContentAlignment\" Value=\"Stretch\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type CheckBox}\">" +
                "<Grid Background=\"Transparent\">" +
                "<Grid.ColumnDefinitions><ColumnDefinition Width=\"Auto\"/><ColumnDefinition Width=\"*\"/></Grid.ColumnDefinitions>" +
                "<Border x:Name=\"track\" Grid.Column=\"0\" Width=\"40\" Height=\"22\" CornerRadius=\"11\" Background=\"{DynamicResource Brush.ToggleOff}\" VerticalAlignment=\"Center\" Padding=\"3\">" +
                "<Border x:Name=\"knob\" Width=\"16\" Height=\"16\" CornerRadius=\"8\" Background=\"White\" HorizontalAlignment=\"Left\" VerticalAlignment=\"Center\"/>" +
                "</Border>" +
                "<ContentPresenter x:Name=\"cp\" Grid.Column=\"1\" Margin=\"10,0,0,0\" VerticalAlignment=\"Center\" HorizontalAlignment=\"Stretch\" RecognizesAccessKey=\"False\">" +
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
                "<MultiTrigger><MultiTrigger.Conditions><Condition Property=\"IsMouseOver\" Value=\"True\"/><Condition Property=\"IsChecked\" Value=\"False\"/></MultiTrigger.Conditions>" +
                "<Setter TargetName=\"track\" Property=\"Background\" Value=\"{DynamicResource Brush.ToggleOffHover}\"/>" +
                "</MultiTrigger>" +
                "<MultiTrigger><MultiTrigger.Conditions><Condition Property=\"IsMouseOver\" Value=\"True\"/><Condition Property=\"IsChecked\" Value=\"True\"/></MultiTrigger.Conditions>" +
                "<Setter TargetName=\"track\" Property=\"Background\" Value=\"{DynamicResource Brush.AccentHover}\"/>" +
                "</MultiTrigger>" +
                "<Trigger Property=\"HasContent\" Value=\"False\">" +
                "<Setter TargetName=\"cp\" Property=\"Visibility\" Value=\"Collapsed\"/>" +
                "</Trigger>" +
                "<Trigger Property=\"IsEnabled\" Value=\"False\">" +
                "<Setter TargetName=\"track\" Property=\"Opacity\" Value=\"0.5\"/>" +
                "<Setter Property=\"Foreground\" Value=\"{DynamicResource Brush.TextMuted}\"/>" +
                "</Trigger>" +
                "</ControlTemplate.Triggers>" +
                "</ControlTemplate></Setter.Value></Setter></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        // Styles a real RadioButton as a Fluent selectable card (works with IsChecked + GroupName!)
        private static Style CreatePresetCardRadioStyle()
        {
            var style = new Style(typeof(RadioButton));
            style.Setters.Add(new Setter(Control.FontFamilyProperty, UiFont));
            style.Setters.Add(new Setter(Control.FontSizeProperty, 12.5));
            style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.TextPrimary")));
            style.Setters.Add(new Setter(FrameworkElement.CursorProperty, Cursors.Hand));
            style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(12, 10, 12, 10)));
            style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Stretch));
            style.Setters.Add(new Setter(Control.VerticalContentAlignmentProperty, VerticalAlignment.Top));

            var template = new ControlTemplate(typeof(RadioButton));
            var card = new FrameworkElementFactory(typeof(Border));
            card.Name = "card";
            card.SetValue(Border.CornerRadiusProperty, new CornerRadius(9));
            card.SetValue(Border.BackgroundProperty, new DynamicResourceExtension("Brush.CardBg"));
            card.SetValue(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.Border"));
            card.SetValue(Border.BorderThicknessProperty, new Thickness(1.5));
            card.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));

            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(FrameworkElement.HorizontalAlignmentProperty, new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
            cp.SetValue(FrameworkElement.VerticalAlignmentProperty, new TemplateBindingExtension(Control.VerticalContentAlignmentProperty));
            card.AppendChild(cp);
            template.VisualTree = card;

            var hover = new MultiTrigger();
            hover.Conditions.Add(new Condition(UIElement.IsMouseOverProperty, true));
            hover.Conditions.Add(new Condition(ToggleButton.IsCheckedProperty, false));
            hover.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.CardSubtle"), "card"));
            hover.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.BorderStrong"), "card"));
            template.Triggers.Add(hover);

            var selected = new Trigger { Property = ToggleButton.IsCheckedProperty, Value = true };
            selected.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("Brush.AccentSoft"), "card"));
            selected.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.Accent"), "card"));
            template.Triggers.Add(selected);

            var disabled = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            disabled.Setters.Add(new Setter(UIElement.OpacityProperty, 0.55, "card"));
            template.Triggers.Add(disabled);

            style.Setters.Add(new Setter(Control.TemplateProperty, template));
            return style;
        }

        private static Style CreateFluentProgressBarStyle()
        {
            var style = new Style(typeof(ProgressBar));
            style.Setters.Add(new Setter(FrameworkElement.HeightProperty, 8.0));
            style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.Divider")));
            style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.Accent")));

            var template = new ControlTemplate(typeof(ProgressBar));
            var grid = new FrameworkElementFactory(typeof(Grid));
            var track = new FrameworkElementFactory(typeof(Border));
            track.Name = "PART_Track";
            track.SetValue(Border.CornerRadiusProperty, new CornerRadius(4));
            track.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            grid.AppendChild(track);

            var indicatorHost = new FrameworkElementFactory(typeof(Border));
            indicatorHost.Name = "PART_Indicator";
            indicatorHost.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Left);
            indicatorHost.SetValue(Border.CornerRadiusProperty, new CornerRadius(4));
            indicatorHost.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.ForegroundProperty));
            grid.AppendChild(indicatorHost);

            template.VisualTree = grid;
            style.Setters.Add(new Setter(Control.TemplateProperty, template));
            return style;
        }

        private static Style CreateFluentToolTipStyle()
        {
            var style = new Style(typeof(ToolTip));
            style.Setters.Add(new Setter(Control.FontFamilyProperty, UiFont));
            style.Setters.Add(new Setter(Control.FontSizeProperty, 12.0));
            style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("Brush.TextPrimary")));
            style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("Brush.CardBg")));
            style.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("Brush.BorderStrong")));
            style.Setters.Add(new Setter(Control.BorderThicknessProperty, new Thickness(1)));
            style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(9, 6, 9, 6)));
            return style;
        }

        private static Style CreateSlimScrollBarStyle()
        {
            const string xaml =
                "<Style xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" " +
                "xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\" TargetType=\"{x:Type ScrollBar}\">" +
                "<Setter Property=\"Background\" Value=\"Transparent\"/>" +
                "<Setter Property=\"Width\" Value=\"9\"/>" +
                "<Setter Property=\"MinWidth\" Value=\"9\"/>" +
                "<Setter Property=\"Template\">" +
                "<Setter.Value><ControlTemplate TargetType=\"{x:Type ScrollBar}\">" +
                "<Track x:Name=\"PART_Track\" IsDirectionReversed=\"True\">" +
                "<Track.DecreaseRepeatButton><RepeatButton Command=\"ScrollBar.PageUpCommand\" Opacity=\"0\" Focusable=\"False\"/></Track.DecreaseRepeatButton>" +
                "<Track.IncreaseRepeatButton><RepeatButton Command=\"ScrollBar.PageDownCommand\" Opacity=\"0\" Focusable=\"False\"/></Track.IncreaseRepeatButton>" +
                "<Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType=\"{x:Type Thumb}\">" +
                "<Border x:Name=\"tb\" CornerRadius=\"4\" Margin=\"2\" Background=\"{DynamicResource Brush.ScrollThumb}\"/>" +
                "<ControlTemplate.Triggers><Trigger Property=\"IsMouseOver\" Value=\"True\">" +
                "<Setter TargetName=\"tb\" Property=\"Background\" Value=\"{DynamicResource Brush.ScrollThumbHover}\"/>" +
                "</Trigger></ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>" +
                "</Track></ControlTemplate></Setter.Value></Setter>" +
                "<Style.Triggers><Trigger Property=\"Orientation\" Value=\"Horizontal\">" +
                "<Setter Property=\"Height\" Value=\"9\"/><Setter Property=\"MinHeight\" Value=\"9\"/>" +
                "<Setter Property=\"Width\" Value=\"Auto\"/><Setter Property=\"MinWidth\" Value=\"0\"/>" +
                "<Setter Property=\"Template\"><Setter.Value><ControlTemplate TargetType=\"{x:Type ScrollBar}\">" +
                "<Track x:Name=\"PART_Track\" IsDirectionReversed=\"False\">" +
                "<Track.DecreaseRepeatButton><RepeatButton Command=\"ScrollBar.PageLeftCommand\" Opacity=\"0\" Focusable=\"False\"/></Track.DecreaseRepeatButton>" +
                "<Track.IncreaseRepeatButton><RepeatButton Command=\"ScrollBar.PageRightCommand\" Opacity=\"0\" Focusable=\"False\"/></Track.IncreaseRepeatButton>" +
                "<Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType=\"{x:Type Thumb}\">" +
                "<Border x:Name=\"tb\" CornerRadius=\"4\" Margin=\"2\" Background=\"{DynamicResource Brush.ScrollThumb}\"/>" +
                "<ControlTemplate.Triggers><Trigger Property=\"IsMouseOver\" Value=\"True\">" +
                "<Setter TargetName=\"tb\" Property=\"Background\" Value=\"{DynamicResource Brush.ScrollThumbHover}\"/>" +
                "</Trigger></ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>" +
                "</Track></ControlTemplate></Setter.Value></Setter>" +
                "</Trigger></Style.Triggers></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        internal static void StyleInputControl(Control control)
        {
            control.SetResourceReference(Control.BackgroundProperty, "Brush.InputBg");
            control.SetResourceReference(Control.ForegroundProperty, "Brush.TextPrimary");
            control.SetResourceReference(Control.BorderBrushProperty, "Brush.BorderStrong");
            control.BorderThickness = new Thickness(1);
            control.Padding = new Thickness(9, 5, 9, 5);
            control.MinHeight = 32;
            control.VerticalContentAlignment = VerticalAlignment.Center;
            control.FontFamily = UiFont;
            control.FontSize = 13;

            var tb = control as TextBox;
            if (tb != null)
            {
                tb.SetResourceReference(TextBoxBase.CaretBrushProperty, "Brush.TextPrimary");
                tb.SetResourceReference(TextBoxBase.SelectionBrushProperty, "Brush.Accent");
                tb.Template = CreateRoundedTextBoxTemplate();
            }
            var pb = control as PasswordBox;
            if (pb != null)
            {
                pb.SetResourceReference(PasswordBox.CaretBrushProperty, "Brush.TextPrimary");
                pb.SetResourceReference(PasswordBox.SelectionBrushProperty, "Brush.Accent");
                pb.Template = CreateRoundedPasswordBoxTemplate();
            }
            var cb = control as ComboBox;
            if (cb != null)
            {
                cb.Style = FluentComboBoxStyle;
            }
        }

        private static ControlTemplate CreateRoundedTextBoxTemplate()
        {
            var template = new ControlTemplate(typeof(TextBox));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "bd";
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(7));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bd.SetValue(Border.SnapsToDevicePixelsProperty, true);

            var sv = new FrameworkElementFactory(typeof(ScrollViewer));
            sv.Name = "PART_ContentHost";
            sv.SetValue(FrameworkElement.MarginProperty, new Thickness(0));
            sv.SetValue(UIElement.FocusableProperty, false);
            bd.AppendChild(sv);
            template.VisualTree = bd;

            var focused = new Trigger { Property = UIElement.IsKeyboardFocusedProperty, Value = true };
            focused.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.Accent"), "bd"));
            focused.Setters.Add(new Setter(Border.BorderThicknessProperty, new Thickness(1.5), "bd"));
            template.Triggers.Add(focused);

            var disabled = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            disabled.Setters.Add(new Setter(UIElement.OpacityProperty, 0.6, "bd"));
            template.Triggers.Add(disabled);

            return template;
        }

        private static ControlTemplate CreateRoundedPasswordBoxTemplate()
        {
            var template = new ControlTemplate(typeof(PasswordBox));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "bd";
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(7));
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bd.SetValue(Border.SnapsToDevicePixelsProperty, true);

            var sv = new FrameworkElementFactory(typeof(ScrollViewer));
            sv.Name = "PART_ContentHost";
            sv.SetValue(FrameworkElement.MarginProperty, new Thickness(0));
            sv.SetValue(UIElement.FocusableProperty, false);
            bd.AppendChild(sv);
            template.VisualTree = bd;

            var focused = new Trigger { Property = UIElement.IsKeyboardFocusedProperty, Value = true };
            focused.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Brush.Accent"), "bd"));
            focused.Setters.Add(new Setter(Border.BorderThicknessProperty, new Thickness(1.5), "bd"));
            template.Triggers.Add(focused);

            return template;
        }

        internal static Border CreateCard(UIElement child, Thickness padding, Thickness margin, double radius = 10)
        {
            var border = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(radius),
                Padding = padding,
                Margin = margin,
                Child = child
            };
            border.SetResourceReference(Border.BackgroundProperty, "Brush.CardBg");
            border.SetResourceReference(Border.BorderBrushProperty, "Brush.Border");
            return border;
        }

        internal static Border CreateSubtleBox(UIElement child, Thickness padding, Thickness margin, double radius = 8)
        {
            var border = new Border
            {
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(radius),
                Padding = padding,
                Margin = margin,
                Child = child
            };
            border.SetResourceReference(Border.BackgroundProperty, "Brush.CardSubtle");
            border.SetResourceReference(Border.BorderBrushProperty, "Brush.Divider");
            return border;
        }

        internal static Border CreateStatusPill(string text, StatusTone tone, out TextBlock textBlock)
        {
            textBlock = new TextBlock
            {
                Text = text ?? "",
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center
            };
            var pill = new Border
            {
                CornerRadius = new CornerRadius(11),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(9, 2, 9, 2),
                VerticalAlignment = VerticalAlignment.Center,
                Child = textBlock
            };
            ApplyPillTone(pill, textBlock, tone);
            return pill;
        }

        internal static void ApplyPillTone(Border pill, TextBlock textBlock, StatusTone tone)
        {
            string bgKey, borderKey, textKey;
            switch (tone)
            {
                case StatusTone.Success: bgKey = "Brush.SuccessBg"; borderKey = "Brush.SuccessBorder"; textKey = "Brush.SuccessText"; break;
                case StatusTone.Info: bgKey = "Brush.InfoBg"; borderKey = "Brush.InfoBorder"; textKey = "Brush.InfoText"; break;
                case StatusTone.Warning: bgKey = "Brush.WarnBg"; borderKey = "Brush.WarnBorder"; textKey = "Brush.WarnText"; break;
                case StatusTone.Danger: bgKey = "Brush.DangerBg"; borderKey = "Brush.DangerBorder"; textKey = "Brush.DangerText"; break;
                default: bgKey = "Brush.NeutralBg"; borderKey = "Brush.NeutralBorder"; textKey = "Brush.NeutralText"; break;
            }
            pill.SetResourceReference(Border.BackgroundProperty, bgKey);
            pill.SetResourceReference(Border.BorderBrushProperty, borderKey);
            textBlock.SetResourceReference(TextBlock.ForegroundProperty, textKey);
        }

        internal static TextBlock CreatePageTitle(string text)
        {
            var tb = new TextBlock
            {
                Text = text,
                FontSize = 20,
                FontWeight = FontWeights.Bold
            };
            tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            return tb;
        }

        internal static TextBlock CreatePageSubtitle(string text)
        {
            var tb = new TextBlock
            {
                Text = text,
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 3, 0, 0)
            };
            tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            return tb;
        }

        internal static TextBlock CreateSectionTitle(string text)
        {
            var tb = new TextBlock
            {
                Text = text,
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 0, 0, 8)
            };
            tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextPrimary");
            return tb;
        }

        internal static TextBlock CreateHintText(string text)
        {
            var tb = new TextBlock
            {
                Text = text,
                FontSize = 11.5,
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 17
            };
            tb.SetResourceReference(TextBlock.ForegroundProperty, "Brush.TextSecondary");
            return tb;
        }

        internal static UIElement CreateDivider(Thickness margin)
        {
            var b = new Border { Height = 1, Margin = margin };
            b.SetResourceReference(Border.BackgroundProperty, "Brush.Divider");
            return b;
        }

        internal static DropShadowEffect CreateSoftShadow(double blur = 16, double depth = 4, double opacity = 0.14)
        {
            return new DropShadowEffect
            {
                Color = Colors.Black,
                BlurRadius = blur,
                ShadowDepth = depth,
                Direction = 270,
                Opacity = opacity
            };
        }
    }

    internal static class FluentIcons
    {
        // Crisp 20x20 / 16x16 stroke Path geometries matching our approved Fluent design
        internal const string Overview = "M3,3 H9 V9 H3 Z M11,3 H17 V9 H11 Z M3,11 H9 V17 H3 Z M11,11 H17 V17 H11 Z";
        internal const string Account = "M10,3.2 A3.2,3.2 0 1 1 9.99,3.2 Z M4,16.5 C4.8,13.5 7,12 10,12 C13,12 15.2,13.5 16,16.5";
        internal const string History = "M10,3 A7,7 0 1 1 9.99,3 Z M10,6.2 V10 L12.8,11.6";
        internal const string Sliders = "M3.5,6 H16.5 M3.5,10 H16.5 M3.5,14 H16.5 M7.5,4.2 V7.8 M13,8.2 V11.8 M9,12.2 V15.8";
        internal const string Settings = "M10,7.2 A2.8,2.8 0 1 1 9.99,7.2 Z M10,2.8 V4.8 M10,15.2 V17.2 M2.8,10 H4.8 M15.2,10 H17.2 M4.9,4.9 L6.4,6.4 M13.6,13.6 L15.1,15.1 M15.1,4.9 L13.6,6.4 M6.4,13.6 L4.9,15.1";
        internal const string Diagnostics = "M2.8,10 H6.2 L8.2,5 L11.8,15 L13.8,10 H17.2";
        internal const string Update = "M10,3.2 V12.5 M6.4,9 L10,12.6 L13.6,9 M3.8,15.8 H16.2";
        internal const string Search = "M8.8,3.2 A5.5,5.5 0 1 1 8.79,3.2 Z M12.8,12.8 L16.8,16.8";
        internal const string Login = "M11.5,3.5 H15.5 C16.3,3.5 17,4.2 17,5 V15 C17,15.8 16.3,16.5 15.5,16.5 H11.5 M3,10 H12.5 M9,6.5 L12.5,10 L9,13.5";
        internal const string Wifi = "M2.5,7.8 C6.6,3.9 13.4,3.9 17.5,7.8 M5.5,11 C8,8.6 12,8.6 14.5,11 M9.2,14.5 A1,1 0 1 1 10.8,14.5 A1,1 0 1 1 9.2,14.5";
        internal const string Refresh = "M16.2,10 A6.2,6.2 0 1 1 14.4,5.6 M16.2,3.4 V6.6 H13";
        internal const string Check = "M4,10.5 L8.2,14.8 L16.5,5.8";
        internal const string Alert = "M10,6.5 V10.8 M10,13.6 H10.02 M10,2.5 A7.5,7.5 0 1 1 9.99,2.5 Z";
        internal const string Cross = "M6.5,6.5 L13.5,13.5 M13.5,6.5 L6.5,13.5 M10,2.5 A7.5,7.5 0 1 1 9.99,2.5 Z";
        internal const string Globe = "M10,2.5 A7.5,7.5 0 1 1 9.99,2.5 Z M2.8,10 H17.2 M10,2.5 C12.4,4.8 13.6,7.4 13.6,10 C13.6,12.6 12.4,15.2 10,17.5 C7.6,15.2 6.4,12.6 6.4,10 C6.4,7.4 7.6,4.8 10,2.5 Z";
        internal const string Shield = "M10,2.5 L16.5,5.2 V9.8 C16.5,13.7 13.7,16.8 10,18 C6.3,16.8 3.5,13.7 3.5,9.8 V5.2 Z M7.2,10.2 L9.2,12.1 L13.2,8.1";
        internal const string Pause = "M6.2,4.5 V15.5 M13.8,4.5 V15.5";
        internal const string Play = "M6.5,4.2 L15.5,10 L6.5,15.8 Z";
        internal const string Sun = "M10,6.5 A3.5,3.5 0 1 1 9.99,6.5 Z M10,2.2 V4 M10,16 V17.8 M2.2,10 H4 M16,10 H17.8 M4.5,4.5 L5.8,5.8 M14.2,14.2 L15.5,15.5 M15.5,4.5 L14.2,5.8 M5.8,14.2 L4.5,15.5";
        internal const string Moon = "M15.8,12.4 A6.2,6.2 0 1 1 7.6,4.2 A5,5 0 0 0 15.8,12.4 Z";
        internal const string Monitor = "M3,4.2 H17 V13 H3 Z M7.5,16.5 H12.5 M10,13 V16.5";

        internal static Viewbox CreateIcon(string pathData, double size, string brushResourceKey = "Brush.TextSecondary", double strokeThickness = 1.75)
        {
            var path = new Path
            {
                Data = Geometry.Parse(pathData),
                StrokeThickness = strokeThickness,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeLineJoin = PenLineJoin.Round,
                Width = 20,
                Height = 20
            };
            if (!String.IsNullOrEmpty(brushResourceKey))
                path.SetResourceReference(Shape.StrokeProperty, brushResourceKey);
            return new Viewbox
            {
                Width = size,
                Height = size,
                Stretch = Stretch.Uniform,
                Child = path
            };
        }

        internal static Viewbox CreateIconWithBrush(string pathData, double size, Brush strokeBrush, double strokeThickness = 1.8)
        {
            var path = new Path
            {
                Data = Geometry.Parse(pathData),
                Stroke = strokeBrush,
                StrokeThickness = strokeThickness,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeLineJoin = PenLineJoin.Round,
                Width = 20,
                Height = 20
            };
            return new Viewbox
            {
                Width = size,
                Height = size,
                Stretch = Stretch.Uniform,
                Child = path
            };
        }

        // Crisp vector AHU 1928 + Wi-Fi arcs app brand emblem
        internal static FrameworkElement CreateBrandLogo(double size)
        {
            var canvas = new Canvas { Width = 64, Height = 64 };
            var bg = new Rectangle
            {
                Width = 64,
                Height = 64,
                RadiusX = 14,
                RadiusY = 14,
                Fill = new LinearGradientBrush(
                    (Color)ColorConverter.ConvertFromString("#0039D6"),
                    (Color)ColorConverter.ConvertFromString("#0089F7"),
                    new Point(0.1, 0.9),
                    new Point(0.9, 0.1))
            };
            canvas.Children.Add(bg);

            var arc1 = new Path
            {
                Data = Geometry.Parse("M12,22 C23.5,11.5 40.5,11.5 52,22"),
                Stroke = Brushes.White,
                StrokeThickness = 4.2,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round
            };
            var arc2 = new Path
            {
                Data = Geometry.Parse("M19.5,29 C26.8,22.5 37.2,22.5 44.5,29"),
                Stroke = Brushes.White,
                StrokeThickness = 4.2,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round
            };
            var gate = new Path
            {
                Data = Geometry.Parse("M10,47 V37 H16 V35 H22 V39 H25 V33 H29 V30 H35 V33 H39 V39 H42 V35 H48 V37 H54 V47 H48 C48,44.8 45.8,43.8 43.5,43.8 C41.2,43.8 39,44.8 39,47 H36 C36,44.5 34.2,43.2 32,43.2 C29.8,43.2 28,44.5 28,47 H25 C25,44.8 22.8,43.8 20.5,43.8 C18.2,43.8 16,44.8 16,47 Z"),
                Fill = Brushes.White
            };
            var yearText = new TextBlock
            {
                Text = "1928",
                Foreground = Brushes.White,
                FontFamily = new FontFamily("Segoe UI, Arial"),
                FontWeight = FontWeights.ExtraBold,
                FontSize = 10.5,
                Width = 64,
                TextAlignment = TextAlignment.Center
            };
            Canvas.SetTop(yearText, 48.5);
            canvas.Children.Add(arc1);
            canvas.Children.Add(arc2);
            canvas.Children.Add(gate);
            canvas.Children.Add(yearText);

            return new Viewbox
            {
                Width = size,
                Height = size,
                Stretch = Stretch.Uniform,
                Child = canvas
            };
        }
    }
}
