using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace AHU.CampusNetwork
{
    public sealed class CampusWindowsEventSource : IDisposable
    {
        private readonly ConcurrentQueue<string> events = new ConcurrentQueue<string>();
        private readonly ManualResetEvent signal = new ManualResetEvent(false);
        private readonly ManualResetEventSlim ready = new ManualResetEventSlim(false);
        private readonly Thread messageThread;
        private readonly object wakeLock = new object();
        private MessageWindow messageWindow;
        private DateTime lastWakeUtc;
        private bool disposed;
        private bool running;

        public CampusWindowsEventSource()
        {
            messageThread = new Thread(RunMessageLoop);
            messageThread.IsBackground = true;
            messageThread.SetApartmentState(ApartmentState.STA);
            messageThread.Start();
            if (!ready.Wait(TimeSpan.FromSeconds(5))) throw new InvalidOperationException("Windows event listener did not start.");
        }

        public bool IsRunning { get { return running && !disposed; } }

        public DateTime LastWakeTimeUtc
        {
            get { lock (wakeLock) return lastWakeUtc; }
        }

        public void InjectEventForTest(string eventKind)
        {
            if (eventKind != "Network" && eventKind != "Resume" && eventKind != "Suspend")
                throw new ArgumentException("Unknown test event.");
            if (eventKind == "Resume") lock (wakeLock) lastWakeUtc = DateTime.UtcNow;
            events.Enqueue(eventKind);
            signal.Set();
        }

        public string WaitOne(int milliseconds)
        {
            if (milliseconds < 0) milliseconds = 0;
            string eventKind;
            if (events.TryDequeue(out eventKind)) return eventKind;
            signal.WaitOne(milliseconds);
            if (events.TryDequeue(out eventKind)) return eventKind;
            signal.Reset();
            return null;
        }

        private void RunMessageLoop()
        {
            try
            {
                messageWindow = new MessageWindow();
                NetworkChange.NetworkAddressChanged += OnNetworkChanged;
                SystemEvents.PowerModeChanged += OnPowerModeChanged;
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
                NetworkChange.NetworkAddressChanged -= OnNetworkChanged;
                SystemEvents.PowerModeChanged -= OnPowerModeChanged;
                running = false;
            }
        }

        private void OnNetworkChanged(object sender, EventArgs e)
        {
            events.Enqueue("Network");
            signal.Set();
        }

        private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Resume) lock (wakeLock) lastWakeUtc = DateTime.UtcNow;
            events.Enqueue(e.Mode.ToString());
            signal.Set();
        }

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
            signal.Set();
            if (messageWindow != null)
            {
                messageWindow.CloseMessage();
            }
            if (messageThread != null && messageThread.IsAlive) messageThread.Join(3000);
            if (messageWindow != null) messageWindow.DestroyHandle();
            signal.Dispose();
            ready.Dispose();
        }
    }
}
