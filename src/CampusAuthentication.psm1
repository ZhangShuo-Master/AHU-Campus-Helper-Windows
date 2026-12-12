Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$moduleRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $moduleRoot 'CampusDetection.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusNetwork.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusStorage.psm1') -Force
Import-Module (Join-Path $moduleRoot 'CampusConfig.psm1') -Force

function New-AuthRecord {
    return [pscustomobject]@{
        schemaVersion = 1
        attemptId = ''
        pending = $false
        lastAttemptUtc = ''
        cooldownUntilUtc = ''
        credentialVersion = ''
        configVersion = ''
        outcome = 'None'
        consecutiveFailures = 0
        paused = $false
        pauseCredentialVersion = ''
        lastReason = 'None'
        clockRollbackCorrected = $false
    }
}

function Test-AuthInteger {
    param($Value, [int]$Minimum, [int]$Maximum)

    if ($Value -isnot [byte] -and $Value -isnot [sbyte] -and $Value -isnot [int16] -and
        $Value -isnot [uint16] -and $Value -isnot [int] -and $Value -isnot [uint32] -and
        $Value -isnot [int64] -and $Value -isnot [uint64]) { return $false }
    return ([decimal]$Value -ge $Minimum -and [decimal]$Value -le $Maximum)
}

function Test-AuthRecord {
    param($Record)

    if ($null -eq $Record -or $Record -isnot [System.Management.Automation.PSCustomObject]) { return $false }
    if ($Record.schemaVersion -ne 1 -or $Record.pending -isnot [bool] -or $Record.paused -isnot [bool]) { return $false }
    if ($null -ne $Record.PSObject.Properties['clockRollbackCorrected'] -and
        $Record.clockRollbackCorrected -isnot [bool]) { return $false }
    if (-not (Test-AuthInteger $Record.consecutiveFailures 0 ([int]::MaxValue))) { return $false }
    foreach ($name in @('attemptId', 'credentialVersion', 'configVersion', 'outcome', 'pauseCredentialVersion', 'lastReason')) {
        if ($null -eq $Record.PSObject.Properties[$name] -or $Record.$name -isnot [string]) { return $false }
    }
    if ($Record.outcome -notin @('None', 'Pending', 'Accepted', 'AlreadyOnline', 'ConfirmedOnline', 'Rejected',
        'Unconfirmed', 'CredentialUpdated', 'Resumed')) { return $false }
    if ($Record.lastReason -notmatch '^[A-Za-z]{1,48}$') { return $false }
    $parsedGuid = [Guid]::Empty
    if ($Record.attemptId -and -not [Guid]::TryParse($Record.attemptId, [ref]$parsedGuid)) { return $false }
    foreach ($name in @('lastAttemptUtc', 'cooldownUntilUtc')) {
        if ($Record.$name -is [DateTime]) {
            if ($Record.$name.Kind -ne [DateTimeKind]::Utc) { return $false }
        } elseif ($Record.$name -is [string] -and $Record.$name) {
            $parsed = [DateTime]::MinValue
            if (-not [DateTime]::TryParse($Record.$name, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed) -or $parsed.Kind -ne [DateTimeKind]::Utc) { return $false }
        } elseif (-not [string]::IsNullOrEmpty([string]$Record.$name)) {
            return $false
        }
    }
    foreach ($name in @('credentialVersion', 'pauseCredentialVersion')) {
        if ($Record.$name -and $Record.$name -notmatch '^[0-9a-f]{64}$') { return $false }
    }
    if ($Record.configVersion -and $Record.configVersion -ne 'default' -and
        $Record.configVersion -notmatch '^[0-9a-f]{64}$') { return $false }
    return $true
}

function Read-AuthRecord {
    param([string]$Path)

    if (-not [IO.File]::Exists($Path)) {
        return [pscustomobject]@{ State = 'New'; Record = (New-AuthRecord) }
    }
    try {
        $record = Read-CampusJson $Path
        if (-not (Test-AuthRecord $record)) { throw 'Invalid record.' }
        $safeRecord = New-AuthRecord
        foreach ($name in @('schemaVersion', 'attemptId', 'pending', 'lastAttemptUtc', 'cooldownUntilUtc',
            'credentialVersion', 'configVersion', 'outcome', 'consecutiveFailures', 'paused',
            'pauseCredentialVersion', 'lastReason', 'clockRollbackCorrected')) {
            if ($null -ne $record.PSObject.Properties[$name]) { $safeRecord.$name = $record.$name }
        }
        foreach ($name in @('lastAttemptUtc', 'cooldownUntilUtc')) {
            if ($safeRecord.$name -is [DateTime]) {
                $safeRecord.$name = $safeRecord.$name.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            }
        }
        return [pscustomobject]@{ State = 'Valid'; Record = $safeRecord }
    } catch {
        return [pscustomobject]@{ State = 'Corrupt'; Record = $null }
    }
}

