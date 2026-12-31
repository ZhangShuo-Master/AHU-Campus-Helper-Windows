Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$moduleRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $moduleRoot 'CampusAuthentication.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusDetection.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusConfig.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusStorage.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusCommands.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusDiagnostics.psm1') -Force

function ConvertTo-UtcText {
    param([DateTime]$Value)
    return $Value.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
}

function Write-WorkerState {
    param([string]$Path, [hashtable]$State)
    Write-CampusAtomicJson $Path $State
}

function Write-CampusHeartbeatFile {
    param([string]$HeartbeatPath, [string]$InstanceId, [int]$HeartbeatIntervalSeconds, [DateTime]$NowUtc)
    $heartbeat = [ordered]@{
        schemaVersion = 1
        instanceId = $InstanceId
        pid = $PID
        heartbeatIntervalSeconds = $HeartbeatIntervalSeconds
        heartbeatUtc = ConvertTo-UtcText $NowUtc
    }
    Write-CampusAtomicJson $HeartbeatPath $heartbeat
}

function Get-CampusFileStamp {
    param([string]$Path)
    try {
        if (-not [IO.File]::Exists($Path)) { return '0' }
        $info = [IO.FileInfo]::new($Path)
        return ('1|' + $info.LastWriteTimeUtc.Ticks + '|' + $info.Length)
    } catch {
        return 'err'
    }
}

function Test-WorkerDetectionOnline {
    param($Detection)
    return ($Detection.State -eq 'Online' -and $Detection.Kind -in @('AlreadyOnline', 'OnlineExternalFailure'))
}

function Get-CampusWlanBackoffMs {
    param(
        [int]$FailureCount,
        [int]$BaseSeconds = 60,
        [int]$MaxSeconds = 240
    )
    $safeBase = [Math]::Max(1, $BaseSeconds)
    $safeMax = [Math]::Max($safeBase, $MaxSeconds)
    $exp = [Math]::Max(0, [Math]::Min(10, $FailureCount - 1))
    return [int][Math]::Min(([double]$safeMax * 1000.0), ([double]$safeBase * 1000.0) * [Math]::Pow(2, $exp))
}

function Invoke-CampusWlanRadioProbe {
    param(
        [AHU.CampusNetwork.ICampusWlanReconnector]$WlanReconnector,
        [string]$ProfileName = ''
    )
    if ($WlanReconnector -is [AHU.CampusNetwork.ICampusWlanRadioController] -and -not [string]::IsNullOrWhiteSpace($ProfileName)) {
        try {
            $probe = $WlanReconnector.ProbeRadioStateForProfile($ProfileName)
            if ($null -ne $probe) {
                $stateText = [string]$probe.RadioState
                return [pscustomobject]@{
                    Supported = $true
                    Succeeded = $true
                    RadioCredible = ($stateText -ne 'Unknown')
                    RadioState = $stateText
                    AirplaneMode = [string]$probe.AirplaneMode
                    Win32Error = [uint32]$probe.Win32Error
                    InterfaceCount = [int]$probe.InterfaceCount
                    AnyInterfaceReady = [bool]$probe.AnyInterfaceReady
                    TargetProfileChecked = [bool]$probe.TargetProfileChecked
                    TargetProfileFound = [bool]$probe.TargetProfileFound
                    DetailCode = if ($probe.DetailCode) { [string]$probe.DetailCode } else { $stateText }
                }
            }
        } catch {
            return [pscustomobject]@{
                Supported = $true
                Succeeded = $false
                RadioCredible = $false
                RadioState = 'Unknown'
                AirplaneMode = 'Unknown'
                Win32Error = [uint32]0
                InterfaceCount = 0
                AnyInterfaceReady = $true
                TargetProfileChecked = $false
                TargetProfileFound = $false
                DetailCode = 'RadioStateUnknown'
            }
        }
    }
    if ($WlanReconnector -is [AHU.CampusNetwork.ICampusWlanDiagnosticsProvider]) {
        try {
            $probe = $WlanReconnector.ProbeRadioState()
            if ($null -ne $probe) {
                $stateText = [string]$probe.RadioState
                $airMode = if ($null -ne $probe.PSObject.Properties['AirplaneMode']) { [string]$probe.AirplaneMode } else { 'Unknown' }
                $profChecked = if ($null -ne $probe.PSObject.Properties['TargetProfileChecked']) { [bool]$probe.TargetProfileChecked } else { $false }
                $profFound = if ($null -ne $probe.PSObject.Properties['TargetProfileFound']) { [bool]$probe.TargetProfileFound } else { $false }
                return [pscustomobject]@{
                    Supported = $true
                    Succeeded = $true
                    RadioCredible = ($stateText -ne 'Unknown')
                    RadioState = $stateText
                    AirplaneMode = $airMode
                    Win32Error = [uint32]$probe.Win32Error
                    InterfaceCount = [int]$probe.InterfaceCount
                    AnyInterfaceReady = [bool]$probe.AnyInterfaceReady
                    TargetProfileChecked = $profChecked
                    TargetProfileFound = $profFound
                    DetailCode = if ($probe.DetailCode) { [string]$probe.DetailCode } else { $stateText }
                }
            }
        } catch {
            return [pscustomobject]@{
                Supported = $true
                Succeeded = $false
                RadioCredible = $false
                RadioState = 'Unknown'
                AirplaneMode = 'Unknown'
                Win32Error = [uint32]0
                InterfaceCount = 0
                AnyInterfaceReady = $true
                TargetProfileChecked = $false
                TargetProfileFound = $false
                DetailCode = 'RadioStateUnknown'
            }
        }
    }
    return [pscustomobject]@{
        Supported = $false
        Succeeded = $false
        RadioCredible = $false
        RadioState = 'Unknown'
        AirplaneMode = 'Unknown'
        Win32Error = [uint32]0
        InterfaceCount = 0
        AnyInterfaceReady = $true
        TargetProfileChecked = $false
        TargetProfileFound = $false
        DetailCode = 'LegacyReconnector'
    }
}

function Invoke-CampusWlanRadioEnable {
    param(
        [AHU.CampusNetwork.ICampusWlanReconnector]$WlanReconnector,
        [string]$ProfileName
    )
    if ($WlanReconnector -is [AHU.CampusNetwork.ICampusWlanRadioController]) {
        try {
            $res = $WlanReconnector.TryEnableSoftwareRadio($ProfileName)
            if ($null -ne $res) {
                return [pscustomobject]@{
                    Supported = $true
                    Accepted = [bool]$res.Accepted
                    AlreadyOn = [bool]$res.AlreadyOn
                    RadioState = [string]$res.RadioState
                    AirplaneMode = [string]$res.AirplaneMode
                    Win32Error = [uint32]$res.Win32Error
                    OutcomeCode = if ($res.OutcomeCode) { [string]$res.OutcomeCode } elseif ($res.Accepted) { 'RadioEnableRequested' } else { 'RadioEnableFailed' }
                }
            }
        } catch {
            return [pscustomobject]@{
                Supported = $true
                Accepted = $false
                AlreadyOn = $false
                RadioState = 'Unknown'
                AirplaneMode = 'Unknown'
                Win32Error = [uint32]0
                OutcomeCode = 'RadioEnableFailed'
            }
        }
    }
    return [pscustomobject]@{
        Supported = $false
        Accepted = $false
        AlreadyOn = $false
        RadioState = 'Unknown'
        AirplaneMode = 'Unknown'
        Win32Error = [uint32]0
        OutcomeCode = 'Unsupported'
    }
}

function Invoke-CampusNetworkUsageInspect {
    param(
        [scriptblock]$NetworkUsageInspector = $null,
        [scriptblock]$WlanEligible = $null
    )
    if ($null -ne $NetworkUsageInspector) {
        $snap = & $NetworkUsageInspector
        if ($null -ne $snap) {
            return [pscustomobject]@{
                HasActiveBroadband = [bool]$snap.HasActiveBroadband
                HasOtherActiveNetwork = [bool]$snap.HasOtherActiveNetwork
                StatusUnknown = [bool]$snap.StatusUnknown
                Kind = [string]$snap.Kind
                DetailCode = if ($snap.DetailCode) { [string]$snap.DetailCode } else { 'OtherNetworkActive' }
                RasError = if ($null -ne $snap.PSObject.Properties['RasError']) { [uint32]$snap.RasError } else { [uint32]0 }
            }
        }
    }
    if ($null -ne $WlanEligible) {
        $eligible = [bool](& $WlanEligible)
        return [pscustomobject]@{
            HasActiveBroadband = $false
            HasOtherActiveNetwork = (-not $eligible)
            StatusUnknown = $false
            Kind = if ($eligible) { 'None' } else { 'ActiveWireless' }
            DetailCode = if ($eligible) { 'None' } else { 'OtherNetworkActive' }
            RasError = [uint32]0
        }
    }
    $live = [AHU.CampusNetwork.CampusWlanPolicy]::InspectActiveNetworks()
    return [pscustomobject]@{
        HasActiveBroadband = [bool]$live.HasActiveBroadband
        HasOtherActiveNetwork = [bool]$live.HasOtherActiveNetwork
        StatusUnknown = [bool]$live.StatusUnknown
        Kind = [string]$live.Kind
        DetailCode = if ($live.DetailCode) { [string]$live.DetailCode } else { 'None' }
        RasError = [uint32]$live.RasError
    }
}

function Invoke-CampusWlanConnectAttempt {
    param(
        [AHU.CampusNetwork.ICampusWlanReconnector]$WlanReconnector,
        [string]$ProfileName,
        [string]$RootPath = ''
    )
    if ($WlanReconnector -is [AHU.CampusNetwork.NativeCampusWlanReconnector] -and
        [string]::Equals(([string]$ProfileName).Trim(), 'ahu.dot1x', [StringComparison]::OrdinalIgnoreCase) -and
        -not [string]::IsNullOrWhiteSpace($RootPath)) {
        try {
            $dot1xCredFile = Join-Path $RootPath 'dot1x-credential.xml'
            $credScript = Join-Path $RootPath 'Set-CampusCredential.ps1'
            if (-not [IO.File]::Exists($credScript)) { $credScript = Join-Path $moduleRoot 'Set-CampusCredential.ps1' }
            if ([IO.File]::Exists($dot1xCredFile) -and [IO.File]::Exists($credScript)) {
                $existingProfiles = @($WlanReconnector.GetSavedProfiles())
                $hasDot1xProfile = $false
                foreach ($ep in $existingProfiles) {
                    if ([string]::Equals([string]$ep, 'ahu.dot1x', [StringComparison]::OrdinalIgnoreCase)) { $hasDot1xProfile = $true; break }
                }
                if (-not $hasDot1xProfile) {
                    $listOut = @(& $credScript -Operation List -CredentialPath $dot1xCredFile)
                    if ($listOut.Count -ge 2 -and -not [string]::IsNullOrWhiteSpace([string]$listOut[1])) {
                        $defDot1x = & $credScript -Operation Read -SelectedUser ([string]$listOut[1]) -CredentialPath $dot1xCredFile
                        if ($null -ne $defDot1x) {
                            $nc = $defDot1x.GetNetworkCredential()
                            $null = $WlanReconnector.SyncDot1xCredentials('ahu.dot1x', $nc.UserName, $nc.Password)
                        }
                    }
                }
            }
        } catch { }
    }
    if ($WlanReconnector -is [AHU.CampusNetwork.ICampusWlanDiagnosticsProvider]) {
        try {
            $attempt = $WlanReconnector.TryConnectDetailed($ProfileName)
            if ($null -ne $attempt) {
                return [pscustomobject]@{
                    Accepted = [bool]$attempt.Accepted
                    UsedTemporaryProfile = [bool]$attempt.UsedTemporaryProfile
                    RadioState = [string]$attempt.RadioState
                    Win32Error = [uint32]$attempt.Win32Error
                    OutcomeCode = if ($attempt.OutcomeCode) { [string]$attempt.OutcomeCode } elseif ($attempt.Accepted) { 'RequestAccepted' } else { 'ConnectFailed' }
                }
            }
        } catch {
            return [pscustomobject]@{
                Accepted = $false
                UsedTemporaryProfile = $false
                RadioState = 'Unknown'
                Win32Error = [uint32]0
                OutcomeCode = 'ConnectFailed'
            }
        }
    }
    try {
        $ok = [bool]$WlanReconnector.Connect($ProfileName)
        return [pscustomobject]@{
            Accepted = $ok
            UsedTemporaryProfile = $false
            RadioState = 'Unknown'
            Win32Error = [uint32]0
            OutcomeCode = if ($ok) { 'RequestAccepted' } else { 'ConnectFailed' }
        }
    } catch {
        return [pscustomobject]@{
            Accepted = $false
            UsedTemporaryProfile = $false
            RadioState = 'Unknown'
            Win32Error = [uint32]0
            OutcomeCode = 'ConnectFailed'
        }
    }
}

function Invoke-CampusStartupLogin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$CredentialPath,
        [Parameter(Mandatory)][string]$RecordPath,
        [AHU.CampusNetwork.ICampusRouteProvider]$RouteProvider,
        [AHU.CampusNetwork.ICampusHttpClient]$HttpClient,
        [ValidateRange(0, 120)][int]$LockWaitSeconds = 5,
        [scriptblock]$Sleep = $null,
        [scriptblock]$Now = $null,
        [scriptblock]$ElapsedMilliseconds = $null
    )

    if ($null -eq $Now) { $Now = { [DateTime]::UtcNow } }
    if ($null -eq $Sleep) { $Sleep = { param($Milliseconds) Start-Sleep -Milliseconds $Milliseconds } }
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $elapsed = {
        if ($null -eq $ElapsedMilliseconds) { return $stopwatch.ElapsedMilliseconds }
        return [long](& $ElapsedMilliseconds)
    }
    $configRead = Get-CampusConfig $ConfigPath
    $journal = New-CampusActivity $ConfigPath $configRead.Logging.maxFileSizeMb
    Write-CampusActivity $journal Service Started Startup
    if (-not $configRead.Reliable) {
        Write-CampusActivity $journal Login ConfigUnreliable Startup
        $stopwatch.Stop()
        return [pscustomobject]@{
            Outcome = if ($configRead.State -eq 'Unreadable') { 'ConfigUnreadable' } else { 'ConfigUnreliable' }
            Submissions = 0; WaitedSeconds = 0; DetectionKind = ''; Reason = 'StartupConfigUnreliable'
        }
    }
    $budgetMs = [long]($configRead.Worker.networkReadyTimeoutSeconds * 1000)
    $requestMs = [int]($configRead.Worker.requestTimeoutSeconds * 1000)
    $lastDetection = $null
    while ($true) {
        # A concurrent worker may have submitted while we were waiting for a route.
        # Capture the attempt before this probe, never after it.
        $snapshot = Get-CampusAuthenticationSnapshot -RecordPath $RecordPath
        $remaining = $budgetMs - (& $elapsed)
        if ($remaining -le 0) { break }
        $probeTimeout = [Math]::Max(1, [Math]::Min($requestMs, [int]($remaining / 2)))
        $lastDetection = Get-CampusNetworkDetection -RouteProvider $RouteProvider -HttpClient $HttpClient `
            -StatusTimeoutMs $probeTimeout -InternetTimeoutMs $probeTimeout -SkipInternetWhenOnline
        Write-CampusActivity $journal Detection $lastDetection.Kind Startup -Changed
        if ($lastDetection.Kind -eq 'CandidateForRecheck' -or (Test-WorkerDetectionOnline $lastDetection)) { break }
        if ($lastDetection.Kind -ne 'NoUsableRoute' -and
            -not ($lastDetection.Kind -eq 'Unknown' -and $lastDetection.Reason -eq 'StatusProbeFailed')) { break }
        $remaining = $budgetMs - (& $elapsed)
        if ($remaining -le 0) { break }
        & $Sleep ([Math]::Min(3000, $remaining))
    }

    if ($null -ne $lastDetection -and $lastDetection.Kind -eq 'CandidateForRecheck') {
        $auth = Invoke-CampusAuthentication -ConfigPath $ConfigPath -CredentialPath $CredentialPath -RecordPath $RecordPath `
            -RouteProvider $RouteProvider -HttpClient $HttpClient -LockWaitSeconds $LockWaitSeconds -Clock $Now `
            -EntryPoint Startup -RequireCandidate -StatusTimeoutMs $requestMs -InternetTimeoutMs $requestMs `
            -RemainingBudgetMs { param($Budget = $budgetMs) return [long]($Budget - (& $elapsed)) }
        Write-CampusLoginActivity $journal $auth Startup
        $stopwatch.Stop()
        return [pscustomobject]@{
            Outcome = $auth.Outcome; Submissions = $auth.Submissions; WaitedSeconds = ((& $elapsed) / 1000.0)
            DetectionKind = $auth.DetectionKind; Reason = $auth.Reason
        }
    }

    if ($null -ne $lastDetection -and ((Test-WorkerDetectionOnline $lastDetection) -or $lastDetection.Kind -eq 'InternetAvailable')) {
        $internetOnly = $lastDetection.Kind -eq 'InternetAvailable'
        if ($snapshot.AttemptId -and $snapshot.NeedsRecovery) {
            $confirmation = Confirm-CampusAuthenticationOnline -RecordPath $RecordPath -ExpectedAttemptId $snapshot.AttemptId -Clock $Now -InternetOnly:$internetOnly
            if ($confirmation.Updated) { Write-CampusActivity $journal Login $confirmation.Outcome Startup }
        }
        $stopwatch.Stop()
        return [pscustomobject]@{
            Outcome = if ($internetOnly) { 'InternetAvailable' } else { 'ConfirmedOnline' }
            Submissions = 0; WaitedSeconds = ((& $elapsed) / 1000.0)
            DetectionKind = $lastDetection.Kind; Reason = $lastDetection.Reason
        }
    }

    $stopwatch.Stop()
    $exhausted = (& $elapsed) -ge $budgetMs
    if ($exhausted) { Write-CampusActivity $journal Login NetworkReadyTimeout Startup }
    return [pscustomobject]@{
        Outcome = if ($exhausted) { 'NetworkReadyTimeout' } else { 'DetectionSkipped' }
        Submissions = 0; WaitedSeconds = ((& $elapsed) / 1000.0)
        DetectionKind = if ($null -ne $lastDetection) { $lastDetection.Kind } else { '' }
        Reason = if ($exhausted) { 'NetworkReadyBudgetExhausted' } elseif ($null -ne $lastDetection) { $lastDetection.Reason } else { 'NoDetection' }
    }
}

