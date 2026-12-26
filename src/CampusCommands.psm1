Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'CampusStorage.psm1') -Force

function Get-CampusCommandSignalName {
    param([Parameter(Mandatory)][string]$CommandPath)
    $fullPath = [IO.Path]::GetFullPath($CommandPath).TrimEnd('\').ToLowerInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $suffix = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fullPath))).Replace('-', '').Substring(0, 24)
        return 'Local\AHUCampusHelper-CommandSignal-' + $suffix
    } finally {
        $sha.Dispose()
    }
}

function Send-CampusCommandSignal {
    param([Parameter(Mandatory)][string]$CommandPath)
    try {
        $name = Get-CampusCommandSignalName $CommandPath
        $handle = $null
        if ([Threading.EventWaitHandle]::TryOpenExisting($name, [ref]$handle)) {
            try { $null = $handle.Set() } finally { $handle.Dispose() }
        }
    } catch { }
}

function Send-CampusWorkerCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CommandPath,
        [Parameter(Mandatory)][string]$StatePath,
        [Parameter(Mandatory)][ValidateSet('Detect', 'Authenticate', 'Pause', 'Resume', 'Stop', 'ReconnectWifi')][string]$Action,
        [Parameter(Mandatory)][string]$TargetInstanceId,
        [ValidateRange(1, 300)][int]$LifetimeSeconds = 30,
        [scriptblock]$Clock = $null
    )

    if ($null -eq $Clock) { $Clock = { [DateTime]::UtcNow } }
    if ([string]::IsNullOrWhiteSpace($TargetInstanceId)) { throw 'Target instance is required.' }
    $now = & $Clock
    $fullPath = [IO.Path]::GetFullPath($CommandPath)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $suffix = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fullPath))).Replace('-', '').Substring(0, 24) }
    finally { $sha.Dispose() }
    $publisherMutex = [Threading.Mutex]::new($false, 'Local\CampusCommandPublisher-' + $suffix)
    $locked = $false
    try {
        try { $locked = $publisherMutex.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Command publisher lock is busy.' }
        if ([IO.File]::Exists($CommandPath)) {
            $existing = Read-CampusJson $CommandPath
            $state = if ([IO.File]::Exists($StatePath)) { Read-CampusJson $StatePath } else { $null }
            $expires = if ($existing.expiresUtc -is [DateTime]) {
                $existing.expiresUtc.ToUniversalTime()
            } else {
                [DateTime]::Parse([string]$existing.expiresUtc, [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            }
            $outcome = if ($null -ne $state) { [string]$state.lastCommandOutcome } else { '' }
            $completed = $null -ne $state -and $state.lastCommandId -eq [string]$existing.commandId -and
                $outcome -and $outcome -ne 'Running'
            if ($expires -gt $now -and -not $completed) { throw 'A command is already in flight.' }
        }
        $command = [pscustomobject]@{
            schemaVersion = 1
            commandId = [Guid]::NewGuid().ToString('N')
            action = $Action
            issuedUtc = $now.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            expiresUtc = $now.AddSeconds($LifetimeSeconds).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            targetInstanceId = $TargetInstanceId
        }
        Write-CampusAtomicJson $CommandPath $command
        Send-CampusCommandSignal $CommandPath
        return $command
    } finally {
        if ($locked) { $publisherMutex.ReleaseMutex() }
        $publisherMutex.Dispose()
    }
}

function Read-CampusWorkerCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CommandPath)

    if (-not [IO.File]::Exists($CommandPath)) { return $null }
    try {
        $command = Read-CampusJson $CommandPath
        if ($command -isnot [System.Management.Automation.PSCustomObject] -or $command.schemaVersion -ne 1 -or
            $command.action -notin @('Detect', 'Authenticate', 'Pause', 'Resume', 'Stop', 'ReconnectWifi') -or
            [string]::IsNullOrWhiteSpace([string]$command.commandId) -or
            [string]::IsNullOrWhiteSpace([string]$command.targetInstanceId)) { throw 'Invalid command.' }
        $parsedId = [Guid]::Empty
        if (-not [Guid]::TryParse([string]$command.commandId, [ref]$parsedId)) { throw 'Invalid command id.' }
        $issued = if ($command.issuedUtc -is [DateTime]) { $command.issuedUtc.ToUniversalTime() } else {
            [DateTime]::Parse([string]$command.issuedUtc, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        }
        $expires = if ($command.expiresUtc -is [DateTime]) { $command.expiresUtc.ToUniversalTime() } else {
            [DateTime]::Parse([string]$command.expiresUtc, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        }
        if ($expires -le $issued) { throw 'Invalid command time.' }
        $command.issuedUtc = $issued.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        $command.expiresUtc = $expires.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        return $command
    } catch {
        return [pscustomobject]@{ schemaVersion = 1; commandId = ''; action = 'Invalid'; targetInstanceId = ''; issuedUtc = ''; expiresUtc = '' }
    }
}

Export-ModuleMember -Function Send-CampusWorkerCommand,Read-CampusWorkerCommand,Get-CampusCommandSignalName,Send-CampusCommandSignal
