using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using AHU.CampusNetwork;

namespace AHU.CampusNetwork.Tests
{
    public sealed class FakeWlanReconnector : ICampusWlanReconnector
    {
        public int RequestCount { get; private set; }
        public bool Result { get; set; }
        public bool Connect(string profileName) { RequestCount++; return Result; }
        public System.Collections.Generic.IList<string> GetSavedProfiles() { return new System.Collections.Generic.List<string>(); }
    }

    public sealed class FakeDiagnosticWlanReconnector : ICampusWlanReconnector, ICampusWlanDiagnosticsProvider, ICampusWlanRadioController
    {
        public int ProbeCount { get; private set; }
        public int RequestCount { get; private set; }
        public int RadioEnableCount { get; private set; }
        public string LastProfile { get; private set; }
        public string LastEnableProfile { get; private set; }
        public CampusWlanRadioState RadioState { get; set; }
        public CampusAirplaneModeState AirplaneMode { get; set; }
        public bool ProbeAnyReady { get; set; }
        public bool ProbeCheckProfile { get; set; }
        public bool ProbeProfileFound { get; set; }
        public string ProbeDetailCode { get; set; }
        public uint ProbeWin32Error { get; set; }
        public bool ThrowOnProbe { get; set; }
        public bool EnableAccepted { get; set; }
        public bool EnableAlreadyOn { get; set; }
        public string EnableOutcomeCode { get; set; }
        public uint EnableWin32Error { get; set; }
        public bool ConnectAccepted { get; set; }
        public string ConnectOutcomeCode { get; set; }
        public uint ConnectWin32Error { get; set; }
        public List<string> Profiles { get; private set; }

        public FakeDiagnosticWlanReconnector()
        {
            RadioState = CampusWlanRadioState.On;
            AirplaneMode = CampusAirplaneModeState.Off;
            ProbeAnyReady = true;
            ProbeCheckProfile = true;
            ProbeProfileFound = true;
            ProbeDetailCode = "RadioOn";
            EnableAccepted = true;
            EnableAlreadyOn = false;
            EnableOutcomeCode = "RadioEnableRequested";
            ConnectAccepted = true;
            ConnectOutcomeCode = "RequestAccepted";
            Profiles = new List<string> { "Synthetic-WiFi", "Synthetic-WiFi-B" };
        }

        public CampusWlanProbeResult ProbeRadioState()
        {
            return ProbeRadioStateForProfile(null);
        }

        public CampusWlanProbeResult ProbeRadioStateForProfile(string profileName)
        {
            ProbeCount++;
            if (ThrowOnProbe) throw new InvalidOperationException("Simulated probe failure.");
            bool checkedProf = ProbeCheckProfile && !String.IsNullOrWhiteSpace(profileName);
            bool foundProf = ProbeProfileFound;
            return new CampusWlanProbeResult
            {
                RadioState = RadioState,
                AirplaneMode = AirplaneMode,
                Win32Error = ProbeWin32Error,
                InterfaceCount = RadioState == CampusWlanRadioState.NoInterface ? 0 : 1,
                AnyInterfaceReady = ProbeAnyReady,
                TargetProfileChecked = checkedProf,
                TargetProfileFound = checkedProf && foundProf,
                DetailCode = ProbeDetailCode ?? RadioState.ToString()
            };
        }

        public CampusWlanRadioEnableResult TryEnableSoftwareRadio(string profileName)
        {
            RadioEnableCount++;
            LastEnableProfile = profileName;
            return new CampusWlanRadioEnableResult
            {
                Accepted = EnableAccepted,
                AlreadyOn = EnableAlreadyOn,
                RadioState = EnableAlreadyOn ? CampusWlanRadioState.On : RadioState,
                AirplaneMode = AirplaneMode,
                Win32Error = EnableWin32Error,
                PhyCountAttempted = EnableAccepted ? 1 : 0,
                OutcomeCode = EnableOutcomeCode ?? (EnableAccepted ? "RadioEnableRequested" : "RadioEnableFailed")
            };
        }

        public CampusWlanAttemptResult TryConnectDetailed(string profileName)
        {
            RequestCount++;
            LastProfile = profileName;
            return new CampusWlanAttemptResult
            {
                Accepted = ConnectAccepted,
                RadioState = RadioState,
                Win32Error = ConnectWin32Error,
                OutcomeCode = ConnectOutcomeCode ?? (ConnectAccepted ? "RequestAccepted" : "ConnectFailed")
            };
        }