function Start-CampusWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$CredentialPath,
        [Parameter(Mandatory)][string]$RecordPath,
        [Parameter(Mandatory)][string]$StatePath,
        [string]$CommandPath = '',
        [string]$LogPath = '',
        [AHU.CampusNetwork.CampusWindowsEventSource]$EventSource = $null,
        [AHU.CampusNetwork.ICampusRouteProvider]$RouteProvider,
        [AHU.CampusNetwork.ICampusHttpClient]$HttpClient,
        [AHU.CampusNetwork.ICampusWlanReconnector]$WlanReconnector = $null,
        [scriptblock]$WlanEligible = $null,
        [scriptblock]$NetworkUsageInspector = $null,
        [ValidateRange(1000, 60000)][int]$RadioEnableWaitTimeoutMs = 15000,
        [ValidateRange(200, 10000)][int]$RadioEnablePollIntervalMs = 2000,
        [string]$MutexName = 'Local\CampusAutoLogin-Worker',
        [ValidateRange(100, 60000)][int]$HeartbeatIntervalMs = 15000,
        [ValidateRange(100, 30000)][int]$CommandFallbackPollMs = 2000,
        [ValidateRange(50, 10000)][int]$IdlePollStepMs = 100,
        [ValidateRange(0, 100000)][int]$MaxIterations = 0,
        [scriptblock]$WaitForSignal = $null,
        [scriptblock]$StopRequested = $null,
        [scriptblock]$Now = $null,
        [scriptblock]$ElapsedMilliseconds = $null,
        [scriptblock]$Jitter = $null,
        [string]$InstanceId = [Guid]::NewGuid().ToString('N')
    )

    $heartbeatOverridden = $PSBoundParameters.ContainsKey('HeartbeatIntervalMs')
    $radioTimeoutOverridden = $PSBoundParameters.ContainsKey('RadioEnableWaitTimeoutMs')
    $radioPollOverridden = $PSBoundParameters.ContainsKey('RadioEnablePollIntervalMs')
    $customWait = $PSBoundParameters.ContainsKey('WaitForSignal') -and ($null -ne $WaitForSignal)

    if ($null -eq $Now) { $Now = { [DateTime]::UtcNow } }
    if ($null -eq $WlanReconnector) { $WlanReconnector = [AHU.CampusNetwork.NativeCampusWlanReconnector]::new((Split-Path -Parent $ConfigPath)) }
    $monotonic = [Diagnostics.Stopwatch]::StartNew()
    $elapsed = {
        if ($null -eq $ElapsedMilliseconds) { return $monotonic.ElapsedMilliseconds }
        return [long](& $ElapsedMilliseconds)
    }
    if (-not $CommandPath) { $CommandPath = Join-Path (Split-Path -Parent $StatePath) 'command.json' }
    if (-not $LogPath) { $LogPath = Join-Path (Split-Path -Parent $StatePath) 'campus.log' }
    if ($null -ne $EventSource) { $EventSource.AttachSignals($CommandPath, $ConfigPath) }
    if ($null -eq $Jitter) {
        $random = [Random]::new()
        $Jitter = { 0.9 + ($random.NextDouble() * 0.2) }
    }
    if ($null -eq $StopRequested) { $StopRequested = { $false } }
    if ($null -eq $WaitForSignal) {
        $WaitForSignal = {
            param($Milliseconds)
            if ($null -ne $EventSource) { return $EventSource.WaitOne($Milliseconds) }
            Start-Sleep -Milliseconds $Milliseconds
            return $null
        }
    }

    $initialConfig = Get-CampusConfig $ConfigPath
    $effectiveHeartbeatMs = if ($heartbeatOverridden) { $HeartbeatIntervalMs } else { [int]($initialConfig.Worker.heartbeatIntervalSeconds * 1000) }

    $mutex = [Threading.Mutex]::new($false, $MutexName)
    $owned = $false
    $heartbeatStop = $null
    $heartbeatWake = $null
    $heartbeatPowerShell = $null
    $heartbeatHandle = $null
    $heartbeatRunspace = $null
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { return [pscustomobject]@{ Outcome = 'AlreadyRunning'; InstanceId = $InstanceId } }

        # A separate runspace keeps liveness fresh even while a bounded probe is in flight,
        # and adapts immediately when heartbeatIntervalSeconds is hot-reloaded.
        $heartbeatPath = $StatePath + '.heartbeat.json'
        $heartbeatStop = [Threading.ManualResetEvent]::new($false)
        $heartbeatWake = [Threading.AutoResetEvent]::new($false)
        $heartbeatControl = [Collections.Concurrent.ConcurrentDictionary[string, int]]::new()
        $heartbeatControl['IntervalMs'] = $effectiveHeartbeatMs
        $heartbeatRunspace = [RunspaceFactory]::CreateRunspace()
        $heartbeatRunspace.Open()
        $heartbeatPowerShell = [PowerShell]::Create()
        $null = $heartbeatPowerShell.AddScript({
            param($HeartbeatPath, $StorageModule, $RuntimeScript, $WorkerInstanceId, $StopEvent, $WakeEvent, $Control)
            if ([IO.File]::Exists($RuntimeScript)) { . $RuntimeScript }
            Import-Module $StorageModule -Force
            $handles = [Threading.WaitHandle[]]@($StopEvent, $WakeEvent)
            while ($true) {
                $curMs = 15000
                $null = $Control.TryGetValue('IntervalMs', [ref]$curMs)
                if ($curMs -lt 100) { $curMs = 100 }
                $heartbeat = [ordered]@{
                    schemaVersion = 1
                    instanceId = $WorkerInstanceId
                    pid = $PID
                    heartbeatIntervalSeconds = [int][Math]::Max(1, [Math]::Round($curMs / 1000.0))
                    heartbeatUtc = [DateTime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
                }
                try { Write-CampusAtomicJson $HeartbeatPath $heartbeat } catch { }
                $waitIdx = [Threading.WaitHandle]::WaitAny($handles, $curMs)
                if ($waitIdx -eq 0) { break }
            }
        }).AddArgument($heartbeatPath).AddArgument((Join-Path $moduleRoot 'CampusStorage.psm1')).AddArgument((Join-Path $moduleRoot 'Runtime.ps1')).AddArgument($InstanceId).AddArgument($heartbeatStop).AddArgument($heartbeatWake).AddArgument($heartbeatControl)
        $heartbeatHandle = $heartbeatPowerShell.BeginInvoke()

        $started = & $Now
        $processStarted = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime()
        $lastHeartbeat = [DateTime]::MinValue
        $lastHeartbeatElapsed = 0
        $lastCheckElapsed = [long]::MinValue
        $lastInternetElapsed = [long]::MinValue
        $lastRadioElapsed = [long]-1
        $lastWifiConnectElapsed = [long]-1
        $lastWiredBroadbandElapsed = [long]-1
        $lastCampusElapsed = [long]-1
        $nextRadioDueMs = [long]0
        $nextWifiConnectDueMs = [long]0
        $nextWiredBroadbandDueMs = [long]0
        $nextCampusAuthDueMs = [long]0
        $nextInternetDueMs = [long]::MaxValue
        $internetScheduleActive = $false
        $activeAuthCooldownElapsed = [long]0
        $nextCheckElapsed = [long]0
        $connectingBoostUntilElapsed = [long]0
        $lastRouteKey = ''
        $lastDetectionKind = ''
        $stableInternetAvailableCount = 0
        $lastNetworkUsage = $null
        $lastRadioProbe = $null
        $checkRequested = $false
        $campusEventStartedMs = [long]-1
        $campusEventDueMs = [long]0
        $radioEventStartedMs = [long]-1
        $radioEventDueMs = [long]0
        $lastState = 'Unknown'
        $lastValidConfig = $null
        $effectiveConfig = New-DefaultCampusConfig
        $configReliable = $false
        $configState = 'Missing'
        $usingLastValid = $false
        $lastConfigVersion = ''
        $lastConfigStamp = ''
        $lastCommandStamp = ''
        $lastCommandFallbackMs = [long]0
        $forceCommandRead = $true
        $stateWriterBox = @{ LastJson = '' }
        $nextCheck = $started
        $wlanLastAttemptElapsed = [long]::MinValue
        $wlanFailures = 0
        $wlanCooldownUntilElapsed = [long]0
        $lastWlanTargetProfile = ''
        $nextTargetRefresh = [long]0
        $targetVersion = ''
        $lastAutoEnableOption = $false
        $lastAutoEnableDelaySeconds = 0
        $lastKnownRadioState = 'Unknown'
        $lastKnownAirplaneMode = 'Unknown'
        $radioEnablePending = $false
        $radioEnableRequestedElapsed = [long]::MinValue
        $radioEnableDeadlineElapsed = [long]0
        $radioEnableDelayActive = $false
        $radioEnableDelayStartElapsed = [long]-1
        $radioEnableDelayUntilElapsed = [long]0
        $radioEnableDelayCompleted = $false
        $radioEnableFailures = 0
        $radioEnableCooldownUntilElapsed = [long]0
        $lastAutoEnabledConfirmed = $false
        $manualWlanRateLimitUntilElapsed = [long]0
        $automaticPaused = $false
        $totalSubmissions = 0
        $stopped = $false
        $state = [ordered]@{
            schemaVersion = 1
            instanceId = $InstanceId
            pid = $PID
            startedUtc = ''
            heartbeatUtc = ''
            heartbeatIntervalSeconds = [int][Math]::Max(1, [Math]::Round($effectiveHeartbeatMs / 1000.0))
            intervalPreset = 'balanced'
            lastCheckUtc = ''
            nextCheckUtc = ''
            nextAllowedUtc = ''
            lastCheckElapsedMs = -1
            nextCheckElapsedMs = 0
            lastWakeUtc = ''
            automaticPaused = $false
            wlanFailures = 0
            wlanLastAttemptUtc = ''
            lastWlanOutcome = ''
            wlanStatus = 'Idle'
            wlanReason = 'None'
            wlanRadioState = 'Unknown'
            wlanNextAttemptUtc = ''
            wlanAutoEnablePhase = 'Idle'
            wlanAutoEnableDelaySeconds = 0
            wlanRadioEnableFailures = 0
            wlanRadioEnableLastAttemptUtc = ''
            wlanRadioEnableNextAttemptUtc = ''
            wlanAirplaneMode = 'Unknown'
            broadbandState = 'None'
            accessMedium = 'Unknown'
            campusWifiKind = 'None'
            lastWlanRetryResult = $null
            lastCommandId = ''
            lastCommandAction = ''
            lastCommandOutcome = ''
            lastCommandAtUtc = ''
            lastDetectResult = $null
            lastLoginReply = $null
            lastAuthFromClick = $false
            networkStage = 'Starting'
            lastDetectionKind = ''
            lastAuthOutcome = ''
            lastReason = ''
            configState = 'Missing'
            configReliable = $false
            usingLastValidConfig = $false
            paused = $false
            totalSubmissions = 0
            stateWriteFailed = $false
            running = $true
        }

        $writeStateIfChanged = {
            param([switch]$Force)
            $serialized = $state | ConvertTo-Json -Depth 12 -Compress
            if (-not $Force -and $serialized -ceq $stateWriterBox.LastJson) { return $false }
            try {
                Write-WorkerState $StatePath $state
                $stateWriterBox.LastJson = $serialized
                return $true
            } catch {
                $state.stateWriteFailed = $true
                return $false
            }
        }

        $recomputeNextCheckElapsed = {
            $target = [long]$nextCampusAuthDueMs
            $deferNow = ($campusEventDueMs -gt $currentElapsed)
            if ($deferNow -and $target -lt $campusEventDueMs) {
                $target = $campusEventDueMs
            }
            if ($activeAuthCooldownElapsed -gt 0) {
                $authTarget = if ($deferNow -and $activeAuthCooldownElapsed -lt $campusEventDueMs) { $campusEventDueMs } else { $activeAuthCooldownElapsed }
                if ($authTarget -lt $target) { $target = $authTarget }
            }
            if ($campusEventDueMs -gt 0 -and $campusEventDueMs -lt $target) {
                $target = $campusEventDueMs
            }
            if ($radioEnableDelayActive -and $radioEnableDelayUntilElapsed -gt 0 -and $radioEnableDelayUntilElapsed -lt $target) {
                $target = $radioEnableDelayUntilElapsed
            }
            if ($radioEnablePending -and $radioEnableDeadlineElapsed -gt 0) {
                $radioPollTarget = if ($nextRadioDueMs -gt 0 -and $nextRadioDueMs -lt $radioEnableDeadlineElapsed) { $nextRadioDueMs } else { $radioEnableDeadlineElapsed }
                if ($radioPollTarget -lt $target) { $target = $radioPollTarget }
            }
            return $target
        }

        $iterations = 0
        $state.startedUtc = ConvertTo-UtcText $processStarted
        $state.nextCheckElapsedMs = 0
        $stopped = $false
        $forceManualAuthentication = $false
        $forceManualWlanRetry = $false
        $suppressAuthThisCheck = $false
        $readOnlyCheck = $false
        $nextLogCleanup = [long]0
        $journal = New-CampusActivity $LogPath
        $pendingCommand = $null
        $lastSeenCommandId = $null
        $seenCommandIds = @{}
        while (-not $stopped) {
            if (& $StopRequested) { $stopped = $true; break }
            $ranWorkThisPass = $false
            $currentElapsed = & $elapsed
            $currentTime = & $Now
            $cmdStampNow = Get-CampusFileStamp $CommandPath
            $command = $null
            if ($cmdStampNow -ne '0' -and ($forceCommandRead -or $cmdStampNow -cne $lastCommandStamp -or ($currentElapsed - $lastCommandFallbackMs) -ge $CommandFallbackPollMs)) {
                $lastCommandStamp = $cmdStampNow
                $lastCommandFallbackMs = $currentElapsed
                $forceCommandRead = $false
                $command = Read-CampusWorkerCommand $CommandPath
            } elseif ($cmdStampNow -eq '0') {
                $lastCommandStamp = '0'
                $forceCommandRead = $false
            }
            if ($null -ne $command -and [string]$command.commandId -ne $lastSeenCommandId) {
                $lastSeenCommandId = [string]$command.commandId
                $commandOutcome = 'Running'
                if ($command.action -eq 'Invalid') { $commandOutcome = 'IgnoredInvalid' }
                else {
                    $expires = [DateTime]::Parse([string]$command.expiresUtc, [Globalization.CultureInfo]::InvariantCulture,
                        [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                    if ($expires -le $currentTime) { $commandOutcome = 'IgnoredExpired' }
                    elseif ($command.targetInstanceId -ne $InstanceId) { $commandOutcome = 'IgnoredTarget' }
                    elseif ($seenCommandIds.ContainsKey([string]$command.commandId)) { $commandOutcome = 'Duplicate' }
                    else {
                        Write-CampusActivity $journal Command $command.action Manual
                        switch ($command.action) {
                            'Pause' { $automaticPaused = $true; $state.automaticPaused = $true; $state.paused = $true; $commandOutcome = 'Paused' }
                            'Resume' {
                                $resume = Clear-CampusAuthenticationPause -RecordPath $RecordPath -LockWaitSeconds 5
                                if ($resume.Outcome -in @('Resumed', 'NotPaused')) {
                                    $resumeSnapshot = Get-CampusAuthenticationSnapshot -RecordPath $RecordPath
                                    if ($resumeSnapshot.Paused) { $commandOutcome = 'ResumeFailed' }
                                    else { $automaticPaused = $false; $state.automaticPaused = $false; $state.paused = $false; $commandOutcome = 'Resumed' }
                                } else { $commandOutcome = $resume.Outcome }
                            }
                            'Stop' { $commandOutcome = 'Stopped'; $stopped = $true }
                            'Detect' { $readOnlyCheck = $true; $pendingCommand = $command }
                            'Authenticate' { $forceManualAuthentication = $true; $pendingCommand = $command }
                            'ReconnectWifi' { $forceManualWlanRetry = $true; $suppressAuthThisCheck = $true; $pendingCommand = $command }
                        }
                    }
                }
                if ($command.commandId) { $seenCommandIds[[string]$command.commandId] = $true }
                if ($commandOutcome -notin @('Running', 'Stopped')) {
                    Write-CampusActivity $journal CommandResult $commandOutcome Manual
                }
                $state.lastCommandId = [string]$command.commandId
                $state.lastCommandAction = [string]$command.action
                $state.lastCommandOutcome = $commandOutcome
                $state.lastCommandAtUtc = ConvertTo-UtcText $currentTime
                $null = & $writeStateIfChanged -Force
                try { Write-CampusLog -Path $LogPath -Component Worker -Event 'CommandCompleted' -Fields @{ status = $commandOutcome; result = $command.action } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                if ($stopped) { break }
            }
            $read = Get-CampusConfig $ConfigPath
            $lastConfigStamp = Get-CampusFileStamp $ConfigPath
            $configState = $read.State
            if ($read.State -eq 'Valid') {
                $effectiveConfig = $read
                $lastValidConfig = $read
                $configReliable = $true
                $usingLastValid = $false
            } else {
                $configReliable = $false
                if ($null -ne $lastValidConfig) {
                    $effectiveConfig = $lastValidConfig
                    $usingLastValid = $true
                } else {
                    $effectiveConfig = $read
                }
            }
            $state.configState = $configState
            $state.configReliable = $configReliable
            $state.usingLastValidConfig = $usingLastValid
            $state.intervalPreset = [string]$effectiveConfig.Worker.intervalPreset
            $journal.Limit = $effectiveConfig.Logging.maxFileSizeMb

            $radioIntervalMs = [long]$effectiveConfig.Worker.wifiRadioCheckSeconds * 1000L
            $wifiConnectIntervalMs = [long]$effectiveConfig.Worker.wifiConnectCheckSeconds * 1000L
            $wiredBroadbandIntervalMs = [long]$effectiveConfig.Worker.wiredBroadbandCheckSeconds * 1000L
            $internetIntervalMs = [long]$effectiveConfig.Worker.internetCheckSeconds * 1000L
            $debounceWindowMs = [long][Math]::Max(500, [Math]::Round([double]$effectiveConfig.Worker.networkChangeDebounceSeconds * 1000.0))
            $wifiRetryBaseSec = [int]$effectiveConfig.Worker.wifiRetryBaseSeconds
            $wifiRetryMaxSec = [int]$effectiveConfig.Worker.wifiRetryMaxSeconds
            $effectiveRadioTimeoutMs = if ($radioTimeoutOverridden) { $RadioEnableWaitTimeoutMs } else { [int]($effectiveConfig.Worker.wifiEnableTimeoutSeconds * 1000) }
            $effectiveRadioPollMs = if ($radioPollOverridden) { $RadioEnablePollIntervalMs } else { [int]($effectiveConfig.Worker.wifiEnablePollSeconds * 1000) }
            $desiredHeartbeatMs = if ($heartbeatOverridden) { $HeartbeatIntervalMs } else { [int]($effectiveConfig.Worker.heartbeatIntervalSeconds * 1000) }
            $state.heartbeatIntervalSeconds = [int][Math]::Max(1, [Math]::Round($desiredHeartbeatMs / 1000.0))

            if ($desiredHeartbeatMs -ne $effectiveHeartbeatMs) {
                $effectiveHeartbeatMs = $desiredHeartbeatMs
                $heartbeatControl['IntervalMs'] = $effectiveHeartbeatMs
                try { $null = $heartbeatWake.Set() } catch { }
            }

            if ($configReliable -and $lastConfigVersion -ne '' -and $read.Version -cne $lastConfigVersion) {
                $ranWorkThisPass = $true
                # Hot-reload: re-anchor active independent schedules immediately without restarting.
                if ($radioEnablePending -and $radioEnableRequestedElapsed -ge 0) {
                    $radioEnableDeadlineElapsed = $radioEnableRequestedElapsed + $effectiveRadioTimeoutMs
                }
                if ($lastRadioElapsed -ge 0) {
                    if ($radioEnablePending -and $radioEnableDeadlineElapsed -gt 0) {
                        $nextRadioDueMs = [Math]::Min($lastRadioElapsed + [long]$effectiveRadioPollMs, $radioEnableDeadlineElapsed)
                    } else {
                        $nextRadioDueMs = $lastRadioElapsed + $radioIntervalMs
                    }
                }
                if ($lastWifiConnectElapsed -ge 0) {
                    $boostActiveHr = ($lastRouteKey -eq 'NONE' -and $connectingBoostUntilElapsed -gt $currentElapsed)
                    $hrConnectMs = if ($boostActiveHr) { [Math]::Min($wifiConnectIntervalMs, 2000L) } else { $wifiConnectIntervalMs }
                    $nextWifiConnectDueMs = $lastWifiConnectElapsed + $hrConnectMs
                }
                if ($lastWiredBroadbandElapsed -ge 0) {
                    $nextWiredBroadbandDueMs = $lastWiredBroadbandElapsed + $wiredBroadbandIntervalMs
                }
                if ($lastCampusElapsed -ge 0) {
                    $nextCampusAuthDueMs = $lastCampusElapsed + ([long]$effectiveConfig.Worker.checkIntervalSeconds * 1000L)
                }
                if ($internetScheduleActive -and $lastInternetElapsed -ge 0) {
                    $nextInternetDueMs = $lastInternetElapsed + $internetIntervalMs
                }
                if ($campusEventStartedMs -ge 0 -and $campusEventDueMs -gt 0) {
                    $campusEventDueMs = $campusEventStartedMs + $debounceWindowMs
                }
                if ($radioEventStartedMs -ge 0 -and $radioEventDueMs -gt 0) {
                    $radioEventDueMs = $radioEventStartedMs + $debounceWindowMs
                }
                $hrAutoEnable = if ($null -ne $effectiveConfig.Worker.PSObject.Properties['autoEnableWifiWhenNoBroadband']) { [bool]$effectiveConfig.Worker.autoEnableWifiWhenNoBroadband } else { $false }
                $hrAutoEnableDelay = if ($null -ne $effectiveConfig.Worker.PSObject.Properties['autoEnableWifiDelaySeconds']) { [int]$effectiveConfig.Worker.autoEnableWifiDelaySeconds } else { 0 }
                if ($hrAutoEnableDelay -ne $lastAutoEnableDelaySeconds) {
                    $lastAutoEnableDelaySeconds = $hrAutoEnableDelay
                    $state.wlanAutoEnableDelaySeconds = $hrAutoEnableDelay
                    if ($radioEnableDelayActive) {
                        if ($hrAutoEnableDelay -le 0) {
                            $radioEnableDelayUntilElapsed = $currentElapsed
                        } else {
                            $radioEnableDelayUntilElapsed = $radioEnableDelayStartElapsed + ([long]$hrAutoEnableDelay * 1000L)
                        }
                    }
                }
                if (($hrAutoEnable -ne $lastAutoEnableOption -and -not $hrAutoEnable) -or -not $effectiveConfig.Worker.reconnectWifi) {
                    if ($radioEnableDelayActive) {
                        $radioEnableDelayUntilElapsed = $currentElapsed
                    }
                    if ($radioEnablePending) {
                        $nextRadioDueMs = $currentElapsed
                    }
                }
                $nextCheckElapsed = & $recomputeNextCheckElapsed
                $state.nextCheckElapsedMs = $nextCheckElapsed
                $state.nextCheckUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds([Math]::Max(0, $nextCheckElapsed - $currentElapsed)))
                $null = & $writeStateIfChanged
            }
            if ($configReliable) { $lastConfigVersion = $read.Version }
            $scheduledCampusDueMs = $nextCampusAuthDueMs
            $scheduledAuthCooldownMs = $activeAuthCooldownElapsed

            if ($configReliable -and $currentElapsed -ge $nextLogCleanup) {
                $nextLogCleanup = $currentElapsed + 3600000
                $cutoff = $currentTime.AddDays(-$effectiveConfig.Logging.retentionDays)
                Get-ChildItem -LiteralPath (Split-Path -Parent $LogPath) -Filter 'campus*.log*' -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match '^campus(-(worker|startup|activity|auth|tray|install))?\.log(\.([0-9]{8}|1))?$' -and $_.LastWriteTimeUtc -lt $cutoff } |
                    Remove-Item -Force -Confirm:$false -ErrorAction SilentlyContinue
            }
            Write-CampusActivity $journal Service Started -Changed
            $mode = if (-not $configReliable) { 'ConfigUnreliable' } elseif ($effectiveConfig.Worker.enabled) { 'Enabled' } else { 'Disabled' }
            Write-CampusActivity $journal Policy $mode -Changed

            $hasCommand = ($null -ne $pendingCommand)
            $campusEventReady = (-not $hasCommand -and $campusEventDueMs -gt 0 -and $currentElapsed -ge $campusEventDueMs)
            $radioEventReady = (-not $hasCommand -and $radioEventDueMs -gt 0 -and $currentElapsed -ge $radioEventDueMs)
            $debounceReady = ($campusEventReady -or $radioEventReady)
            $debounceDeferringRemote = ($campusEventDueMs -gt $currentElapsed -and -not $hasCommand -and -not $checkRequested)
            $radioDelayReady = ($radioEnableDelayActive -and $currentElapsed -ge $radioEnableDelayUntilElapsed)
            $radioPollReady = ($radioEnablePending -and ($currentElapsed -ge $nextRadioDueMs -or ($radioEnableDeadlineElapsed -gt 0 -and $currentElapsed -ge $radioEnableDeadlineElapsed)))
            $radioCooldownReady = ($lastRouteKey -eq 'NONE' -and $effectiveConfig.Worker.reconnectWifi -and $effectiveConfig.Worker.autoEnableWifiWhenNoBroadband -and $radioEnableCooldownUntilElapsed -gt 0 -and $currentElapsed -ge $radioEnableCooldownUntilElapsed)
            $wlanCooldownReady = ($lastRouteKey -eq 'NONE' -and $effectiveConfig.Worker.reconnectWifi -and $wlanCooldownUntilElapsed -gt 0 -and $currentElapsed -ge $wlanCooldownUntilElapsed)
            $radioDue = ($currentElapsed -ge $nextRadioDueMs) -or $radioDelayReady -or $radioPollReady -or $radioCooldownReady -or $radioEventReady -or $campusEventReady
            $wifiConnectDue = ($currentElapsed -ge $nextWifiConnectDueMs) -or $wlanCooldownReady -or $campusEventReady
            $wiredDue = ($currentElapsed -ge $nextWiredBroadbandDueMs) -or $campusEventReady
            $campusDue = ($currentElapsed -ge $nextCampusAuthDueMs) -or $campusEventReady -or ($activeAuthCooldownElapsed -gt 0 -and $currentElapsed -ge $activeAuthCooldownElapsed)
            $internetDue = ($internetScheduleActive -and $lastRouteKey -ne '' -and $lastRouteKey -ne 'NONE' -and
                $lastDetectionKind -in @('AlreadyOnline', 'OnlineExternalFailure', 'InternetAvailable') -and
                $currentElapsed -ge $nextInternetDueMs)

            if ($hasCommand -or $checkRequested -or $debounceReady -or $radioDue -or $wifiConnectDue -or $wiredDue -or $campusDue -or $internetDue) {
                $ranWorkThisPass = $true
                $wasEventCampus = $campusEventReady
                $wasEventRadio = ($radioEventReady -or $campusEventReady)
                if ($campusEventReady) {
                    $campusEventStartedMs = [long]-1
                    $campusEventDueMs = [long]0
                }
                if ($radioEventReady) {
                    $radioEventStartedMs = [long]-1
                    $radioEventDueMs = [long]0
                }

                # Local-only route snapshot (zero remote HTTP traffic).
                # A read-only Detect command observes route changes for its own fresh measurement
                # without consuming or overwriting the automatic scheduler's route baseline.
                $localRoute = Get-CampusLocalRoute -RouteProvider $RouteProvider
                $currentRouteKey = if ($localRoute.HasRoute) { $localRoute.RouteKey } else { 'NONE' }
                $routeChanged = ($lastRouteKey -ne '' -and $currentRouteKey -cne $lastRouteKey)
                if ($routeChanged -and -not $readOnlyCheck) {
                    # Network switch clears stale caches immediately.
                    $lastState = 'Unknown'
                    $lastDetectionKind = ''
                    $stableInternetAvailableCount = 0
                    $lastInternetElapsed = [long]::MinValue
                    $nextInternetDueMs = [long]::MaxValue
                    $internetScheduleActive = $false
                    $lastNetworkUsage = $null
                    if (-not $debounceDeferringRemote) {
                        $nextWiredBroadbandDueMs = $currentElapsed
                        if ($localRoute.HasRoute) {
                            $connectingBoostUntilElapsed = [long]0
                            $campusDue = $true
                        } else {
                            $radioDue = $true
                            $wifiConnectDue = $true
                            $wiredDue = $true
                        }
                    }
                }
                if (-not $readOnlyCheck) {
                    $lastRouteKey = $currentRouteKey
                }

                if ($wasEventCampus) {
                    $wiredDue = $true
                    $wifiConnectDue = $true
                    $radioDue = $true
                }
                $needCampusCheck = $hasCommand -or $checkRequested -or ($lastCheckElapsed -eq [long]::MinValue) -or
                    ((-not $debounceDeferringRemote) -and ($campusDue -or $routeChanged))
                $forceFreshInternetAfterDrop = $false

                # Independent external-internet probe when due before campus check (zero school portal requests).
                if ($localRoute.HasRoute -and -not $needCampusCheck -and $internetDue -and -not $debounceDeferringRemote) {
                    $timeoutMsExt = [int]($effectiveConfig.Worker.requestTimeoutSeconds * 1000)
                    $extCheck = Test-CampusExternalConnectivity -RouteProvider $RouteProvider -HttpClient $HttpClient `
                        -ExpectedRouteKey $localRoute.RouteKey -InternetTimeoutMs $timeoutMsExt
                    if ($extCheck.Kind -in @('NoUsableRoute', 'RouteChanged', 'SourceBindingFailed')) {
                        $lastState = 'Unknown'
                        $lastDetectionKind = ''
                        $stableInternetAvailableCount = 0
                        $lastInternetElapsed = [long]::MinValue
                        $nextInternetDueMs = [long]::MaxValue
                        $internetScheduleActive = $false
                        $lastNetworkUsage = $null
                        if ($extCheck.Kind -eq 'NoUsableRoute') {
                            $localRoute = Get-CampusLocalRoute -RouteProvider $RouteProvider
                            $lastRouteKey = if ($localRoute.HasRoute) { $localRoute.RouteKey } else { 'NONE' }
                        }
                        $needCampusCheck = $true
                    } else {
                        $lastInternetElapsed = $currentElapsed
                        $nextInternetDueMs = $currentElapsed + $internetIntervalMs
                        $internetScheduleActive = $true
                        if ($lastDetectionKind -eq 'AlreadyOnline' -and -not $extCheck.ExternalConnectivity) {
                            $lastDetectionKind = 'OnlineExternalFailure'
                            $state.networkStage = 'OnlineExternalFailure'
                            $state.lastDetectionKind = 'OnlineExternalFailure'
                            $state.lastCheckUtc = ConvertTo-UtcText $currentTime
                            Write-CampusActivity $journal Detection OnlineExternalFailure Auto -Changed
                            $null = & $writeStateIfChanged
                        } elseif ($lastDetectionKind -eq 'OnlineExternalFailure' -and $extCheck.ExternalConnectivity) {
                            $lastDetectionKind = 'AlreadyOnline'
                            $state.networkStage = 'Online'
                            $state.lastDetectionKind = 'AlreadyOnline'
                            $state.lastCheckUtc = ConvertTo-UtcText $currentTime
                            Write-CampusActivity $journal Detection AlreadyOnline Auto -Changed
                            $null = & $writeStateIfChanged
                        } elseif ($lastDetectionKind -eq 'InternetAvailable' -and -not $extCheck.ExternalConnectivity) {
                            $stableInternetAvailableCount = 0
                            $forceFreshInternetAfterDrop = $true
                            $needCampusCheck = $true
                        }
                    }
                }

                # Local-only maintenance while a stable route is active (or while an active event debounce defers remote/reconnect work):
                # NEVER poll school portal or external internet during local Wi-Fi/broadband ticks.
                $runLocalOnly = (-not $needCampusCheck) -and ($localRoute.HasRoute -or ($debounceDeferringRemote -and -not $radioDelayReady -and -not $radioPollReady))
                if ($runLocalOnly) {
                    $currentTargetProfile = if ($null -ne $effectiveConfig -and $null -ne $effectiveConfig.Worker) { [string]$effectiveConfig.Worker.targetWifiProfile } else { '' }
                    if ($localRoute.HasRoute) {
                        # Route is already active: cancel any obsolete no-route delay/enable/cooldown deadlines immediately.
                        $radioEnablePending = $false
                        $radioEnableDeadlineElapsed = [long]0
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $wlanCooldownUntilElapsed = [long]0
                        $radioEnableCooldownUntilElapsed = [long]0
                    }
                    if ($radioDue) {
                        $lastRadioElapsed = $currentElapsed
                        $nextRadioDueMs = $currentElapsed + $radioIntervalMs
                        $localRadio = Invoke-CampusWlanRadioProbe -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                        $lastRadioProbe = $localRadio
                        if ($localRadio.Supported -and $localRadio.Succeeded) {
                            if ($localRadio.AirplaneMode -ne 'Unknown' -or $state.wlanAirplaneMode -eq 'Unknown') {
                                $state.wlanAirplaneMode = $localRadio.AirplaneMode
                            }
                            if ($localRoute.HasRoute -and $localRadio.AirplaneMode -ne 'Unknown') {
                                $lastKnownAirplaneMode = $localRadio.AirplaneMode
                            }
                            if ($localRadio.RadioCredible) {
                                Write-CampusActivity $journal Radio $localRadio.RadioState -Changed
                                $state.wlanRadioState = $localRadio.RadioState
                                if ($localRoute.HasRoute) {
                                    $lastKnownRadioState = $localRadio.RadioState
                                }
                            }
                        }
                    }
                    if ($wifiConnectDue) {
                        $lastWifiConnectElapsed = $currentElapsed
                        $boostLocal = (-not $localRoute.HasRoute -and $connectingBoostUntilElapsed -gt $currentElapsed)
                        $nextWifiConnectDueMs = $currentElapsed + $(if ($boostLocal) { [Math]::Min($wifiConnectIntervalMs, 2000L) } else { $wifiConnectIntervalMs })
                    }
                    if ($wiredDue) {
                        $lastWiredBroadbandElapsed = $currentElapsed
                        $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                        if ($localRoute.HasRoute -and $effectiveConfig.Worker.reconnectWifi) {
                            $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
                            $lastNetworkUsage = $networkUsage
                            $state.broadbandState = $networkUsage.Kind
                        }
                    }
                    $nextCheckElapsed = & $recomputeNextCheckElapsed
                    $null = & $writeStateIfChanged
                } else {
                    $checkRequested = $false
                    $readOnlyThisCheck = $readOnlyCheck
                    $readOnlyCheck = $false
                    $timeoutMs = [int]($effectiveConfig.Worker.requestTimeoutSeconds * 1000)
                    $snapshot = Get-CampusAuthenticationSnapshot -RecordPath $RecordPath
                    $prevWlanStatus = [string]$state.wlanStatus
                    $prevWlanReason = [string]$state.wlanReason
                    $prevWlanRadio = [string]$state.wlanRadioState
                    $prevWlanPhase = [string]$state.wlanAutoEnablePhase
                    $wlanActionTakenThisTick = $false
                    $radioEnableAcceptedThisTick = $false
                    $targetChangedThisCheck = $false
                    $radioRecoveredToOnThisCheck = $false
                    $airplaneRecoveredToOffThisCheck = $false
                    $priorDetectionKind = $lastDetectionKind

                    if (-not $localRoute.HasRoute) {
                        # No network route: skip remote school/internet HTTP requests completely.
                        $detection = [pscustomobject]@{
                            Kind = 'NoUsableRoute'
                            State = 'Unknown'
                            ExternalConnectivity = $null
                            ClientIPv4 = ''
                            ClientMac = ''
                            SourceIPv4 = ''
                            InterfaceIndex = 0
                            InterfaceType = 0
                            InterfaceName = ''
                            Reason = $localRoute.Reason
                        }
                    } else {
                        $skipInternet = (-not $readOnlyThisCheck -and -not $forceManualAuthentication -and -not $wasEventCampus -and -not $routeChanged -and -not $forceFreshInternetAfterDrop -and
                            $lastState -eq 'Online' -and $priorDetectionKind -in @('AlreadyOnline', 'OnlineExternalFailure') -and $internetScheduleActive -and $currentElapsed -lt $nextInternetDueMs)
                        $assumeInternet = (-not $readOnlyThisCheck -and -not $forceManualAuthentication -and -not $wasEventCampus -and -not $routeChanged -and -not $forceFreshInternetAfterDrop -and
                            $priorDetectionKind -eq 'InternetAvailable' -and $internetScheduleActive -and $currentElapsed -lt $nextInternetDueMs)
                        $detection = Get-CampusNetworkDetection -RouteProvider $RouteProvider -HttpClient $HttpClient `
                            -StatusTimeoutMs $timeoutMs -InternetTimeoutMs $timeoutMs -SkipInternetWhenOnline:$skipInternet -AssumeInternetAvailable:$assumeInternet -PortalOnly:$forceManualAuthentication
                        if ($detection.Reason -eq 'OnlineExternalProbeSkipped' -and $priorDetectionKind -eq 'OnlineExternalFailure') {
                            $detection = [pscustomobject]@{
                                Kind = 'OnlineExternalFailure'
                                State = $detection.State
                                ExternalConnectivity = $false
                                ClientIPv4 = $detection.ClientIPv4
                                ClientMac = $detection.ClientMac
                                SourceIPv4 = $detection.SourceIPv4
                                InterfaceIndex = $detection.InterfaceIndex
                                InterfaceType = $detection.InterfaceType
                                InterfaceName = $detection.InterfaceName
                                Reason = $detection.Reason
                            }
                        }
                    }

                    $source = if ($null -ne $pendingCommand) { 'Manual' } else { 'Auto' }
                    $link = if ($detection.Kind -eq 'NoUsableRoute') { 'Down' } elseif ($detection.InterfaceType -eq 71) { 'Wireless' } else { 'Ready' }
                    Write-CampusActivity $journal Link $link -Changed
                    # An online-only poll cannot establish recovery of internet connectivity.
                    $skippedAfterFailure = $detection.Reason -eq 'OnlineExternalProbeSkipped' -and $journal.Seen['Detection'] -eq 'OnlineExternalFailure'
                    if (-not $skippedAfterFailure -or $source -eq 'Manual') {
                        Write-CampusActivity $journal Detection $detection.Kind $source -Changed:($source -eq 'Auto')
                    }
                    if (-not $readOnlyThisCheck -and $detection.Kind -ne 'CandidateForRecheck') { $journal.Seen.Remove('Login') }
                    $preserveAutoBaselineOnReadOnly = ($readOnlyThisCheck -and (
                        $routeChanged -or
                        (-not $routeChanged -and $detection.Kind -eq 'Unknown' -and $internetScheduleActive)
                    ))
                    if (-not $preserveAutoBaselineOnReadOnly) {
                        $lastState = $detection.State
                        $lastDetectionKind = $detection.Kind
                        if ($detection.Kind -in @('AlreadyOnline', 'OnlineExternalFailure', 'InternetAvailable')) {
                            if ($null -ne $detection.ExternalConnectivity -and $detection.Reason -notin @('OnlineExternalProbeSkipped', 'OfflineExternalProbeCached')) {
                                $lastInternetElapsed = $currentElapsed
                                $nextInternetDueMs = $currentElapsed + $internetIntervalMs
                                $internetScheduleActive = $true
                            }
                        } else {
                            $internetScheduleActive = $false
                            $lastInternetElapsed = [long]::MinValue
                            $nextInternetDueMs = [long]::MaxValue
                        }
                        if ($detection.Kind -eq 'InternetAvailable' -and -not $routeChanged) {
                            if (-not $readOnlyThisCheck -and -not $forceManualAuthentication) {
                                $stableInternetAvailableCount++
                            }
                        } elseif (-not $readOnlyThisCheck) {
                            $stableInternetAvailableCount = 0
                        }
                    }
                    $state.networkStage = switch ($detection.Kind) {
                    'NoUsableRoute' { 'WaitingForNetwork' }
                    'NetworkMismatch' { 'NetworkMismatch' }
                    'RouteChanged' { 'NetworkMismatch' }
                    'Unknown' { 'Unknown' }
                    'OnlineExternalFailure' { 'OnlineExternalFailure' }
                    'AlreadyOnline' { 'Online' }
                    'InternetAvailable' { 'ExternalAvailable' }
                    'CandidateForRecheck' { 'AuthenticationNeeded' }
                    'PortalOffline' { 'AuthenticationNeeded' }
                    default { 'Unknown' }
                }
                $state.lastDetectionKind = $detection.Kind
                $state.lastCheckUtc = ConvertTo-UtcText $currentTime
                $state.lastCheckElapsedMs = $lastCheckElapsed

                # Update privacy-safe access medium (Wifi / Wired / Other / None) and campus Wi-Fi kind enum
                $activeWifiKind = 'None'
                if ($WlanReconnector -is [AHU.CampusNetwork.NativeCampusWlanReconnector]) {
                    try {
                        $wifiInfo = $WlanReconnector.QueryActiveWifi()
                        if ($null -ne $wifiInfo -and $wifiInfo.Connected) {
                            $activeWifiKind = [string]$wifiInfo.Kind
                        }
                    } catch { }
                }
                $state.campusWifiKind = if ($activeWifiKind -in @('AhuPortal', 'AhuDot1x', 'OtherWifi', 'None')) { $activeWifiKind } else { 'None' }
                if ($detection.Kind -eq 'NoUsableRoute') {
                    $state.accessMedium = 'None'
                } elseif ([int]$detection.InterfaceType -eq 71) {
                    $state.accessMedium = 'Wifi'
                } elseif ([int]$detection.InterfaceType -eq 6) {
                    $state.accessMedium = 'Wired'
                } elseif ([int]$detection.InterfaceType -gt 0) {
                    $state.accessMedium = 'Other'
                } elseif ($activeWifiKind -ne 'None') {
                    $state.accessMedium = 'Wifi'
                } else {
                    $state.accessMedium = 'Unknown'
                }

                $manualWlanThisCheck = $forceManualWlanRetry
                $forceManualWlanRetry = $false
                $suppressAuth = $suppressAuthThisCheck
                $suppressAuthThisCheck = $false
                $manualWlanOutcome = ''
                $manualWlanRadioState = [string]$state.wlanRadioState
                $manualWlanReason = ''
                $manualWlanWin32Error = [uint32]0
                $radioOffStates = @('SoftwareOff', 'HardwareOff', 'NoInterface', 'ServiceUnavailable', 'AccessDenied')

                $currentTargetProfile = if ($null -ne $effectiveConfig -and $null -ne $effectiveConfig.Worker) { [string]$effectiveConfig.Worker.targetWifiProfile } else { '' }
                # Capture the user's existing selection on upgrade, including while online.
                # Never refresh a profile as a side effect of a read-only Detect command.
                if ($configReliable -and -not $readOnlyThisCheck -and
                    $WlanReconnector -is [AHU.CampusNetwork.NativeCampusWlanReconnector] -and
                    ($currentElapsed -ge $nextTargetRefresh -or $targetVersion -ne $read.Version)) {
                    $targetVersion = $read.Version
                    $targetToKeep = if ($effectiveConfig.Worker.reconnectWifi) { $currentTargetProfile } else { '' }
                    $retention = $WlanReconnector.RememberTarget($targetToKeep)
                    $nextTargetRefresh = $currentElapsed + $(if ($retention -eq 'Unavailable') { 30000 } else { 300000 })
                    if ($retention -eq 'Saved') { Write-CampusActivity $journal WifiTarget Saved }
                    elseif ($retention -eq 'Unavailable' -and $targetToKeep) { Write-CampusActivity $journal WifiTarget Unavailable -Changed }
                }
                $currentAutoEnable = if ($null -ne $effectiveConfig -and $null -ne $effectiveConfig.Worker -and $null -ne $effectiveConfig.Worker.PSObject.Properties['autoEnableWifiWhenNoBroadband']) { [bool]$effectiveConfig.Worker.autoEnableWifiWhenNoBroadband } else { $false }
                $currentAutoEnableDelaySeconds = if ($null -ne $effectiveConfig -and $null -ne $effectiveConfig.Worker -and $null -ne $effectiveConfig.Worker.PSObject.Properties['autoEnableWifiDelaySeconds']) { [int]$effectiveConfig.Worker.autoEnableWifiDelaySeconds } else { 0 }
                $state.wlanAutoEnableDelaySeconds = $currentAutoEnableDelaySeconds
                if ($configReliable -and -not $readOnlyThisCheck -and $currentTargetProfile -cne $lastWlanTargetProfile) {
                    $hadPreviousProfile = -not [string]::IsNullOrEmpty($lastWlanTargetProfile)
                    $lastWlanTargetProfile = $currentTargetProfile
                    $wlanFailures = 0
                    $wlanCooldownUntilElapsed = 0
                    $radioEnablePending = $false
                    $radioEnableDelayActive = $false
                    $radioEnableDelayStartElapsed = [long]-1
                    $radioEnableDelayUntilElapsed = [long]0
                    $radioEnableDelayCompleted = $false
                    $radioEnableFailures = 0
                    $radioEnableCooldownUntilElapsed = [long]0
                    $lastAutoEnabledConfirmed = $false
                    $state.wlanFailures = 0
                    $state.wlanNextAttemptUtc = ''
                    $state.wlanRadioEnableFailures = 0
                    $state.wlanRadioEnableNextAttemptUtc = ''
                    $state.wlanAutoEnablePhase = 'Idle'
                    if ($hadPreviousProfile) {
                        $targetChangedThisCheck = $true
                        Write-CampusActivity $journal WifiPolicy TargetChanged
                        $state.wlanStatus = 'Idle'
                        $state.wlanReason = 'TargetProfileChanged'
                        $state.lastWlanOutcome = ''
                    }
                }
                if ($configReliable -and -not $readOnlyThisCheck -and $currentAutoEnable -ne $lastAutoEnableOption) {
                    $lastAutoEnableOption = $currentAutoEnable
                    $radioEnablePending = $false
                    $radioEnableDelayActive = $false
                    $radioEnableDelayStartElapsed = [long]-1
                    $radioEnableDelayUntilElapsed = [long]0
                    $radioEnableDelayCompleted = $false
                    $radioEnableFailures = 0
                    $radioEnableCooldownUntilElapsed = [long]0
                    $lastAutoEnabledConfirmed = $false
                    $state.wlanRadioEnableFailures = 0
                    $state.wlanRadioEnableNextAttemptUtc = ''
                    if (-not $currentAutoEnable -and ($state.wlanStatus -in @('EnablingRadio', 'RadioOnWaitingConnect', 'RadioEnableFailed') -or ($state.wlanStatus -eq 'RadioOff' -and $state.wlanReason -eq 'SoftwareRadioOffAutoEnableDelay'))) {
                        $state.wlanStatus = 'Idle'
                        $state.wlanReason = 'None'
                        $state.wlanAutoEnablePhase = 'Idle'
                        $state.wlanNextAttemptUtc = ''
                    }
                }
                if ($configReliable -and -not $readOnlyThisCheck -and $currentAutoEnableDelaySeconds -ne $lastAutoEnableDelaySeconds) {
                    $lastAutoEnableDelaySeconds = $currentAutoEnableDelaySeconds
                    if ($radioEnableDelayActive) {
                        if ($currentAutoEnableDelaySeconds -le 0) {
                            $radioEnableDelayActive = $false
                            $radioEnableDelayStartElapsed = [long]-1
                            $radioEnableDelayUntilElapsed = [long]0
                        } else {
                            $radioEnableDelayUntilElapsed = $radioEnableDelayStartElapsed + ([long]$currentAutoEnableDelaySeconds * 1000L)
                        }
                    }
                }

                $radioEnableConfirmedThisCheck = $false
                $radioProbe = $null
                $shouldProbeRadio = ($radioDue -or $manualWlanThisCheck -or $readOnlyThisCheck -or $radioDelayReady -or $radioPollReady -or $radioCooldownReady -or $wasEventRadio -or $routeChanged -or ($lastRadioElapsed -lt 0))
                if ($shouldProbeRadio) {
                    $radioProbe = Invoke-CampusWlanRadioProbe -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                    if (-not $readOnlyThisCheck) {
                        $lastRadioElapsed = $currentElapsed
                        $nextRadioDueMs = $currentElapsed + $radioIntervalMs
                        $lastRadioProbe = $radioProbe
                    }
                    if ($radioProbe.Supported -and $radioProbe.Succeeded) {
                        if ($radioProbe.AirplaneMode -ne 'Unknown' -or $state.wlanAirplaneMode -eq 'Unknown') {
                            $state.wlanAirplaneMode = $radioProbe.AirplaneMode
                        }
                        if (-not $readOnlyThisCheck) {
                            if ($lastKnownAirplaneMode -eq 'On' -and $radioProbe.AirplaneMode -eq 'Off') {
                                $airplaneRecoveredToOffThisCheck = $true
                                $wlanFailures = 0
                                $wlanCooldownUntilElapsed = 0
                                $radioEnableFailures = 0
                                $radioEnableCooldownUntilElapsed = 0
                                $state.wlanFailures = 0
                                $state.wlanNextAttemptUtc = ''
                                $state.wlanRadioEnableFailures = 0
                                $state.wlanRadioEnableNextAttemptUtc = ''
                            }
                            if ($radioProbe.AirplaneMode -ne 'Unknown') {
                                $lastKnownAirplaneMode = $radioProbe.AirplaneMode
                            }
                        }
                        if ($radioProbe.RadioCredible) {
                            Write-CampusActivity $journal Radio $radioProbe.RadioState -Changed
                            $state.wlanRadioState = $radioProbe.RadioState
                            $manualWlanRadioState = $radioProbe.RadioState
                            if (-not $readOnlyThisCheck) {
                                if ($lastKnownRadioState -in $radioOffStates -and $radioProbe.RadioState -eq 'On') {
                                    $radioRecoveredToOnThisCheck = $true
                                    $wlanFailures = 0
                                    $wlanCooldownUntilElapsed = 0
                                    $radioEnableDelayActive = $false
                                    $radioEnableDelayStartElapsed = [long]-1
                                    $radioEnableDelayUntilElapsed = [long]0
                                    $radioEnableDelayCompleted = $false
                                    $radioEnableFailures = 0
                                    $radioEnableCooldownUntilElapsed = [long]0
                                    $state.wlanFailures = 0
                                    $state.wlanNextAttemptUtc = ''
                                    $state.wlanRadioEnableFailures = 0
                                    $state.wlanRadioEnableNextAttemptUtc = ''
                                    if ($radioEnablePending) {
                                        $radioEnablePending = $false
                                        $lastAutoEnabledConfirmed = $true
                                        $radioEnableConfirmedThisCheck = $true
                                        if ($detection.Kind -eq 'NoUsableRoute') {
                                            $state.wlanAutoEnablePhase = 'RadioOnWaitingConnect'
                                        }
                                        try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnableConfirmed' -Fields @{ status = 'RadioOnWaitingConnect'; result = 'RadioOn'; reason = 'ConfirmedAfterAsyncEnable' } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                    }
                                }
                                $lastKnownRadioState = $radioProbe.RadioState
                            }
                        } else {
                            if ($manualWlanThisCheck -and $state.wlanRadioState -eq 'Unknown') {
                                $manualWlanRadioState = 'Unknown'
                            }
                            if ($detection.Kind -eq 'NoUsableRoute' -and $state.wlanRadioState -eq 'Unknown') {
                                Write-CampusActivity $journal Radio 'Unknown' -Changed
                            }
                        }
                    }
                } else {
                    $radioProbe = $lastRadioProbe
                }

                if ($detection.Kind -ne 'NoUsableRoute') {
                    if (-not $readOnlyThisCheck) {
                        $hadWlanIssue = ($wlanFailures -gt 0 -or $wlanCooldownUntilElapsed -gt 0 -or $radioEnablePending -or $radioEnableDelayActive -or $radioEnableFailures -gt 0 -or
                            $state.wlanStatus -in @('RequestAccepted', 'Failed', 'Cooldown', 'RadioOff', 'Unavailable', 'ProfileNotFound', 'EnablingRadio', 'RadioOnWaitingConnect', 'RadioEnableFailed', 'SkippedBroadband'))
                        $wlanFailures = 0
                        $wlanCooldownUntilElapsed = 0
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $radioEnableFailures = 0
                        $radioEnableCooldownUntilElapsed = [long]0
                        $lastAutoEnabledConfirmed = $false
                        $state.wlanFailures = 0
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableFailures = 0
                        $state.wlanRadioEnableNextAttemptUtc = ''
                        $state.wlanAutoEnablePhase = 'Idle'
                        if ($effectiveConfig.Worker.reconnectWifi) {
                            if ($wiredDue -or $lastWiredBroadbandElapsed -lt 0) {
                                $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
                                $lastNetworkUsage = $networkUsage
                                $lastWiredBroadbandElapsed = $currentElapsed
                                $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                                $state.broadbandState = $networkUsage.Kind
                            }
                        } else {
                            $state.broadbandState = 'None'
                            if ($wiredDue -or $lastWiredBroadbandElapsed -lt 0) {
                                $lastWiredBroadbandElapsed = $currentElapsed
                                $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                            }
                        }
                        if ($hadWlanIssue) {
                            $state.wlanStatus = 'Idle'
                            $state.wlanReason = 'NetworkRecovered'
                        } elseif ($state.wlanStatus -ne 'Idle') {
                            $state.wlanStatus = 'Idle'
                            $state.wlanReason = 'None'
                        }
                    }
                    if ($manualWlanThisCheck) {
                        if ($detection.Kind -eq 'CandidateForRecheck') {
                            $manualWlanOutcome = 'NetworkAlreadyConnected'
                            $manualWlanReason = 'CampusRouteAlreadyPresent'
                        } else {
                            $manualWlanOutcome = 'OtherNetworkActive'
                            $manualWlanReason = 'ActiveRouteAlreadyPresent'
                        }
                    }
                } elseif ($manualWlanThisCheck) {
                    $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
                    $state.broadbandState = $networkUsage.Kind
                    if (-not $configReliable) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $manualWlanOutcome = 'ConfigUnreliable'
                        $manualWlanReason = 'ConfigUnreliable'
                        $state.wlanStatus = 'Unavailable'
                        $state.wlanReason = 'ConfigUnreliable'
                    } elseif (-not $effectiveConfig.Worker.reconnectWifi) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $manualWlanOutcome = 'Disabled'
                        $manualWlanReason = 'WlanDisabled'
                        $state.wlanStatus = 'Disabled'
                        $state.wlanReason = 'WlanDisabled'
                        $state.wlanNextAttemptUtc = ''
                    } elseif ([string]::IsNullOrWhiteSpace($currentTargetProfile)) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $manualWlanOutcome = 'NoTargetProfile'
                        $manualWlanReason = 'NoTargetProfile'
                        $state.wlanStatus = 'NoTargetProfile'
                        $state.wlanReason = 'NoTargetProfile'
                        $state.wlanNextAttemptUtc = ''
                    } elseif ($networkUsage.HasOtherActiveNetwork) {
                        $wlanFailures = 0
                        $wlanCooldownUntilElapsed = 0
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $radioEnableFailures = 0
                        $radioEnableCooldownUntilElapsed = [long]0
                        $lastAutoEnabledConfirmed = $false
                        $state.wlanFailures = 0
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableFailures = 0
                        $state.wlanRadioEnableNextAttemptUtc = ''
                        $manualWlanOutcome = 'OtherNetworkActive'
                        $manualWlanReason = $networkUsage.DetailCode
                        $state.wlanStatus = if ($networkUsage.HasActiveBroadband) { 'SkippedBroadband' } else { 'SkippedOtherNetwork' }
                        $state.wlanReason = $networkUsage.DetailCode
                        $state.wlanAutoEnablePhase = if ($networkUsage.HasActiveBroadband -or $networkUsage.StatusUnknown) { 'DeferredBroadband' } else { 'DeferredOtherNetwork' }
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and $radioProbe.Succeeded -and $radioProbe.AirplaneMode -eq 'On') {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $manualWlanOutcome = 'AirplaneModeOn'
                        $manualWlanReason = 'AirplaneModeOn'
                        $manualWlanWin32Error = $radioProbe.Win32Error
                        $state.wlanStatus = 'RadioOff'
                        $state.wlanReason = 'AirplaneModeOn'
                        $state.wlanAutoEnablePhase = 'BlockedAirplaneMode'
                        $state.lastWlanOutcome = 'RadioOff'
                        $state.wlanNextAttemptUtc = ''
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and $radioProbe.Succeeded -and ($radioProbe.RadioState -in $radioOffStates -or -not $radioProbe.AnyInterfaceReady)) {
                        $manualWlanOutcome = $radioProbe.DetailCode
                        $manualWlanReason = $radioProbe.DetailCode
                        $manualWlanWin32Error = $radioProbe.Win32Error
                        $state.wlanStatus = if ($radioProbe.RadioState -in @('SoftwareOff', 'HardwareOff')) { 'RadioOff' } else { 'Unavailable' }
                        $state.wlanReason = $radioProbe.DetailCode
                        $state.lastWlanOutcome = $state.wlanStatus
                        $state.wlanNextAttemptUtc = ''
                    } elseif ($currentElapsed -lt $manualWlanRateLimitUntilElapsed) {
                        $manualWlanOutcome = 'RateLimited'
                        $manualWlanReason = 'ManualRetryRateLimited'
                    } else {
                        $wlanActionTakenThisTick = $true
                        $wlanLastAttemptElapsed = $currentElapsed
                        $manualWlanRateLimitUntilElapsed = $currentElapsed + 5000
                        $state.wlanLastAttemptUtc = ConvertTo-UtcText $currentTime
                        Write-CampusActivity $journal Connect Requested Manual
                        $attempt = Invoke-CampusWlanConnectAttempt -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile -RootPath (Split-Path -Parent $CredentialPath)
                        if ($attempt.UsedTemporaryProfile) { Write-CampusActivity $journal WifiTarget Temporary Manual }
                        if ($attempt.RadioState -ne 'Unknown') {
                            $lastKnownRadioState = $attempt.RadioState
                            $state.wlanRadioState = $attempt.RadioState
                            $manualWlanRadioState = $attempt.RadioState
                        }
                        $manualWlanWin32Error = $attempt.Win32Error
                        if ($attempt.Accepted) {
                            $acceptedCooldownMs = [Math]::Max(15000, $wifiRetryBaseSec * 1000)
                            $wlanFailures = 0
                            $wlanCooldownUntilElapsed = $currentElapsed + $acceptedCooldownMs
                            $connectingBoostUntilElapsed = $currentElapsed + [Math]::Max(15000, [Math]::Min(30000, $effectiveRadioTimeoutMs))
                            $state.wlanFailures = 0
                            $state.wlanStatus = 'RequestAccepted'
                            $state.wlanReason = 'WlanRequestAcceptedWaitingIp'
                            $state.lastWlanOutcome = 'Connected'
                            $state.wlanNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($acceptedCooldownMs))
                            $manualWlanOutcome = 'RequestAccepted'
                            $manualWlanReason = if ($manualWlanRadioState -eq 'Unknown' -and $null -ne $radioProbe -and $radioProbe.Supported) { 'RadioStateUnknownAccepted' } else { 'WlanRequestAcceptedWaitingIp' }
                        } elseif ($attempt.OutcomeCode -in @('SoftwareRadioOff', 'HardwareRadioOff')) {
                            $state.wlanStatus = 'RadioOff'
                            $state.wlanReason = $attempt.OutcomeCode
                            $state.lastWlanOutcome = 'RadioOff'
                            $state.wlanNextAttemptUtc = ''
                            $manualWlanOutcome = $attempt.OutcomeCode
                            $manualWlanReason = $attempt.OutcomeCode
                        } elseif ($attempt.OutcomeCode -in @('NoWirelessInterface', 'WlanServiceUnavailable', 'AccessDenied')) {
                            $state.wlanStatus = 'Unavailable'
                            $state.wlanReason = $attempt.OutcomeCode
                            $state.lastWlanOutcome = 'Unavailable'
                            $state.wlanNextAttemptUtc = ''
                            $manualWlanOutcome = $attempt.OutcomeCode
                            $manualWlanReason = $attempt.OutcomeCode
                        } else {
                            $wlanFailures++
                            $backoffMs = Get-CampusWlanBackoffMs $wlanFailures $wifiRetryBaseSec $wifiRetryMaxSec
                            $wlanCooldownUntilElapsed = $currentElapsed + $backoffMs
                            $state.wlanFailures = $wlanFailures
                            $state.wlanStatus = if ($attempt.OutcomeCode -eq 'ProfileNotFound') { 'ProfileNotFound' } else { 'Failed' }
                            $state.wlanReason = $attempt.OutcomeCode
                            $state.lastWlanOutcome = 'Failed'
                            $state.wlanNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($backoffMs))
                            $manualWlanOutcome = $attempt.OutcomeCode
                            $manualWlanReason = $attempt.OutcomeCode
                        }
                        try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanReconnect' -Fields @{ status = $state.wlanStatus; result = $manualWlanOutcome; reason = $state.wlanReason; attempts = $wlanFailures; errorType = $state.wlanRadioState } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                    }
                } elseif (-not $readOnlyThisCheck) {
                    if ($wlanCooldownReady) { $wlanCooldownUntilElapsed = [long]0 }
                    if ($radioCooldownReady) { $radioEnableCooldownUntilElapsed = [long]0 }
                    if ($wiredDue -or $radioDelayReady -or $needCampusCheck -or $null -eq $lastNetworkUsage) {
                        $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
                        $lastNetworkUsage = $networkUsage
                        $lastWiredBroadbandElapsed = $currentElapsed
                        $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                    } else {
                        $networkUsage = $lastNetworkUsage
                    }
                    $state.broadbandState = $networkUsage.Kind
                    $proceedToConnect = $false
                    if (-not $configReliable) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = 'Unavailable'
                        $state.wlanReason = 'ConfigUnreliable'
                        $state.wlanAutoEnablePhase = 'Idle'
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } elseif (-not $effectiveConfig.Worker.enabled -or $automaticPaused) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = 'SkippedPaused'
                        $state.wlanReason = 'WorkerPaused'
                        $state.wlanAutoEnablePhase = 'Idle'
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } elseif (-not $effectiveConfig.Worker.reconnectWifi) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = 'Disabled'
                        $state.wlanReason = 'WlanDisabled'
                        $state.wlanAutoEnablePhase = 'Idle'
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } elseif ([string]::IsNullOrWhiteSpace($currentTargetProfile)) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = 'NoTargetProfile'
                        $state.wlanReason = 'NoTargetProfile'
                        $state.wlanAutoEnablePhase = 'Idle'
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } elseif ($networkUsage.HasOtherActiveNetwork) {
                        $wlanFailures = 0
                        $wlanCooldownUntilElapsed = 0
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $radioEnableFailures = 0
                        $radioEnableCooldownUntilElapsed = [long]0
                        $lastAutoEnabledConfirmed = $false
                        $state.wlanFailures = 0
                        $state.wlanRadioEnableFailures = 0
                        $state.wlanRadioEnableNextAttemptUtc = ''
                        $state.wlanStatus = if ($networkUsage.HasActiveBroadband) { 'SkippedBroadband' } else { 'SkippedOtherNetwork' }
                        $state.wlanReason = $networkUsage.DetailCode
                        $state.wlanAutoEnablePhase = if ($networkUsage.HasActiveBroadband -or $networkUsage.StatusUnknown) { 'DeferredBroadband' } else { 'DeferredOtherNetwork' }
                        $state.wlanNextAttemptUtc = ''
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and $radioProbe.Succeeded -and $radioProbe.AirplaneMode -eq 'On') {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = 'RadioOff'
                        $state.wlanReason = 'AirplaneModeOn'
                        $state.wlanAutoEnablePhase = 'BlockedAirplaneMode'
                        $state.lastWlanOutcome = 'RadioOff'
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and $radioProbe.Succeeded -and $radioProbe.RadioState -in @('HardwareOff', 'NoInterface', 'ServiceUnavailable', 'AccessDenied')) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = if ($radioProbe.RadioState -eq 'HardwareOff') { 'RadioOff' } else { 'Unavailable' }
                        $state.wlanReason = if ($radioProbe.RadioState -eq 'HardwareOff') { 'HardwareRadioOff' } else { $radioProbe.DetailCode }
                        $state.wlanAutoEnablePhase = if ($radioProbe.RadioState -eq 'HardwareOff') { 'BlockedHardwareOff' } else { 'Idle' }
                        $state.lastWlanOutcome = $state.wlanStatus
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and $radioProbe.Succeeded -and $radioProbe.RadioState -eq 'SoftwareOff') {
                        if (-not $currentAutoEnable) {
                            $radioEnablePending = $false
                            $radioEnableDelayActive = $false
                            $radioEnableDelayStartElapsed = [long]-1
                            $radioEnableDelayUntilElapsed = [long]0
                            $radioEnableDelayCompleted = $false
                            $state.wlanStatus = 'RadioOff'
                            $state.wlanReason = 'SoftwareRadioOff'
                            $state.wlanAutoEnablePhase = 'Idle'
                            $state.lastWlanOutcome = 'RadioOff'
                            $state.wlanNextAttemptUtc = ''
                            $state.wlanRadioEnableNextAttemptUtc = ''
                        } elseif ($radioEnablePending) {
                            if ($currentElapsed -lt $radioEnableDeadlineElapsed) {
                                $state.wlanStatus = 'EnablingRadio'
                                $state.wlanReason = 'WaitingRadioOn'
                                $state.wlanAutoEnablePhase = 'EnablingRadio'
                                $state.lastWlanOutcome = 'EnablingRadio'
                                $state.wlanNextAttemptUtc = ''
                            } else {
                                $radioEnablePending = $false
                                $radioEnableDelayActive = $false
                                $radioEnableDelayStartElapsed = [long]-1
                                $radioEnableDelayUntilElapsed = [long]0
                                $radioEnableDelayCompleted = $true
                                $wlanActionTakenThisTick = $true
                                $radioEnableFailures++
                                $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures $wifiRetryBaseSec $wifiRetryMaxSec
                                $radioEnableCooldownUntilElapsed = $currentElapsed + $radioBackoffMs
                                $state.wlanRadioEnableFailures = $radioEnableFailures
                                $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($radioBackoffMs))
                                $state.wlanStatus = 'RadioEnableFailed'
                                $state.wlanReason = 'RadioEnableTimeout'
                                $state.wlanAutoEnablePhase = 'Cooldown'
                                $state.lastWlanOutcome = 'RadioEnableFailed'
                                $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                                try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'RadioEnableFailed'; result = 'RadioEnableTimeout'; reason = 'RadioEnableTimeout'; attempts = $radioEnableFailures; errorType = 'Timeout' } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                            }
                        } elseif ($currentElapsed -lt $radioEnableCooldownUntilElapsed) {
                            $radioEnableDelayActive = $false
                            if ($state.wlanStatus -notin @('RadioEnableFailed', 'ProfileNotFound')) {
                                $state.wlanStatus = 'RadioEnableFailed'
                                $state.wlanReason = 'RadioEnableFailed'
                                $state.wlanAutoEnablePhase = 'Cooldown'
                                $state.lastWlanOutcome = 'RadioEnableFailed'
                            }
                            $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                        } elseif ($radioProbe.TargetProfileChecked -and -not $radioProbe.TargetProfileFound) {
                            $radioEnableDelayActive = $false
                            $radioEnableDelayStartElapsed = [long]-1
                            $radioEnableDelayUntilElapsed = [long]0
                            $radioEnableDelayCompleted = $true
                            $wlanActionTakenThisTick = $true
                            $radioEnableFailures++
                            $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures $wifiRetryBaseSec $wifiRetryMaxSec
                            $radioEnableCooldownUntilElapsed = $currentElapsed + $radioBackoffMs
                            $state.wlanRadioEnableFailures = $radioEnableFailures
                            $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($radioBackoffMs))
                            $state.wlanStatus = 'ProfileNotFound'
                            $state.wlanReason = 'ProfileNotFound'
                            $state.wlanAutoEnablePhase = 'Failed'
                            $state.lastWlanOutcome = 'ProfileNotFound'
                            $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                            try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'ProfileNotFound'; result = 'ProfileNotFound'; reason = 'ProfileNotFound'; attempts = $radioEnableFailures; errorType = 'SoftwareOff' } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                        } else {
                            $shouldEnableRadio = $true
                            if ($currentAutoEnableDelaySeconds -gt 0 -and -not $radioEnableDelayCompleted) {
                                if (-not $radioEnableDelayActive) {
                                    $radioEnableDelayActive = $true
                                    $radioEnableDelayStartElapsed = $currentElapsed
                                    $radioEnableDelayUntilElapsed = $currentElapsed + ([long]$currentAutoEnableDelaySeconds * 1000L)
                                }
                                if ($currentElapsed -lt $radioEnableDelayUntilElapsed) {
                                    $shouldEnableRadio = $false
                                    $remainingDelayMs = $radioEnableDelayUntilElapsed - $currentElapsed
                                    $state.wlanStatus = 'RadioOff'
                                    $state.wlanReason = 'SoftwareRadioOffAutoEnableDelay'
                                    $state.wlanAutoEnablePhase = 'WaitingDelay'
                                    $state.lastWlanOutcome = 'RadioOff'
                                    $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($remainingDelayMs))
                                    $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                                } else {
                                    $radioEnableDelayActive = $false
                                    $radioEnableDelayStartElapsed = [long]-1
                                    $radioEnableDelayUntilElapsed = [long]0
                                    $radioEnableDelayCompleted = $true
                                }
                            } else {
                                $radioEnableDelayActive = $false
                                $radioEnableDelayStartElapsed = [long]-1
                                $radioEnableDelayUntilElapsed = [long]0
                            }
                            if ($shouldEnableRadio) {
                                # Fresh safety re-check right before enabling radio (broadband + radio/airplane state).
                                if ($lastWiredBroadbandElapsed -ne $currentElapsed) {
                                    $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
                                    $lastNetworkUsage = $networkUsage
                                    $lastWiredBroadbandElapsed = $currentElapsed
                                    $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                                    $state.broadbandState = $networkUsage.Kind
                                    if ($networkUsage.HasOtherActiveNetwork) {
                                        $shouldEnableRadio = $false
                                        $state.wlanStatus = if ($networkUsage.HasActiveBroadband) { 'SkippedBroadband' } else { 'SkippedOtherNetwork' }
                                        $state.wlanReason = $networkUsage.DetailCode
                                        $state.wlanAutoEnablePhase = if ($networkUsage.HasActiveBroadband -or $networkUsage.StatusUnknown) { 'DeferredBroadband' } else { 'DeferredOtherNetwork' }
                                        $state.wlanNextAttemptUtc = ''
                                        $state.wlanRadioEnableNextAttemptUtc = ''
                                    }
                                }
                                if ($shouldEnableRadio -and $lastRadioElapsed -ne $currentElapsed) {
                                    $lastRadioElapsed = $currentElapsed
                                    $nextRadioDueMs = $currentElapsed + $radioIntervalMs
                                    $radioProbe = Invoke-CampusWlanRadioProbe -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                                    $lastRadioProbe = $radioProbe
                                    if ($radioProbe.Supported -and $radioProbe.Succeeded) {
                                        if ($radioProbe.AirplaneMode -ne 'Unknown' -or $state.wlanAirplaneMode -eq 'Unknown') { $state.wlanAirplaneMode = $radioProbe.AirplaneMode }
                                        if ($radioProbe.AirplaneMode -ne 'Unknown') { $lastKnownAirplaneMode = $radioProbe.AirplaneMode }
                                        if ($radioProbe.RadioCredible) {
                                            Write-CampusActivity $journal Radio $radioProbe.RadioState -Changed
                                            $state.wlanRadioState = $radioProbe.RadioState
                                            $lastKnownRadioState = $radioProbe.RadioState
                                        }
                                        if ($radioProbe.AirplaneMode -eq 'On') {
                                            $shouldEnableRadio = $false
                                            $state.wlanStatus = 'RadioOff'
                                            $state.wlanReason = 'AirplaneModeOn'
                                            $state.wlanAutoEnablePhase = 'BlockedAirplaneMode'
                                        } elseif ($radioProbe.RadioState -ne 'SoftwareOff') {
                                            $shouldEnableRadio = $false
                                            if ($radioProbe.RadioState -eq 'On') { $proceedToConnect = $true }
                                        }
                                    }
                                }
                            }
                            if ($shouldEnableRadio) {
                                $wlanActionTakenThisTick = $true
                                Write-CampusActivity $journal EnableRadio Requested
                                $enableResult = Invoke-CampusWlanRadioEnable -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                                Write-CampusActivity $journal EnableRadio $enableResult.OutcomeCode
                                if (-not $enableResult.Supported) {
                                    $state.wlanStatus = 'RadioOff'
                                    $state.wlanReason = 'SoftwareRadioOff'
                                    $state.wlanAutoEnablePhase = 'Idle'
                                    $state.lastWlanOutcome = 'RadioOff'
                                    $state.wlanNextAttemptUtc = ''
                                    $state.wlanRadioEnableNextAttemptUtc = ''
                                } elseif ($enableResult.AlreadyOn) {
                                    Write-CampusActivity $journal Radio On -Changed
                                    $radioEnablePending = $false
                                    $radioEnableDelayActive = $false
                                    $radioEnableDelayStartElapsed = [long]-1
                                    $radioEnableDelayUntilElapsed = [long]0
                                    $radioEnableDelayCompleted = $false
                                    $lastKnownRadioState = 'On'
                                    $state.wlanRadioState = 'On'
                                    $radioEnableConfirmedThisCheck = $true
                                    $state.wlanAutoEnablePhase = 'RadioOnWaitingConnect'
                                    $state.wlanRadioEnableNextAttemptUtc = ''
                                    $proceedToConnect = $true
                                } elseif ($enableResult.Accepted) {
                                    $radioEnablePending = $true
                                    $radioEnableAcceptedThisTick = $true
                                    $radioEnableDelayActive = $false
                                    $radioEnableDelayStartElapsed = [long]-1
                                    $radioEnableDelayUntilElapsed = [long]0
                                    $radioEnableDelayCompleted = $true
                                    $radioEnableRequestedElapsed = $currentElapsed
                                    $radioEnableDeadlineElapsed = $currentElapsed + $effectiveRadioTimeoutMs
                                    $state.wlanRadioEnableLastAttemptUtc = ConvertTo-UtcText $currentTime
                                    $state.wlanRadioEnableNextAttemptUtc = ''
                                    $state.wlanStatus = 'EnablingRadio'
                                    $state.wlanReason = 'RadioEnableRequested'
                                    $state.wlanAutoEnablePhase = 'EnablingRadio'
                                    $state.lastWlanOutcome = 'EnablingRadio'
                                    $state.wlanNextAttemptUtc = ''
                                    try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'EnablingRadio'; result = 'RadioEnableRequested'; reason = 'RadioEnableRequested'; attempts = $radioEnableFailures; errorType = 'Win32_0' } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                } elseif ($enableResult.OutcomeCode -eq 'AirplaneModeOn') {
                                    $radioEnableDelayCompleted = $false
                                    $lastKnownAirplaneMode = 'On'
                                    $state.wlanAirplaneMode = 'On'
                                    $state.wlanStatus = 'RadioOff'
                                    $state.wlanReason = 'AirplaneModeOn'
                                    $state.wlanAutoEnablePhase = 'BlockedAirplaneMode'
                                    $state.lastWlanOutcome = 'RadioOff'
                                    $state.wlanNextAttemptUtc = ''
                                    $state.wlanRadioEnableNextAttemptUtc = ''
                                    try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'RadioOff'; result = 'AirplaneModeOn'; reason = 'AirplaneModeOn'; attempts = $radioEnableFailures; errorType = ('Win32_' + $enableResult.Win32Error) } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                } elseif ($enableResult.OutcomeCode -eq 'HardwareRadioOff') {
                                    $radioEnableDelayCompleted = $false
                                    $lastKnownRadioState = 'HardwareOff'
                                    $state.wlanRadioState = 'HardwareOff'
                                    $state.wlanStatus = 'RadioOff'
                                    $state.wlanReason = 'HardwareRadioOff'
                                    $state.wlanAutoEnablePhase = 'BlockedHardwareOff'
                                    $state.lastWlanOutcome = 'RadioOff'
                                    $state.wlanNextAttemptUtc = ''
                                    $state.wlanRadioEnableNextAttemptUtc = ''
                                    try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'RadioOff'; result = 'HardwareRadioOff'; reason = 'HardwareRadioOff'; attempts = $radioEnableFailures; errorType = ('Win32_' + $enableResult.Win32Error) } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                } elseif ($enableResult.OutcomeCode -eq 'ProfileNotFound') {
                                    $radioEnableDelayCompleted = $true
                                    $radioEnableFailures++
                                    $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures $wifiRetryBaseSec $wifiRetryMaxSec
                                    $radioEnableCooldownUntilElapsed = $currentElapsed + $radioBackoffMs
                                    $state.wlanRadioEnableLastAttemptUtc = ConvertTo-UtcText $currentTime
                                    $state.wlanRadioEnableFailures = $radioEnableFailures
                                    $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($radioBackoffMs))
                                    $state.wlanStatus = 'ProfileNotFound'
                                    $state.wlanReason = 'ProfileNotFound'
                                    $state.wlanAutoEnablePhase = 'Failed'
                                    $state.lastWlanOutcome = 'ProfileNotFound'
                                    $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                                    try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'ProfileNotFound'; result = 'ProfileNotFound'; reason = 'ProfileNotFound'; attempts = $radioEnableFailures; errorType = ('Win32_' + $enableResult.Win32Error) } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                } else {
                                    $radioEnableDelayCompleted = $true
                                    $radioEnableFailures++
                                    $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures $wifiRetryBaseSec $wifiRetryMaxSec
                                    $radioEnableCooldownUntilElapsed = $currentElapsed + $radioBackoffMs
                                    $state.wlanRadioEnableLastAttemptUtc = ConvertTo-UtcText $currentTime
                                    $state.wlanRadioEnableFailures = $radioEnableFailures
                                    $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($radioBackoffMs))
                                    $state.wlanStatus = 'RadioEnableFailed'
                                    $state.wlanReason = $enableResult.OutcomeCode
                                    $state.wlanAutoEnablePhase = if ($enableResult.OutcomeCode -in @('AccessDenied', 'SystemRejected')) { $enableResult.OutcomeCode } else { 'Failed' }
                                    $state.lastWlanOutcome = 'RadioEnableFailed'
                                    $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                                    try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'RadioEnableFailed'; result = $enableResult.OutcomeCode; reason = $enableResult.OutcomeCode; attempts = $radioEnableFailures; errorType = ('Win32_' + $enableResult.Win32Error) } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                }
                            }
                        }
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and (-not $radioProbe.Succeeded -or ($radioProbe.RadioState -eq 'Unknown' -and ($radioEnablePending -or $radioEnableDelayActive -or $lastKnownRadioState -in $radioOffStates)))) {
                        # Inconclusive or failed radio probe: keep existing delay/policy tracking instead of blindly connecting.
                        if ($radioEnablePending -and $currentElapsed -ge $radioEnableDeadlineElapsed) {
                            $radioEnablePending = $false
                            $radioEnableDeadlineElapsed = [long]0
                            $radioEnableDelayActive = $false
                            $radioEnableDelayStartElapsed = [long]-1
                            $radioEnableDelayUntilElapsed = [long]0
                            $radioEnableDelayCompleted = $true
                            $wlanActionTakenThisTick = $true
                            $radioEnableFailures++
                            $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures $wifiRetryBaseSec $wifiRetryMaxSec
                            $radioEnableCooldownUntilElapsed = $currentElapsed + $radioBackoffMs
                            $state.wlanRadioEnableFailures = $radioEnableFailures
                            $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($radioBackoffMs))
                            $state.wlanStatus = 'RadioEnableFailed'
                            $state.wlanReason = 'RadioEnableTimeout'
                            $state.wlanAutoEnablePhase = 'Cooldown'
                            $state.lastWlanOutcome = 'RadioEnableFailed'
                            $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                            try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanRadioEnable' -Fields @{ status = 'RadioEnableFailed'; result = 'RadioEnableTimeout'; reason = 'RadioEnableTimeout'; attempts = $radioEnableFailures; errorType = 'Timeout' } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                        } elseif ($radioEnableDelayActive -and $currentElapsed -ge $radioEnableDelayUntilElapsed) {
                            # Delay deadline expired while radio probe failed/inconclusive: defer by a bounded positive interval so we never busy-spin.
                            $deferStepMs = [Math]::Max(1000L, [Math]::Min($radioIntervalMs, [long]$effectiveRadioPollMs))
                            $radioEnableDelayUntilElapsed = $currentElapsed + $deferStepMs
                            $state.wlanStatus = 'RadioOff'
                            $state.wlanReason = 'SoftwareRadioOffAutoEnableDelay'
                            $state.wlanAutoEnablePhase = 'WaitingDelay'
                            $state.wlanRadioEnableNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($deferStepMs))
                            $state.wlanNextAttemptUtc = $state.wlanRadioEnableNextAttemptUtc
                        }
                    } elseif ($null -ne $radioProbe -and $radioProbe.Supported -and -not $radioProbe.AnyInterfaceReady) {
                        $radioEnablePending = $false
                        $radioEnableDelayActive = $false
                        $radioEnableDelayStartElapsed = [long]-1
                        $radioEnableDelayUntilElapsed = [long]0
                        $radioEnableDelayCompleted = $false
                        $state.wlanStatus = 'Unavailable'
                        $state.wlanReason = $radioProbe.DetailCode
                        $state.lastWlanOutcome = 'Unavailable'
                        $state.wlanNextAttemptUtc = ''
                        $state.wlanRadioEnableNextAttemptUtc = ''
                    } else {
                        $proceedToConnect = $true
                    }

                    if ($proceedToConnect) {
                        if ($currentElapsed -lt $wlanCooldownUntilElapsed) {
                            if ($radioEnableConfirmedThisCheck) {
                                $state.wlanStatus = 'RadioOnWaitingConnect'
                                $state.wlanReason = 'RadioOnWaitingConnectCooldown'
                                $state.wlanAutoEnablePhase = 'RadioOnWaitingConnect'
                            } elseif ($wlanFailures -gt 0) {
                                $state.wlanStatus = 'Cooldown'
                            }
                        } elseif ($wifiConnectDue -or $wlanCooldownReady -or $radioEnableConfirmedThisCheck -or $radioRecoveredToOnThisCheck -or $airplaneRecoveredToOffThisCheck -or $targetChangedThisCheck -or $needCampusCheck) {
                            # Fresh safety re-check right before connecting Wi-Fi (broadband/other-network + radio/airplane state).
                            $blockedByFreshSafety = $false
                            if ($lastWiredBroadbandElapsed -ne $currentElapsed) {
                                $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
                                $lastNetworkUsage = $networkUsage
                                $lastWiredBroadbandElapsed = $currentElapsed
                                $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                                $state.broadbandState = $networkUsage.Kind
                                if ($networkUsage.HasOtherActiveNetwork) {
                                    $blockedByFreshSafety = $true
                                    $state.wlanStatus = if ($networkUsage.HasActiveBroadband) { 'SkippedBroadband' } else { 'SkippedOtherNetwork' }
                                    $state.wlanReason = $networkUsage.DetailCode
                                    $state.wlanAutoEnablePhase = if ($networkUsage.HasActiveBroadband -or $networkUsage.StatusUnknown) { 'DeferredBroadband' } else { 'DeferredOtherNetwork' }
                                    $state.wlanNextAttemptUtc = ''
                                }
                            }
                            if (-not $blockedByFreshSafety -and $lastRadioElapsed -ne $currentElapsed) {
                                $lastRadioElapsed = $currentElapsed
                                $nextRadioDueMs = $currentElapsed + $radioIntervalMs
                                $freshRadio = Invoke-CampusWlanRadioProbe -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                                $lastRadioProbe = $freshRadio
                                $radioProbe = $freshRadio
                                if ($freshRadio.Supported) {
                                    if (-not $freshRadio.Succeeded) {
                                        $blockedByFreshSafety = $true
                                    } else {
                                        if ($freshRadio.AirplaneMode -ne 'Unknown' -or $state.wlanAirplaneMode -eq 'Unknown') {
                                            $state.wlanAirplaneMode = $freshRadio.AirplaneMode
                                        }
                                        if ($freshRadio.AirplaneMode -ne 'Unknown') {
                                            $lastKnownAirplaneMode = $freshRadio.AirplaneMode
                                        }
                                        if ($freshRadio.RadioCredible) {
                                            Write-CampusActivity $journal Radio $freshRadio.RadioState -Changed
                                            $state.wlanRadioState = $freshRadio.RadioState
                                            $lastKnownRadioState = $freshRadio.RadioState
                                        }
                                        if ($freshRadio.AirplaneMode -eq 'On') {
                                            $blockedByFreshSafety = $true
                                            $radioEnablePending = $false
                                            $radioEnableDelayActive = $false
                                            $radioEnableDelayStartElapsed = [long]-1
                                            $radioEnableDelayUntilElapsed = [long]0
                                            $state.wlanStatus = 'RadioOff'
                                            $state.wlanReason = 'AirplaneModeOn'
                                            $state.wlanAutoEnablePhase = 'BlockedAirplaneMode'
                                            $state.lastWlanOutcome = 'RadioOff'
                                            $state.wlanNextAttemptUtc = ''
                                            $state.wlanRadioEnableNextAttemptUtc = ''
                                        } elseif ($freshRadio.RadioState -in $radioOffStates -or -not $freshRadio.AnyInterfaceReady) {
                                            $blockedByFreshSafety = $true
                                            $state.wlanStatus = if ($freshRadio.RadioState -in @('SoftwareOff', 'HardwareOff')) { 'RadioOff' } else { 'Unavailable' }
                                            $state.wlanReason = if ($freshRadio.RadioState -eq 'HardwareOff') { 'HardwareRadioOff' } elseif ($freshRadio.RadioState -eq 'SoftwareOff') { 'SoftwareRadioOff' } else { $freshRadio.DetailCode }
                                            $state.wlanAutoEnablePhase = if ($freshRadio.RadioState -eq 'HardwareOff') { 'BlockedHardwareOff' } else { 'Idle' }
                                            $state.lastWlanOutcome = $state.wlanStatus
                                            $state.wlanNextAttemptUtc = ''
                                        }
                                    }
                                }
                            }
                            if (-not $blockedByFreshSafety) {
                                $wlanActionTakenThisTick = $true
                                $wlanLastAttemptElapsed = $currentElapsed
                                $state.wlanLastAttemptUtc = ConvertTo-UtcText $currentTime
                                Write-CampusActivity $journal Connect Requested
                                $attempt = Invoke-CampusWlanConnectAttempt -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile -RootPath (Split-Path -Parent $CredentialPath)
                                if ($attempt.UsedTemporaryProfile) { Write-CampusActivity $journal WifiTarget Temporary }
                                if ($attempt.RadioState -ne 'Unknown') {
                                    $lastKnownRadioState = $attempt.RadioState
                                    $state.wlanRadioState = $attempt.RadioState
                                }
                                if ($attempt.Accepted) {
                                    $acceptedCooldownMs = [Math]::Max(15000, $wifiRetryBaseSec * 1000)
                                    $wlanFailures = 0
                                    $wlanCooldownUntilElapsed = $currentElapsed + $acceptedCooldownMs
                                    $connectingBoostUntilElapsed = $currentElapsed + [Math]::Max(15000, [Math]::Min(30000, $effectiveRadioTimeoutMs))
                                    $state.wlanFailures = 0
                                    $state.wlanStatus = 'RequestAccepted'
                                    $state.wlanReason = if ($radioEnableConfirmedThisCheck) { 'RadioEnabledAndConnectRequested' } else { 'WlanRequestAcceptedWaitingIp' }
                                    $state.wlanAutoEnablePhase = if ($radioEnableConfirmedThisCheck) { 'RadioOnWaitingConnect' } else { 'Idle' }
                                    $state.lastWlanOutcome = 'Connected'
                                    $state.wlanNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($acceptedCooldownMs))
                                } elseif ($attempt.OutcomeCode -in @('SoftwareRadioOff', 'HardwareRadioOff')) {
                                    $state.wlanStatus = 'RadioOff'
                                    $state.wlanReason = $attempt.OutcomeCode
                                    $state.lastWlanOutcome = 'RadioOff'
                                    $state.wlanNextAttemptUtc = ''
                                } elseif ($attempt.OutcomeCode -in @('NoWirelessInterface', 'WlanServiceUnavailable', 'AccessDenied')) {
                                    $state.wlanStatus = 'Unavailable'
                                    $state.wlanReason = $attempt.OutcomeCode
                                    $state.lastWlanOutcome = 'Unavailable'
                                    $state.wlanNextAttemptUtc = ''
                                } else {
                                    $wlanFailures++
                                    $backoffMs = Get-CampusWlanBackoffMs $wlanFailures $wifiRetryBaseSec $wifiRetryMaxSec
                                    $wlanCooldownUntilElapsed = $currentElapsed + $backoffMs
                                    $state.wlanFailures = $wlanFailures
                                    $state.wlanStatus = if ($attempt.OutcomeCode -eq 'ProfileNotFound') { 'ProfileNotFound' } else { 'Failed' }
                                    $state.wlanReason = $attempt.OutcomeCode
                                    $state.lastWlanOutcome = 'Failed'
                                    $state.wlanNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($backoffMs))
                                }
                                try { Write-CampusLog -Path $LogPath -Component Worker -Event 'WlanReconnect' -Fields @{ status = $state.wlanStatus; result = $attempt.OutcomeCode; reason = $state.wlanReason; attempts = $wlanFailures; errorType = $state.wlanRadioState } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                                Write-CampusActivity $journal Connect $attempt.OutcomeCode -Attempts $wlanFailures
                            }
                        }
                    }
                }

                if ($manualWlanThisCheck) {
                    Write-CampusActivity $journal Connect $manualWlanOutcome Manual -Attempts $wlanFailures
                } elseif ($detection.Kind -ne 'NoUsableRoute') {
                    if (-not $readOnlyThisCheck) {
                        $journal.Seen.Remove('WifiPolicy')
                    }
                } elseif (-not $readOnlyThisCheck) {
                    $wifiPolicy = switch ($state.wlanStatus) {
                        'SkippedBroadband' { 'Broadband' }
                        'SkippedOtherNetwork' { if ($networkUsage.StatusUnknown) { 'UnknownBroadband' } else { 'OtherNetwork' } }
                        'RadioEnableFailed' { $state.wlanReason }
                        'RadioOff' { $state.wlanReason }
                        'EnablingRadio' { 'WaitingRadioOn' }
                        'Unavailable' { $state.wlanReason }
                        default { $state.wlanStatus }
                    }
                    Write-CampusActivity $journal WifiPolicy $wifiPolicy -Changed -Attempts $radioEnableFailures
                }

                $auth = $null
                $authRan = $false
                $manualThisCheck = $forceManualAuthentication
                $forceManualAuthentication = $false
                $maySubmit = $configReliable -and $effectiveConfig.Worker.enabled -and -not $automaticPaused -and -not $readOnlyThisCheck -and -not $suppressAuth
                $clickReady = $manualThisCheck -and -not $suppressAuth -and -not $readOnlyThisCheck -and
                    $detection.Kind -in @('PortalOffline', 'AlreadyOnline')
                if ($clickReady -or ($maySubmit -and $detection.Kind -eq 'CandidateForRecheck')) {
                    $authRan = $true
                    $auth = Invoke-CampusAuthentication -ConfigPath $ConfigPath -CredentialPath $CredentialPath -RecordPath $RecordPath `
                        -RouteProvider $RouteProvider -HttpClient $HttpClient -LockWaitSeconds 5 -Clock $Now `
                        -EntryPoint $(if ($manualThisCheck) { 'Manual' } else { 'Worker' }) -RequireCandidate -ExplicitResume:$manualThisCheck -StatusTimeoutMs $timeoutMs -InternetTimeoutMs $timeoutMs
                    $postAuthConfirmedKind = ''
                    if ($auth.DetectionKind -eq 'InternetAvailable') {
                        $lastDetectionKind = 'InternetAvailable'
                        $internetScheduleActive = $true
                        $lastInternetElapsed = $currentElapsed
                        $nextInternetDueMs = $currentElapsed + $internetIntervalMs
                        $state.networkStage = 'ExternalAvailable'
                        $state.lastDetectionKind = $auth.DetectionKind
                        Write-CampusActivity $journal Detection InternetAvailable $source -Changed
                    } elseif ($auth.Outcome -eq 'ConfirmedOnline') {
                        $lastState = 'Online'
                        $lastDetectionKind = if ($auth.DetectionKind) { [string]$auth.DetectionKind } else { 'AlreadyOnline' }
                        if ($lastDetectionKind -in @('AlreadyOnline', 'OnlineExternalFailure')) {
                            $internetScheduleActive = $true
                            $lastInternetElapsed = $currentElapsed
                            $nextInternetDueMs = $currentElapsed + $internetIntervalMs
                        }
                        $state.networkStage = if ($lastDetectionKind -eq 'OnlineExternalFailure') { 'OnlineExternalFailure' } else { 'Online' }
                        $state.lastDetectionKind = $lastDetectionKind
                    } elseif ($auth.Outcome -in @('Accepted', 'AlreadyOnline')) {
                        # Confirm real connectivity right after the portal accepts login or reports already online,
                        # so the UI transitions immediately instead of remaining stuck at AuthenticationNeeded.
                        $postAuthTimeout = [Math]::Max(1, [Math]::Min($timeoutMs, 5000))
                        $postAuthDetection = Get-CampusNetworkDetection -RouteProvider $RouteProvider -HttpClient $HttpClient `
                            -StatusTimeoutMs $postAuthTimeout -InternetTimeoutMs $postAuthTimeout
                        if ($postAuthDetection.Kind -in @('AlreadyOnline', 'OnlineExternalFailure', 'InternetAvailable')) {
                            $lastState = $postAuthDetection.State
                            $lastDetectionKind = $postAuthDetection.Kind
                            $internetScheduleActive = $true
                            $lastInternetElapsed = $currentElapsed
                            $nextInternetDueMs = $currentElapsed + $internetIntervalMs
                            $state.lastDetectionKind = $postAuthDetection.Kind
                            $state.networkStage = switch ($postAuthDetection.Kind) {
                                'AlreadyOnline' { 'Online' }
                                'OnlineExternalFailure' { 'OnlineExternalFailure' }
                                'InternetAvailable' { 'ExternalAvailable' }
                                default { $state.networkStage }
                            }
                            $postAuthConfirmedKind = $postAuthDetection.Kind
                        }
                    }
                } elseif ((Test-WorkerDetectionOnline $detection) -or $detection.Kind -eq 'InternetAvailable') {
                    $internetOnly = $detection.Kind -eq 'InternetAvailable'
                    $confirmation = $null
                    if (-not $readOnlyThisCheck -and -not $suppressAuth -and $snapshot.AttemptId -and $snapshot.NeedsRecovery) {
                        $confirmation = Confirm-CampusAuthenticationOnline -RecordPath $RecordPath -ExpectedAttemptId $snapshot.AttemptId -Clock $Now -InternetOnly:$internetOnly
                    }
                    $updated = $null -ne $confirmation -and $confirmation.Updated
                    $auth = [pscustomobject]@{
                        Outcome = if ($internetOnly) { 'DetectionOnly' } elseif ($updated -and $snapshot.Pending) { 'ConfirmedOnline' } else { 'AlreadyOnline' }
                        Submissions = 0; Pending = ($snapshot.Pending -and -not $updated); Paused = $snapshot.Paused
                        CooldownUntilUtc = if ($updated) { $confirmation.CooldownUntilUtc } else { $snapshot.CooldownUntilUtc }
                        Reason = if ($internetOnly) { 'OfflineButExternalReady' } else { 'PortalAlreadyOnline' }
                    }
                    if ($updated -and $internetOnly) { Write-CampusActivity $journal Login InternetRestored $source }
                } else {
                    $auth = [pscustomobject]@{
                        Outcome = 'DetectionOnly'; Submissions = 0; Pending = $snapshot.Pending; Paused = $snapshot.Paused
                        CooldownUntilUtc = $snapshot.CooldownUntilUtc
                        Reason = if ($readOnlyThisCheck) { 'ReadOnlyCommand' } elseif ($suppressAuth) { 'WlanRetryCommand' } elseif ($configReliable) { 'NoCandidateForSubmission' } else { 'ConfigUnreliable' }
                    }
                }
                if ($authRan -or $auth.Outcome -eq 'ConfirmedOnline') {
                    Write-CampusLoginActivity $journal $auth $source
                    if ($authRan -and $postAuthConfirmedKind) {
                        Write-CampusActivity $journal Detection $postAuthConfirmedKind $source -Changed:($source -eq 'Auto')
                    }
                } elseif ($detection.Kind -eq 'CandidateForRecheck') {
                    $why = if ($readOnlyThisCheck -or $suppressAuth) { 'ReadOnly' } elseif ($automaticPaused) { 'PausedByUser' } else { $mode }
                    Write-CampusActivity $journal Login $why $source -Changed:($source -eq 'Auto')
                }
                $state.lastAuthOutcome = $auth.Outcome
                $state.lastAuthFromClick = $manualThisCheck
                $state.lastLoginReply = $null
                if ($authRan -and $auth.Submissions -eq 1 -and $auth.ProtectedReply) {
                    $state.lastLoginReply = [ordered]@{
                        instanceId = $InstanceId
                        commandId = if ($manualThisCheck) { $pendingCommand.commandId } else { '' }
                        protectedText = $auth.ProtectedReply
                    }
                }
                $state.lastReason = $auth.Reason
                # The command reports its own result separately. Render the current
                # login wait from the ledger without writing it or resubmitting.
                if (($readOnlyThisCheck -or $suppressAuth) -and $detection.Kind -eq 'CandidateForRecheck' -and
                    $snapshot.CooldownUntilUtc -and [DateTime]::Parse($snapshot.CooldownUntilUtc,
                        [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() -gt (& $Now)) {
                    $state.lastReason = $snapshot.LastReason
                    $state.lastAuthOutcome = if ($snapshot.Pending) { 'UnconfirmedCooldown' }
                        elseif ($snapshot.Outcome -in @('Accepted', 'AlreadyOnline')) { $snapshot.Outcome }
                        else { 'Cooldown' }
                }
                $state.paused = ($auth.Paused -or $automaticPaused)
                $state.nextAllowedUtc = $auth.CooldownUntilUtc
                $totalSubmissions += $auth.Submissions
                $state.totalSubmissions = $totalSubmissions
                if ($null -ne $pendingCommand) {
                    $state.lastCommandId = $pendingCommand.commandId
                    $state.lastCommandAction = $pendingCommand.action
                    if ($readOnlyThisCheck -and $pendingCommand.action -eq 'Detect') {
                        $state.lastCommandOutcome = 'Detected'
                        $state.lastDetectResult = [ordered]@{
                            commandId = [string]$pendingCommand.commandId
                            instanceId = $InstanceId
                            completedAtUtc = ConvertTo-UtcText $currentTime
                            detectionKind = [string]$detection.Kind
                            networkStage = [string]$state.networkStage
                            reason = [string]$detection.Reason
                            externalConnectivity = $detection.ExternalConnectivity
                        }
                    } elseif ($manualWlanThisCheck -and $pendingCommand.action -eq 'ReconnectWifi') {
                        $state.lastCommandOutcome = $manualWlanOutcome
                        $state.lastWlanRetryResult = [ordered]@{
                            commandId = [string]$pendingCommand.commandId
                            instanceId = $InstanceId
                            completedAtUtc = ConvertTo-UtcText $currentTime
                            outcome = [string]$manualWlanOutcome
                            radioState = [string]$manualWlanRadioState
                            reason = [string]$manualWlanReason
                            win32Error = [int]$manualWlanWin32Error
                            nextAttemptUtc = [string]$state.wlanNextAttemptUtc
                            wlanFailures = [int]$wlanFailures
                        }
                    } else {
                        $state.lastCommandOutcome = if ($auth.Submissions -and $auth.Outcome -in @('UnconfirmedCooldown','InternetRestored')) {
                            'Unconfirmed'
                        } else { $auth.Outcome }
                    }
                    $state.lastCommandAtUtc = ConvertTo-UtcText $currentTime
                    $pendingCommand = $null
                }

                $currentTime = & $Now
                $currentElapsed = & $elapsed

                # Advance independent local schedules (never let read-only Detect or unrelated ticks postpone Wi-Fi connect/retry or confirm-poll).
                if (-not $readOnlyThisCheck) {
                    $boostActive = ($detection.Kind -eq 'NoUsableRoute' -and $connectingBoostUntilElapsed -gt $currentElapsed)
                    if ($wifiConnectDue -or $wlanActionTakenThisTick -or $lastWifiConnectElapsed -lt 0 -or ($boostActive -and $nextWifiConnectDueMs -gt ($currentElapsed + 2000L))) {
                        $lastWifiConnectElapsed = $currentElapsed
                        $nextWifiConnectDueMs = $currentElapsed + $(if ($boostActive) { [Math]::Min($wifiConnectIntervalMs, 2000L) } else { $wifiConnectIntervalMs })
                    }
                    if ($wiredDue -and $nextWiredBroadbandDueMs -le $currentElapsed) {
                        $nextWiredBroadbandDueMs = $currentElapsed + $wiredBroadbandIntervalMs
                    }
                    if ($radioEnablePending) {
                        # Anchor confirm-poll to actual automatic radio probe / enable-accept time, capped by timeout deadline.
                        # Never let read-only Detect or shorter unrelated Wi-Fi connect ticks push confirm-poll out to timeout!
                        if ($shouldProbeRadio -or $radioEnableAcceptedThisTick -or $nextRadioDueMs -gt $radioEnableDeadlineElapsed -or $nextRadioDueMs -le $currentElapsed) {
                            $baseRadioMs = if ($shouldProbeRadio -or $radioEnableAcceptedThisTick) { $currentElapsed } elseif ($lastRadioElapsed -ge 0) { $lastRadioElapsed } else { $currentElapsed }
                            $targetRadioMs = [Math]::Min($baseRadioMs + [long]$effectiveRadioPollMs, $radioEnableDeadlineElapsed)
                            if ($targetRadioMs -le $currentElapsed) {
                                $targetRadioMs = if ($currentElapsed -lt $radioEnableDeadlineElapsed) { [Math]::Min($currentElapsed + [long]$effectiveRadioPollMs, $radioEnableDeadlineElapsed) } else { $radioEnableDeadlineElapsed }
                            }
                            $nextRadioDueMs = $targetRadioMs
                        }
                    } elseif (-not $shouldProbeRadio -and $nextRadioDueMs -le $currentElapsed) {
                        $nextRadioDueMs = $currentElapsed + $radioIntervalMs
                    }
                }
                if (-not $readOnlyThisCheck -and -not $suppressAuth -and $activeAuthCooldownElapsed -gt 0 -and $currentElapsed -ge $activeAuthCooldownElapsed) {
                    $activeAuthCooldownElapsed = [long]0
                }

                $enteredDelayThisTick = ($prevWlanPhase -cne 'WaitingDelay' -and [string]$state.wlanAutoEnablePhase -ceq 'WaitingDelay')
                $isSignificantIteration = $needCampusCheck -or $hasCommand -or $wlanActionTakenThisTick -or $radioDelayReady -or $radioEnableConfirmedThisCheck -or $radioRecoveredToOnThisCheck -or $airplaneRecoveredToOffThisCheck -or $enteredDelayThisTick

                if ($isSignificantIteration) {
                    $iterations++
                    $lastCheckElapsed = $currentElapsed
                    $state.lastCheckUtc = ConvertTo-UtcText $currentTime
                    $state.lastCheckElapsedMs = $lastCheckElapsed

                    if (-not $readOnlyThisCheck -and -not $suppressAuth) {
                        $intervalMs = [long][Math]::Max(1000, [Math]::Round($effectiveConfig.Worker.checkIntervalSeconds * (& $Jitter) * 1000.0))
                        if ($needCampusCheck -or $hasCommand -or $lastCampusElapsed -lt 0) {
                            $lastCampusElapsed = $currentElapsed
                            if ($detection.Kind -eq 'InternetAvailable' -and $stableInternetAvailableCount -ge 2) {
                                # Stable InternetAvailable: throttle campus portal polls to align with internetCheckSeconds.
                                $remainingInternetMs = [Math]::Max($intervalMs, $nextInternetDueMs - $currentElapsed)
                                $nextCampusAuthDueMs = $currentElapsed + $remainingInternetMs
                            } elseif ($authRan -and $auth.Outcome -in @('Accepted', 'AlreadyOnline') -and $state.networkStage -eq 'AuthenticationNeeded') {
                                # Portal accepted/reported online but immediate post-probe has not flipped yet:
                                # follow up promptly instead of waiting up to 30-60 minutes under custom long intervals.
                                $confirmCapMs = if ($manualThisCheck) { 5000L } else { 30000L }
                                $nextCampusAuthDueMs = $currentElapsed + [Math]::Min($intervalMs, $confirmCapMs)
                            } else {
                                $nextCampusAuthDueMs = $currentElapsed + $intervalMs
                            }
                        }
                        $activeAuthCooldownElapsed = [long]0
                        $pendingCooldown = if ($auth.Pending -or $auth.Outcome -in @('Cooldown', 'UnconfirmedBackoff')) { $auth.CooldownUntilUtc } else { '' }
                        if ($pendingCooldown) {
                            $allowed = [DateTime]::Parse($pendingCooldown, [Globalization.CultureInfo]::InvariantCulture,
                                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                            $allowedMs = ($allowed - $currentTime).TotalMilliseconds
                            if ($allowedMs -gt 0) {
                                $activeAuthCooldownElapsed = $currentElapsed + [long][Math]::Ceiling($allowedMs)
                            }
                        }
                    } else {
                        # A read-only Detect or auth-suppressed ReconnectWifi command must NEVER reset or pull forward
                        # a future campus check, nor consume an overdue automatic campus/auth-cooldown check.
                        if ($scheduledCampusDueMs -le $currentElapsed) {
                            $nextCampusAuthDueMs = $currentElapsed + 200L
                        } else {
                            $nextCampusAuthDueMs = $scheduledCampusDueMs
                        }
                        if ($scheduledAuthCooldownMs -gt 0) {
                            if ($scheduledAuthCooldownMs -le $currentElapsed) {
                                $activeAuthCooldownElapsed = $currentElapsed + 200L
                            } else {
                                $activeAuthCooldownElapsed = $scheduledAuthCooldownMs
                            }
                        }
                    }
                    $nextCheckElapsed = & $recomputeNextCheckElapsed
                    $nextCheck = $currentTime.AddMilliseconds([Math]::Max(0, $nextCheckElapsed - $currentElapsed))
                    $state.nextCheckElapsedMs = $nextCheckElapsed
                    $state.nextCheckUtc = ConvertTo-UtcText $nextCheck
                    $state.heartbeatUtc = ConvertTo-UtcText $currentTime
                    $lastHeartbeat = $currentTime
                    $lastHeartbeatElapsed = $currentElapsed
                    $null = & $writeStateIfChanged
                    if ($needCampusCheck -or $hasCommand) {
                        try { Write-CampusLog -Path $LogPath -Component Worker -Event 'NetworkCheck' -Fields @{ status = $detection.Kind; result = $auth.Outcome; submissions = $auth.Submissions; reason = $auth.Reason } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                    }
                } else {
                    $nextCheckElapsed = & $recomputeNextCheckElapsed
                    if ($state.nextCheckElapsedMs -ne $nextCheckElapsed) {
                        $state.nextCheckElapsedMs = $nextCheckElapsed
                        $state.nextCheckUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds([Math]::Max(0, $nextCheckElapsed - $currentElapsed)))
                    }
                    $null = & $writeStateIfChanged
                }
                }
            }

            if ($MaxIterations -gt 0 -and $iterations -ge $MaxIterations) { $stopped = $true; break }
            while (-not $stopped) {
                if (& $StopRequested) { $stopped = $true; break }
                $currentElapsed = & $elapsed
                # Compute earliest monotonic wake across all active & applicable schedulers.
                # Every active deadline uses > 0 (not > $currentElapsed) so sleeping to the exact deadline
                # immediately wakes the outer loop to execute & consume it once.
                $nextCheckElapsed = & $recomputeNextCheckElapsed
                $debounceDeferringNow = ($campusEventDueMs -gt $currentElapsed)
                $nextWakeElapsed = [long]::MaxValue
                $campusWake = if ($debounceDeferringNow -and $nextCampusAuthDueMs -lt $campusEventDueMs) { $campusEventDueMs } else { $nextCampusAuthDueMs }
                if ($campusWake -lt $nextWakeElapsed) { $nextWakeElapsed = $campusWake }
                if ($activeAuthCooldownElapsed -gt 0) {
                    $authWake = if ($debounceDeferringNow -and $activeAuthCooldownElapsed -lt $campusEventDueMs) { $campusEventDueMs } else { $activeAuthCooldownElapsed }
                    if ($authWake -lt $nextWakeElapsed) { $nextWakeElapsed = $authWake }
                }
                if ($nextRadioDueMs -lt $nextWakeElapsed) { $nextWakeElapsed = $nextRadioDueMs }
                if ($nextWifiConnectDueMs -lt $nextWakeElapsed) { $nextWakeElapsed = $nextWifiConnectDueMs }
                if ($effectiveConfig.Worker.reconnectWifi -and $nextWiredBroadbandDueMs -lt $nextWakeElapsed) {
                    $nextWakeElapsed = $nextWiredBroadbandDueMs
                }
                if ($lastRouteKey -eq 'NONE' -and $effectiveConfig.Worker.reconnectWifi) {
                    if ($wlanCooldownUntilElapsed -gt 0) {
                        $wlanWake = if ($debounceDeferringNow -and $wlanCooldownUntilElapsed -lt $campusEventDueMs) { $campusEventDueMs } else { $wlanCooldownUntilElapsed }
                        if ($wlanWake -lt $nextWakeElapsed) { $nextWakeElapsed = $wlanWake }
                    }
                    if ($effectiveConfig.Worker.autoEnableWifiWhenNoBroadband -and $radioEnableCooldownUntilElapsed -gt 0) {
                        $radioCoolWake = if ($debounceDeferringNow -and $radioEnableCooldownUntilElapsed -lt $campusEventDueMs) { $campusEventDueMs } else { $radioEnableCooldownUntilElapsed }
                        if ($radioCoolWake -lt $nextWakeElapsed) { $nextWakeElapsed = $radioCoolWake }
                    }
                }
                if ($internetScheduleActive -and $lastRouteKey -ne '' -and $lastRouteKey -ne 'NONE' -and
                    $lastDetectionKind -in @('AlreadyOnline', 'OnlineExternalFailure', 'InternetAvailable')) {
                    $internetWake = if ($debounceDeferringNow -and $nextInternetDueMs -lt $campusEventDueMs) { $campusEventDueMs } else { $nextInternetDueMs }
                    if ($internetWake -lt $nextWakeElapsed) { $nextWakeElapsed = $internetWake }
                }
                if ($campusEventDueMs -gt 0 -and $campusEventDueMs -lt $nextWakeElapsed) {
                    $nextWakeElapsed = $campusEventDueMs
                }
                if ($radioEventDueMs -gt 0 -and $radioEventDueMs -lt $nextWakeElapsed) {
                    $nextWakeElapsed = $radioEventDueMs
                }
                if ($radioEnableDelayActive -and $radioEnableDelayUntilElapsed -gt 0 -and $radioEnableDelayUntilElapsed -lt $nextWakeElapsed) {
                    $nextWakeElapsed = $radioEnableDelayUntilElapsed
                }
                if ($radioEnablePending -and $radioEnableDeadlineElapsed -gt 0 -and $radioEnableDeadlineElapsed -lt $nextWakeElapsed) {
                    $nextWakeElapsed = $radioEnableDeadlineElapsed
                }

                $waitMs = [int][Math]::Min([int]::MaxValue, $nextWakeElapsed - $currentElapsed)
                if ($waitMs -le 0) {
                    if ($ranWorkThisPass) { break }
                    $waitMs = [Math]::Max(50, [Math]::Min($IdlePollStepMs, 250))
                }
                $chunk = if ($customWait) { [Math]::Min($IdlePollStepMs, $waitMs) } else { [Math]::Min($CommandFallbackPollMs, $waitMs) }
                $signaled = & $WaitForSignal $chunk
                $ranWorkThisPass = $true
                $currentTime = & $Now
                $currentElapsed = & $elapsed
                if (& $StopRequested) { $stopped = $true; break }

                # Always register any dequeued non-Command/non-Config OS or WLAN event FIRST so a co-ready
                # command or config change can never drop an already-dequeued notification.
                $eventWokeLoop = $false
                if ($signaled -and $signaled -notin @('Command', 'Config')) {
                    $eventWokeLoop = $true
                    if ($signaled -in @('Suspend', 'Resume')) { Write-CampusActivity $journal Power $signaled }
                    if ($signaled -ne 'Suspend') {
                        $triggerEvent = $true
                        if ($signaled -eq 'Resume') {
                            $state.lastWakeUtc = if ($null -ne $EventSource -and $EventSource.LastWakeTimeUtc -ne [DateTime]::MinValue) {
                                ConvertTo-UtcText $EventSource.LastWakeTimeUtc
                            } else { ConvertTo-UtcText $currentTime }
                            if (-not $effectiveConfig.Worker.checkAfterResume) { $triggerEvent = $false }
                        }
                        if ($triggerEvent) {
                            if ($signaled -in @('WlanConnecting', 'WlanConnected')) {
                                $connectingBoostUntilElapsed = $currentElapsed + [Math]::Max(15000, [Math]::Min(30000, $effectiveRadioTimeoutMs))
                            }
                            if ($signaled -in @('WlanRadio', 'WlanOperationMode')) {
                                if ($radioEnablePending -and $signaled -eq 'WlanRadio') {
                                    $nextRadioDueMs = $currentElapsed
                                } else {
                                    if ($radioEventStartedMs -lt 0) { $radioEventStartedMs = $currentElapsed }
                                    $radioEventDueMs = $radioEventStartedMs + $debounceWindowMs
                                }
                            } else {
                                # Clear stale detection/network-usage caches on network/WLAN/resume events,
                                # and wait for the bounded debounce window before running probes.
                                $lastState = 'Unknown'
                                $lastDetectionKind = ''
                                $stableInternetAvailableCount = 0
                                $lastInternetElapsed = [long]::MinValue
                                $nextInternetDueMs = [long]::MaxValue
                                $internetScheduleActive = $false
                                $lastNetworkUsage = $null
                                if ($campusEventStartedMs -lt 0) { $campusEventStartedMs = $currentElapsed }
                                $campusEventDueMs = $campusEventStartedMs + $debounceWindowMs
                            }
                        }
                    }
                    $nextCheckElapsed = & $recomputeNextCheckElapsed
                    $state.nextCheckElapsedMs = $nextCheckElapsed
                    $state.nextCheckUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds([Math]::Max(0, $nextCheckElapsed - $currentElapsed)))
                }

                # Low-overhead command check: wake immediately on Command signal, or only when file metadata changes / fallback due.
                $cmdStampIdle = Get-CampusFileStamp $CommandPath
                $newCommandReady = $false
                if ($signaled -eq 'Command') {
                    if ($cmdStampIdle -eq '0') {
                        $forceCommandRead = $true
                        $checkRequested = $true
                        $newCommandReady = $true
                    } else {
                        $lastCommandFallbackMs = $currentElapsed
                        $waitingCommand = Read-CampusWorkerCommand $CommandPath
                        $lastCommandStamp = $cmdStampIdle
                        if ($null -eq $waitingCommand -or [string]$waitingCommand.commandId -ne $lastSeenCommandId) {
                            $forceCommandRead = $true
                            $newCommandReady = $true
                        }
                    }
                } elseif ($cmdStampIdle -ne '0' -and ($cmdStampIdle -cne $lastCommandStamp -or ($currentElapsed - $lastCommandFallbackMs) -ge $CommandFallbackPollMs)) {
                    $lastCommandFallbackMs = $currentElapsed
                    $waitingCommand = Read-CampusWorkerCommand $CommandPath
                    $lastCommandStamp = $cmdStampIdle
                    if ($null -ne $waitingCommand -and [string]$waitingCommand.commandId -ne $lastSeenCommandId) {
                        $forceCommandRead = $true
                        $newCommandReady = $true
                    }
                } elseif ($cmdStampIdle -eq '0') {
                    $lastCommandStamp = '0'
                }

                # Hot-reload wake on Config signal or config metadata change.
                $cfgStampIdle = Get-CampusFileStamp $ConfigPath
                $cfgChangedIdle = ($signaled -eq 'Config' -or ($cfgStampIdle -cne $lastConfigStamp))

                if ($newCommandReady -or $cfgChangedIdle -or $eventWokeLoop) { break }
                # Independent heartbeat under simulated clocks: write ONLY heartbeat.json, NEVER rewrite worker-state.json!
                if ($null -ne $ElapsedMilliseconds -and ($currentElapsed - $lastHeartbeatElapsed) -ge $effectiveHeartbeatMs) {
                    $lastHeartbeat = $currentTime
                    $lastHeartbeatElapsed = $currentElapsed
                    try {
                        Write-CampusHeartbeatFile -HeartbeatPath $heartbeatPath -InstanceId $InstanceId `
                            -HeartbeatIntervalSeconds ([int][Math]::Max(1, [Math]::Round($effectiveHeartbeatMs / 1000.0))) -NowUtc $currentTime
                    } catch { }
                }
            }
        }
        $state.running = $false
        Write-CampusActivity $journal Service Stopped
        $state.heartbeatUtc = ConvertTo-UtcText (& $Now)
        $null = & $writeStateIfChanged -Force
        return [pscustomobject]@{ Outcome = 'Stopped'; InstanceId = $InstanceId; Iterations = $iterations; Submissions = $totalSubmissions }
    } finally {
        if ($null -ne $heartbeatStop) {
            $null = $heartbeatStop.Set()
            if ($null -ne $heartbeatPowerShell) {
                try { $null = $heartbeatPowerShell.EndInvoke($heartbeatHandle) } catch { }
                $heartbeatPowerShell.Dispose()
            }
            $heartbeatStop.Dispose()
        }
        if ($null -ne $heartbeatWake) { $heartbeatWake.Dispose() }
        if ($null -ne $heartbeatRunspace) { $heartbeatRunspace.Dispose() }
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

Export-ModuleMember -Function Invoke-CampusStartupLogin,Start-CampusWorker
