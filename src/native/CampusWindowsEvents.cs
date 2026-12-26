using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace AHU.CampusNetwork
{
    public sealed class CampusWindowsEventSource : IDisposable
    {
        private const uint WlanNotificationSourceNone = 0x00000000;
        private const uint WlanNotificationSourceAcm = 0x00000008;
        private const uint WlanNotificationSourceMsm = 0x00000010;

        private const uint AcmConnectionStart = 9;
        private const uint AcmConnectionComplete = 10;
        private const uint AcmConnectionAttemptFail = 11;
        private const uint AcmInterfaceArrival = 13;
        private const uint AcmInterfaceRemoval = 14;
        private const uint AcmDisconnecting = 20;
        private const uint AcmDisconnected = 21;

        // Windows SDK um/wlanapi.h (WLAN_NOTIFICATION_MSM, L2_NOTIFICATION_CODE_PUBLIC_BEGIN = 0):
        // 0=start, 1=associating, 2=associated, 3=authenticating, 4=connected,
        // 5=roaming_start, 6=roaming_end, 7=radio_state_change, 8=signal_quality_change,
        // 9=disassociating, 10=disconnected, 11=peer_join, 12=peer_leave,
        // 13=adapter_removal, 14=adapter_operation_mode_change, 15=link_degraded, 16=link_improved.
        private const uint MsmConnected = 4;
        private const uint MsmRadioStateChange = 7;
        private const uint MsmDisconnected = 10;
        private const uint MsmAdapterRemoval = 13;
        private const uint MsmAdapterOperationModeChange = 14;

        private readonly ConcurrentQueue<string> events = new ConcurrentQueue<string>();
        private readonly AutoResetEvent signal = new AutoResetEvent(false);
        private readonly ManualResetEvent disposedSignal = new ManualResetEvent(false);
        private readonly ManualResetEventSlim ready = new ManualResetEventSlim(false);
        private readonly Thread messageThread;
        private readonly object wakeLock = new object();
        private readonly object signalLock = new object();
        private EventWaitHandle commandSignal;
        private EventWaitHandle configSignal;
        private IntPtr wlanHandle = IntPtr.Zero;
        private WlanNotificationCallback wlanCallback;
        private MessageWindow messageWindow;
        private DateTime lastWakeUtc;
        private volatile bool disposed;
        private volatile bool running;
        private volatile bool wlanNotificationActive;

        public CampusWindowsEventSource() : this(null, null)
        {
        }

        public CampusWindowsEventSource(string commandPath, string configPath)
        {
            AttachSignals(commandPath, configPath);
            messageThread = new Thread(RunMessageLoop);
            messageThread.IsBackground = true;
            messageThread.SetApartmentState(ApartmentState.STA);
            messageThread.Start();
            if (!ready.Wait(TimeSpan.FromSeconds(5))) throw new InvalidOperationException("Windows event listener did not start.");
        }

        public bool IsRunning { get { return running && !disposed; } }

        public bool IsWlanNotificationActive { get { return wlanNotificationActive && !disposed; } }

        public DateTime LastWakeTimeUtc
        {
            get { lock (wakeLock) return lastWakeUtc; }
        }

        public static string BuildSignalName(string kind, string path)
        {
            if (String.IsNullOrWhiteSpace(kind) || String.IsNullOrWhiteSpace(path)) return "";
            string fullPath = Path.GetFullPath(path).TrimEnd('\\').ToLowerInvariant();
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(fullPath));
                string suffix = BitConverter.ToString(hash).Replace("-", "").Substring(0, 24);
                return "Local\\AHUCampusHelper-" + kind + "Signal-" + suffix;
            }
        }

        public static bool PulseSignal(string kind, string path)
        {
            try
            {
                string name = BuildSignalName(kind, path);
                if (String.IsNullOrEmpty(name)) return false;
                EventWaitHandle existing;
                if (EventWaitHandle.TryOpenExisting(name, out existing))
                {
                    using (existing)
                    {
                        return existing.Set();
                    }
                }
            }
            catch { }
            return false;
        }

        public void AttachSignals(string commandPath, string configPath)
        {
            lock (signalLock)
            {
                if (disposed) return;
                if (!String.IsNullOrWhiteSpace(commandPath) && commandSignal == null)
                {
                    try
                    {
                        string cmdName = BuildSignalName("Command", commandPath);
                        if (!String.IsNullOrEmpty(cmdName))
                            commandSignal = new EventWaitHandle(false, EventResetMode.AutoReset, cmdName);
                    }
                    catch { commandSignal = null; }
                }
                if (!String.IsNullOrWhiteSpace(configPath) && configSignal == null)
                {
                    try
                    {
                        string cfgName = BuildSignalName("Config", configPath);
                        if (!String.IsNullOrEmpty(cfgName))
                            configSignal = new EventWaitHandle(false, EventResetMode.AutoReset, cfgName);
                    }
                    catch { configSignal = null; }
                }
            }
        }

        public static string ClassifyWlanNotification(uint notificationSource, uint notificationCode)
        {
            if (notificationSource == WlanNotificationSourceAcm)
            {
                switch (notificationCode)
                {
                    case AcmConnectionStart: return "WlanConnecting";
                    case AcmConnectionComplete: return "WlanConnected";
                    case AcmConnectionAttemptFail:
                    case AcmDisconnecting:
                    case AcmDisconnected: return "WlanDisconnected";
                    case AcmInterfaceArrival:
                    case AcmInterfaceRemoval: return "WlanInterface";
                    default: return null;
                }
            }
            if (notificationSource == WlanNotificationSourceMsm)
            {
                switch (notificationCode)
                {
                    case MsmRadioStateChange: return "WlanRadio";
                    case MsmConnected: return "WlanConnected";
                    case MsmDisconnected: return "WlanDisconnected";
                    case MsmAdapterRemoval: return "WlanInterface";
                    case MsmAdapterOperationModeChange: return "WlanOperationMode";
                    default: return null;
                }
            }
            return null;
        }

        public void InjectEventForTest(string eventKind)
        {
            if (eventKind != "Network" && eventKind != "Resume" && eventKind != "Suspend" &&
                eventKind != "WlanRadio" && eventKind != "WlanConnected" && eventKind != "WlanDisconnected" &&
                eventKind != "WlanConnecting" && eventKind != "WlanInterface" && eventKind != "WlanOperationMode" &&
                eventKind != "Command" && eventKind != "Config")
                throw new ArgumentException("Unknown test event.");
            if (eventKind == "Resume") lock (wakeLock) lastWakeUtc = DateTime.UtcNow;
            events.Enqueue(eventKind);
            if (!disposed)
            {
                try { signal.Set(); } catch (ObjectDisposedException) { }
            }
        }

        public string WaitOne(int milliseconds)
        {
            if (milliseconds < 0) milliseconds = 0;
            string eventKind;
            if (events.TryDequeue(out eventKind)) return eventKind;
            if (disposed) return null;

            List<WaitHandle> handles = new List<WaitHandle>(4);
            handles.Add(disposedSignal);
            handles.Add(signal);
            int cmdIdx = -1;
            int cfgIdx = -1;
            lock (signalLock)
            {
                if (disposed) return null;
                if (commandSignal != null) { cmdIdx = handles.Count; handles.Add(commandSignal); }
                if (configSignal != null) { cfgIdx = handles.Count; handles.Add(configSignal); }
            }

            int triggered;
            try
            {
                triggered = WaitHandle.WaitAny(handles.ToArray(), milliseconds);
            }
            catch (ObjectDisposedException)
            {
                return null;
            }
            if (triggered == WaitHandle.WaitTimeout || triggered == 0) return null;
            if (triggered == cmdIdx) return "Command";
            if (triggered == cfgIdx) return "Config";
            if (events.TryDequeue(out eventKind)) return eventKind;
            return null;
        }

        private void StartWlanNotifications()
        {
            try
            {
                uint negotiated;
                IntPtr handle;
                uint openRc = WlanOpenHandle(2, IntPtr.Zero, out negotiated, out handle);
                if (openRc != 0 || handle == IntPtr.Zero) return;
                wlanHandle = handle;
                wlanCallback = new WlanNotificationCallback(OnWlanNotification);
                uint prevSource;
                uint regRc = WlanRegisterNotification(
                    wlanHandle,
                    WlanNotificationSourceAcm | WlanNotificationSourceMsm,
                    true,
                    wlanCallback,
                    IntPtr.Zero,
                    IntPtr.Zero,
                    out prevSource);
                if (regRc == 0)
                {
                    wlanNotificationActive = true;
                }
                else
                {
                    WlanCloseHandle(wlanHandle, IntPtr.Zero);
                    wlanHandle = IntPtr.Zero;
                    wlanCallback = null;
                }
            }
            catch
            {
                StopWlanNotifications();
            }
        }

        private void StopWlanNotifications()
        {
            wlanNotificationActive = false;
            IntPtr handle = Interlocked.Exchange(ref wlanHandle, IntPtr.Zero);
            if (handle != IntPtr.Zero)
            {
                try
                {
                    uint prevSource;
                    WlanRegisterNotification(handle, WlanNotificationSourceNone, true, null, IntPtr.Zero, IntPtr.Zero, out prevSource);
                }
                catch { }
                try { WlanCloseHandle(handle, IntPtr.Zero); } catch { }
            }
            wlanCallback = null;
        }

        private void OnWlanNotification(ref WLAN_NOTIFICATION_DATA data, IntPtr context)
        {
            if (disposed) return;
            try
            {
                string mapped = ClassifyWlanNotification(data.NotificationSource, data.NotificationCode);
                if (mapped != null)
                {
                    events.Enqueue(mapped);
                    signal.Set();
                }
            }
            catch { }
        }

        private void RunMessageLoop()
        {
            try
            {
                messageWindow = new MessageWindow();
                NetworkChange.NetworkAddressChanged += OnNetworkChanged;
                NetworkChange.NetworkAvailabilityChanged += OnNetworkAvailabilityChanged;
                SystemEvents.PowerModeChanged += OnPowerModeChanged;
                StartWlanNotifications();
                running = true;
                ready.Set();
                Application.Run(new ApplicationContext());
            }
            catch
            {
                running = false;
                ready.Set();
            }
            finally
            {
                StopWlanNotifications();
                NetworkChange.NetworkAddressChanged -= OnNetworkChanged;
                NetworkChange.NetworkAvailabilityChanged -= OnNetworkAvailabilityChanged;
                SystemEvents.PowerModeChanged -= OnPowerModeChanged;
                running = false;
            }
        }

        private void OnNetworkChanged(object sender, EventArgs e)
        {
            if (disposed) return;
            events.Enqueue("Network");
            try { signal.Set(); } catch (ObjectDisposedException) { }
        }

        private void OnNetworkAvailabilityChanged(object sender, NetworkAvailabilityEventArgs e)
        {
            if (disposed) return;
            events.Enqueue("Network");
            try { signal.Set(); } catch (ObjectDisposedException) { }
        }

        private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
        {
            if (disposed) return;
            if (e.Mode == PowerModes.Resume) lock (wakeLock) lastWakeUtc = DateTime.UtcNow;
            events.Enqueue(e.Mode.ToString());
            try { signal.Set(); } catch (ObjectDisposedException) { }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct WLAN_NOTIFICATION_DATA
        {
            public uint NotificationSource;
            public uint NotificationCode;
            public Guid InterfaceGuid;
            public uint dwDataSize;
            public IntPtr pData;
        }

        private delegate void WlanNotificationCallback(ref WLAN_NOTIFICATION_DATA data, IntPtr context);

        [DllImport("wlanapi.dll")]
        private static extern uint WlanOpenHandle(uint clientVersion, IntPtr context, out uint negotiatedVersion, out IntPtr clientHandle);

        [DllImport("wlanapi.dll")]
        private static extern uint WlanCloseHandle(IntPtr clientHandle, IntPtr context);

        [DllImport("wlanapi.dll")]
        private static extern uint WlanRegisterNotification(
            IntPtr clientHandle,
            uint notifSource,
            [MarshalAs(UnmanagedType.Bool)] bool ignoreDuplicate,
            WlanNotificationCallback funcCallback,
            IntPtr callbackContext,
            IntPtr reserved,
            out uint prevNotifSource);

        [DllImport("user32.dll")]
        private static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

        private sealed class MessageWindow : NativeWindow
        {
            public MessageWindow()
            {
                CreateParams parameters = new CreateParams();
                parameters.Caption = "CampusAutoLogin messages";
                parameters.Parent = new IntPtr(-3); // HWND_MESSAGE
                CreateHandle(parameters);
            }
            public void CloseMessage()
            {
                if (Handle != IntPtr.Zero) PostMessage(Handle, 0x0010, IntPtr.Zero, IntPtr.Zero);
            }
            protected override void WndProc(ref Message message)
            {
                if (message.Msg == 0x0010) { Application.ExitThread(); return; }
                base.WndProc(ref message);
            }
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            try { disposedSignal.Set(); } catch { }
            try { signal.Set(); } catch { }
            StopWlanNotifications();
            if (messageWindow != null)
            {
                messageWindow.CloseMessage();
            }
            if (messageThread != null && messageThread.IsAlive) messageThread.Join(3000);
            if (messageWindow != null) messageWindow.DestroyHandle();
            lock (signalLock)
            {
                if (commandSignal != null) { commandSignal.Dispose(); commandSignal = null; }
                if (configSignal != null) { configSignal.Dispose(); configSignal = null; }
            }
            signal.Dispose();
            disposedSignal.Dispose();
            ready.Dispose();
        }
    }
}