        public bool Connect(string profileName) { return TryConnectDetailed(profileName).Accepted; }
        public IList<string> GetSavedProfiles() { return new List<string>(Profiles); }
    }

    public sealed class MutableRouteProvider : ICampusRouteProvider
    {
        public CampusRouteSnapshot Current { get; set; }
        public MutableRouteProvider(CampusRouteSnapshot initial) { Current = initial; }
        public CampusRouteSnapshot GetRoute() { return Current; }
    }

    public sealed class LoopbackRouteProvider : ICampusRouteProvider
    {
        private readonly List<CampusRouteSnapshot> routes;
        private int index;
        public int CallCount { get { return index + 1; } }

        public LoopbackRouteProvider(params CampusRouteSnapshot[] snapshots)
        {
            if (snapshots == null || snapshots.Length == 0) throw new ArgumentException("Route required.");
            routes = new List<CampusRouteSnapshot>(snapshots);
        }

        public CampusRouteSnapshot GetRoute()
        {
            int current = index;
            if (current < routes.Count - 1) index++;
            return routes[current];
        }
    }

    public sealed class LoopbackRequest
    {
        public string Path { get; set; }
        public string RemoteEndPoint { get; set; }
    }

    public sealed class LoopbackReply
    {
        public byte[] Body { get; set; }
        public int StatusCode { get; set; }
        public string Location { get; set; }
        public int DelayMilliseconds { get; set; }
        public bool CloseWithoutResponse { get; set; }
    }

    public sealed class LoopbackServer : IDisposable
    {
        private readonly TcpListener listener;
        private readonly Thread thread;
        private volatile bool stopped;
        public int Port { get; private set; }
        public int RequestCount { get { return paths.Count; } }
        public ConcurrentQueue<string> paths = new ConcurrentQueue<string>();
        public ConcurrentQueue<string> remoteEndPoints = new ConcurrentQueue<string>();
        public byte[] StatusBody { get; set; }
        public byte[] InternetBody { get; set; }
        public bool RestoreInternetAfterProbe { get; set; }
        public byte[] LoginBody { get; set; }
        public bool LoginRedirect { get; set; }
        public bool LoginCloseWithoutResponse { get; set; }
        public bool OnlineAfterLogin { get; set; }
        public bool MismatchAfterLogin { get; set; }
        public string RecordPathToCheckOnLogin { get; set; }
        public bool SawPendingRecordOnLogin { get; set; }
        public string ReplaceRecordWithDirectoryOnLogin { get; set; }
        public string DisableConfigPathOnStatus { get; set; }
        public int DisableConfigPathOnStatusNumber { get; set; }
        private int statusCount;
        public int LoginDelayMilliseconds { get; set; }
        public int LoginStatusCode { get; set; }
        public int LoginRequestCount { get { return loginCount; } }
        private int loginCount;
        public int StatusCode { get; set; }
        public int InternetStatusCode { get; set; }
        public int StatusDelayMilliseconds { get; set; }
        public int InternetDelayMilliseconds { get; set; }
        public bool StatusRedirect { get; set; }
        public bool InternetRedirect { get; set; }
        public bool StatusCloseWithoutResponse { get; set; }
        public bool OversizedBody { get; set; }

        public LoopbackServer()
        {
            listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            Port = ((IPEndPoint)listener.LocalEndpoint).Port;
            StatusBody = Encoding.ASCII.GetBytes("{\"result\":0}");
            InternetBody = Encoding.ASCII.GetBytes("Microsoft Connect Test");
            LoginBody = Encoding.ASCII.GetBytes("{\"result\":1,\"ret_code\":0}");
            thread = new Thread(new ThreadStart(AcceptLoop));
            thread.IsBackground = true;
            thread.Start();
        }

        private void AcceptLoop()
        {
            while (!stopped)
            {
                TcpClient client;
                try { client = listener.AcceptTcpClient(); }
                catch { if (!stopped) throw; return; }
                Task.Run(() => Handle(client));
            }
        }

