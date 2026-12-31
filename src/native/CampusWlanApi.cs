using System;
using System.Runtime.InteropServices;

namespace AHU.CampusNetwork
{
    public sealed partial class NativeCampusWlanReconnector
    {
        [DllImport("wlanapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint WlanGetProfile(IntPtr client, ref Guid id, string name,
            IntPtr reserved, out IntPtr profile, ref uint flags, out uint access);
        [DllImport("wlanapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint WlanSetProfile(IntPtr client, ref Guid id, uint flags,
            string profileXml, string allUserProfileSecurity, [MarshalAs(UnmanagedType.Bool)] bool overwrite,
            IntPtr reserved, out uint reasonCode);
        [DllImport("wlanapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint WlanSetProfileEapXmlUserData(IntPtr client, ref Guid id, string profileName,
            uint flags, string eapXmlUserData, IntPtr reserved);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanOpenHandle(uint clientVersion, IntPtr context, out uint negotiatedVersion, out IntPtr clientHandle);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanCloseHandle(IntPtr clientHandle, IntPtr context);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanEnumInterfaces(IntPtr clientHandle, IntPtr reserved, out IntPtr list);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanGetProfileList(IntPtr clientHandle, ref Guid interfaceGuid, IntPtr reserved, out IntPtr list);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanQueryInterface(IntPtr clientHandle, ref Guid interfaceGuid, int opCode, IntPtr reserved, out uint dataSize, out IntPtr data, out int opcodeValueType);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanSetInterface(IntPtr clientHandle, ref Guid interfaceGuid, int opCode, uint dataSize, IntPtr data, IntPtr reserved);
        [DllImport("wlanapi.dll")]
        private static extern uint WlanConnect(IntPtr clientHandle, ref Guid interfaceGuid, ref WLAN_CONNECTION_PARAMETERS parameters, IntPtr reserved);
        [DllImport("wlanapi.dll")]
        private static extern void WlanFreeMemory(IntPtr memory);
    }
}
