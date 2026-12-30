Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'CampusStorage.psm1') -Force

function Test-ConfigInteger {
    param($Value, [int]$Minimum, [int]$Maximum)
    if ($Value -isnot [byte] -and $Value -isnot [sbyte] -and $Value -isnot [int16] -and
        $Value -isnot [uint16] -and $Value -isnot [int] -and $Value -isnot [uint32] -and
        $Value -isnot [int64] -and $Value -isnot [uint64]) { return $false }
    return ([decimal]$Value -ge $Minimum -and [decimal]$Value -le $Maximum)
}

function Test-ConfigNumber {
    param($Value, [double]$Minimum, [double]$Maximum)
    if ($null -eq $Value -or $Value -is [bool] -or $Value -is [string]) { return $false }
    if ($Value -isnot [byte] -and $Value -isnot [sbyte] -and $Value -isnot [int16] -and
        $Value -isnot [uint16] -and $Value -isnot [int] -and $Value -isnot [uint32] -and
        $Value -isnot [int64] -and $Value -isnot [uint64] -and $Value -isnot [single] -and
        $Value -isnot [double] -and $Value -isnot [decimal]) { return $false }
    $num = [double]$Value
    if ([double]::IsNaN($num) -or [double]::IsInfinity($num)) { return $false }
    return ($num -ge $Minimum -and $num -le $Maximum)
}

function Get-CampusConfigSignalName {
    param([Parameter(Mandatory)][string]$ConfigPath)
    $fullPath = [IO.Path]::GetFullPath($ConfigPath).TrimEnd('\').ToLowerInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $suffix = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fullPath))).Replace('-', '').Substring(0, 24)
        return 'Local\AHUCampusHelper-ConfigSignal-' + $suffix
    } finally {
        $sha.Dispose()
    }
}

function Send-CampusConfigSignal {
    param([Parameter(Mandatory)][string]$ConfigPath)
    try {
        $name = Get-CampusConfigSignalName $ConfigPath
        $handle = $null
        if ([Threading.EventWaitHandle]::TryOpenExisting($name, [ref]$handle)) {
            try { $null = $handle.Set() } finally { $handle.Dispose() }
        }
    } catch { }
}

function Get-CampusIntervalPresets {
    return [ordered]@{
        powerSaving = [pscustomobject]@{
            wifiRadioCheckSeconds = 30
            wifiConnectCheckSeconds = 30
            wiredBroadbandCheckSeconds = 60
            checkIntervalSeconds = 120
            internetCheckSeconds = 600
            networkChangeDebounceSeconds = 3.0
            autoEnableWifiDelaySeconds = 0
            wifiRetryBaseSeconds = 120
            retryBaseSeconds = 120
        }
        balanced = [pscustomobject]@{
            wifiRadioCheckSeconds = 10
            wifiConnectCheckSeconds = 15
            wiredBroadbandCheckSeconds = 30
            checkIntervalSeconds = 30
            internetCheckSeconds = 180
            networkChangeDebounceSeconds = 2.5
            autoEnableWifiDelaySeconds = 0
            wifiRetryBaseSeconds = 60
            retryBaseSeconds = 60
        }
        fast = [pscustomobject]@{
            wifiRadioCheckSeconds = 5
            wifiConnectCheckSeconds = 5
            wiredBroadbandCheckSeconds = 15
            checkIntervalSeconds = 15
            internetCheckSeconds = 60
            networkChangeDebounceSeconds = 1.0
            autoEnableWifiDelaySeconds = 0
            wifiRetryBaseSeconds = 30
            retryBaseSeconds = 30
        }
    }
}

function Resolve-CampusIntervalPreset {
    param($Worker)
    if ($null -eq $Worker) { return 'balanced' }
    $presets = Get-CampusIntervalPresets
    foreach ($presetName in @('powerSaving', 'balanced', 'fast')) {
        $preset = $presets[$presetName]
        $matched = $true
        foreach ($prop in $preset.PSObject.Properties) {
            if ($null -eq $Worker.PSObject.Properties[$prop.Name]) { $matched = $false; break }
            $actual = [double]$Worker.($prop.Name)
            $expected = [double]$prop.Value
            if ([Math]::Abs($actual - $expected) -gt 0.0001) { $matched = $false; break }
        }
        if ($matched) { return $presetName }
    }
    return 'custom'
}