        private void Handle(TcpClient client)
        {
            using (client)
            {
                try
                {
                    client.ReceiveTimeout = 3000;
                    NetworkStream stream = client.GetStream();
                    StreamReader reader = new StreamReader(stream, Encoding.ASCII, false, 1024, true);
                    string requestLine = reader.ReadLine();
                    if (String.IsNullOrEmpty(requestLine)) return;
                    string path = requestLine.Split(' ')[1];
                    string header;
                    do { header = reader.ReadLine(); } while (!String.IsNullOrEmpty(header));
                    paths.Enqueue(path);
                    remoteEndPoints.Enqueue(client.Client.LocalEndPoint.ToString());
                    bool isStatus = path.StartsWith("/drcom/chkstatus", StringComparison.Ordinal);
                    bool isLogin = path.StartsWith("/eportal/", StringComparison.Ordinal);
                    if (isStatus && !String.IsNullOrEmpty(DisableConfigPathOnStatus) &&
                        (DisableConfigPathOnStatusNumber == 0 || Interlocked.Increment(ref statusCount) == DisableConfigPathOnStatusNumber))
                        File.WriteAllText(DisableConfigPathOnStatus, "{\"schemaVersion\":1,\"worker\":{\"enabled\":false}}");
                    if (isLogin) Interlocked.Increment(ref loginCount);
                    if (isLogin && !String.IsNullOrEmpty(ReplaceRecordWithDirectoryOnLogin))
                    {
                        if (File.Exists(ReplaceRecordWithDirectoryOnLogin)) File.Delete(ReplaceRecordWithDirectoryOnLogin);
                        if (!Directory.Exists(ReplaceRecordWithDirectoryOnLogin)) Directory.CreateDirectory(ReplaceRecordWithDirectoryOnLogin);
                    }
                    if (isLogin && !String.IsNullOrEmpty(RecordPathToCheckOnLogin) && File.Exists(RecordPathToCheckOnLogin))
                        SawPendingRecordOnLogin = System.Text.RegularExpressions.Regex.IsMatch(
                            File.ReadAllText(RecordPathToCheckOnLogin), "\"pending\"\\s*:\\s*true", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
                    if (isLogin && OnlineAfterLogin)
                        StatusBody = Encoding.ASCII.GetBytes("{\"result\":1,\"v46ip\":\"127.0.0.1\",\"ss4\":\"001122334455\"}");
                    if (isLogin && MismatchAfterLogin)
                        StatusBody = Encoding.ASCII.GetBytes("{\"result\":1,\"v46ip\":\"192.0.2.99\",\"ss4\":\"001122334455\"}");
                    if (isStatus && StatusCloseWithoutResponse) return;
                    if (isLogin && LoginCloseWithoutResponse) return;
                    if (!isStatus && !isLogin && InternetDelayMilliseconds > 0) Thread.Sleep(InternetDelayMilliseconds);
                    if (isStatus && StatusDelayMilliseconds > 0) Thread.Sleep(StatusDelayMilliseconds);
                    if (isLogin && LoginDelayMilliseconds > 0) Thread.Sleep(LoginDelayMilliseconds);
                    bool redirect = isStatus ? StatusRedirect : (isLogin ? LoginRedirect : InternetRedirect);
                    int status = isStatus ? StatusCode : (isLogin ? LoginStatusCode : InternetStatusCode);
                    if (status == 0) status = redirect ? 302 : 200;
                    byte[] body = isStatus ? StatusBody : (isLogin ? LoginBody : InternetBody);
                    if (!isStatus && !isLogin && RestoreInternetAfterProbe)
                    {
                        RestoreInternetAfterProbe = false;
                        InternetBody = Encoding.ASCII.GetBytes("Microsoft Connect Test");
                    }
                    if (OversizedBody) body = new byte[65537];
                    string locationHeader = redirect ? "\r\nLocation: http://www.msftconnecttest.com/connecttest.txt" : "";
                    string headers = "HTTP/1.1 " + status + (status == 200 ? " OK" : " Test") + "\r\n" +
                        "Content-Length: " + body.Length + "\r\nConnection: close" + locationHeader;
                    byte[] headerBytes = Encoding.ASCII.GetBytes(headers + "\r\n\r\n");
                    stream.Write(headerBytes, 0, headerBytes.Length);
                    if (status != 204) stream.Write(body, 0, body.Length);
                    stream.Flush();
                }
                catch { /* A timed-out client is expected to disconnect. */ }
            }
        }

        public void Dispose()
        {
            stopped = true;
            listener.Stop();
        }
    }

