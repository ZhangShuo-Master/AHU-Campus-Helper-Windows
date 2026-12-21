using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Management;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;

namespace AHU.CampusNetwork
{
    // Site messages can include account details. Never store their text in status or log files.
    public static class PortalReply
    {
        private static readonly byte[] Purpose = Encoding.UTF8.GetBytes("AHU.PortalReply.v1");
        public static string Seal(string message)
        {
            if (String.IsNullOrWhiteSpace(message) || message.Length > 32768 || message.IndexOf('\0') >= 0) return "";
            return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(message), Purpose, DataProtectionScope.CurrentUser));
        }
        public static string Open(string value)
        {
            if (String.IsNullOrEmpty(value) || value.Length > 180000) return "";
            try {
                return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(value), Purpose, DataProtectionScope.CurrentUser));
            } catch (FormatException) { return ""; }
              catch (CryptographicException) { return ""; }
        }
    }

    public sealed class CampusSourceBindingException : Exception
    {
        public CampusSourceBindingException() { }
    }

    public sealed class CampusRouteSnapshot
    {
        public uint InterfaceIndex { get; set; }
        public string InterfaceName { get; set; }
        public string InterfaceDescription { get; set; }
        public uint InterfaceType { get; set; }
        public int OperationalStatus { get; set; }
        public string SourceIPv4 { get; set; }
        public bool IsPhysicalAdapter { get; set; }
    }

    public interface ICampusRouteProvider
    {
        CampusRouteSnapshot GetRoute();
    }

    public interface ICampusHttpClient
    {
        // The destination URI is selected by the detection module, never by user configuration.
        byte[] GetBytes(Uri uri, TimeSpan timeout, IPAddress sourceAddress);
    }

    public sealed class WindowsCampusRouteProvider : ICampusRouteProvider
    {
        private const string PortalAddress = "172.16.253.3";

        public static NetworkInterface FindInterfaceByIndex(IEnumerable<NetworkInterface> interfaces, uint interfaceIndex)
        {
            foreach (NetworkInterface candidate in interfaces)
            {
                if (candidate == null) continue;
                try
                {
                    IPv4InterfaceProperties ipv4 = candidate.GetIPProperties().GetIPv4Properties();
                    if (ipv4 != null && ipv4.Index == interfaceIndex) return candidate;
                }
                catch (NetworkInformationException) { }
                catch (PlatformNotSupportedException) { }
            }
            return null;
        }

        public CampusRouteSnapshot GetRoute()
        {
            try
            {
                IPAddress portal;
                if (!IPAddress.TryParse(PortalAddress, out portal) || portal.AddressFamily != AddressFamily.InterNetwork)
                    throw new InvalidOperationException("Invalid fixed Portal address.");

                // GetBestInterfaceEx takes sockaddr* DestinationAddress and ULONG* BestIfIndex.
                SockAddrIn destination = new SockAddrIn();
                destination.family = unchecked((ushort)AddressFamily.InterNetwork);
                destination.address = BitConverter.ToUInt32(portal.GetAddressBytes(), 0);
                destination.zero = new byte[8];
                uint interfaceIndex;
                uint error = GetBestInterfaceEx(ref destination, out interfaceIndex);
                if (error != 0 || interfaceIndex == 0)
                    throw new InvalidOperationException("Portal route unavailable.");

                HashSet<Guid> physicalAdapters = GetPhysicalAdapterGuids();
                NetworkInterface selected = null;
                List<NetworkInterface> interfaces = new List<NetworkInterface>(NetworkInterface.GetAllNetworkInterfaces());
                selected = FindInterfaceByIndex(interfaces, interfaceIndex);
                if (selected == null || selected.OperationalStatus != OperationalStatus.Up ||
                    (selected.NetworkInterfaceType != NetworkInterfaceType.Ethernet &&
                     selected.NetworkInterfaceType != NetworkInterfaceType.Wireless80211) ||
                    !physicalAdapters.Contains(new Guid(selected.Id)))
                    throw new InvalidOperationException("Selected route interface is not an active physical adapter.");

                // UDP Connect performs source selection without sending a packet.
                string source;
                using (Socket socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
                {
                    socket.Connect(new IPEndPoint(portal, 80));
                    IPEndPoint local = socket.LocalEndPoint as IPEndPoint;
                    if (local == null || !IsUsableSource(local.Address))
                        throw new InvalidOperationException("Route source address is not usable.");
                    source = local.Address.ToString();
                }

                bool assigned = false;
                try
                {
                    foreach (UnicastIPAddressInformation address in selected.GetIPProperties().UnicastAddresses)
                    {
                        if (address.Address.AddressFamily == AddressFamily.InterNetwork && address.Address.ToString() == source)
                        {
                            assigned = true;
                            break;
                        }
                    }
                }
                catch (NetworkInformationException) { assigned = false; }
                catch (PlatformNotSupportedException) { assigned = false; }
                if (!assigned)
                    throw new InvalidOperationException("Route source does not belong to the selected interface.");

                return new CampusRouteSnapshot
                {
                    InterfaceIndex = interfaceIndex,
                    InterfaceName = selected.Name,
                    InterfaceDescription = selected.Description,
                    InterfaceType = (uint)selected.NetworkInterfaceType,
                    OperationalStatus = (int)selected.OperationalStatus,
                    SourceIPv4 = source,
                    IsPhysicalAdapter = true
                };
            }
            catch
            {
                throw new InvalidOperationException("Unable to resolve a usable physical Portal route.");
            }
        }

        private static bool IsUsableSource(IPAddress address)
        {
            return address != null && address.AddressFamily == AddressFamily.InterNetwork &&
                !address.Equals(IPAddress.Any) && !address.Equals(IPAddress.Loopback) &&
                !IPAddress.IsLoopback(address);
        }

        private static HashSet<Guid> GetPhysicalAdapterGuids()
        {
            HashSet<Guid> result = new HashSet<Guid>();
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(
                    "SELECT GUID, PhysicalAdapter FROM Win32_NetworkAdapter"))
                using (ManagementObjectCollection adapters = searcher.Get())
                {
                    foreach (ManagementObject adapter in adapters)
                    {
                        object guidValue = adapter["GUID"];
                        object physicalValue = adapter["PhysicalAdapter"];
                        Guid guid;
                        if (guidValue is string && physicalValue is bool && (bool)physicalValue &&
                            Guid.TryParse("{" + ((string)guidValue).Trim('{', '}') + "}", out guid))
                            result.Add(guid);
                    }
                }
            }
            catch
            {
                // An unverifiable adapter is never treated as a physical campus interface.
            }
            return result;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct SockAddrIn
        {
            public ushort family;
            public ushort port;
            public uint address;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)]
            public byte[] zero;
        }

        [DllImport("iphlpapi.dll", ExactSpelling = true)]
        private static extern uint GetBestInterfaceEx(ref SockAddrIn destinationAddress, out uint bestIfIndex);
    }

    public sealed class CampusHttpClient : ICampusHttpClient
    {
        private const int MaxHeaderBytes = 16384;
        private const int MaxBodyBytes = 65536;
        private readonly bool allowLoopbackTest;

        public CampusHttpClient() : this(false) { }

        private CampusHttpClient(bool allowLoopbackTest)
        {
            this.allowLoopbackTest = allowLoopbackTest;
        }

        // Explicit test-only factory; production detection constructs the parameterless client.
        public static CampusHttpClient CreateForLoopbackTest()
        {
            return new CampusHttpClient(true);
        }

        public byte[] GetBytes(Uri uri, TimeSpan timeout, IPAddress sourceAddress)
        {
            if (uri == null || timeout <= TimeSpan.Zero || sourceAddress == null ||
                sourceAddress.AddressFamily != AddressFamily.InterNetwork ||
                (!allowLoopbackTest && IPAddress.IsLoopback(sourceAddress)))
                throw new ArgumentException("Invalid request parameters.");
            if (uri.Scheme != Uri.UriSchemeHttp || !IsAllowedDestination(uri))
                throw new ArgumentException("Destination is not allowed.");

            Stopwatch clock = Stopwatch.StartNew();
            TcpClient client = null;
            try
            {
                client = new TcpClient(AddressFamily.InterNetwork);
                try
                {
                    // A dedicated socket proves the actual connection is bound to the requested source.
                    client.Client.Bind(new IPEndPoint(sourceAddress, 0));
                }
                catch
                {
                    throw new CampusSourceBindingException();
                }
                Task connect = client.ConnectAsync(uri.Host, uri.Port);
                if (!connect.Wait(RemainingMilliseconds(clock, timeout)))
                    throw new TimeoutException();
                connect.GetAwaiter().GetResult();
                NetworkStream stream = client.GetStream();
                string hostHeader = uri.IsDefaultPort ? uri.Host : uri.Host + ":" + uri.Port.ToString(CultureInfo.InvariantCulture);
                string request = "GET " + uri.PathAndQuery + " HTTP/1.1\r\nHost: " + hostHeader +
                    "\r\nUser-Agent: Mozilla/5.0 CampusAutoLogin/2.0\r\nReferer: http://172.16.253.3/" +
                    "\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n";
                byte[] requestBytes = Encoding.ASCII.GetBytes(request);
                stream.WriteTimeout = RemainingMilliseconds(clock, timeout);
                stream.Write(requestBytes, 0, requestBytes.Length);
                stream.Flush();

                string statusLine = ReadLine(stream, clock, timeout, 1024);
                string[] statusParts = statusLine.Split(' ');
                int statusCode;
                if (statusParts.Length < 2 || !statusParts[0].StartsWith("HTTP/", StringComparison.OrdinalIgnoreCase) ||
                    !Int32.TryParse(statusParts[1], out statusCode))
                    throw new InvalidDataException("Invalid HTTP response.");
                Dictionary<string, string> headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                int headerBytes = statusLine.Length;
                while (true)
                {
                    string line = ReadLine(stream, clock, timeout, MaxHeaderBytes);
                    headerBytes += line.Length;
                    if (headerBytes > MaxHeaderBytes) throw new InvalidDataException("HTTP headers too large.");
                    if (line.Length == 0) break;
                    int colon = line.IndexOf(':');
                    if (colon <= 0) throw new InvalidDataException("Invalid HTTP header.");
                    string name = line.Substring(0, colon).Trim();
                    string value = line.Substring(colon + 1).Trim();
                    string existing;
                    headers[name] = headers.TryGetValue(name, out existing) ? existing + "," + value : value;
                }
                if (statusCode < 200 || statusCode >= 300)
                    throw new InvalidDataException("Non-success HTTP response.");
                string contentEncoding;
                if (headers.TryGetValue("Content-Encoding", out contentEncoding) &&
                    !String.Equals(contentEncoding.Trim(), "identity", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Unsupported content encoding.");

                bool chunked;
                string transferEncoding = GetHeader(headers, "Transfer-Encoding");
                if (transferEncoding.Length != 0 && !String.Equals(transferEncoding, "chunked", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Unsupported transfer encoding.");
                chunked = transferEncoding.Length != 0;
                if (chunked && headers.ContainsKey("Content-Length"))
                    throw new InvalidDataException("Ambiguous HTTP body framing.");

                using (MemoryStream body = new MemoryStream())
                {
                    if (chunked)
                        ReadChunkedBody(stream, body, clock, timeout);
                    else
                    {
                        int contentLength = -1;
                        string lengthText = GetHeader(headers, "Content-Length");
                        if (lengthText.Length != 0)
                        {
                            if (!Int32.TryParse(lengthText, out contentLength) || contentLength < 0 || contentLength > MaxBodyBytes)
                                throw new InvalidDataException("Invalid HTTP body length.");
                        }
                        ReadBody(stream, body, contentLength, clock, timeout);
                    }
                    return body.ToArray();
                }
            }
            finally
            {
                if (client != null) client.Close();
                clock.Stop();
            }
        }

        private bool IsAllowedDestination(Uri uri)
        {
            IPAddress loopback;
            if (allowLoopbackTest && IPAddress.TryParse(uri.Host, out loopback) && IPAddress.IsLoopback(loopback))
                return true;
            return (uri.Host == "172.16.253.3" && uri.Port == 80 && uri.AbsolutePath == "/drcom/chkstatus") ||
                (uri.Host == "www.msftconnecttest.com" && uri.Port == 80 && uri.AbsolutePath == "/connecttest.txt");
        }

        private static string GetHeader(Dictionary<string, string> headers, string name)
        {
            string value;
            return headers.TryGetValue(name, out value) ? value : "";
        }

        private static int RemainingMilliseconds(Stopwatch clock, TimeSpan timeout)
        {
            double remaining = timeout.TotalMilliseconds - clock.Elapsed.TotalMilliseconds;
            if (remaining <= 0) throw new TimeoutException();
            return (int)Math.Ceiling(remaining);
        }

        private static string ReadLine(Stream stream, Stopwatch clock, TimeSpan timeout, int maximum)
        {
            List<byte> bytes = new List<byte>();
            while (true)
            {
                stream.ReadTimeout = RemainingMilliseconds(clock, timeout);
                int value = stream.ReadByte();
                if (value < 0) throw new EndOfStreamException();
                if (value == 10)
                {
                    if (bytes.Count > 0 && bytes[bytes.Count - 1] == 13) bytes.RemoveAt(bytes.Count - 1);
                    return Encoding.ASCII.GetString(bytes.ToArray());
                }
                bytes.Add((byte)value);
                if (bytes.Count > maximum) throw new InvalidDataException("HTTP line too large.");
            }
        }

        private static void ReadBody(Stream stream, MemoryStream body, int contentLength, Stopwatch clock, TimeSpan timeout)
        {
            byte[] buffer = new byte[4096];
            int total = 0;
            while (contentLength < 0 || total < contentLength)
            {
                int count = contentLength < 0 ? buffer.Length : Math.Min(buffer.Length, contentLength - total);
                stream.ReadTimeout = RemainingMilliseconds(clock, timeout);
                int read = stream.Read(buffer, 0, count);
                if (read == 0)
                {
                    if (contentLength >= 0) throw new EndOfStreamException();
                    break;
                }
                total += read;
                if (total > MaxBodyBytes) throw new InvalidDataException("HTTP body too large.");
                body.Write(buffer, 0, read);
            }
        }

        private static void ReadChunkedBody(Stream stream, MemoryStream body, Stopwatch clock, TimeSpan timeout)
        {
            while (true)
            {
                string sizeLine = ReadLine(stream, clock, timeout, 128);
                int semicolon = sizeLine.IndexOf(';');
                string sizeText = semicolon >= 0 ? sizeLine.Substring(0, semicolon) : sizeLine;
                int size;
                if (!Int32.TryParse(sizeText.Trim(), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out size) || size < 0)
                    throw new InvalidDataException("Invalid HTTP chunk.");
                if (size == 0)
                {
                    int trailerBytes = 0;
                    while (true)
                    {
                        string trailer = ReadLine(stream, clock, timeout, MaxHeaderBytes);
                        trailerBytes += trailer.Length;
                        if (trailerBytes > MaxHeaderBytes) throw new InvalidDataException("HTTP trailers too large.");
                        if (trailer.Length == 0) return;
                    }
                }
                if (size > MaxBodyBytes || body.Length + size > MaxBodyBytes)
                    throw new InvalidDataException("HTTP body too large.");
                stream.ReadTimeout = RemainingMilliseconds(clock, timeout);
                byte[] chunk = new byte[size];
                int offset = 0;
                while (offset < size)
                {
                    stream.ReadTimeout = RemainingMilliseconds(clock, timeout);
                    int read = stream.Read(chunk, offset, size - offset);
                    if (read == 0) throw new EndOfStreamException();
                    offset += read;
                }
                body.Write(chunk, 0, chunk.Length);
                if (ReadLine(stream, clock, timeout, 2).Length != 0)
                    throw new InvalidDataException("Invalid HTTP chunk terminator.");
            }
        }
    }
}
