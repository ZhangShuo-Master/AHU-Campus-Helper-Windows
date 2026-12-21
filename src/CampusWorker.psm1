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

function Test-WorkerDetectionOnline {
    param($Detection)
    return ($Detection.State -eq 'Online' -and $Detection.Kind -in @('AlreadyOnline', 'OnlineExternalFailure'))
}

function Get-CampusWlanBackoffMs {
    param([int]$FailureCount)
    $exp = [Math]::Max(0, [Math]::Min(4, $FailureCount - 1))
    return [int][Math]::Min(240000, 60000 * [Math]::Pow(2, $exp))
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
        [string]$ProfileName
    )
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
        [ValidateRange(100, 60000)][int]$HeartbeatIntervalMs = 5000,
        [ValidateRange(0, 100000)][int]$MaxIterations = 0,
        [scriptblock]$WaitForSignal = $null,
        [scriptblock]$StopRequested = $null,
        [scriptblock]$Now = $null,
        [scriptblock]$ElapsedMilliseconds = $null,
        [scriptblock]$Jitter = $null,
        [string]$InstanceId = [Guid]::NewGuid().ToString('N')
    )

    if ($null -eq $Now) { $Now = { [DateTime]::UtcNow } }
    if ($null -eq $WlanReconnector) { $WlanReconnector = [AHU.CampusNetwork.NativeCampusWlanReconnector]::new((Split-Path -Parent $ConfigPath)) }
    $monotonic = [Diagnostics.Stopwatch]::StartNew()
    $elapsed = {
        if ($null -eq $ElapsedMilliseconds) { return $monotonic.ElapsedMilliseconds }
        return [long](& $ElapsedMilliseconds)
    }
    if (-not $CommandPath) { $CommandPath = Join-Path (Split-Path -Parent $StatePath) 'command.json' }
    if (-not $LogPath) { $LogPath = Join-Path (Split-Path -Parent $StatePath) 'campus.log' }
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

    $mutex = [Threading.Mutex]::new($false, $MutexName)
    $owned = $false
    $heartbeatStop = $null
    $heartbeatPowerShell = $null
    $heartbeatHandle = $null
    $heartbeatRunspace = $null
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { return [pscustomobject]@{ Outcome = 'AlreadyRunning'; InstanceId = $InstanceId } }

        # A separate runspace keeps liveness fresh even while a bounded probe is in flight.
        $heartbeatStop = [Threading.ManualResetEvent]::new($false)
        $heartbeatRunspace = [RunspaceFactory]::CreateRunspace()
        $heartbeatRunspace.Open()
        $heartbeatPowerShell = [PowerShell]::Create()
        $null = $heartbeatPowerShell.AddScript({
            param($HeartbeatPath, $StorageModule, $RuntimeScript, $WorkerInstanceId, $StopEvent, $IntervalMs)
            if ([IO.File]::Exists($RuntimeScript)) { . $RuntimeScript }
            Import-Module $StorageModule -Force
            do {
                $heartbeat = [ordered]@{
                    schemaVersion = 1
                    instanceId = $WorkerInstanceId
                    pid = $PID
                    heartbeatUtc = [DateTime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
                }
                try { Write-CampusAtomicJson $HeartbeatPath $heartbeat } catch { }
            } while (-not $StopEvent.WaitOne($IntervalMs))
        }).AddArgument($StatePath + '.heartbeat.json').AddArgument((Join-Path $moduleRoot 'CampusStorage.psm1')).AddArgument((Join-Path $moduleRoot 'Runtime.ps1')).AddArgument($InstanceId).AddArgument($heartbeatStop).AddArgument($HeartbeatIntervalMs)
        $heartbeatHandle = $heartbeatPowerShell.BeginInvoke()

        $started = & $Now
        $processStarted = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime()
        $lastHeartbeat = [DateTime]::MinValue
        $lastHeartbeatElapsed = 0
        $lastCheckElapsed = [long]::MinValue
        $lastInternetElapsed = [long]::MinValue
        $nextCheckElapsed = 0
        $checkRequested = $false
        $debounceUntilElapsed = 0
        $lastState = 'Unknown'
        $lastValidConfig = $null
        $effectiveConfig = New-DefaultCampusConfig
        $configReliable = $false
        $configState = 'Missing'
        $usingLastValid = $false
        $nextCheck = $started
        $wlanLastAttemptElapsed = [long]::MinValue
        $wlanFailures = 0
        $wlanCooldownUntilElapsed = 0
        $lastWlanTargetProfile = ''
        $nextTargetRefresh = 0
        $targetVersion = ''
        $lastAutoEnableOption = $false
        $lastAutoEnableDelaySeconds = 0
        $lastKnownRadioState = 'Unknown'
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
        $manualWlanRateLimitUntilElapsed = 0
        $automaticPaused = $false
        $totalSubmissions = 0
        $stopped = $false
        $state = [ordered]@{
            schemaVersion = 1
            instanceId = $InstanceId
            pid = $PID
            startedUtc = ''
            heartbeatUtc = ''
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

        $iterations = 0
        $state.startedUtc = ConvertTo-UtcText $processStarted
        $state.nextCheckElapsedMs = 0
        $stopped = $false
        $forceManualAuthentication = $false
        $forceManualWlanRetry = $false
        $suppressAuthThisCheck = $false
        $readOnlyCheck = $false
        $nextLogCleanup = 0
        $journal = New-CampusActivity $LogPath
        $pendingCommand = $null
        $lastSeenCommandId = $null
        $seenCommandIds = @{}
        $debounceStartedElapsed = -1
        while (-not $stopped) {
            $currentElapsed = & $elapsed
            $currentTime = & $Now
            $scheduledCheck = $nextCheckElapsed
            $command = Read-CampusWorkerCommand $CommandPath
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
                            'Pause' { $automaticPaused = $true; $state.automaticPaused = $true; $commandOutcome = 'Paused' }
                            'Resume' {
                                $resume = Clear-CampusAuthenticationPause -RecordPath $RecordPath -LockWaitSeconds 5
                                if ($resume.Outcome -in @('Resumed', 'NotPaused')) {
                                    $resumeSnapshot = Get-CampusAuthenticationSnapshot -RecordPath $RecordPath
                                    if ($resumeSnapshot.Paused) { $commandOutcome = 'ResumeFailed' }
                                    else { $automaticPaused = $false; $state.automaticPaused = $false; $commandOutcome = 'Resumed' }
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
                try { Write-WorkerState $StatePath $state } catch { $state.stateWriteFailed = $true }
                try { Write-CampusLog -Path $LogPath -Component Worker -Event 'CommandCompleted' -Fields @{ status = $commandOutcome; result = $command.action } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
                if ($stopped) { break }
            }
            $read = Get-CampusConfig $ConfigPath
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
            $journal.Limit = $effectiveConfig.Logging.maxFileSizeMb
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

            if ($null -ne $pendingCommand -or $checkRequested -or $currentElapsed -ge $nextCheckElapsed) {
                $checkRequested = $false
                $iterations++
                $lastCheckElapsed = $currentElapsed
                $readOnlyThisCheck = $readOnlyCheck
                $readOnlyCheck = $false
                $skipInternet = (-not $readOnlyThisCheck -and $lastState -eq 'Online' -and (($currentElapsed - $lastInternetElapsed) / 1000.0) -lt 180)
                $timeoutMs = [int]($effectiveConfig.Worker.requestTimeoutSeconds * 1000)
                $snapshot = Get-CampusAuthenticationSnapshot -RecordPath $RecordPath
                $detection = Get-CampusNetworkDetection -RouteProvider $RouteProvider -HttpClient $HttpClient `
                    -StatusTimeoutMs $timeoutMs -InternetTimeoutMs $timeoutMs -SkipInternetWhenOnline:$skipInternet -PortalOnly:$forceManualAuthentication
                $source = if ($null -ne $pendingCommand) { 'Manual' } else { 'Auto' }
                $link = if ($detection.Kind -eq 'NoUsableRoute') { 'Down' } elseif ($detection.InterfaceType -eq 71) { 'Wireless' } else { 'Ready' }
                Write-CampusActivity $journal Link $link -Changed
                # An online-only poll cannot establish recovery of internet connectivity.
                $skippedAfterFailure = $detection.Reason -eq 'OnlineExternalProbeSkipped' -and $journal.Seen['Detection'] -eq 'OnlineExternalFailure'
                if (-not $skippedAfterFailure -or $source -eq 'Manual') {
                    Write-CampusActivity $journal Detection $detection.Kind $source -Changed:($source -eq 'Auto')
                }
                if ($detection.Kind -ne 'CandidateForRecheck') { $journal.Seen.Remove('Login') }
                $lastState = $detection.State
                if ($detection.State -eq 'Online' -and $null -ne $detection.ExternalConnectivity) {
                    $lastInternetElapsed = $currentElapsed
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
                $shouldProbeRadio = ($detection.Kind -eq 'NoUsableRoute' -or $manualWlanThisCheck -or
                    $WlanReconnector -isnot [AHU.CampusNetwork.NativeCampusWlanReconnector] -or
                    $RouteProvider -is [AHU.CampusNetwork.WindowsCampusRouteProvider])
                if ($shouldProbeRadio) {
                    $radioProbe = Invoke-CampusWlanRadioProbe -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                    if ($radioProbe.Supported -and $radioProbe.Succeeded) {
                        if ($radioProbe.AirplaneMode -ne 'Unknown' -or $state.wlanAirplaneMode -eq 'Unknown') {
                            $state.wlanAirplaneMode = $radioProbe.AirplaneMode
                        }
                        if ($radioProbe.RadioCredible) {
                            Write-CampusActivity $journal Radio $radioProbe.RadioState -Changed
                            $state.wlanRadioState = $radioProbe.RadioState
                            $manualWlanRadioState = $radioProbe.RadioState
                            if (-not $readOnlyThisCheck) {
                                if ($lastKnownRadioState -in $radioOffStates -and $radioProbe.RadioState -eq 'On') {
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
                        $state.broadbandState = 'None'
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
                        $wlanLastAttemptElapsed = $currentElapsed
                        $manualWlanRateLimitUntilElapsed = $currentElapsed + 5000
                        $state.wlanLastAttemptUtc = ConvertTo-UtcText $currentTime
                        Write-CampusActivity $journal Connect Requested Manual
                        $attempt = Invoke-CampusWlanConnectAttempt -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                        if ($attempt.UsedTemporaryProfile) { Write-CampusActivity $journal WifiTarget Temporary Manual }
                        if ($attempt.RadioState -ne 'Unknown') {
                            $lastKnownRadioState = $attempt.RadioState
                            $state.wlanRadioState = $attempt.RadioState
                            $manualWlanRadioState = $attempt.RadioState
                        }
                        $manualWlanWin32Error = $attempt.Win32Error
                        if ($attempt.Accepted) {
                            $wlanFailures = 0
                            $wlanCooldownUntilElapsed = $currentElapsed + 60000
                            $state.wlanFailures = 0
                            $state.wlanStatus = 'RequestAccepted'
                            $state.wlanReason = 'WlanRequestAcceptedWaitingIp'
                            $state.lastWlanOutcome = 'Connected'
                            $state.wlanNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds(60000))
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
                            $backoffMs = Get-CampusWlanBackoffMs $wlanFailures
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
                    $networkUsage = Invoke-CampusNetworkUsageInspect -NetworkUsageInspector $NetworkUsageInspector -WlanEligible $WlanEligible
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
                        $state.wlanReason = $radioProbe.DetailCode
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
                                $radioEnableFailures++
                                $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures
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
                            $radioEnableFailures++
                            $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures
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
                                    $radioEnableDelayActive = $false
                                    $radioEnableDelayStartElapsed = [long]-1
                                    $radioEnableDelayUntilElapsed = [long]0
                                    $radioEnableDelayCompleted = $true
                                    $radioEnableRequestedElapsed = $currentElapsed
                                    $radioEnableDeadlineElapsed = $currentElapsed + $RadioEnableWaitTimeoutMs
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
                                    $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures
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
                                    $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures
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
                            $radioEnableDelayActive = $false
                            $radioEnableDelayStartElapsed = [long]-1
                            $radioEnableDelayUntilElapsed = [long]0
                            $radioEnableDelayCompleted = $true
                            $radioEnableFailures++
                            $radioBackoffMs = Get-CampusWlanBackoffMs $radioEnableFailures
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
                        } else {
                            $wlanLastAttemptElapsed = $currentElapsed
                            $state.wlanLastAttemptUtc = ConvertTo-UtcText $currentTime
                            Write-CampusActivity $journal Connect Requested
                            $attempt = Invoke-CampusWlanConnectAttempt -WlanReconnector $WlanReconnector -ProfileName $currentTargetProfile
                            if ($attempt.UsedTemporaryProfile) { Write-CampusActivity $journal WifiTarget Temporary }
                            if ($attempt.RadioState -ne 'Unknown') {
                                $lastKnownRadioState = $attempt.RadioState
                                $state.wlanRadioState = $attempt.RadioState
                            }
                            if ($attempt.Accepted) {
                                $wlanFailures = 0
                                $wlanCooldownUntilElapsed = $currentElapsed + 60000
                                $state.wlanFailures = 0
                                $state.wlanStatus = 'RequestAccepted'
                                $state.wlanReason = if ($radioEnableConfirmedThisCheck) { 'RadioEnabledAndConnectRequested' } else { 'WlanRequestAcceptedWaitingIp' }
                                $state.wlanAutoEnablePhase = if ($radioEnableConfirmedThisCheck) { 'RadioOnWaitingConnect' } else { 'Idle' }
                                $state.lastWlanOutcome = 'Connected'
                                $state.wlanNextAttemptUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds(60000))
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
                                $backoffMs = Get-CampusWlanBackoffMs $wlanFailures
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
                    if ($auth.DetectionKind -eq 'InternetAvailable') {
                        $state.networkStage = 'ExternalAvailable'
                        $state.lastDetectionKind = $auth.DetectionKind
                        Write-CampusActivity $journal Detection InternetAvailable $source -Changed
                    } elseif ($auth.Outcome -eq 'ConfirmedOnline') {
                        $state.networkStage = 'Online'
                        $state.lastDetectionKind = $auth.DetectionKind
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
                $intervalMs = [int]($effectiveConfig.Worker.checkIntervalSeconds * (& $Jitter) * 1000)
                $nextCheckElapsed = $currentElapsed + [Math]::Max(1000, $intervalMs)
                $debounceStartedElapsed = -1
                $debounceUntilElapsed = 0
                # A read-only command must not postpone an already scheduled automatic check.
                if ($readOnlyThisCheck -or $suppressAuth) {
                    # Run an overdue poll separately after publishing the command ACK.
                    $resumeAt = if ($scheduledCheck -gt $currentElapsed) { $scheduledCheck } else { $currentElapsed + 200 }
                    $nextCheckElapsed = [Math]::Min([long]$nextCheckElapsed, [long]$resumeAt)
                }
                $pendingCooldown = if ($auth.Pending -or $auth.Outcome -in @('Cooldown', 'UnconfirmedBackoff')) { $auth.CooldownUntilUtc } else { '' }
                if ($pendingCooldown) {
                    $allowed = [DateTime]::Parse($pendingCooldown, [Globalization.CultureInfo]::InvariantCulture,
                        [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                    $allowedMs = ($allowed - $currentTime).TotalMilliseconds
                    if ($allowedMs -gt 0 -and ($currentElapsed + $allowedMs) -lt $nextCheckElapsed) {
                        $nextCheckElapsed = $currentElapsed + [long][Math]::Ceiling($allowedMs)
                    }
                }
                if ($radioEnablePending) {
                    $remainingRadioMs = $radioEnableDeadlineElapsed - $currentElapsed
                    $radioPollMs = if ($remainingRadioMs -le 0) { 200 } else { [Math]::Min($RadioEnablePollIntervalMs, $remainingRadioMs) }
                    if (($currentElapsed + $radioPollMs) -lt $nextCheckElapsed) {
                        $nextCheckElapsed = $currentElapsed + $radioPollMs
                    }
                }
                if ($radioEnableDelayActive) {
                    $delayTargetElapsed = if ($radioEnableDelayUntilElapsed -gt $currentElapsed) { $radioEnableDelayUntilElapsed } else { $currentElapsed + 2000 }
                    if ($delayTargetElapsed -lt $nextCheckElapsed) {
                        $nextCheckElapsed = $delayTargetElapsed
                    }
                }
                $nextCheck = $currentTime.AddMilliseconds([Math]::Max(0, $nextCheckElapsed - $currentElapsed))
                $state.nextCheckElapsedMs = $nextCheckElapsed
                $state.nextCheckUtc = ConvertTo-UtcText $nextCheck
                $state.heartbeatUtc = ConvertTo-UtcText $currentTime
                $lastHeartbeat = $currentTime
                $lastHeartbeatElapsed = $currentElapsed
                try { Write-WorkerState $StatePath $state } catch { $state.stateWriteFailed = $true }
                try { Write-CampusLog -Path $LogPath -Component Worker -Event 'NetworkCheck' -Fields @{ status = $detection.Kind; result = $auth.Outcome; submissions = $auth.Submissions; reason = $auth.Reason } -MaxFileSizeMb $effectiveConfig.Logging.maxFileSizeMb } catch { }
            }

            if ($MaxIterations -gt 0 -and $iterations -ge $MaxIterations) { $stopped = $true; break }
            while (-not $stopped) {
                $currentElapsed = & $elapsed
                $waitMs = [int][Math]::Min([int]::MaxValue, $nextCheckElapsed - $currentElapsed)
                if ($waitMs -le 0) { break }
                if (& $StopRequested) { $stopped = $true; break }
                $chunk = [Math]::Min(100, $waitMs)
                $signaled = & $WaitForSignal $chunk
                $currentTime = & $Now
                $currentElapsed = & $elapsed
                if (& $StopRequested) { $stopped = $true; break }
                $waitingCommand = Read-CampusWorkerCommand $CommandPath
                if ($null -ne $waitingCommand -and [string]$waitingCommand.commandId -ne $lastSeenCommandId) {
                    break
                }
                if ($signaled -eq 'Command') {
                    $checkRequested = $true
                    break
                }
                if ($signaled) {
                    if ($signaled -in @('Suspend', 'Resume')) { Write-CampusActivity $journal Power $signaled }
                    if ($signaled -ne 'Suspend') {
                        if ($signaled -eq 'Resume') {
                            $state.lastWakeUtc = if ($null -ne $EventSource -and $EventSource.LastWakeTimeUtc -ne [DateTime]::MinValue) {
                                ConvertTo-UtcText $EventSource.LastWakeTimeUtc
                            } else { ConvertTo-UtcText $currentTime }
                            if (-not $effectiveConfig.Worker.checkAfterResume) { $signaled = $null }
                        }
                        if ($signaled) {
                            if ($debounceStartedElapsed -lt 0) { $debounceStartedElapsed = $currentElapsed }
                            $debounceUntilElapsed = $debounceStartedElapsed + 2500
                        }
                    }
                    if ($debounceUntilElapsed -gt $currentElapsed -and $debounceUntilElapsed -lt $nextCheckElapsed) {
                        $nextCheckElapsed = $debounceUntilElapsed
                        $state.nextCheckElapsedMs = $nextCheckElapsed
                        $state.nextCheckUtc = ConvertTo-UtcText ($currentTime.AddMilliseconds($nextCheckElapsed - $currentElapsed))
                    }
                    break
                }
                if (($currentElapsed - $lastHeartbeatElapsed) -ge $HeartbeatIntervalMs) {
                    $state.heartbeatUtc = ConvertTo-UtcText $currentTime
                    $lastHeartbeat = $currentTime
                    $lastHeartbeatElapsed = $currentElapsed
                    try { Write-WorkerState $StatePath $state } catch { $state.stateWriteFailed = $true }
                }
            }
        }
        $state.running = $false
        Write-CampusActivity $journal Service Stopped
        $state.heartbeatUtc = ConvertTo-UtcText (& $Now)
        try { Write-WorkerState $StatePath $state } catch { $state.stateWriteFailed = $true }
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
        if ($null -ne $heartbeatRunspace) { $heartbeatRunspace.Dispose() }
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

Export-ModuleMember -Function Invoke-CampusStartupLogin,Start-CampusWorker