function Write-AuthRecord {
    param([string]$Path, $Record)
    Write-CampusAtomicJson $Path $Record
}

function Get-AuthFileHash {
    param([string]$Path)
    Get-CampusFileHash $Path
}

function Get-AuthConfig {
    param([string]$Path)

    $read = Get-CampusConfig $Path
    if ($read.State -in @('Invalid', 'Unreadable')) {
        return [pscustomobject]@{ Valid = $false; State = $read.State; Config = $null; Version = '' }
    }
    $config = [pscustomobject]@{
        schemaVersion = 1
        cooldownSeconds = 15
        retryBaseSeconds = $read.Worker.retryBaseSeconds
        retryMaxSeconds = $read.Worker.retryMaxSeconds
        requestTimeoutSeconds = $read.Worker.requestTimeoutSeconds
    }
    return [pscustomobject]@{
        Valid = $true; State = $read.State; Config = $config; Version = $read.Version
        Enabled = $read.Worker.enabled; Reliable = ($read.State -eq 'Valid')
    }
}

function Get-AuthRetrySeconds {
    param($Config, [int]$Failures, [string]$DetectionKind = '')

    if ($Failures -le 0 -or $DetectionKind -eq 'Unknown') { return [int]$Config.cooldownSeconds }
    $exponent = [Math]::Min(20, $Failures - 1)
    return [int][Math]::Min([double]$Config.retryMaxSeconds,
        [double]$Config.retryBaseSeconds * [Math]::Pow(2, $exponent))
}

function ConvertTo-UtcText {
    param([DateTime]$Value)
    return $Value.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
}

function New-AuthResult {
    param([string]$Outcome = 'Unknown', [int]$Submissions = 0)
    return [pscustomobject]@{
        Outcome = $Outcome
        Submissions = $Submissions
        SubmittedUtc = $null
        RecordState = 'Unknown'
        Pending = $false
        Paused = $false
        CooldownUntilUtc = ''
        CredentialVersion = ''
        DetectionKind = ''
        Reason = ''
    }
}

function Test-DetectionConfirmedOnline {
    param($Detection)

    # State is populated before address/route validation; only final validated kinds are confirmation.
    return ($Detection.State -eq 'Online' -and
        $Detection.Kind -in @('AlreadyOnline', 'OnlineExternalFailure'))
}

function Test-AuthRouteMatches {
    param($Route, $Detection)

    $source = $null
    return ($null -ne $Route -and $Route.InterfaceIndex -eq $Detection.InterfaceIndex -and
        $Route.InterfaceName -eq $Detection.InterfaceName -and $Route.OperationalStatus -eq 1 -and
        $Route.IsPhysicalAdapter -and [Net.IPAddress]::TryParse([string]$Route.SourceIPv4, [ref]$source) -and
        $source.ToString() -eq $Detection.SourceIPv4)
}