    public sealed class LoopbackHttpClient : ICampusHttpClient
    {
        private readonly int port;
        public int RequestCount { get; private set; }
        public string BoundSource { get; private set; }
        public string BoundRemoteEndPoint { get; private set; }
        public bool ThrowSourceBinding { get; set; }
        public int ThrowSourceBindingAfter { get; set; }

        public LoopbackHttpClient(int loopbackPort) { port = loopbackPort; }

        public byte[] SubmitForm(string user, string password, string mac, TimeSpan timeout, IPAddress source)
        {
            if (!IPAddress.IsLoopback(source)) throw new InvalidOperationException();
            return GetBytes(new Uri("http://172.16.253.3:803/eportal/portal/login?user_account=" +
                Uri.EscapeDataString(user) + "&user_password=" + Uri.EscapeDataString(password) +
                "&wlan_user_mac=" + Uri.EscapeDataString(mac)), timeout, source);
        }

        public byte[] GetBytes(Uri uri, TimeSpan timeout, IPAddress sourceAddress)
        {
            if (ThrowSourceBinding || (ThrowSourceBindingAfter > 0 && RequestCount >= ThrowSourceBindingAfter))
                throw new CampusSourceBindingException();
            if (uri.Host != "172.16.253.3" && uri.Host != "www.msftconnecttest.com")
                throw new InvalidOperationException("Unexpected destination.");
            RequestCount++;
            BoundSource = sourceAddress.ToString();
            BoundRemoteEndPoint = "127.0.0.1:" + port;
            using (TcpClient client = new TcpClient(AddressFamily.InterNetwork))
            {
                client.Client.Bind(new IPEndPoint(sourceAddress, 0));
                Task connect = client.ConnectAsync(IPAddress.Loopback, port);
                if (!connect.Wait(timeout)) throw new TimeoutException();
                connect.GetAwaiter().GetResult();
                NetworkStream stream = client.GetStream();
                stream.ReadTimeout = (int)timeout.TotalMilliseconds;
                stream.WriteTimeout = (int)timeout.TotalMilliseconds;
                string host = "127.0.0.1:" + port;
                byte[] requestBytes = Encoding.ASCII.GetBytes("GET " + uri.PathAndQuery + " HTTP/1.1\r\nHost: " + host +
                    "\r\nUser-Agent: CampusDetectionTest/1.0\r\nConnection: close\r\n\r\n");
                stream.Write(requestBytes, 0, requestBytes.Length);
                List<byte> headerBytes = new List<byte>();
                int matched = 0;
                byte[] terminator = { 13, 10, 13, 10 };
                while (matched < 4)
                {
                    int value = stream.ReadByte();
                    if (value < 0) throw new EndOfStreamException();
                    headerBytes.Add((byte)value);
                    if (headerBytes.Count > 16384) throw new InvalidDataException("Headers too large.");
                    matched = value == terminator[matched] ? matched + 1 : (value == 13 ? 1 : 0);
                }
                string[] lines = Encoding.ASCII.GetString(headerBytes.ToArray()).Split(new[] { "\r\n" }, StringSplitOptions.None);
                int statusCode;
                if (lines.Length < 1 || !Int32.TryParse(lines[0].Split(' ')[1], out statusCode))
                    throw new InvalidDataException("Invalid status line.");
                if (statusCode < 200 || statusCode >= 300) throw new WebException("Non-success response.");
                int contentLength = 0;
                for (int i = 1; i < lines.Length; i++)
                {
                    if (lines[i].StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                        contentLength = Int32.Parse(lines[i].Substring(15).Trim());
                }
                if (contentLength > 65536) throw new InvalidDataException("Body too large.");
                byte[] body = new byte[contentLength];
                int offset = 0;
                while (offset < contentLength)
                {
                    stream.ReadTimeout = (int)timeout.TotalMilliseconds;
                    int read = stream.Read(body, offset, contentLength - offset);
                    if (read == 0) throw new EndOfStreamException();
                    offset += read;
                }
                return body;
            }
        }
    }
}