function New-DefaultCampusConfig {
    return [pscustomobject]@{
        Worker = [pscustomobject]@{
            enabled = $true
            intervalPreset = 'balanced'
            wifiRadioCheckSeconds = 10
            wifiConnectCheckSeconds = 15
            wiredBroadbandCheckSeconds = 30
            checkIntervalSeconds = 30
            internetCheckSeconds = 180
            networkChangeDebounceSeconds = 2.5
            autoEnableWifiDelaySeconds = 0
            wifiRetryBaseSeconds = 60
            retryBaseSeconds = 60
            wifiEnablePollSeconds = 2
            wifiEnableTimeoutSeconds = 15
            wifiRetryMaxSeconds = 240
            retryMaxSeconds = 900
            requestTimeoutSeconds = 10
            networkReadyTimeoutSeconds = 120
            heartbeatIntervalSeconds = 15
            checkAfterResume = $true
            reconnectWifi = $false
            autoEnableWifiWhenNoBroadband = $false
            targetWifiProfile = ''
        }
        App = [pscustomobject]@{
            startWithWindows = $false
            loginScriptEnabled = $true
            startWorkerOnLaunch = $true
            closeToTray = $true
            showNotifications = $true
            checkForUpdates = $true
            uiRefreshIntervalSeconds = 5
            themeMode = 'system'
        }
        Logging = [pscustomobject]@{ retentionDays = 14; maxFileSizeMb = 5 }
    }
}

function Get-CampusConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $defaults = New-DefaultCampusConfig
    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            return [pscustomobject]@{
                State = 'Missing'; Reliable = $false; Version = 'default'
                Worker = $defaults.Worker; App = $defaults.App; Logging = $defaults.Logging; Raw = $null
            }
        }
        if ([IO.Directory]::Exists($Path)) { throw 'Configuration path is not a file.' }
        $text = Read-CampusText $Path
    } catch {
        return [pscustomobject]@{
            State = 'Unreadable'; Reliable = $false; Version = ''
            Worker = $defaults.Worker; App = $defaults.App; Logging = $defaults.Logging; Raw = $null
        }
    }
    try {
        $raw = $text | ConvertFrom-Json -ErrorAction Stop
        if ($raw -isnot [System.Management.Automation.PSCustomObject] -or $raw.schemaVersion -ne 1 -or
            $null -eq $raw.PSObject.Properties['worker'] -or $raw.worker -isnot [System.Management.Automation.PSCustomObject]) {
            throw 'Invalid v1 configuration.'
        }
        $worker = New-DefaultCampusConfig | ForEach-Object { $_.Worker }
        $integerRules = @{
            wifiRadioCheckSeconds = @(2, 300)
            wifiConnectCheckSeconds = @(2, 300)
            wiredBroadbandCheckSeconds = @(5, 600)
            checkIntervalSeconds = @(15, 3600)
            internetCheckSeconds = @(30, 3600)
            autoEnableWifiDelaySeconds = @(0, 3600)
            wifiRetryBaseSeconds = @(10, 1800)
            retryBaseSeconds = @(1, 86400)
            wifiEnablePollSeconds = @(1, 10)
            wifiEnableTimeoutSeconds = @(5, 60)
            wifiRetryMaxSeconds = @(60, 1800)
            retryMaxSeconds = @(1, 86400)
            requestTimeoutSeconds = @(1, 60)
            networkReadyTimeoutSeconds = @(1, 3600)
            heartbeatIntervalSeconds = @(5, 60)
        }
        foreach ($name in $integerRules.Keys) {
            if ($null -ne $raw.worker.PSObject.Properties[$name]) {
                $value = $raw.worker.$name
                if (-not (Test-ConfigInteger $value $integerRules[$name][0] $integerRules[$name][1])) {
                    throw ('Invalid worker field: ' + $name)
                }
                $worker.$name = [int]$value
            }
        }
        if ($null -ne $raw.worker.PSObject.Properties['networkChangeDebounceSeconds']) {
            $debounceVal = $raw.worker.networkChangeDebounceSeconds
            if (-not (Test-ConfigNumber $debounceVal 0.5 30.0)) {
                throw 'Invalid worker field: networkChangeDebounceSeconds'
            }
            $worker.networkChangeDebounceSeconds = [Math]::Round([double]$debounceVal, 2)
        }
        $declaredPreset = $null
        if ($null -ne $raw.worker.PSObject.Properties['intervalPreset']) {
            $presetVal = $raw.worker.intervalPreset
            if ($presetVal -isnot [string] -or $presetVal -notin @('powerSaving', 'balanced', 'fast', 'custom')) {
                throw 'Invalid worker field: intervalPreset'
            }
            $declaredPreset = [string]$presetVal
        }
        foreach ($name in @('enabled', 'checkAfterResume', 'reconnectWifi', 'autoEnableWifiWhenNoBroadband')) {
            if ($null -ne $raw.worker.PSObject.Properties[$name]) {
                if ($raw.worker.$name -isnot [bool]) { throw ('Invalid worker field: ' + $name) }
                $worker.$name = $raw.worker.$name
            }
        }
        if ($null -ne $raw.worker.PSObject.Properties['targetWifiProfile']) {
            if ($raw.worker.targetWifiProfile -isnot [string] -or $raw.worker.targetWifiProfile.Length -gt 256) {
                throw 'Invalid worker field: targetWifiProfile'
            }
            $worker.targetWifiProfile = $raw.worker.targetWifiProfile
        }
        if ($worker.retryMaxSeconds -lt $worker.retryBaseSeconds) { throw 'Invalid worker retry ordering.' }
        if ($worker.wifiRetryMaxSeconds -lt $worker.wifiRetryBaseSeconds) { throw 'Invalid worker wifi retry ordering.' }
        $resolvedPreset = Resolve-CampusIntervalPreset $worker
        if ($null -eq $declaredPreset) {
            $worker.intervalPreset = $resolvedPreset
        } elseif ($declaredPreset -eq 'custom') {
            $worker.intervalPreset = 'custom'
        } elseif ($resolvedPreset -eq $declaredPreset) {
            $worker.intervalPreset = $declaredPreset
        } else {
            $worker.intervalPreset = 'custom'
        }

        $app = New-DefaultCampusConfig | ForEach-Object { $_.App }
        if ($null -ne $raw.PSObject.Properties['app']) {
            if ($raw.app -isnot [System.Management.Automation.PSCustomObject]) { throw 'Invalid app configuration.' }
            foreach ($name in @('startWithWindows', 'loginScriptEnabled', 'startWorkerOnLaunch', 'closeToTray', 'showNotifications', 'checkForUpdates')) {
                if ($null -ne $raw.app.PSObject.Properties[$name]) {
                    if ($raw.app.$name -isnot [bool]) { throw ('Invalid app field: ' + $name) }
                    $app.$name = $raw.app.$name
                }
            }
            if ($null -ne $raw.app.PSObject.Properties['uiRefreshIntervalSeconds']) {
                if (-not (Test-ConfigInteger $raw.app.uiRefreshIntervalSeconds 2 60)) {
                    throw 'Invalid app field: uiRefreshIntervalSeconds'
                }
                $app.uiRefreshIntervalSeconds = [int]$raw.app.uiRefreshIntervalSeconds
            }
            if ($null -ne $raw.app.PSObject.Properties['themeMode']) {
                $themeVal = $raw.app.themeMode
                if ($themeVal -isnot [string] -or $themeVal -notin @('system', 'light', 'dark')) {
                    throw 'Invalid app field: themeMode'
                }
                $app.themeMode = [string]$themeVal
            }
        }
        $logging = New-DefaultCampusConfig | ForEach-Object { $_.Logging }
        if ($null -ne $raw.PSObject.Properties['logging']) {
            if ($raw.logging -isnot [System.Management.Automation.PSCustomObject]) { throw 'Invalid logging configuration.' }
            if ($null -ne $raw.logging.PSObject.Properties['retentionDays']) {
                if (-not (Test-ConfigInteger $raw.logging.retentionDays 1 365)) { throw 'Invalid logging retention.' }
                $logging.retentionDays = [int]$raw.logging.retentionDays
            }
            if ($null -ne $raw.logging.PSObject.Properties['maxFileSizeMb']) {
                if (-not (Test-ConfigInteger $raw.logging.maxFileSizeMb 1 100)) { throw 'Invalid logging size.' }
                $logging.maxFileSizeMb = [int]$raw.logging.maxFileSizeMb
            }
        }
        return [pscustomobject]@{
            State = 'Valid'; Reliable = $true; Version = (Get-CampusFileHash $Path)
            Worker = $worker; App = $app; Logging = $logging; Raw = $raw
        }
    } catch {
        return [pscustomobject]@{
            State = 'Invalid'; Reliable = $false; Version = ''; Failure = $_.Exception.Message
            Worker = $defaults.Worker; App = $defaults.App; Logging = $defaults.Logging; Raw = $null
        }
    }
}