function Invoke-CampusAuthentication {
    [CmdletBinding()]
    param(
        [string]$ConfigPath,
        [string]$CredentialPath,
        [string]$RecordPath,
        [AHU.CampusNetwork.ICampusRouteProvider]$RouteProvider,
        [AHU.CampusNetwork.ICampusHttpClient]$HttpClient,
        [string]$MutexName = 'Local\CampusAutoLogin-172-16-253-3',
        [ValidateRange(0, 120)][int]$LockWaitSeconds = 0,
        [ValidateRange(1, 60000)][int]$StatusTimeoutMs = 8000,
        [ValidateRange(1, 60000)][int]$InternetTimeoutMs = 5000,
        [ValidateSet('Startup', 'Worker', 'Manual')][string]$EntryPoint = 'Manual',
        [switch]$RequireCandidate,
        [switch]$ExplicitResume,
        [scriptblock]$RemainingBudgetMs = $null,
        [scriptblock]$Clock = $null
    )

    if ($null -eq $Clock) { $Clock = { [DateTime]::UtcNow } }
    $getRemainingBudget = {
        if ($null -eq $RemainingBudgetMs) { return [int]::MaxValue }
        return [int](& $RemainingBudgetMs)
    }

    $mutex = $null
    $owned = $false
    $credential = $null
    $url = $null
    $fields = $null
    $result = New-AuthResult
    try {
        $remainingBeforeLock = & $getRemainingBudget
        if ($remainingBeforeLock -le 0) {
            $result.Outcome = 'BudgetExhausted'
            $result.Reason = 'AuthenticationBudgetExhausted'
            return $result
        }
        $mutex = [Threading.Mutex]::new($false, $MutexName)
        $lockBudget = [Math]::Min([int]($LockWaitSeconds * 1000), $remainingBeforeLock)
        try { $owned = $mutex.WaitOne($lockBudget) }
        catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) {
            $result.Outcome = 'LockBusy'
            $result.Reason = 'AuthenticationLockBusy'
            return $result
        }

        $recordRead = Read-AuthRecord $RecordPath
        $result.RecordState = $recordRead.State
        if ($recordRead.State -eq 'Corrupt') {
            $result.Outcome = 'RecordCorrupt'
            $result.Reason = 'AuthenticationRecordCorrupt'
            return $result
        }
        $record = $recordRead.Record
        if ($ExplicitResume -and $record.paused) {
            $record.paused = $false
            $record.pauseCredentialVersion = ''
            $record.outcome = 'Resumed'
            $record.lastReason = 'ExplicitResume'
            $record.cooldownUntilUtc = ''
            try { Write-AuthRecord $RecordPath $record } catch {
                $result.Outcome = 'RecordUnavailable'
                $result.Reason = 'AuthenticationRecordWriteFailed'
                return $result
            }
        }
        $configRead = Get-AuthConfig $ConfigPath
        if (-not $configRead.Valid) {
            $result.Outcome = if ($configRead.State -eq 'Unreadable') { 'ConfigUnreadable' } else { 'ConfigInvalid' }
            $result.Reason = 'AuthenticationConfigUnavailable'
            return $result
        }
        $config = $configRead.Config
        if ($EntryPoint -eq 'Worker' -and (-not $configRead.Reliable -or -not $configRead.Enabled)) {
            $result.Outcome = if ($configRead.Reliable) { 'WorkerDisabled' } else { 'ConfigUnreliable' }
            $result.Reason = 'WorkerPolicyDisabled'
            return $result
        }
        $now = (& $Clock)
        $cooldownUntil = [DateTime]::MinValue
        if ($record.cooldownUntilUtc) {
            $cooldownUntil = [DateTime]::Parse($record.cooldownUntilUtc, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        }
        $lastAttempt = [DateTime]::MinValue
        if ($record.lastAttemptUtc) {
            $lastAttempt = [DateTime]::Parse($record.lastAttemptUtc, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        }
        if (-not $record.clockRollbackCorrected -and
            (($cooldownUntil -gt $now.AddSeconds($config.retryMaxSeconds)) -or
             ($lastAttempt -gt $now -and $cooldownUntil -gt $now))) {
            $cooldownUntil = $now.AddSeconds($config.retryMaxSeconds)
            $record.cooldownUntilUtc = ConvertTo-UtcText $cooldownUntil
            $record.clockRollbackCorrected = $true
            $record.lastReason = 'ClockRollbackClamped'
            try { Write-AuthRecord $RecordPath $record } catch {
                $result.Outcome = 'RecordUnavailable'
                $result.Reason = 'AuthenticationRecordWriteFailed'
                return $result
            }
        }

        $credentialVersion = ''
        if ([IO.File]::Exists($CredentialPath)) {
            try { $credentialVersion = Get-AuthFileHash $CredentialPath }
            catch {
                $result.Outcome = 'CredentialUnavailable'
                $result.Reason = 'CredentialVersionUnavailable'
                return $result
            }
        }
        if ($record.paused -and $credentialVersion -and $credentialVersion -ne $record.pauseCredentialVersion) {
            $record.paused = $false
            $record.pauseCredentialVersion = ''
            $record.outcome = 'CredentialUpdated'
            $record.lastReason = 'CredentialVersionChanged'
            try { Write-AuthRecord $RecordPath $record } catch {
                $result.Outcome = 'RecordUnavailable'
                $result.Reason = 'AuthenticationRecordWriteFailed'
                return $result
            }
        }
        if ($record.paused) {
            $result.Outcome = 'Paused'
            $result.Paused = $true
            $result.CredentialVersion = $credentialVersion
            $result.Reason = 'AuthenticationPaused'
            return $result
        }

        $remainingBeforeProbe = & $getRemainingBudget
        if ($remainingBeforeProbe -le 0) {
            $result.Outcome = 'BudgetExhausted'
            $result.Reason = 'AuthenticationBudgetExhausted'
            return $result
        }
        $probeTimeout = [Math]::Max(1, [Math]::Min([Math]::Min($StatusTimeoutMs, $InternetTimeoutMs),
            [int]($remainingBeforeProbe / 2)))
        $detection = Get-CampusNetworkDetection -RouteProvider $RouteProvider -HttpClient $HttpClient `
            -StatusTimeoutMs $probeTimeout -InternetTimeoutMs $probeTimeout -SkipInternetWhenOnline
        $result.DetectionKind = $detection.Kind
        $result.CredentialVersion = $credentialVersion
        if (Test-DetectionConfirmedOnline $detection) {
            if ($record.pending) {
                $record.pending = $false
                $record.outcome = 'ConfirmedOnline'
                $record.lastReason = 'PendingAttemptConfirmedOnline'
                $record.consecutiveFailures = 0
                try { Write-AuthRecord $RecordPath $record } catch {
                    $result.Outcome = 'RecordUnavailable'
                    $result.Reason = 'AuthenticationRecordWriteFailed'
                    return $result
                }
            }
            $result.Outcome = 'ConfirmedOnline'
            $result.Pending = $record.pending
            $result.Paused = $record.paused
            $result.Reason = 'PortalAlreadyOnline'
            return $result
        }
        if ($detection.Kind -ne 'CandidateForRecheck') {
            $result.Outcome = 'DetectionSkipped'
            $result.Pending = $record.pending
            $result.Paused = $record.paused
            $result.Reason = $detection.Reason
            return $result
        }
        if ($record.pending) {
            if ($cooldownUntil -gt $now) {
                $result.Outcome = 'UnconfirmedCooldown'
                $result.Pending = $true
                $result.CooldownUntilUtc = $record.cooldownUntilUtc
                $result.Reason = 'PendingAttemptCooldown'
                return $result
            }
            # The short confirmation window has elapsed with offline evidence: back off, never resend here.
            $delay = Get-AuthRetrySeconds $config $record.consecutiveFailures $detection.Kind
            $record.pending = $false
            $record.outcome = 'Unconfirmed'
            $record.lastReason = 'UnconfirmedOfflineBackoff'
            $record.cooldownUntilUtc = ConvertTo-UtcText ($now.AddSeconds($delay))
            try { Write-AuthRecord $RecordPath $record } catch {
                $result.Outcome = 'RecordUnavailable'
                $result.Reason = 'AuthenticationRecordWriteFailed'
                return $result
            }
            $result.Outcome = 'UnconfirmedBackoff'
            $result.Pending = $false
            $result.CooldownUntilUtc = $record.cooldownUntilUtc
            $result.Reason = 'UnconfirmedOfflineBackoff'
            return $result
        }
        if ($cooldownUntil -gt $now) {
            $result.Outcome = 'Cooldown'
            $result.Pending = $record.pending
            $result.CooldownUntilUtc = $record.cooldownUntilUtc
            $result.Reason = 'SubmissionCooldown'
            return $result
        }
        if (-not $credentialVersion) {
            $result.Outcome = 'CredentialUnavailable'
            $result.Reason = 'CredentialMissing'
            return $result
        }

        try {
            $credential = Import-Clixml -LiteralPath $CredentialPath
            if ($credential -isnot [Management.Automation.PSCredential] -or [string]::IsNullOrWhiteSpace($credential.UserName)) {
                throw 'Invalid credential.'
            }
        } catch {
            $result.Outcome = 'CredentialUnavailable'
            $result.Reason = 'CredentialInvalid'
            return $result
        }
        try {
            $loadedCredentialVersion = Get-AuthFileHash $CredentialPath
        } catch { $loadedCredentialVersion = '' }
        if ($loadedCredentialVersion -ne $credentialVersion) {
            $result.Outcome = 'CredentialChanged'
            $result.Reason = 'CredentialChangedDuringRead'
            return $result
        }

        try {
            $clientMac = $detection.ClientMac
            if (-not $clientMac) { $clientMac = '000000000000' }
            $fields = [ordered]@{
                c = 'Portal'; a = 'login'; callback = 'campusCheck'; login_method = '1'
                user_account = $credential.UserName
                user_password = $credential.GetNetworkCredential().Password
                wlan_user_ip = $detection.ClientIPv4
                wlan_user_ipv6 = ''
                wlan_user_mac = $clientMac
                wlan_ac_ip = ''; wlan_ac_name = ''; jsVersion = '3.3.2'
            }
            $url = 'http://172.16.253.3:801/eportal/?' + (ConvertTo-PortalQuery $fields)
        } catch {
            $result.Outcome = 'LocalError'
            $result.Reason = 'LoginRequestConstructionFailed'
            return $result
        } finally {
            if ($null -ne $fields) { $fields.Clear() }
        }

        try {
            if (-not (Test-AuthRouteMatches ($RouteProvider.GetRoute()) $detection)) {
                $result.Outcome = 'DetectionSkipped'
                $result.DetectionKind = 'RouteChanged'
                $result.Reason = 'RouteChangedBeforeSubmission'
                return $result
            }
        } catch {
            $result.Outcome = 'DetectionSkipped'
            $result.DetectionKind = 'RouteChanged'
            $result.Reason = 'RouteQueryFailedBeforeSubmission'
            return $result
        }

        $remainingBeforeAttempt = & $getRemainingBudget
        if ($remainingBeforeAttempt -le 0) {
            $result.Outcome = 'BudgetExhausted'
            $result.Reason = 'AuthenticationBudgetExhausted'
            return $result
        }
        if ($EntryPoint -eq 'Worker') {
            $currentPolicy = Get-AuthConfig $ConfigPath
            if (-not $currentPolicy.Reliable -or -not $currentPolicy.Enabled) {
                $result.Outcome = if ($currentPolicy.Reliable) { 'WorkerDisabled' } else { 'ConfigUnreliable' }
                $result.Reason = 'WorkerPolicyDisabledBeforeSend'
                return $result
            }
        }
        $attemptTime = (& $Clock)
        $record.attemptId = [Guid]::NewGuid().ToString('N')
        $record.pending = $true
        $record.lastAttemptUtc = ConvertTo-UtcText $attemptTime
        $record.cooldownUntilUtc = ConvertTo-UtcText $attemptTime.AddSeconds($config.cooldownSeconds)
        $record.credentialVersion = $credentialVersion
        $record.configVersion = $configRead.Version
        $record.outcome = 'Pending'
        $record.lastReason = 'AttemptRecorded'
        $record.clockRollbackCorrected = $false
        # A crash after this durable pending record must conservatively block immediate resubmission.
        try { Write-AuthRecord $RecordPath $record } catch {
            $result.Outcome = 'RecordUnavailable'
            $result.Reason = 'AuthenticationRecordWriteFailed'
            return $result
        }

        try {
            $routeStillMatches = Test-AuthRouteMatches ($RouteProvider.GetRoute()) $detection
        } catch { $routeStillMatches = $false }
        if (-not $routeStillMatches) {
            $record.pending = $false
            $record.outcome = 'None'
            $record.lastReason = 'RouteChangedBeforeSubmission'
            $record.cooldownUntilUtc = ''
            try { Write-AuthRecord $RecordPath $record } catch {
                $result.Outcome = 'RecordUnavailable'
                $result.Reason = 'AuthenticationRecordWriteFailed'
                return $result
            }
            $result.Outcome = 'DetectionSkipped'
            $result.DetectionKind = 'RouteChanged'
            $result.Pending = $false
            $result.Reason = 'RouteChangedBeforeSubmission'
            return $result
        }

        $result.RecordState = 'Valid'
        $result.Pending = $true
        $result.CooldownUntilUtc = $record.cooldownUntilUtc
        $result.Paused = $record.paused
        $loginFailure = $false
        try {
            $remainingBeforeSend = & $getRemainingBudget
            if ($remainingBeforeSend -le 0) {
                $record.pending = $false
                $record.outcome = 'None'
                $record.lastReason = 'BudgetExhaustedBeforeSend'
                $record.cooldownUntilUtc = ''
                try { Write-AuthRecord $RecordPath $record } catch { }
                $result.Outcome = 'BudgetExhausted'
                $result.Pending = $false
                $result.Reason = 'AuthenticationBudgetExhausted'
                return $result
            }
            $loginTimeoutMs = [Math]::Max(1, [Math]::Min([int]($config.requestTimeoutSeconds * 1000), $remainingBeforeSend))
            $result.Submissions = 1
            $result.SubmittedUtc = [DateTime]::UtcNow
            $replyBytes = $HttpClient.GetBytes([uri]$url, [TimeSpan]::FromMilliseconds($loginTimeoutMs), [Net.IPAddress]::Parse($detection.SourceIPv4))
            $loginResult = Get-PortalLoginResult -Text ([Text.Encoding]::GetEncoding(936).GetString($replyBytes))
        } catch {
            $loginFailure = $true
        } finally {
            $url = $null
            $fields = $null
            $credential = $null
        }

        if (-not $loginFailure) {
            if ($loginResult.Classification -in @('Accepted', 'AlreadyOnline')) {
                $record.pending = $false
                $record.outcome = $loginResult.Classification
                $record.lastReason = $loginResult.Classification
                $record.consecutiveFailures = 0
                $record.cooldownUntilUtc = ConvertTo-UtcText ((& $Clock).AddSeconds($config.cooldownSeconds))
                try { Write-AuthRecord $RecordPath $record } catch {
                    $result.Outcome = 'RecordWriteFailedAfterSubmission'
                    $result.Reason = 'AuthenticationResultWriteFailed'
                    return $result
                }
                $result.Outcome = $loginResult.Classification
                $result.Pending = $false
                $result.CooldownUntilUtc = $record.cooldownUntilUtc
                $result.Reason = $loginResult.Classification
                return $result
            }
            if ($loginResult.Classification -eq 'Rejected') {
                $record.pending = $false
                $record.outcome = 'Rejected'
                $record.lastReason = 'Rejected'
                $record.paused = $true
                $record.pauseCredentialVersion = $credentialVersion
                $record.consecutiveFailures = 0
                $record.cooldownUntilUtc = ''
                try { Write-AuthRecord $RecordPath $record } catch {
                    $result.Outcome = 'RecordWriteFailedAfterSubmission'
                    $result.Reason = 'AuthenticationResultWriteFailed'
                    return $result
                }
                $result.Outcome = 'Rejected'
                $result.Paused = $true
                $result.CooldownUntilUtc = ''
                $result.Reason = 'Rejected'
                return $result
            }
        }

        # A sent request with no decisive reply is resolved by status only, never by immediate resubmission.
        $remainingAfterSend = & $getRemainingBudget
        if ($remainingAfterSend -le 0) {
            $result.Outcome = 'UnconfirmedCooldown'
            $result.Pending = $true
            $result.CooldownUntilUtc = $record.cooldownUntilUtc
            $result.Reason = 'ConfirmationBudgetExhausted'
            return $result
        }
        $postProbeTimeout = [Math]::Max(1, [Math]::Min([Math]::Min($StatusTimeoutMs, $InternetTimeoutMs),
            [int]($remainingAfterSend / 2)))
        $postDetection = Get-CampusNetworkDetection -RouteProvider $RouteProvider -HttpClient $HttpClient `
            -StatusTimeoutMs $postProbeTimeout -InternetTimeoutMs $postProbeTimeout -SkipInternetWhenOnline
        $record.consecutiveFailures++
        if (Test-DetectionConfirmedOnline $postDetection) {
            $record.pending = $false
            $record.outcome = 'ConfirmedOnline'
            $record.lastReason = 'UnconfirmedReplyConfirmedOnline'
            $record.consecutiveFailures = 0
            $result.Outcome = 'ConfirmedOnline'
            $result.Pending = $false
        } else {
            $delay = [int]$config.cooldownSeconds
            $record.pending = $true
            $record.outcome = 'Unconfirmed'
            $record.lastReason = 'UnconfirmedReply'
            $record.cooldownUntilUtc = ConvertTo-UtcText ((& $Clock).AddSeconds($delay))
            $result.Outcome = if ($postDetection.State -eq 'Unknown') { 'UnconfirmedStatusUnknown' } else { 'UnconfirmedCooldown' }
            $result.Pending = $true
        }
        try { Write-AuthRecord $RecordPath $record } catch {
            $result.Outcome = 'RecordWriteFailedAfterSubmission'
            $result.Reason = 'AuthenticationResultWriteFailed'
            return $result
        }
        $result.CooldownUntilUtc = $record.cooldownUntilUtc
        $result.Paused = $record.paused
        $result.DetectionKind = $postDetection.Kind
        $result.Reason = 'UnconfirmedReply'
        return $result
    } finally {
        $url = $null
        $fields = $null
        $credential = $null
        if ($owned) { $mutex.ReleaseMutex() }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}

function Get-CampusAuthenticationSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RecordPath,
        [string]$MutexName = 'Local\CampusAutoLogin-172-16-253-3'
    )

    $mutex = [Threading.Mutex]::new($false, $MutexName)
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { return [pscustomobject]@{ State = 'Busy'; AttemptId = ''; Pending = $false; Paused = $false; CooldownUntilUtc = ''; Outcome = 'LockBusy' } }
        $read = Read-AuthRecord $RecordPath
        if ($read.State -eq 'Corrupt') {
            return [pscustomobject]@{ State = 'Corrupt'; AttemptId = ''; Pending = $false; Paused = $false; CooldownUntilUtc = ''; Outcome = 'RecordCorrupt' }
        }
        return [pscustomobject]@{
            State = $read.State; AttemptId = $read.Record.attemptId; Pending = $read.Record.pending; Paused = $read.Record.paused
            CooldownUntilUtc = $read.Record.cooldownUntilUtc; Outcome = $read.Record.outcome
        }
    } finally {
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Confirm-CampusAuthenticationOnline {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RecordPath,
        [Parameter(Mandatory)][string]$ExpectedAttemptId,
        [string]$MutexName = 'Local\CampusAutoLogin-172-16-253-3',
        [scriptblock]$Clock = $null
    )

    if ($null -eq $Clock) { $Clock = { [DateTime]::UtcNow } }
    $mutex = [Threading.Mutex]::new($false, $MutexName)
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { return [pscustomobject]@{ Outcome = 'LockBusy'; Updated = $false } }
        $read = Read-AuthRecord $RecordPath
        if ($read.State -eq 'Corrupt') { return [pscustomobject]@{ Outcome = 'RecordCorrupt'; Updated = $false } }
        if (-not $read.Record.pending -or $read.Record.attemptId -ne $ExpectedAttemptId) {
            return [pscustomobject]@{ Outcome = 'RecordChanged'; Updated = $false }
        }
        $record = $read.Record
        $record.pending = $false
        $record.outcome = 'ConfirmedOnline'
        $record.lastReason = 'PendingAttemptConfirmedOnline'
        $record.consecutiveFailures = 0
        $record.cooldownUntilUtc = ConvertTo-UtcText ((& $Clock).AddSeconds(15))
        try { Write-AuthRecord $RecordPath $record }
        catch { return [pscustomobject]@{ Outcome = 'RecordUnavailable'; Updated = $false } }
        return [pscustomobject]@{ Outcome = 'ConfirmedOnline'; Updated = $true }
    } finally {
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Clear-CampusAuthenticationPause {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RecordPath,
        [string]$MutexName = 'Local\CampusAutoLogin-172-16-253-3',
        [ValidateRange(0, 120)][int]$LockWaitSeconds = 0
    )

    $mutex = [Threading.Mutex]::new($false, $MutexName)
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne([TimeSpan]::FromSeconds($LockWaitSeconds)) }
        catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { return [pscustomobject]@{ Outcome = 'LockBusy'; Reason = 'AuthenticationLockBusy' } }
        $recordRead = Read-AuthRecord $RecordPath
        if ($recordRead.State -eq 'Corrupt') { return [pscustomobject]@{ Outcome = 'RecordCorrupt'; Reason = 'AuthenticationRecordCorrupt' } }
        $record = $recordRead.Record
        if (-not $record.paused) { return [pscustomobject]@{ Outcome = 'NotPaused'; Reason = 'NoAuthenticationPause' } }
        $record.paused = $false
        $record.pauseCredentialVersion = ''
        $record.outcome = 'Resumed'
        $record.lastReason = 'ExplicitResume'
        $record.cooldownUntilUtc = ''
        try { Write-AuthRecord $RecordPath $record }
        catch { return [pscustomobject]@{ Outcome = 'RecordUnavailable'; Reason = 'AuthenticationRecordWriteFailed' } }
        return [pscustomobject]@{ Outcome = 'Resumed'; Reason = 'ExplicitResume' }
    } finally {
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

Export-ModuleMember -Function Invoke-CampusAuthentication,Clear-CampusAuthenticationPause,Get-CampusAuthenticationSnapshot,Confirm-CampusAuthenticationOnline
