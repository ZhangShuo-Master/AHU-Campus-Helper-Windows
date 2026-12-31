using System;
using System.Runtime.InteropServices;

namespace AHU.CampusNetwork
{
    // Test build replaces only the Windows wlanapi imports.
    public sealed partial class NativeCampusWlanReconnector
    {
        public static bool Saved = true;
        public static bool RadioOn = true;
        public static bool Denied;
        public static uint Mode = 99;
        public static string LastArgument;
        public static int Calls;
        public static string ProfileXml;
        public static string ProfileName = "Example-Campus";
        public static bool Connected;
        public static string ConnectedProfileName = "";
        public static string LastSetProfileXml;
        public static uint LastSetProfileFlags;
        public static string LastEapProfileName;
        public static string LastEapUserXml;
        public static uint LastEapFlags = 99;
        public static int EapSyncCalls;
        public static uint EapSyncError;

        private static uint WlanOpenHandle(uint v, IntPtr p, out uint version, out IntPtr client)
        { version = 2; client = new IntPtr(1); return 0; }
        private static uint WlanCloseHandle(IntPtr client, IntPtr p) { return 0; }
        private static void WlanFreeMemory(IntPtr data) { Marshal.FreeHGlobal(data); }
        private static IntPtr ListOf<T>(T item, bool present)
        {
            IntPtr data = Marshal.AllocHGlobal(8 + Marshal.SizeOf(typeof(T)));
            Marshal.WriteInt32(data, present ? 1 : 0);
            if (present) Marshal.StructureToPtr(item, IntPtr.Add(data, 8), false);
            return data;
        }
        private static uint WlanEnumInterfaces(IntPtr client, IntPtr p, out IntPtr data)
        {
            data = ListOf(new WLAN_INTERFACE_INFO { InterfaceGuid = Guid.NewGuid(), strInterfaceDescription = "fake" }, true);
            return 0;
        }
        private static uint WlanGetProfileList(IntPtr client, ref Guid id, IntPtr p, out IntPtr data)
        {
            data = ListOf(new WLAN_PROFILE_INFO { strProfileName = ProfileName }, Saved);
            return Denied ? 5u : 0u;
        }
        private static uint WlanGetProfile(IntPtr client, ref Guid id, string name, IntPtr p,
            out IntPtr data, ref uint flags, out uint access)
        {
            access = 0;
            data = IntPtr.Zero;
            if (!Saved || name != ProfileName || flags != 0 || Denied) return 1168;
            data = Marshal.StringToHGlobalUni(ProfileXml);
            return 0;
        }
        private static uint WlanSetProfile(IntPtr client, ref Guid id, uint flags, string profileXml,
            string allUserProfileSecurity, bool overwrite, IntPtr reserved, out uint reasonCode)
        {
            reasonCode = 0;
            if (Denied) return 5;
            LastSetProfileFlags = flags;
            LastSetProfileXml = profileXml;
            Saved = true;
            ProfileXml = profileXml;
            return 0;
        }
        private static uint WlanSetProfileEapXmlUserData(IntPtr client, ref Guid id, string profileName,
            uint flags, string eapXmlUserData, IntPtr reserved)
        {
            EapSyncCalls++;
            LastEapProfileName = profileName;
            LastEapFlags = flags;
            LastEapUserXml = eapXmlUserData;
            if (Denied) return 5;
            return EapSyncError;
        }
        private static uint WlanQueryInterface(IntPtr client, ref Guid id, int code, IntPtr p, out uint size, out IntPtr data, out int type)
        {
            type = 0;
            if (code == 7) // wlan_intf_opcode_current_connection
            {
                if (!Connected || String.IsNullOrEmpty(ConnectedProfileName))
                {
                    size = 0;
                    data = IntPtr.Zero;
                    return 5023; // ERROR_INVALID_STATE
                }
                size = 560;
                data = Marshal.AllocHGlobal((int)size);
                for (int i = 0; i < (int)size; i++) Marshal.WriteByte(data, i, 0);
                Marshal.WriteInt32(data, 0, 1); // wlan_interface_state_connected
                Marshal.WriteInt32(data, 4, 0); // wlan_connection_mode_profile
                byte[] nameBytes = System.Text.Encoding.Unicode.GetBytes(ConnectedProfileName);
                int copyLen = Math.Min(nameBytes.Length, 510);
                Marshal.Copy(nameBytes, 0, IntPtr.Add(data, 8), copyLen);
                return 0;
            }
            size = 16;
            data = Marshal.AllocHGlobal(16);
            Marshal.Copy(new int[] { 1, 0, RadioOn ? 1 : 2, 1 }, 0, data, 4);
            return 0;
        }
        private static uint WlanSetInterface(IntPtr client, ref Guid id, int code, uint size, IntPtr data, IntPtr p)
        { RadioOn = true; return 0; }
        private static uint WlanConnect(IntPtr client, ref Guid id, ref WLAN_CONNECTION_PARAMETERS request, IntPtr p)
        {
            Calls++;
            Mode = request.wlanConnectionMode;
            LastArgument = Marshal.PtrToStringUni(request.strProfile);
            if (Denied) return 5;
            if (request.dwFlags != 0 || request.dot11BssType != 1 || !RadioOn) return 87;
            if (Mode == 0 && Saved && LastArgument == ProfileName) return 0;
            if (Mode == 1 && !Saved && LastArgument == ProfileXml) return 0;
            return 1168;
        }
    }
}