function Write-CampusConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Config)

    if ($Config.Raw -is [System.Management.Automation.PSCustomObject]) {
        $raw = $Config.Raw
    } else {
        $raw = [pscustomobject]@{ schemaVersion = 1 }
    }
    $raw | Add-Member -NotePropertyName schemaVersion -NotePropertyValue 1 -Force
    foreach ($section in @('Worker', 'App', 'Logging')) {
        $jsonName = $section.ToLowerInvariant()
        $existing = $null
        if ($null -ne $raw.PSObject.Properties[$jsonName] -and $raw.$jsonName -is [System.Management.Automation.PSCustomObject]) {
            $existing = $raw.$jsonName
        } else {
            $existing = [pscustomobject]@{}
            $raw | Add-Member -NotePropertyName $jsonName -NotePropertyValue $existing -Force
        }
        foreach ($property in $Config.$section.PSObject.Properties) {
            $existing | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value -Force
        }
    }
    Write-CampusAtomicJson $Path $raw
    Send-CampusConfigSignal $Path
}

Export-ModuleMember -Function Get-CampusConfig,Write-CampusConfig,New-DefaultCampusConfig,Get-CampusIntervalPresets,Resolve-CampusIntervalPreset,Get-CampusConfigSignalName,Send-CampusConfigSignal
