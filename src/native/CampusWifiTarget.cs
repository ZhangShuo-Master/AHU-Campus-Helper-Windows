using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Xml;

namespace AHU.CampusNetwork
{
    public sealed partial class NativeCampusWlanReconnector
    {
        private readonly string targetFile;
        private const int MaxProfileBytes = 256 * 1024;
        private const uint TemporaryProfile = 1;
        private static readonly byte[] Purpose = Encoding.UTF8.GetBytes("AHU.WifiTarget.v1");

        public NativeCampusWlanReconnector() { }

        public NativeCampusWlanReconnector(string root)
        {
            targetFile = Path.Combine(Path.GetFullPath(root), "wifi-target.bin");
        }

        // Only query the selected profile. Flags = 0 keeps key material encrypted.
        private static string ReadWindowsProfile(string name)
        {
            IntPtr handle = IntPtr.Zero;
            try
            {
                uint version, error;
                if (WlanOpenHandle(2, IntPtr.Zero, out version, out handle) != 0) return null;
                foreach (Guid adapter in EnumerateWirelessInterfaces(handle, out error))
                {
                    Guid id = adapter;
                    uint flags = 0, access;
                    IntPtr profile = IntPtr.Zero;
                    try
                    {
                        if (WlanGetProfile(handle, ref id, name, IntPtr.Zero, out profile, ref flags, out access) != 0 ||
                            profile == IntPtr.Zero || (flags & 1) != 0) continue; // Group policy is managed externally.
                        string xml = Marshal.PtrToStringUni(profile);
                        if (MatchesTarget(xml, name)) return xml;
                    }
                    finally { if (profile != IntPtr.Zero) WlanFreeMemory(profile); }
                }
                return null;
            }
            finally { if (handle != IntPtr.Zero) WlanCloseHandle(handle, IntPtr.Zero); }
        }

        private static bool MatchesTarget(string xml, string name)
        {
            if (String.IsNullOrWhiteSpace(name) || String.IsNullOrEmpty(xml) || Encoding.UTF8.GetByteCount(xml) > MaxProfileBytes)
                return false;
            var doc = new XmlDocument { XmlResolver = null };
            var settings = new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null };
            using (var reader = XmlReader.Create(new StringReader(xml), settings)) doc.Load(reader);
            var ns = new XmlNamespaceManager(doc.NameTable);
            ns.AddNamespace("w", "http://www.microsoft.com/networking/WLAN/profile/v1");
            var target = doc.SelectSingleNode("/w:WLANProfile/w:name", ns);
            var type = doc.SelectSingleNode("/w:WLANProfile/w:connectionType", ns);
            if (target == null || target.InnerText != name || type == null || type.InnerText != "ESS" ||
                doc.SelectSingleNode("/w:WLANProfile/w:SSIDConfig/w:SSID", ns) == null ||
                doc.SelectSingleNode("/w:WLANProfile/w:MSM/w:security/w:authEncryption", ns) == null) return false;
            foreach (XmlNode key in doc.SelectNodes("//*[local-name()='keyMaterial']"))
            {
                var marker = key.ParentNode.SelectSingleNode("w:protected", ns);
                if (marker == null || marker.InnerText != "true" || String.IsNullOrWhiteSpace(key.InnerText)) return false;
            }
            return true;
        }

        private string LoadTarget(string name)
        {
            if (targetFile == null || String.IsNullOrWhiteSpace(name)) return null;
            try
            {
                var info = new FileInfo(targetFile);
                if (!info.Exists || info.Length > MaxProfileBytes + 4096 ||
                    (info.Attributes & FileAttributes.ReparsePoint) != 0) return null;
                byte[] data = ProtectedData.Unprotect(File.ReadAllBytes(targetFile), Purpose, DataProtectionScope.CurrentUser);
                try
                {
                    string xml = Encoding.UTF8.GetString(data);
                    return MatchesTarget(xml, name) ? xml : null;
                }
                finally { Array.Clear(data, 0, data.Length); }
            }
            catch (Exception) { return null; }
        }

        public bool HasRememberedTarget(string name) { return LoadTarget(name) != null; }

        private void StoreTarget(string xml)
        {
            byte[] data = Encoding.UTF8.GetBytes(xml);
            string temp = targetFile + "." + Guid.NewGuid().ToString("N").Substring(0, 12) + ".tmp";
            try
            {
                File.WriteAllBytes(temp, ProtectedData.Protect(data, Purpose, DataProtectionScope.CurrentUser));
                if (File.Exists(targetFile)) File.Replace(temp, targetFile, null);
                else File.Move(temp, targetFile);
            }
            finally
            {
                Array.Clear(data, 0, data.Length);
                if (File.Exists(temp)) File.Delete(temp);
            }
        }

        // A missing profile is normal after "Forget". Preserve the last valid copy for that exact name.
        public string RememberTarget(string name)
        {
            if (targetFile == null) return "Unavailable";
            try
            {
                if (String.IsNullOrWhiteSpace(name))
                {
                    File.Delete(targetFile);
                    return "Cleared";
                }
                string previous = LoadTarget(name);
                string current = ReadWindowsProfile(name);
                if (current == null)
                {
                    if (previous != null) return "Retained";
                    return "Unavailable";
                }
                if (current == previous) return "Current";
                StoreTarget(current);
                return HasRememberedTarget(name) ? "Saved" : "Unavailable";
            }
            catch (Exception) { return "Unavailable"; }
        }
    }
}
