Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'CampusStorage.psm1') -Force

function Write-CampusLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('Worker', 'Startup', 'Auth', 'Tray', 'Install', 'Activity')][string]$Component,
        [ValidateSet('Info', 'Warn', 'Error')][string]$Level = 'Info',
        [Parameter(Mandatory)][string]$Event,
        [hashtable]$Fields = @{},
        [ValidateRange(1, 100)][int]$MaxFileSizeMb = 5,
        [DateTime]$TimeUtc = [DateTime]::UtcNow
    )

    if ($Event -notmatch '^[A-Za-z0-9_-]{1,48}$') { throw 'Invalid log event.' }
    $values = [ordered]@{}
    foreach ($key in @('status', 'result', 'reason', 'attempts', 'submissions', 'interfaceIndex', 'errorType')) {
        if ($Fields.ContainsKey($key)) {
            $value = [string]$Fields[$key]
            if ($key -in @('reason', 'status', 'result', 'errorType')) {
                if ($value -notmatch '^[A-Za-z0-9_.:-]{1,128}$') { $value = 'Redacted' }
            } elseif ($value -notmatch '^\d{1,10}$') { $value = '0' }
            if ($value.Length -gt 128) { $value = $value.Substring(0, 128) }
            $values[$key] = $value
        }
    }
    $entry = [ordered]@{
        timeUtc = $TimeUtc.ToUniversalTime().ToString('o')
        component = $Component
        level = $Level
        event = $Event
        fields = $values
    } | ConvertTo-Json -Depth 4 -Compress
    $directory = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($directory)) { New-Item -ItemType Directory -Path $directory | Out-Null }
    $Path = Join-Path $directory ('campus-' + $Component.ToLowerInvariant() + '.log')
    if ([IO.File]::Exists($Path)) {
        $existing = New-Object IO.FileInfo($Path)
        if ($existing.LastWriteTimeUtc.Date -ne [DateTime]::UtcNow.Date) {
            $daily = $Path + '.' + $existing.LastWriteTimeUtc.ToString('yyyyMMdd')
            if ([IO.File]::Exists($daily)) { [IO.File]::Delete($daily) }
            [IO.File]::Move($Path, $daily)
        }
    }
    if ([IO.File]::Exists($Path) -and (New-Object IO.FileInfo($Path)).Length -gt ($MaxFileSizeMb * 1MB)) {
        $archive = $Path + '.1'
        if ([IO.File]::Exists($archive)) { [IO.File]::Delete($archive) }
        [IO.File]::Move($Path, $archive)
    }
    [IO.File]::AppendAllText($Path, $entry + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
}

# Only event codes and counters cross this boundary. Never pass profile names,
# credentials, exception messages or response bodies to the activity journal.
function New-CampusActivity {
    param([string]$Path, [int]$Limit = 5)
    return @{ Path = $Path; Limit = $Limit; Seen = @{} }
}

function Write-CampusActivity {
    param($Journal, [string]$Event, [string]$Status, [string]$Source = 'Auto',
        [switch]$Changed, [int]$Attempts = 0, [DateTime]$TimeUtc = [DateTime]::UtcNow)
    $guard = $null
    $held = $false
    try {
        if ($Changed -and $Journal.Seen[$Event] -eq $Status) { return }
        # Serialize rotation and append across the worker and the logon task.
        $guard = [Threading.Mutex]::new($false, 'Local\AHUCampusHelper-ActivityLog')
        try { $held = $guard.WaitOne(100) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { return }
        $fields = @{ status = $Status; result = $Source }
        if ($Attempts -gt 0) { $fields.attempts = $Attempts }
        Write-CampusLog -Path $Journal.Path -Component Activity -Event $Event -Fields $fields -MaxFileSizeMb $Journal.Limit -TimeUtc $TimeUtc
        $Journal.Seen[$Event] = $Status
    } catch {
        # Diagnostics must not interrupt a connection or cause an authentication retry.
    } finally {
        if ($held) { $guard.ReleaseMutex() }
        if ($null -ne $guard) { $guard.Dispose() }
    }
}

function Write-CampusLoginActivity {
    param($Journal, $Result, [string]$Source)
    if ($Result.Submissions -gt 0) {
        Write-CampusActivity $Journal Login Submitted $Source -TimeUtc $Result.SubmittedUtc
    }
    $status = $Result.Outcome
    if ($Result.Reason -in @('LoginResponseUnavailable', 'LoginResponseUnknown', 'UnconfirmedOfflineBackoff', 'ClockRollbackClamped')) {
        $status = $Result.Reason
    }
    Write-CampusActivity $Journal Login $status $Source -Changed:($Source -eq 'Auto' -and $Result.Submissions -eq 0)
}

function Export-CampusDiagnostics {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$OutputPath,
        [Parameter(Mandatory)][string]$StatePath,
        [string]$AuthRecordPath = '',
        [string]$LogPath = ''
    )

    $diagnostic = [ordered]@{ schemaVersion = 1; exportedUtc = [DateTime]::UtcNow.ToString('o') }
    foreach ($item in @(@('workerState', $StatePath), @('authRecord', $AuthRecordPath), @('recentLog', $LogPath))) {
        if ($item[1] -and [IO.File]::Exists($item[1])) {
            $text = Read-CampusText $item[1]
            if ($item[0] -eq 'recentLog') {
                $lines = $text -split "\r?\n" | Select-Object -Last 100
                $diagnostic[$item[0]] = $lines
            } else {
                $value = $text | ConvertFrom-Json
                if ($item[0] -eq 'workerState') { $value.PSObject.Properties.Remove('lastLoginReply') }
                $diagnostic[$item[0]] = $value
            }
        } elseif ($item[0] -eq 'recentLog' -and $item[1] -and [IO.Directory]::Exists($item[1])) {
            $diagnostic[$item[0]] = Get-ChildItem -LiteralPath $item[1] -Filter '*.log*' -File |
                Sort-Object LastWriteTime -Descending | Select-Object -First 5 | ForEach-Object { Read-CampusText $_.FullName }
        }
    }
    Write-CampusAtomicJson $OutputPath $diagnostic
}

Export-ModuleMember -Function Write-CampusLog,Export-CampusDiagnostics,New-CampusActivity,Write-CampusActivity,Write-CampusLoginActivity
