using System;
using System.Collections.Generic;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace AHU.CampusNetwork
{
    public enum CampusWlanRadioState
    {
        Unknown = 0,
        On = 1,
        SoftwareOff = 2,
        HardwareOff = 3,
        NoInterface = 4,
        ServiceUnavailable = 5,
        AccessDenied = 6
    }

    public enum CampusAirplaneModeState
    {
        Unknown = 0,
        Off = 1,
        On = 2
    }

    public enum CampusActiveNetworkKind
    {
        None = 0,
        PhysicalWired = 1,
        ActivePppoeBroadband = 2,
        ActiveWireless = 3,
        BroadbandStatusUnknown = 4
    }

    public sealed class CampusWlanProbeResult
    {
        public CampusWlanRadioState RadioState { get; set; }
        public CampusAirplaneModeState AirplaneMode { get; set; }
        public uint Win32Error { get; set; }
        public int InterfaceCount { get; set; }
        public bool AnyInterfaceReady { get; set; }
        public bool TargetProfileChecked { get; set; }
        public bool TargetProfileFound { get; set; }
        public string DetailCode { get; set; }
    }

    public sealed class CampusWlanAttemptResult
    {
        public bool Accepted { get; set; }
        public CampusWlanRadioState RadioState { get; set; }
        public uint Win32Error { get; set; }
        public string OutcomeCode { get; set; }
    }

    public sealed class CampusWlanRadioEnableResult
    {
        public bool Accepted { get; set; }
        public bool AlreadyOn { get; set; }
        public CampusWlanRadioState RadioState { get; set; }
        public CampusAirplaneModeState AirplaneMode { get; set; }
        public uint Win32Error { get; set; }
        public int PhyCountAttempted { get; set; }
        public string OutcomeCode { get; set; }
    }

    public sealed class CampusAdapterSnapshot
    {
        public string Name { get; set; }
        public string Description { get; set; }
        public NetworkInterfaceType InterfaceType { get; set; }
        public OperationalStatus OperationalStatus { get; set; }
        public string[] IPv4Addresses { get; set; }
    }

    public sealed class CampusRasConnectionInfo
    {
        public string EntryName { get; set; }
        public string DeviceType { get; set; }
        public string DeviceName { get; set; }
        public uint ConnectState { get; set; }
        public uint ErrorCode { get; set; }
    }

    public sealed class CampusRasProbeResult
    {
        public bool Succeeded { get; set; }
        public uint Win32Error { get; set; }
        public List<CampusRasConnectionInfo> Connections { get; set; }

        public CampusRasProbeResult()
        {
            Connections = new List<CampusRasConnectionInfo>();
        }
    }

    public sealed class CampusNetworkUsageSnapshot
    {
        public bool HasActiveBroadband { get; set; }
        public bool HasOtherActiveNetwork { get; set; }
        public bool StatusUnknown { get; set; }
        public CampusActiveNetworkKind Kind { get; set; }
        public string DetailCode { get; set; }
        public uint RasError { get; set; }
    }

    public interface ICampusWlanReconnector
    {
        bool Connect(string profileName);
        IList<string> GetSavedProfiles();
    }

    public interface ICampusWlanDiagnosticsProvider
    {
        CampusWlanProbeResult ProbeRadioState();
        CampusWlanAttemptResult TryConnectDetailed(string profileName);
    }

    public interface ICampusWlanRadioController
    {
        CampusWlanProbeResult ProbeRadioStateForProfile(string profileName);
        CampusWlanRadioEnableResult TryEnableSoftwareRadio(string profileName);
    }

    public static class CampusAirplaneModeDetector
    {
        private const string RadioManagementKeyPath = @"SYSTEM\CurrentControlSet\Control\RadioManagement\SystemRadioState";

        // Best-effort read-only check of Windows RadioManagement SystemRadioState registry backing value:
        // 0 = Airplane Mode Off, 1 = Airplane Mode On, missing/unreadable = Unknown.
        // Never modifies the registry or turns off Airplane Mode.
        public static CampusAirplaneModeState Probe()
        {
            try
            {
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(RadioManagementKeyPath, false))
                {
                    if (key == null) return CampusAirplaneModeState.Unknown;
                    object raw = key.GetValue("");
                    if (raw == null) return CampusAirplaneModeState.Unknown;
                    int value = Convert.ToInt32(raw);
                    if (value == 1) return CampusAirplaneModeState.On;
                    if (value == 0) return CampusAirplaneModeState.Off;
                    return CampusAirplaneModeState.Unknown;
                }
            }
            catch
            {
                return CampusAirplaneModeState.Unknown;
            }
        }
    }

    public sealed class NativeCampusWlanReconnector : ICampusWlanReconnector, ICampusWlanDiagnosticsProvider, ICampusWlanRadioController
    {
        private const int WlanIntfOpcodeRadioState = 4;
        private const int Dot11RadioStateUnknown = 0;
        private const int Dot11RadioStateOn = 1;
        private const int Dot11RadioStateOff = 2;
        private const uint ErrorInvalidFunction = 1;
        private const uint ErrorAccessDenied = 5;
        private const uint ErrorNotReady = 21;
        private const uint ErrorGenFailure = 31;
        private const uint ErrorNotSupported = 50;
        private const uint ErrorServiceNotActive = 1062;
        private const uint ErrorNotFound = 1168;
        private const uint ErrorInvalidState = 5023;

        private struct PhyRadioEntry
        {
            public uint PhyIndex;
            public int SoftwareState;
            public int HardwareState;
        }

        public bool Connect(string profileName)
        {
            return TryConnectDetailed(profileName).Accepted;
        }

        public CampusWlanProbeResult ProbeRadioState()
        {
            return ProbeRadioStateInternal(null);
        }

        public CampusWlanProbeResult ProbeRadioStateForProfile(string profileName)
        {
            return ProbeRadioStateInternal(profileName);
        }

        private CampusWlanProbeResult ProbeRadioStateInternal(string profileName)
        {
            CampusAirplaneModeState airplaneMode = CampusAirplaneModeDetector.Probe();
            IntPtr handle = IntPtr.Zero;
            try
            {
                uint negotiated;
                uint openResult = WlanOpenHandle(2, IntPtr.Zero, out negotiated, out handle);
                if (openResult != 0)
                {
                    CampusWlanProbeResult openErr = ClassifyOpenError(openResult);
                    openErr.AirplaneMode = airplaneMode;
                    return openErr;
                }
                uint enumError;
                List<Guid> interfaces = EnumerateWirelessInterfaces(handle, out enumError);
                if (enumError != 0)
                {
                    CampusWlanProbeResult enumErr = ClassifyOpenError(enumError);
                    enumErr.AirplaneMode = airplaneMode;
                    return enumErr;
                }
                if (interfaces.Count == 0)
                {
                    return new CampusWlanProbeResult
                    {
                        RadioState = CampusWlanRadioState.NoInterface,
                        AirplaneMode = airplaneMode,
                        Win32Error = 0,
                        InterfaceCount = 0,
                        AnyInterfaceReady = false,
                        DetailCode = "NoWirelessInterface"
                    };
                }

                bool checkProfile = !String.IsNullOrWhiteSpace(profileName);
                List<Guid> targetInterfaces = new List<Guid>();
                bool anyListed = false;
                if (checkProfile)
                {
                    foreach (Guid id in interfaces)
                    {
                        bool listedOk;
                        uint listErr;
                        List<string> profiles = GetInterfaceProfiles(handle, id, out listedOk, out listErr);
                        if (listedOk)
                        {
                            anyListed = true;
                            if (profiles.Exists(p => String.Equals(p, profileName, StringComparison.OrdinalIgnoreCase)))
                                targetInterfaces.Add(id);
                        }
                    }
                }

                List<Guid> inspectList = (checkProfile && targetInterfaces.Count > 0) ? targetInterfaces : interfaces;
                bool anyOn = false;
                bool anyUnknown = false;
                bool anyHardwareOff = false;
                bool anySoftwareOff = false;
                uint lastErr = 0;

                foreach (Guid id in inspectList)
                {
                    uint err;
                    CampusWlanRadioState st = QueryInterfaceRadioState(handle, id, out err);
                    if (err != 0) lastErr = err;
                    if (st == CampusWlanRadioState.On) anyOn = true;
                    else if (st == CampusWlanRadioState.Unknown) anyUnknown = true;
                    else if (st == CampusWlanRadioState.HardwareOff) anyHardwareOff = true;
                    else if (st == CampusWlanRadioState.SoftwareOff) anySoftwareOff = true;
                }

                CampusWlanRadioState resolvedState;
                bool anyReady;
                string detailCode;
                if (anyOn)
                {
                    resolvedState = CampusWlanRadioState.On;
                    anyReady = true;
                    detailCode = "RadioOn";
                    lastErr = 0;
                }
                else if (anyUnknown)
                {
                    resolvedState = CampusWlanRadioState.Unknown;
                    anyReady = true;
                    detailCode = "RadioStateUnknown";
                }
                else if (anyHardwareOff)
                {
                    resolvedState = CampusWlanRadioState.HardwareOff;
                    anyReady = false;
                    detailCode = "HardwareRadioOff";
                    lastErr = 0;
                }
                else if (anySoftwareOff)
                {
                    resolvedState = CampusWlanRadioState.SoftwareOff;
                    anyReady = false;
                    detailCode = "SoftwareRadioOff";
                    lastErr = 0;
                }
                else
                {
                    resolvedState = CampusWlanRadioState.Unknown;
                    anyReady = true;
                    detailCode = "RadioStateUnknown";
                }

                return new CampusWlanProbeResult
                {
                    RadioState = resolvedState,
                    AirplaneMode = airplaneMode,
                    Win32Error = lastErr,
                    InterfaceCount = interfaces.Count,
                    AnyInterfaceReady = anyReady,
                    TargetProfileChecked = checkProfile && anyListed,
                    TargetProfileFound = checkProfile && targetInterfaces.Count > 0,
                    DetailCode = detailCode
                };
            }
            finally
            {
                if (handle != IntPtr.Zero) WlanCloseHandle(handle, IntPtr.Zero);
            }
        }

        public CampusWlanRadioEnableResult TryEnableSoftwareRadio(string profileName)
        {
            CampusAirplaneModeState airplaneMode = CampusAirplaneModeDetector.Probe();
            if (String.IsNullOrWhiteSpace(profileName) || profileName.Length > 256)
            {
                return new CampusWlanRadioEnableResult
                {
                    Accepted = false,
                    AlreadyOn = false,
                    RadioState = CampusWlanRadioState.Unknown,
                    AirplaneMode = airplaneMode,
                    Win32Error = 0,
                    OutcomeCode = "NoTargetProfile"
                };
            }

            if (airplaneMode == CampusAirplaneModeState.On)
            {
                return new CampusWlanRadioEnableResult
                {
                    Accepted = false,
                    AlreadyOn = false,
                    RadioState = CampusWlanRadioState.SoftwareOff,
                    AirplaneMode = CampusAirplaneModeState.On,
                    Win32Error = 0,
                    OutcomeCode = "AirplaneModeOn"
                };
            }

            IntPtr handle = IntPtr.Zero;
            try
            {
                uint negotiated;
                uint openResult = WlanOpenHandle(2, IntPtr.Zero, out negotiated, out handle);
                if (openResult != 0)
                {
                    CampusWlanProbeResult err = ClassifyOpenError(openResult);
                    return new CampusWlanRadioEnableResult
                    {
                        Accepted = false,
                        AlreadyOn = false,
                        RadioState = err.RadioState,
                        AirplaneMode = airplaneMode,
                        Win32Error = openResult,
                        OutcomeCode = err.DetailCode
                    };
                }

                uint enumError;
                List<Guid> interfaces = EnumerateWirelessInterfaces(handle, out enumError);
                if (enumError != 0)
                {
                    CampusWlanProbeResult err = ClassifyOpenError(enumError);
                    return new CampusWlanRadioEnableResult
                    {
                        Accepted = false,
                        AlreadyOn = false,
                        RadioState = err.RadioState,
                        AirplaneMode = airplaneMode,
                        Win32Error = enumError,
                        OutcomeCode = err.DetailCode
                    };
                }
                if (interfaces.Count == 0)
                {
                    return new CampusWlanRadioEnableResult
                    {
                        Accepted = false,
                        AlreadyOn = false,
                        RadioState = CampusWlanRadioState.NoInterface,
                        AirplaneMode = airplaneMode,
                        Win32Error = 0,
                        OutcomeCode = "NoWirelessInterface"
                    };
                }

                // Prefer ONLY wireless interfaces that already hold the saved target campus profile.
                List<Guid> matchingInterfaces = new List<Guid>();
                bool anyListed = false;
                uint lastListErr = 0;
                foreach (Guid id in interfaces)
                {
                    bool listedOk;
                    uint listErr;
                    List<string> profiles = GetInterfaceProfiles(handle, id, out listedOk, out listErr);
                    if (listedOk)
                    {
                        anyListed = true;
                        if (profiles.Exists(p => String.Equals(p, profileName, StringComparison.OrdinalIgnoreCase)))
                            matchingInterfaces.Add(id);
                    }
                    else if (listErr != 0)
                    {
                        lastListErr = listErr;
                    }
                }

                if (matchingInterfaces.Count == 0)
                {
                    if (!anyListed && lastListErr == ErrorAccessDenied)
                    {
                        return new CampusWlanRadioEnableResult
                        {
                            Accepted = false,
                            AlreadyOn = false,
                            RadioState = CampusWlanRadioState.AccessDenied,
                            AirplaneMode = airplaneMode,
                            Win32Error = ErrorAccessDenied,
                            OutcomeCode = "AccessDenied"
                        };
                    }
                    return new CampusWlanRadioEnableResult
                    {
                        Accepted = false,
                        AlreadyOn = false,
                        RadioState = CampusWlanRadioState.Unknown,
                        AirplaneMode = airplaneMode,
                        Win32Error = ErrorNotFound,
                        OutcomeCode = "ProfileNotFound"
                    };
                }

                Guid selectedSoftwareOff = Guid.Empty;
                List<PhyRadioEntry> selectedPhys = null;
                bool anyHardwareOff = false;
                uint lastQueryErr = 0;

                foreach (Guid id in matchingInterfaces)
                {
                    uint qErr;
                    List<PhyRadioEntry> phys = QueryInterfacePhyStates(handle, id, out qErr);
                    if (qErr != 0) lastQueryErr = qErr;
                    CampusWlanRadioState st = ClassifyPhyStates(phys);
                    if (st == CampusWlanRadioState.On)
                    {
                        return new CampusWlanRadioEnableResult
                        {
                            Accepted = false,
                            AlreadyOn = true,
                            RadioState = CampusWlanRadioState.On,
                            AirplaneMode = airplaneMode,
                            Win32Error = 0,
                            OutcomeCode = "AlreadyOn"
                        };
                    }
                    if (st == CampusWlanRadioState.HardwareOff)
                    {
                        anyHardwareOff = true;
                        continue;
                    }
                    if (st == CampusWlanRadioState.SoftwareOff && selectedSoftwareOff == Guid.Empty)
                    {
                        selectedSoftwareOff = id;
                        selectedPhys = phys;
                    }
                }

                if (selectedSoftwareOff == Guid.Empty)
                {
                    if (anyHardwareOff)
                    {
                        return new CampusWlanRadioEnableResult
                        {
                            Accepted = false,
                            AlreadyOn = false,
                            RadioState = CampusWlanRadioState.HardwareOff,
                            AirplaneMode = airplaneMode,
                            Win32Error = 0,
                            OutcomeCode = "HardwareRadioOff"
                        };
                    }
                    return new CampusWlanRadioEnableResult
                    {
                        Accepted = false,
                        AlreadyOn = false,
                        RadioState = CampusWlanRadioState.Unknown,
                        AirplaneMode = airplaneMode,
                        Win32Error = lastQueryErr,
                        OutcomeCode = "RadioStateUnknown"
                    };
                }

                // Per Microsoft Learn (WlanSetInterface + WLAN_PHY_RADIO_STATE):
                // Pass each PHY's exact dwPhyIndex with dot11SoftwareRadioState = dot11_radio_state_on (1).
                // dot11HardwareRadioState is ignored by WlanSetInterface and cannot override a hardware switch.
                int attempted = 0;
                int succeeded = 0;
                uint lastSetError = 0;
                int structSize = Marshal.SizeOf(typeof(WLAN_PHY_RADIO_STATE));
                IntPtr buffer = Marshal.AllocHGlobal(structSize);
                try
                {
                    foreach (PhyRadioEntry phy in selectedPhys)
                    {
                        if (phy.HardwareState == Dot11RadioStateOff) continue;
                        if (phy.SoftwareState != Dot11RadioStateOff) continue;

                        WLAN_PHY_RADIO_STATE req = new WLAN_PHY_RADIO_STATE
                        {
                            dwPhyIndex = phy.PhyIndex,
                            dot11SoftwareRadioState = Dot11RadioStateOn,
                            dot11HardwareRadioState = Dot11RadioStateUnknown
                        };
                        Marshal.StructureToPtr(req, buffer, false);
                        Guid targetGuid = selectedSoftwareOff;
                        attempted++;
                        uint rc = WlanSetInterface(handle, ref targetGuid, WlanIntfOpcodeRadioState, (uint)structSize, buffer, IntPtr.Zero);
                        if (rc == 0)
                        {
                            succeeded++;
                        }
                        else
                        {
                            lastSetError = rc;
                            if (rc == ErrorAccessDenied)
                            {
                                return new CampusWlanRadioEnableResult
                                {
                                    Accepted = false,
                                    AlreadyOn = false,
                                    RadioState = CampusWlanRadioState.SoftwareOff,
                                    AirplaneMode = airplaneMode,
                                    Win32Error = rc,
                                    PhyCountAttempted = attempted,
                                    OutcomeCode = "AccessDenied"
                                };
                            }
                        }
                    }
                }
                finally
                {
                    Marshal.FreeHGlobal(buffer);
                }

                if (succeeded > 0)
                {
                    return new CampusWlanRadioEnableResult
                    {
                        Accepted = true,
                        AlreadyOn = false,
                        RadioState = CampusWlanRadioState.SoftwareOff,
                        AirplaneMode = airplaneMode,
                        Win32Error = 0,
                        PhyCountAttempted = attempted,
                        OutcomeCode = "RadioEnableRequested"
                    };
                }

                return new CampusWlanRadioEnableResult
                {
                    Accepted = false,
                    AlreadyOn = false,
                    RadioState = CampusWlanRadioState.SoftwareOff,
                    AirplaneMode = airplaneMode,
                    Win32Error = lastSetError,
                    PhyCountAttempted = attempted,
                    OutcomeCode = MapRadioSetError(lastSetError)
                };
            }
            finally
            {
                if (handle != IntPtr.Zero) WlanCloseHandle(handle, IntPtr.Zero);
            }
        }

        public CampusWlanAttemptResult TryConnectDetailed(string profileName)
        {
            if (String.IsNullOrWhiteSpace(profileName) || profileName.Length > 256)
            {
                return new CampusWlanAttemptResult
                {
                    Accepted = false,
                    RadioState = CampusWlanRadioState.Unknown,
                    Win32Error = 0,
                    OutcomeCode = "NoTargetProfile"
                };
            }

            IntPtr handle = IntPtr.Zero;
            IntPtr profilePtr = IntPtr.Zero;
            try
            {
                uint negotiated;
                uint openResult = WlanOpenHandle(2, IntPtr.Zero, out negotiated, out handle);
                if (openResult != 0)
                {
                    CampusWlanProbeResult probeErr = ClassifyOpenError(openResult);
                    return new CampusWlanAttemptResult
                    {
                        Accepted = false,
                        RadioState = probeErr.RadioState,
                        Win32Error = openResult,
                        OutcomeCode = probeErr.DetailCode
                    };
                }

                uint enumError;
                List<Guid> interfaces = EnumerateWirelessInterfaces(handle, out enumError);
                if (enumError != 0)
                {
                    CampusWlanProbeResult enumErr = ClassifyOpenError(enumError);
                    return new CampusWlanAttemptResult
                    {
                        Accepted = false,
                        RadioState = enumErr.RadioState,
                        Win32Error = enumError,
                        OutcomeCode = enumErr.DetailCode
                    };
                }
                if (interfaces.Count == 0)
                {
                    return new CampusWlanAttemptResult
                    {
                        Accepted = false,
                        RadioState = CampusWlanRadioState.NoInterface,
                        Win32Error = 0,
                        OutcomeCode = "NoWirelessInterface"
                    };
                }

                // Filter out interfaces whose radio is reliably known to be off.
                // Prefer an interface that is Radio On and contains the saved profile.
                List<Guid> readyWithProfile = new List<Guid>();
                List<Guid> readyUnverifiedProfile = new List<Guid>();
                bool anyHardwareOff = false;
                bool anySoftwareOff = false;
                bool anyProfileListChecked = false;
                CampusWlanRadioState bestReadyRadio = CampusWlanRadioState.Unknown;

                foreach (Guid id in interfaces)
                {
                    uint radioErr;
                    CampusWlanRadioState st = QueryInterfaceRadioState(handle, id, out radioErr);
                    if (st == CampusWlanRadioState.HardwareOff) { anyHardwareOff = true; continue; }
                    if (st == CampusWlanRadioState.SoftwareOff) { anySoftwareOff = true; continue; }
                    if (st == CampusWlanRadioState.On) bestReadyRadio = CampusWlanRadioState.On;

                    bool listedOk;
                    uint listErr;
                    List<string> ifaceProfiles = GetInterfaceProfiles(handle, id, out listedOk, out listErr);
                    if (listedOk)
                    {
                        anyProfileListChecked = true;
                        if (ifaceProfiles.Exists(p => String.Equals(p, profileName, StringComparison.OrdinalIgnoreCase)))
                            readyWithProfile.Add(id);
                    }
                    else
                    {
                        readyUnverifiedProfile.Add(id);
                    }
                }

                List<Guid> candidates = readyWithProfile.Count > 0 ? readyWithProfile : readyUnverifiedProfile;
                if (candidates.Count == 0)
                {
                    if (anyProfileListChecked && !anyHardwareOff && !anySoftwareOff)
                    {
                        return new CampusWlanAttemptResult
                        {
                            Accepted = false,
                            RadioState = bestReadyRadio,
                            Win32Error = ErrorNotFound,
                            OutcomeCode = "ProfileNotFound"
                        };
                    }
                    if (anyProfileListChecked && bestReadyRadio == CampusWlanRadioState.On)
                    {
                        return new CampusWlanAttemptResult
                        {
                            Accepted = false,
                            RadioState = CampusWlanRadioState.On,
                            Win32Error = ErrorNotFound,
                            OutcomeCode = "ProfileNotFound"
                        };
                    }
                    if (anyHardwareOff)
                    {
                        return new CampusWlanAttemptResult
                        {
                            Accepted = false,
                            RadioState = CampusWlanRadioState.HardwareOff,
                            Win32Error = 0,
                            OutcomeCode = "HardwareRadioOff"
                        };
                    }
                    return new CampusWlanAttemptResult
                    {
                        Accepted = false,
                        RadioState = CampusWlanRadioState.SoftwareOff,
                        Win32Error = 0,
                        OutcomeCode = "SoftwareRadioOff"
                    };
                }

                profilePtr = Marshal.StringToHGlobalUni(profileName);
                uint lastConnectError = 0;
                foreach (Guid candidate in candidates)
                {
                    Guid targetGuid = candidate;
                    WLAN_CONNECTION_PARAMETERS parameters = new WLAN_CONNECTION_PARAMETERS();
                    parameters.wlanConnectionMode = 0;
                    parameters.strProfile = profilePtr;
                    parameters.pDot11Ssid = IntPtr.Zero;
                    parameters.pDesiredBssidList = IntPtr.Zero;
                    parameters.dot11BssType = CampusWlanAbi.InfrastructureBssType;
                    parameters.dwFlags = 0;
                    uint connectResult = WlanConnect(handle, ref targetGuid, ref parameters, IntPtr.Zero);
                    if (connectResult == 0)
                    {
                        return new CampusWlanAttemptResult
                        {
                            Accepted = true,
                            RadioState = bestReadyRadio,
                            Win32Error = 0,
                            OutcomeCode = "RequestAccepted"
                        };
                    }
                    lastConnectError = connectResult;
                }

                return new CampusWlanAttemptResult
                {
                    Accepted = false,
                    RadioState = bestReadyRadio,
                    Win32Error = lastConnectError,
                    OutcomeCode = MapConnectError(lastConnectError)
                };
            }
            finally
            {
                if (profilePtr != IntPtr.Zero) Marshal.FreeHGlobal(profilePtr);
                if (handle != IntPtr.Zero) WlanCloseHandle(handle, IntPtr.Zero);
            }
        }

        public IList<string> GetSavedProfiles()
        {
            HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            List<string> profiles = new List<string>();
            IntPtr handle = IntPtr.Zero;
            try
            {
                uint negotiated;
                if (WlanOpenHandle(2, IntPtr.Zero, out negotiated, out handle) != 0) return profiles;
                uint enumError;
                foreach (Guid id in EnumerateWirelessInterfaces(handle, out enumError))
                {
                    bool listedOk;
                    uint listErr;
                    foreach (string name in GetInterfaceProfiles(handle, id, out listedOk, out listErr))
                    {
                        if (!String.IsNullOrWhiteSpace(name) && seen.Add(name)) profiles.Add(name);
                    }
                }
            }
            finally { if (handle != IntPtr.Zero) WlanCloseHandle(handle, IntPtr.Zero); }
            profiles.Sort(StringComparer.OrdinalIgnoreCase);
            return profiles;
        }

        private static CampusWlanProbeResult ClassifyOpenError(uint error)
        {
            if (error == ErrorAccessDenied)
                return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.AccessDenied, Win32Error = error, InterfaceCount = 0, AnyInterfaceReady = false, DetailCode = "AccessDenied" };
            if (error == ErrorServiceNotActive)
                return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.ServiceUnavailable, Win32Error = error, InterfaceCount = 0, AnyInterfaceReady = false, DetailCode = "WlanServiceUnavailable" };
            return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.Unknown, Win32Error = error, InterfaceCount = 0, AnyInterfaceReady = false, DetailCode = "WlanServiceUnavailable" };
        }

        private static string MapConnectError(uint error)
        {
            if (error == ErrorAccessDenied) return "AccessDenied";
            if (error == ErrorNotFound) return "ProfileNotFound";
            if (error == ErrorInvalidState || error == ErrorNotReady) return "InvalidState";
            if (error == ErrorServiceNotActive) return "WlanServiceUnavailable";
            return "ConnectFailed";
        }

        private static string MapRadioSetError(uint error)
        {
            if (error == ErrorAccessDenied) return "AccessDenied";
            if (error == ErrorServiceNotActive) return "WlanServiceUnavailable";
            if (error == ErrorNotSupported || error == ErrorInvalidFunction || error == ErrorInvalidState || error == ErrorNotReady || error == ErrorGenFailure)
                return "SystemRejected";
            return "RadioEnableFailed";
        }

        private static List<Guid> EnumerateWirelessInterfaces(IntPtr handle, out uint win32Error)
        {
            win32Error = 0;
            List<Guid> result = new List<Guid>();
            IntPtr list = IntPtr.Zero;
            try
            {
                uint rc = WlanEnumInterfaces(handle, IntPtr.Zero, out list);
                if (rc != 0) { win32Error = rc; return result; }
                if (list == IntPtr.Zero) return result;
                uint count = (uint)Marshal.ReadInt32(list);
                int size = Marshal.SizeOf(typeof(WLAN_INTERFACE_INFO));
                for (int i = 0; i < count; i++)
                {
                    WLAN_INTERFACE_INFO info = (WLAN_INTERFACE_INFO)Marshal.PtrToStructure(
                        IntPtr.Add(list, CampusWlanAbi.ListHeaderSize + i * size), typeof(WLAN_INTERFACE_INFO));
                    if (info.InterfaceGuid != Guid.Empty) result.Add(info.InterfaceGuid);
                }
                return result;
            }
            finally { if (list != IntPtr.Zero) WlanFreeMemory(list); }
        }

        private static List<string> GetInterfaceProfiles(IntPtr handle, Guid interfaceGuid, out bool succeeded, out uint win32Error)
        {
            succeeded = false;
            win32Error = 0;
            List<string> profiles = new List<string>();
            IntPtr list = IntPtr.Zero;
            Guid id = interfaceGuid;
            try
            {
                uint rc = WlanGetProfileList(handle, ref id, IntPtr.Zero, out list);
                if (rc != 0 || list == IntPtr.Zero)
                {
                    win32Error = rc;
                    return profiles;
                }
                succeeded = true;
                uint count = (uint)Marshal.ReadInt32(list);
                int size = Marshal.SizeOf(typeof(WLAN_PROFILE_INFO));
                for (int i = 0; i < count; i++)
                {
                    WLAN_PROFILE_INFO info = (WLAN_PROFILE_INFO)Marshal.PtrToStructure(
                        IntPtr.Add(list, CampusWlanAbi.ListHeaderSize + i * size), typeof(WLAN_PROFILE_INFO));
                    if (!String.IsNullOrWhiteSpace(info.strProfileName)) profiles.Add(info.strProfileName);
                }
                return profiles;
            }
            finally { if (list != IntPtr.Zero) WlanFreeMemory(list); }
        }

        private static List<PhyRadioEntry> QueryInterfacePhyStates(IntPtr handle, Guid interfaceGuid, out uint win32Error)
        {
            win32Error = 0;
            List<PhyRadioEntry> entries = new List<PhyRadioEntry>();
            IntPtr data = IntPtr.Zero;
            Guid id = interfaceGuid;
            try
            {
                uint size;
                int valueType;
                uint rc = WlanQueryInterface(handle, ref id, WlanIntfOpcodeRadioState, IntPtr.Zero, out size, out data, out valueType);
                if (rc != 0 || data == IntPtr.Zero || size < 16)
                {
                    win32Error = rc;
                    return entries;
                }
                int phyCount = Marshal.ReadInt32(data, 0);
                if (phyCount <= 0) return entries;
                int maxPhys = Math.Min(phyCount, 64);
                for (int i = 0; i < maxPhys; i++)
                {
                    int entryOffset = 4 + (i * 12);
                    if (entryOffset + 12 > size) break;
                    entries.Add(new PhyRadioEntry
                    {
                        PhyIndex = unchecked((uint)Marshal.ReadInt32(data, entryOffset)),
                        SoftwareState = Marshal.ReadInt32(data, entryOffset + 4),
                        HardwareState = Marshal.ReadInt32(data, entryOffset + 8)
                    });
                }
                return entries;
            }
            finally
            {
                if (data != IntPtr.Zero) WlanFreeMemory(data);
            }
        }

        private static CampusWlanRadioState ClassifyPhyStates(List<PhyRadioEntry> entries)
        {
            if (entries == null || entries.Count == 0) return CampusWlanRadioState.Unknown;
            bool anyOn = false;
            bool anyHwOff = false;
            bool anySwOff = false;
            foreach (PhyRadioEntry entry in entries)
            {
                if (entry.HardwareState == Dot11RadioStateOff) anyHwOff = true;
                else if (entry.SoftwareState == Dot11RadioStateOff) anySwOff = true;
                else if (entry.SoftwareState == Dot11RadioStateOn && entry.HardwareState == Dot11RadioStateOn) anyOn = true;
            }
            if (anyOn) return CampusWlanRadioState.On;
            if (anyHwOff) return CampusWlanRadioState.HardwareOff;
            if (anySwOff) return CampusWlanRadioState.SoftwareOff;
            return CampusWlanRadioState.Unknown;
        }

        private static CampusWlanRadioState QueryInterfaceRadioState(IntPtr handle, Guid interfaceGuid, out uint win32Error)
        {
            List<PhyRadioEntry> entries = QueryInterfacePhyStates(handle, interfaceGuid, out win32Error);
            return ClassifyPhyStates(entries);
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct WLAN_INTERFACE_INFO
        {
            public Guid InterfaceGuid;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
            public string strInterfaceDescription;
            public uint isState;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct WLAN_PROFILE_INFO
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
            public string strProfileName;
            public uint dwFlags;
        }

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

    // Matches Win32 wlanapi.h WLAN_PHY_RADIO_STATE exact layout (12 bytes on x86/x64):
    // dwPhyIndex (0), dot11SoftwareRadioState (4), dot11HardwareRadioState (8).
    [StructLayout(LayoutKind.Sequential)]
    internal struct WLAN_PHY_RADIO_STATE
    {
        public uint dwPhyIndex;
        public uint dot11SoftwareRadioState;
        public uint dot11HardwareRadioState;
    }

    // Matches Win32 wlanapi.h WLAN_CONNECTION_PARAMETERS exact field order:
    // wlanConnectionMode (0), strProfile (8/4), pDot11Ssid (16/8),
    // pDesiredBssidList (24/12), dot11BssType (32/16), dwFlags (36/20).
    [StructLayout(LayoutKind.Sequential)]
    internal struct WLAN_CONNECTION_PARAMETERS
    {
        public uint wlanConnectionMode;
        public IntPtr strProfile;
        public IntPtr pDot11Ssid;
        public IntPtr pDesiredBssidList;
        public uint dot11BssType;
        public uint dwFlags;
    }

    // Matches Win32 ras.h (#include <pshpack4.h>) exact layout on x86/x64.
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    internal struct RAS_LUID
    {
        public uint LowPart;
        public int HighPart;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4, CharSet = CharSet.Unicode)]
    internal struct RASCONNW
    {
        public uint dwSize;
        public IntPtr hrasconn;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 257)] // RAS_MaxEntryName (256) + 1
        public string szEntryName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 17)]  // RAS_MaxDeviceType (16) + 1
        public string szDeviceType;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)] // RAS_MaxDeviceName (128) + 1
        public string szDeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] // MAX_PATH (260)
        public string szPhonebook;
        public uint dwSubEntry;
        public Guid guidEntry;
        public uint dwFlags;
        public RAS_LUID luid;
        public Guid guidCorrelationId;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4, CharSet = CharSet.Unicode)]
    internal struct RASCONNSTATUSW
    {
        public uint dwSize;
        public uint rasconnstate;
        public uint dwError;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 17)]  // RAS_MaxDeviceType (16) + 1
        public string szDeviceType;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)] // RAS_MaxDeviceName (128) + 1
        public string szDeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)] // RAS_MaxPhoneNumber (128) + 1
        public string szPhoneNumber;
    }

    public static class CampusWlanAbi
    {
        public const int ListHeaderSize = 8;
        public const uint InfrastructureBssType = 1;
        public const int WlanIntfOpcodeRadioState = 4;
        public const uint Dot11RadioStateOn = 1;
        public const uint Dot11RadioStateOff = 2;
        public static int ConnectionParameterSize { get { return Marshal.SizeOf(typeof(WLAN_CONNECTION_PARAMETERS)); } }
        public static int ProfilePointerOffset { get { return Marshal.OffsetOf(typeof(WLAN_CONNECTION_PARAMETERS), "strProfile").ToInt32(); } }
        public static int BssListPointerOffset { get { return Marshal.OffsetOf(typeof(WLAN_CONNECTION_PARAMETERS), "pDesiredBssidList").ToInt32(); } }
        public static int BssTypeOffset { get { return Marshal.OffsetOf(typeof(WLAN_CONNECTION_PARAMETERS), "dot11BssType").ToInt32(); } }
        public static int FlagsOffset { get { return Marshal.OffsetOf(typeof(WLAN_CONNECTION_PARAMETERS), "dwFlags").ToInt32(); } }
        public static int PhyRadioStateSize { get { return Marshal.SizeOf(typeof(WLAN_PHY_RADIO_STATE)); } }
        public static int PhyIndexOffset { get { return Marshal.OffsetOf(typeof(WLAN_PHY_RADIO_STATE), "dwPhyIndex").ToInt32(); } }
        public static int SoftwareRadioStateOffset { get { return Marshal.OffsetOf(typeof(WLAN_PHY_RADIO_STATE), "dot11SoftwareRadioState").ToInt32(); } }
        public static int HardwareRadioStateOffset { get { return Marshal.OffsetOf(typeof(WLAN_PHY_RADIO_STATE), "dot11HardwareRadioState").ToInt32(); } }
    }

    public static class CampusRasAbi
    {
        public const uint RascsConnected = 0x2000;
        public const uint RascsDisconnected = 0x2001;
        public const uint ErrorInvalidHandle = 6;
        public const uint ErrorBufferTooSmall = 603;
        public const uint ErrorInvalidSize = 632;
        public const uint RasetBroadband = 5;
        public const string RasdtPppoe = "PPPoE";
        public static int RasConnSize { get { return Marshal.SizeOf(typeof(RASCONNW)); } }
        public static int RasConnHandleOffset { get { return Marshal.OffsetOf(typeof(RASCONNW), "hrasconn").ToInt32(); } }
        public static int RasConnDeviceTypeOffset { get { return Marshal.OffsetOf(typeof(RASCONNW), "szDeviceType").ToInt32(); } }
        public static int RasConnStatusSize { get { return Marshal.SizeOf(typeof(RASCONNSTATUSW)); } }
        public static int RasConnStatusStateOffset { get { return Marshal.OffsetOf(typeof(RASCONNSTATUSW), "rasconnstate").ToInt32(); } }
    }

    public static class NativeCampusRasProbe
    {
        private const uint MaxBufferBytes = 4 * 1024 * 1024;

        public static CampusRasProbeResult Probe()
        {
            CampusRasProbeResult result = new CampusRasProbeResult();
            int structSize = Marshal.SizeOf(typeof(RASCONNW));
            uint bufferBytes = (uint)structSize;
            uint count = 0;

            for (int attempt = 0; attempt < 3; attempt++)
            {
                if (bufferBytes < (uint)structSize || bufferBytes > MaxBufferBytes)
                {
                    result.Succeeded = false;
                    result.Win32Error = CampusRasAbi.ErrorBufferTooSmall;
                    return result;
                }

                IntPtr buffer = Marshal.AllocHGlobal((int)bufferBytes);
                try
                {
                    // Zero the first entry header and set lprasconn[0].dwSize = sizeof(RASCONNW).
                    for (int i = 0; i < structSize; i++) Marshal.WriteByte(buffer, i, 0);
                    Marshal.WriteInt32(buffer, 0, structSize);

                    uint cb = bufferBytes;
                    count = 0;
                    uint rc = RasEnumConnectionsW(buffer, ref cb, ref count);
                    if (rc == CampusRasAbi.ErrorBufferTooSmall)
                    {
                        bufferBytes = cb > bufferBytes ? cb : (uint)(bufferBytes * 2);
                        continue;
                    }
                    if (rc != 0)
                    {
                        result.Succeeded = false;
                        result.Win32Error = rc;
                        return result;
                    }

                    uint maxEntries = bufferBytes / (uint)structSize;
                    uint safeCount = Math.Min(count, maxEntries);
                    for (uint i = 0; i < safeCount; i++)
                    {
                        IntPtr entryPtr = IntPtr.Add(buffer, (int)(i * (uint)structSize));
                        RASCONNW conn = (RASCONNW)Marshal.PtrToStructure(entryPtr, typeof(RASCONNW));

                        RASCONNSTATUSW status = new RASCONNSTATUSW();
                        status.dwSize = (uint)Marshal.SizeOf(typeof(RASCONNSTATUSW));
                        uint statusRc = RasGetConnectStatusW(conn.hrasconn, ref status);
                        if (statusRc == CampusRasAbi.ErrorInvalidHandle)
                        {
                            // Connection closed between enumerate and status query.
                            continue;
                        }
                        if (statusRc != 0)
                        {
                            // Cannot verify connection status safely -> fail-safe unknown.
                            result.Succeeded = false;
                            result.Win32Error = statusRc;
                            return result;
                        }

                        string devType = !String.IsNullOrWhiteSpace(status.szDeviceType) ? status.szDeviceType : (conn.szDeviceType ?? "");
                        string devName = !String.IsNullOrWhiteSpace(status.szDeviceName) ? status.szDeviceName : (conn.szDeviceName ?? "");
                        result.Connections.Add(new CampusRasConnectionInfo
                        {
                            EntryName = conn.szEntryName ?? "",
                            DeviceType = devType.Trim(),
                            DeviceName = devName.Trim(),
                            ConnectState = status.rasconnstate,
                            ErrorCode = status.dwError
                        });
                    }

                    result.Succeeded = true;
                    result.Win32Error = 0;
                    return result;
                }
                catch
                {
                    result.Succeeded = false;
                    result.Win32Error = uint.MaxValue;
                    return result;
                }
                finally
                {
                    Marshal.FreeHGlobal(buffer);
                }
            }

            result.Succeeded = false;
            result.Win32Error = CampusRasAbi.ErrorBufferTooSmall;
            return result;
        }

        [DllImport("rasapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint RasEnumConnectionsW(IntPtr lprasconn, ref uint lpcb, ref uint lpcConnections);

        [DllImport("rasapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint RasGetConnectStatusW(IntPtr hrasconn, ref RASCONNSTATUSW lprasconnstatus);
    }

    public static class CampusWlanPolicy
    {
        private static readonly string[] virtualMarkers =
        {
            "virtualbox", "vmware", "hyper-v", "vethernet", "tap", "tun", "wsl", "docker",
            "tailscale", "zerotier", "loopback", "tunnel", "parallels", "wireguard", "openvpn",
            "wintun", "vpn", "clash", "mihomo", "sing-box", "easyconnect", "sangfor", "hamachi",
            "radmin", "softether", "npcap", "wan miniport", "teredo", "isatap", "virtual"
        };

        public static bool IsVirtualAdapter(string name, string description)
        {
            string text = ((name ?? "") + " " + (description ?? "")).ToLowerInvariant();
            foreach (string marker in virtualMarkers) if (text.Contains(marker)) return true;
            return false;
        }

        public static bool IsUsableUnicastIPv4(string ipv4Text)
        {
            System.Net.IPAddress parsed;
            if (String.IsNullOrWhiteSpace(ipv4Text) || !System.Net.IPAddress.TryParse(ipv4Text, out parsed)) return false;
            if (parsed.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) return false;
            byte[] bytes = parsed.GetAddressBytes();
            return bytes.Length == 4 && bytes[0] != 0 && bytes[0] != 127 && !(bytes[0] == 169 && bytes[1] == 254);
        }

        public static bool IsActivePppoeConnection(CampusRasConnectionInfo conn)
        {
            if (conn == null) return false;
            if (conn.ErrorCode != 0) return false;
            if (conn.ConnectState == CampusRasAbi.RascsDisconnected) return false;
            bool stateActive = (conn.ConnectState == CampusRasAbi.RascsConnected) || (conn.ConnectState < CampusRasAbi.RascsConnected);
            if (!stateActive) return false;

            string devType = (conn.DeviceType ?? "").Trim();
            if (String.Equals(devType, CampusRasAbi.RasdtPppoe, StringComparison.OrdinalIgnoreCase)) return true;
            if (String.Equals(devType, "vpn", StringComparison.OrdinalIgnoreCase)) return false;
            if (String.IsNullOrEmpty(devType))
            {
                string devName = (conn.DeviceName ?? "").ToLowerInvariant();
                if (devName.Contains("pppoe")) return true;
            }
            return false;
        }

        public static CampusNetworkUsageSnapshot EvaluateNetworkUsage(
            IEnumerable<CampusAdapterSnapshot> adapters,
            CampusRasProbeResult rasProbe)
        {
            bool activeWired = false;
            bool activeWireless = false;

            if (adapters != null)
            {
                foreach (CampusAdapterSnapshot nic in adapters)
                {
                    if (nic == null || nic.OperationalStatus != OperationalStatus.Up) continue;
                    if (nic.InterfaceType != NetworkInterfaceType.Ethernet &&
                        nic.InterfaceType != NetworkInterfaceType.Wireless80211) continue;
                    if (IsVirtualAdapter(nic.Name, nic.Description)) continue;
                    if (nic.IPv4Addresses == null) continue;

                    bool hasUsableIp = false;
                    foreach (string ip in nic.IPv4Addresses)
                    {
                        if (IsUsableUnicastIPv4(ip)) { hasUsableIp = true; break; }
                    }
                    if (!hasUsableIp) continue;

                    if (nic.InterfaceType == NetworkInterfaceType.Ethernet) activeWired = true;
                    else if (nic.InterfaceType == NetworkInterfaceType.Wireless80211) activeWireless = true;
                }
            }

            if (activeWired)
            {
                return new CampusNetworkUsageSnapshot
                {
                    HasActiveBroadband = true,
                    HasOtherActiveNetwork = true,
                    StatusUnknown = false,
                    Kind = CampusActiveNetworkKind.PhysicalWired,
                    DetailCode = "PhysicalWiredActive",
                    RasError = 0
                };
            }

            if (rasProbe == null || !rasProbe.Succeeded)
            {
                return new CampusNetworkUsageSnapshot
                {
                    HasActiveBroadband = false,
                    HasOtherActiveNetwork = true,
                    StatusUnknown = true,
                    Kind = CampusActiveNetworkKind.BroadbandStatusUnknown,
                    DetailCode = "RasQueryUnknown",
                    RasError = rasProbe != null ? rasProbe.Win32Error : uint.MaxValue
                };
            }

            if (rasProbe.Connections != null)
            {
                foreach (CampusRasConnectionInfo conn in rasProbe.Connections)
                {
                    if (IsActivePppoeConnection(conn))
                    {
                        return new CampusNetworkUsageSnapshot
                        {
                            HasActiveBroadband = true,
                            HasOtherActiveNetwork = true,
                            StatusUnknown = false,
                            Kind = CampusActiveNetworkKind.ActivePppoeBroadband,
                            DetailCode = "PppoeBroadbandActive",
                            RasError = 0
                        };
                    }
                }
            }

            if (activeWireless)
            {
                return new CampusNetworkUsageSnapshot
                {
                    HasActiveBroadband = false,
                    HasOtherActiveNetwork = true,
                    StatusUnknown = false,
                    Kind = CampusActiveNetworkKind.ActiveWireless,
                    DetailCode = "OtherWirelessActive",
                    RasError = 0
                };
            }

            return new CampusNetworkUsageSnapshot
            {
                HasActiveBroadband = false,
                HasOtherActiveNetwork = false,
                StatusUnknown = false,
                Kind = CampusActiveNetworkKind.None,
                DetailCode = "None",
                RasError = 0
            };
        }

        public static CampusNetworkUsageSnapshot InspectActiveNetworks()
        {
            List<CampusAdapterSnapshot> snapshots = new List<CampusAdapterSnapshot>();
            foreach (NetworkInterface nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                List<string> ips = new List<string>();
                try
                {
                    UnicastIPAddressInformationCollection addresses = nic.GetIPProperties().UnicastAddresses;
                    if (addresses != null)
                    {
                        foreach (UnicastIPAddressInformation address in addresses)
                        {
                            if (address.Address != null && address.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork)
                                ips.Add(address.Address.ToString());
                        }
                    }
                }
                catch (NetworkInformationException) { }
                catch (PlatformNotSupportedException) { }

                snapshots.Add(new CampusAdapterSnapshot
                {
                    Name = nic.Name,
                    Description = nic.Description,
                    InterfaceType = nic.NetworkInterfaceType,
                    OperationalStatus = nic.OperationalStatus,
                    IPv4Addresses = ips.ToArray()
                });
            }

            CampusRasProbeResult rasProbe = NativeCampusRasProbe.Probe();
            return EvaluateNetworkUsage(snapshots, rasProbe);
        }

        public static bool IsOtherRealNetworkActive()
        {
            return InspectActiveNetworks().HasOtherActiveNetwork;
        }

        public static bool IsEligibleForSavedProfileReconnect()
        {
            return !InspectActiveNetworks().HasOtherActiveNetwork;
        }
    }
}
