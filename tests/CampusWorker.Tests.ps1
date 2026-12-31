[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CampusWorkerTests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$script:checks = 0
$script:failures = 0
$script:server = $null
$script:clock = [DateTime]::UtcNow
$script:stop = $false
$script:waitMode = ''
$script:heartbeatCount = 0
$script:lastHeartbeat = ''

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    $script:checks++
    $expectedText = if ($null -eq $Expected) { '<null>' } else { [string]$Expected }
    $actualText = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
    if ($expectedText -cne $actualText) {
        $script:failures++
        Write-Output ("FAIL {0}: expected [{1}], actual [{2}]" -f $Name, $expectedText, $actualText)
    }
}

function Write-TestConfig {
    param([string]$Path, [bool]$Enabled = $true, [int]$Interval = 30,
        [int]$RequestTimeout = 10, [int]$NetworkReadyTimeout = 120, [bool]$CheckAfterResume = $true)
    [IO.File]::WriteAllText($Path,
        ('{{"schemaVersion":1,"worker":{{"enabled":{0},"checkIntervalSeconds":{1},"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":{2},"networkReadyTimeoutSeconds":{3},"checkAfterResume":{4},"reconnectWifi":false,"targetWifiProfile":""}},"unknownTop":"keep"}}' -f
            $(if ($Enabled) { 'true' } else { 'false' }), $Interval, $RequestTimeout, $NetworkReadyTimeout,
            $(if ($CheckAfterResume) { 'true' } else { 'false' })), [Text.UTF8Encoding]::new($false))
}

function New-WorkerState {
    param([string]$Name)
    $directory = Join-Path $testRoot $Name
    New-Item -ItemType Directory -Path $directory | Out-Null
    $state = [pscustomobject]@{
        Directory = $directory
        ConfigPath = Join-Path $directory 'config.json'
        CredentialPath = Join-Path $directory 'credential.xml'
        RecordPath = Join-Path $directory 'auth-record.json'
        StatePath = Join-Path $directory 'worker-state.json'
        MutexName = 'Local\CampusWorkerTest-' + [Guid]::NewGuid().ToString('N')
    }
    Write-TestConfig $state.ConfigPath
    $secure = ConvertTo-SecureString 'synthetic+password=1' -AsPlainText -Force
    [Management.Automation.PSCredential]::new('synthetic@example.com', $secure) | Export-Clixml -LiteralPath $state.CredentialPath
    return $state
}

function Start-TestWorker {
    param($State, [int]$MaxIterations = 1, [int]$HeartbeatIntervalMs = 5000,
        [string]$InstanceId = [Guid]::NewGuid().ToString('N'), $Provider = $null, $Wlan = $null, [bool]$WlanEligible = $false)
    $script:clock = [DateTime]::UtcNow
    $script:elapsedMs = 0
    $script:waitStarted = $script:clock
    $script:stop = $false
    $script:heartbeatCount = 0
    $script:lastHeartbeat = ''
    $script:sawBackoff = $false
    $script:backoffNextCheck = ''
    $script:backoffLastCheck = ''
    $script:backoffAllowed = ''
    $script:signalSent = $false
    $script:commandSent = $false
    $script:commandStage = 0
    if ($null -eq $Provider) { $Provider = $script:provider }
    return Start-CampusWorker -ConfigPath $State.ConfigPath -CredentialPath $State.CredentialPath `
        -RecordPath $State.RecordPath -StatePath $State.StatePath -RouteProvider $Provider -HttpClient $script:client `
        -WlanReconnector $Wlan -WlanEligible { $WlanEligible } `
        -MutexName $State.MutexName -MaxIterations $MaxIterations -HeartbeatIntervalMs $HeartbeatIntervalMs `
        -WaitForSignal $script:waitAction -StopRequested { $script:stop } -Now { $script:clock } `
        -ElapsedMilliseconds { $script:elapsedMs } -Jitter { 1 } -InstanceId $InstanceId
}

function Read-ActivityEvents {
    param($State)
    foreach ($line in [IO.File]::ReadAllLines((Join-Path $State.Directory 'campus-activity.log'))) {
        $item = $line | ConvertFrom-Json
        if (-not $item.timeUtc -or $item.component -ne 'Activity') { throw 'Invalid activity entry' }
        $item.event + '/' + $item.fields.status + '/' + $item.fields.result
    }
}

function Read-WorkerState {
    param($State)
    return Get-Content -LiteralPath $State.StatePath -Raw | ConvertFrom-Json
}

try {
    $sourceRoot = Join-Path $testRoot 'src'
    New-Item -ItemType Directory -Path $sourceRoot | Out-Null
    foreach ($name in @('CampusNetwork.psm1', 'CampusStorage.psm1', 'CampusConfig.psm1', 'CampusDetection.psm1',
        'CampusAuthentication.psm1', 'CampusCommands.psm1', 'CampusDiagnostics.psm1', 'CampusWorker.psm1')) {
        Copy-Item -LiteralPath (Join-Path $repoRoot ('src\' + $name)) -Destination $sourceRoot
    }
    & (Join-Path $repoRoot 'src\build\Build-CampusCore.ps1') -OutputDirectory (Join-Path $sourceRoot 'bin') | Out-Null
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $compiler)) { $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    $coreReference = Join-Path $sourceRoot 'bin\CampusNetwork.Core.dll'
    $fixturePath = Join-Path $sourceRoot 'CampusDetection.Fixtures.dll'
    & $compiler /nologo /target:library /platform:anycpu /out:$fixturePath /r:$coreReference /r:System.Net.Http.dll /r:System.Management.dll (Join-Path $repoRoot 'tests\fixtures\CampusDetection.Fixtures.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Fixture compilation failed.' }
    Import-Module (Join-Path $sourceRoot 'CampusWorker.psm1') -Force
    Import-Module (Join-Path $sourceRoot 'CampusAuthentication.psm1') -Force
    Import-Module (Join-Path $sourceRoot 'CampusConfig.psm1') -Force
    Import-Module (Join-Path $sourceRoot 'CampusCommands.psm1') -Force
    Import-Module (Join-Path $sourceRoot 'CampusStorage.psm1') -Force
    Import-Module $fixturePath -Force

    $configPath = Join-Path $testRoot 'config-validation.json'
    $missing = Get-CampusConfig (Join-Path $testRoot 'absent-config.json')
    Assert-Equal 'missing config state' 'Missing' $missing.State
    Assert-Equal 'missing config not reliable' $false $missing.Reliable
    [IO.File]::WriteAllText($configPath, '{"schemaVersion":1,"worker":{"enabled":true,"checkIntervalSeconds":30,"unknownWorker":"keep"},"unknownTop":"keep"}', [Text.UTF8Encoding]::new($false))
    $config = Get-CampusConfig $configPath
    Assert-Equal 'valid config state' 'Valid' $config.State
    Assert-Equal 'valid config reliable' $true $config.Reliable
    $config.Worker.checkIntervalSeconds = 45
    Write-CampusConfig $configPath $config
    $rewritten = Get-CampusConfig $configPath
    Assert-Equal 'config rewrite interval' 45 $rewritten.Worker.checkIntervalSeconds
    $raw = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    Assert-Equal 'config preserves unknown top' 'keep' $raw.unknownTop
    Assert-Equal 'config preserves unknown worker' 'keep' $raw.worker.unknownWorker
    Assert-Equal 'config atomic temp cleaned' 0 @(Get-ChildItem -LiteralPath $testRoot -Filter '.campus-*.tmp').Count

    $invalidConfigs = @(
        '{"schemaVersion":1,"worker":[]}',
        '{"schemaVersion":1,"worker":"bad"}',
        '{"schemaVersion":1}',
        '{"schemaVersion":1,"worker":{"enabled":"true"}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiWhenNoBroadband":"true"}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiWhenNoBroadband":1}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiDelaySeconds":-1}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiDelaySeconds":3601}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiDelaySeconds":"15"}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiDelaySeconds":true}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiDelaySeconds":1.5}}',
        '{"schemaVersion":1,"worker":{"autoEnableWifiDelaySeconds":null}}',
        '{"schemaVersion":1,"worker":{"checkIntervalSeconds":14}}',
        '{"schemaVersion":1,"worker":{"checkIntervalSeconds":3601}}',
        '{"schemaVersion":1,"worker":{"wiredBroadbandCheckSeconds":601}}',
        '{"schemaVersion":1,"worker":{"retryBaseSeconds":60,"retryMaxSeconds":30}}',
        '{"schemaVersion":1,"worker":{"requestTimeoutSeconds":0}}',
        '{"schemaVersion":1,"worker":{"requestTimeoutSeconds":61}}',
        '{"schemaVersion":2,"worker":{}}'
    )
    Assert-Equal 'default/upgrade autoEnableWifiWhenNoBroadband is false' $false $config.Worker.autoEnableWifiWhenNoBroadband
    Assert-Equal 'default/upgrade autoEnableWifiDelaySeconds is 0' 0 $config.Worker.autoEnableWifiDelaySeconds
    foreach ($validDelay in @(0, 5, 15, 30, 45, 60, 3600)) {
        [IO.File]::WriteAllText($configPath, ('{{"schemaVersion":1,"worker":{{"autoEnableWifiDelaySeconds":{0}}}}}' -f $validDelay), [Text.UTF8Encoding]::new($false))
        $parsedDelay = Get-CampusConfig $configPath
        Assert-Equal ('valid autoEnableWifiDelaySeconds ' + $validDelay) 'Valid' $parsedDelay.State
        Assert-Equal ('parsed autoEnableWifiDelaySeconds ' + $validDelay) $validDelay $parsedDelay.Worker.autoEnableWifiDelaySeconds
    }
    foreach ($validCheckInterval in @(15, 30, 120, 600, 3600)) {
        [IO.File]::WriteAllText($configPath, ('{{"schemaVersion":1,"worker":{{"checkIntervalSeconds":{0}}}}}' -f $validCheckInterval), [Text.UTF8Encoding]::new($false))
        $parsedCheckInterval = Get-CampusConfig $configPath
        Assert-Equal ('valid checkIntervalSeconds ' + $validCheckInterval) 'Valid' $parsedCheckInterval.State
        Assert-Equal ('parsed checkIntervalSeconds ' + $validCheckInterval) $validCheckInterval $parsedCheckInterval.Worker.checkIntervalSeconds
        if ($validCheckInterval -eq 3600) {
            Assert-Equal 'checkIntervalSeconds 3600 resolves custom preset' 'custom' $parsedCheckInterval.Worker.intervalPreset
        }
    }
    $presetsCheck = Get-CampusIntervalPresets
    Assert-Equal 'powerSaving preset checkIntervalSeconds unchanged' 120 $presetsCheck.powerSaving.checkIntervalSeconds
    Assert-Equal 'balanced preset checkIntervalSeconds unchanged' 30 $presetsCheck.balanced.checkIntervalSeconds
    Assert-Equal 'fast preset checkIntervalSeconds unchanged' 15 $presetsCheck.fast.checkIntervalSeconds
    Assert-Equal 'default checkIntervalSeconds unchanged' 30 (New-DefaultCampusConfig).Worker.checkIntervalSeconds
    foreach ($text in $invalidConfigs) {
        [IO.File]::WriteAllText($configPath, $text, [Text.UTF8Encoding]::new($false))
        Assert-Equal ('invalid config rejected: ' + $text) 'Invalid' (Get-CampusConfig $configPath).State
    }
    [IO.File]::WriteAllText($configPath, '{bad', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'corrupt config state' 'Invalid' (Get-CampusConfig $configPath).State

    $route = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
    $route.InterfaceIndex = 12
    $route.InterfaceName = 'synthetic-campus'
    $route.InterfaceDescription = 'synthetic adapter'
    $route.InterfaceType = 6
    $route.OperationalStatus = 1
    $route.SourceIPv4 = '127.0.0.1'
    $route.IsPhysicalAdapter = $true
    $script:provider = [AHU.CampusNetwork.Tests.LoopbackRouteProvider]::new([AHU.CampusNetwork.CampusRouteSnapshot[]]@($route))
    $script:server = [AHU.CampusNetwork.Tests.LoopbackServer]::new()
    $script:client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($script:server.Port)
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $script:waitAction = {
        param($Milliseconds)
        $script:clock = $script:clock.AddMilliseconds($Milliseconds)
        $script:elapsedMs += $Milliseconds
        try {
            $hbFile = $script:activeStatePath + '.heartbeat.json'
            if ([IO.File]::Exists($hbFile)) {
                $hbObj = Get-Content -LiteralPath $hbFile -Raw | ConvertFrom-Json
                if ($hbObj.heartbeatUtc -ne $script:lastHeartbeat) {
                    $script:lastHeartbeat = $hbObj.heartbeatUtc
                    $script:heartbeatCount++
                }
            }
            $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
            if ($script:waitMode -eq 'recover-after-backoff') {
                if ($current.lastAuthOutcome -eq 'UnconfirmedBackoff' -and -not $script:sawBackoff) {
                    $script:sawBackoff = $true
                    $script:backoffNextCheck = $current.nextCheckUtc
                    $script:backoffLastCheck = $current.lastCheckUtc
                    $script:backoffAllowed = $current.nextAllowedUtc
                }
                if (($script:clock - $script:waitStarted).TotalSeconds -ge 30) {
                    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
                    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
                }
            }
        } catch { }
        if ($script:waitMode -eq 'online' -and $script:server.StatusBody -notmatch '"result":1') {
            $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
        }
        if ($script:waitMode -eq 'signal' -and -not $script:signalSent -and ($script:clock - $script:waitStarted).TotalSeconds -ge 5) { $script:signalSent = $true; return 'Command' }
        if ($script:waitMode -eq 'detect-at-deadline' -and -not $script:commandSent -and $script:elapsedMs -ge 30000) {
            $script:commandSent = $true
            $script:elapsedMs += 10
            $script:clock = $script:clock.AddMilliseconds(10)
            $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
            $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
            $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                -StatePath $script:activeStatePath -Action Detect -TargetInstanceId $current.instanceId -Clock { $script:clock }
            return 'Command'
        }
        if ($script:waitMode -eq 'event' -and -not $script:signalSent -and ($script:clock - $script:waitStarted).TotalSeconds -ge 5) { $script:signalSent = $true; return 'Network' }
        if ($script:waitMode -eq 'resume' -and -not $script:signalSent -and ($script:clock - $script:waitStarted).TotalSeconds -ge 5) { $script:signalSent = $true; return 'Resume' }
        if ($script:waitMode -eq 'continuous-event' -and ($script:clock - $script:waitStarted).TotalSeconds -lt 10) { return 'Network' }
        if ($script:waitMode -eq 'command-reject-resume') {
            $elapsedSeconds = ($script:clock - $script:waitStarted).TotalSeconds
            if ($elapsedSeconds -ge 5) { $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}') }
            if ($elapsedSeconds -ge 5 -and $script:commandStage -eq 0) {
                $script:commandStage = 1
                $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                    -StatePath $script:activeStatePath -Action Resume -TargetInstanceId $current.instanceId -Clock { $script:clock }
            }
            if ($elapsedSeconds -ge 10 -and $script:commandStage -eq 1) {
                $script:commandStage = 2
                $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                    -StatePath $script:activeStatePath -Action Authenticate -TargetInstanceId $current.instanceId -Clock { $script:clock }
            }
        }
        if ($script:waitMode -eq 'command-detect-online-failure' -and -not $script:commandSent -and ($script:clock - $script:waitStarted).TotalSeconds -ge 5) {
            $script:commandSent = $true
            $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
            $script:recordBeforeDetect = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $script:activeStatePath) 'auth-record.json'))
            $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                -StatePath $script:activeStatePath -Action Detect -TargetInstanceId $current.instanceId -Clock { $script:clock }
            $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
        }
        if ($script:waitMode -eq 'command-pauseresume') {
            $elapsedSeconds = ($script:clock - $script:waitStarted).TotalSeconds
            if ($elapsedSeconds -ge 5 -and $script:commandStage -eq 0) {
                $script:commandStage = 1
                $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                    -StatePath $script:activeStatePath -Action Pause -TargetInstanceId $current.instanceId -Clock { $script:clock }
            }
            if ($elapsedSeconds -ge 10 -and $script:commandStage -eq 1) {
                $script:commandStage = 2
                $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                    -StatePath $script:activeStatePath -Action Resume -TargetInstanceId $current.instanceId -Clock { $script:clock }
            }
        }
        if ($script:waitMode -eq 'command-duplicate') {
            $elapsedSeconds = ($script:clock - $script:waitStarted).TotalSeconds
            if ($elapsedSeconds -ge 5 -and $script:commandStage -eq 0) {
                $script:commandStage = 1
                $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
                $script:duplicateCommand = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                    -StatePath $script:activeStatePath -Action Detect -TargetInstanceId $current.instanceId -Clock { $script:clock }
            }
            if ($elapsedSeconds -ge 10 -and $script:commandStage -eq 1) {
                $script:commandStage = 2
                $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                    -StatePath $script:activeStatePath -Action Pause -TargetInstanceId $current.instanceId -Clock { $script:clock }
            }
            if ($elapsedSeconds -ge 15 -and $script:commandStage -eq 2) {
                $script:commandStage = 3
                Write-CampusAtomicJson (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') $script:duplicateCommand
            }
        }
        if ($script:waitMode -like 'command-*' -and $script:waitMode -notin @('command-pauseresume', 'command-duplicate', 'command-reject-resume', 'command-detect-online-failure') -and -not $script:commandSent -and ($script:clock - $script:waitStarted).TotalSeconds -ge 5) {
            $script:commandSent = $true
            $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
            $action = $script:waitMode.Substring(8)
            $action = $action.Substring(0, 1).ToUpperInvariant() + $action.Substring(1)
            $null = Send-CampusWorkerCommand -CommandPath (Join-Path (Split-Path -Parent $script:activeStatePath) 'command.json') `
                -StatePath $script:activeStatePath -Action $action -TargetInstanceId $current.instanceId -Clock { $script:clock }
            if ($action -eq 'Detect') {
                $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
            }
        }
        if ($script:waitMode -eq 'reload' -and -not $script:reloaded) {
            $script:reloaded = $true
            Write-TestConfig $script:activeStatePath.Replace('worker-state.json', 'config.json') $true
        }
        if ($script:waitMode -eq 'stop') { $script:stop = $true }
        return $false
    }

    $state = New-WorkerState 'startup-ready'
    $script:clock = [DateTime]::UtcNow
    $script:elapsedMs = 0
    $before = $script:server.LoginRequestCount
    $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client -Now { $script:clock } -ElapsedMilliseconds { $script:elapsedMs } -Sleep { param($Ms) $script:elapsedMs += $Ms }
    Assert-Equal 'startup accepted' 'Accepted' $startup.Outcome
    Assert-Equal 'startup one submission' 1 $startup.Submissions
    Assert-Equal 'startup server count' ($before + 1) $script:server.LoginRequestCount
    $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client -Now { $script:clock } -ElapsedMilliseconds { $script:elapsedMs } -Sleep { param($Ms) $script:elapsedMs += $Ms }
    Assert-Equal 'duplicate startup outcome' 'Cooldown' $startup.Outcome
    Assert-Equal 'duplicate startup zero submissions' 0 $startup.Submissions
    Assert-Equal 'duplicate startup no extra login' ($before + 1) $script:server.LoginRequestCount

    $state = New-WorkerState 'startup-online-pending'
    $record = & (@(Get-Module CampusAuthentication)[0]) { New-AuthRecord }
    $now = [DateTime]::UtcNow
    $record.attemptId = [Guid]::NewGuid().ToString('N')
    $record.pending = $true
    $record.lastAttemptUtc = $now.ToString('o')
    $record.cooldownUntilUtc = $now.AddSeconds(15).ToString('o')
    $record.outcome = 'Pending'
    $record.lastReason = 'AttemptRecorded'
    & (@(Get-Module CampusAuthentication)[0]) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:clock = [DateTime]::UtcNow
    $script:elapsedMs = 0
    $before = $script:server.LoginRequestCount
    $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client -Now { $script:clock } -ElapsedMilliseconds { $script:elapsedMs } -Sleep { param($Ms) $script:elapsedMs += $Ms }
    Assert-Equal 'startup online pending outcome' 'ConfirmedOnline' $startup.Outcome
    Assert-Equal 'startup online pending zero submissions' 0 $startup.Submissions
    Assert-Equal 'startup online pending no login' $before $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'startup online pending cleared' $false $record.pending
    Assert-Equal 'startup writes confirmed recovery' $true (@(Read-ActivityEvents $state) -contains 'Login/ConfirmedOnline/Startup')
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $down = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
    $down.InterfaceIndex = 13; $down.InterfaceName = 'down'; $down.InterfaceType = 6; $down.OperationalStatus = 0
    $down.SourceIPv4 = '127.0.0.1'; $down.IsPhysicalAdapter = $true
    $downProvider = [AHU.CampusNetwork.Tests.LoopbackRouteProvider]::new([AHU.CampusNetwork.CampusRouteSnapshot[]]@($down))
    $state = New-WorkerState 'startup-recovery-during-wait'
    $waitingProvider = [AHU.CampusNetwork.Tests.LoopbackRouteProvider]::new([AHU.CampusNetwork.CampusRouteSnapshot[]]@($down, $route))
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $script:elapsedMs = 0
    $script:waitingPath = $state.RecordPath
    $script:waitingRecord = & (@(Get-Module CampusAuthentication)[0]) { New-AuthRecord }
    $script:waitingRecord.attemptId = [Guid]::NewGuid().ToString('N')
    $script:waitingRecord.outcome = 'Unconfirmed'
    $script:waitingRecord.consecutiveFailures = 7
    $before = $script:server.LoginRequestCount
    $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $waitingProvider -HttpClient $script:client -ElapsedMilliseconds { $script:elapsedMs } -Sleep {
            param($Ms)
            $script:elapsedMs += $Ms
            Write-CampusAtomicJson $script:waitingPath $script:waitingRecord
        }
    Assert-Equal 'startup refreshes snapshot after network wait' 0 (Read-CampusJson $state.RecordPath).consecutiveFailures
    Assert-Equal 'startup internet recovery activity' $true (@(Read-ActivityEvents $state) -contains 'Login/InternetRestored/Startup')
    foreach ($needsReset in @($true, $false)) {
        $state = New-WorkerState "startup-recovery-in-lock-$needsReset"
        if ($needsReset) { Write-CampusAtomicJson $state.RecordPath $script:waitingRecord }
        $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
        $script:server.RestoreInternetAfterProbe = $true
        $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
            -RouteProvider $script:provider -HttpClient $script:client
        $expected = if ($needsReset) { 'InternetRestored' } else { 'InternetAvailable' }
        Assert-Equal 'startup success when internet recovers at recheck' $expected $startup.Outcome
        Assert-Equal 'startup recovery in lock recorded' $true (@(Read-ActivityEvents $state) -contains "Login/$expected/Startup")
    }
    Assert-Equal 'startup recovery never sends login' $before $script:server.LoginRequestCount
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $state = New-WorkerState 'startup-wait'
    Write-TestConfig $state.ConfigPath $true 30 10 6
    $script:clock = [DateTime]::UtcNow
    $script:elapsedMs = 0
    $before = $script:server.LoginRequestCount
    $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $downProvider -HttpClient $script:client -Now { $script:clock } -ElapsedMilliseconds { $script:elapsedMs } -Sleep { param($Ms) $script:elapsedMs += $Ms }
    Assert-Equal 'startup bounded wait outcome' 'NetworkReadyTimeout' $startup.Outcome
    Assert-Equal 'startup bounded wait duration' $true ($startup.WaitedSeconds -ge 5.9 -and $startup.WaitedSeconds -le 6.1)
    Assert-Equal 'startup bounded wait zero submissions' 0 $startup.Submissions
    Assert-Equal 'startup bounded wait no login' $before $script:server.LoginRequestCount

    $state = New-WorkerState 'wlan-eligible'
    $config = Get-Content -LiteralPath $state.ConfigPath -Raw | ConvertFrom-Json
    $config.worker.reconnectWifi = $true
    $config.worker.targetWifiProfile = 'Synthetic-WiFi'
    $config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $state.ConfigPath -Encoding UTF8
    $fakeWlan = [AHU.CampusNetwork.Tests.FakeWlanReconnector]::new()
    $fakeWlan.Result = $true
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $null = Start-TestWorker $state 1 -Provider $downProvider -Wlan $fakeWlan -WlanEligible $true
    Assert-Equal 'eligible WLAN reconnect requested once' 1 $fakeWlan.RequestCount
    $workerState = Read-WorkerState $state
    Assert-Equal 'eligible WLAN outcome' 'Connected' $workerState.lastWlanOutcome

    $state = New-WorkerState 'wlan-ineligible'
    $config = Get-Content -LiteralPath $state.ConfigPath -Raw | ConvertFrom-Json
    $config.worker.reconnectWifi = $true
    $config.worker.targetWifiProfile = 'Synthetic-WiFi'
    $config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $state.ConfigPath -Encoding UTF8
    $fakeWlan = [AHU.CampusNetwork.Tests.FakeWlanReconnector]::new()
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $null = Start-TestWorker $state 1 -Provider $downProvider -Wlan $fakeWlan -WlanEligible $false
    Assert-Equal 'ineligible WLAN zero requests' 0 $fakeWlan.RequestCount

    $state = New-WorkerState 'startup-slow-response'
    Write-TestConfig $state.ConfigPath $true 30 1 1
    $script:server.StatusDelayMilliseconds = 1500
    $before = $script:server.LoginRequestCount
    $slowClock = [Diagnostics.Stopwatch]::StartNew()
    $startup = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client
    $slowClock.Stop()
    Assert-Equal 'startup slow response outcome' 'NetworkReadyTimeout' $startup.Outcome
    Assert-Equal 'startup slow response zero submissions' 0 $startup.Submissions
    Assert-Equal 'startup slow response no login' $before $script:server.LoginRequestCount
    Assert-Equal 'startup slow response bounded' $true ($slowClock.ElapsedMilliseconds -lt 3000)
    $script:server.StatusDelayMilliseconds = 0

    $state = New-WorkerState 'single-instance'
    $readyPath = Join-Path $state.Directory 'mutex-ready'
    $releasePath = Join-Path $state.Directory 'mutex-release'
    $holderScript = Join-Path $state.Directory 'Hold-Mutex.ps1'
    [IO.File]::WriteAllText($holderScript, @'
param($MutexName, $ReadyPath, $ReleasePath)
$m = [Threading.Mutex]::new($false, $MutexName)
$m.WaitOne(0)
[IO.File]::WriteAllText($ReadyPath, 'ready')
while (-not [IO.File]::Exists($ReleasePath)) { Start-Sleep -Milliseconds 50 }
$m.ReleaseMutex()
$m.Dispose()
'@, [Text.UTF8Encoding]::new($false))
    $holder = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $holderScript,
        '-MutexName', $state.MutexName, '-ReadyPath', $readyPath, '-ReleasePath', $releasePath)
    $readyDeadline = [DateTime]::UtcNow.AddSeconds(5)
    while (-not [IO.File]::Exists($readyPath) -and [DateTime]::UtcNow -lt $readyDeadline) { Start-Sleep -Milliseconds 50 }
    Assert-Equal 'mutex holder ready' $true ([IO.File]::Exists($readyPath))
    $result = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client -MutexName $state.MutexName -MaxIterations 1
    Assert-Equal 'worker single instance outcome' 'AlreadyRunning' $result.Outcome
    [IO.File]::WriteAllText($releasePath, 'release')
    $null = Wait-Process -Id $holder.Id -ErrorAction SilentlyContinue

    $state = New-WorkerState 'default-loop'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'online'
    $script:waitStarted = [DateTime]::UtcNow
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'worker default loop stopped' 'Stopped' $result.Outcome
    Assert-Equal 'worker default loop iterations' 2 $result.Iterations
    Assert-Equal 'worker default loop one login' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'worker default 30 second interval' 30 (([DateTime]::Parse($workerState.nextCheckUtc).ToUniversalTime() - [DateTime]::Parse($workerState.lastCheckUtc).ToUniversalTime()).TotalSeconds)
    Assert-Equal 'worker heartbeat independent' $true ($script:heartbeatCount -ge 5)
    Assert-Equal 'worker state instance present' $true (-not [string]::IsNullOrWhiteSpace($workerState.instanceId))
    $reportedStart = [DateTime]::Parse($workerState.startedUtc, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    Assert-Equal 'worker state real process start' $true ($reportedStart -le [DateTime]::UtcNow.AddMinutes(1) -and $reportedStart -ge [DateTime]::UtcNow.AddDays(-1))
    Assert-Equal 'worker state final stopped' $false $workerState.running

    $state = New-WorkerState 'heartbeat-during-probe'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.StatusDelayMilliseconds = 600
    $null = Start-TestWorker $state 1 100
    $probeWorkerState = Read-WorkerState $state
    $heartbeatPath = $state.StatePath + '.heartbeat.json'
    Assert-Equal 'independent heartbeat file exists' $true ([IO.File]::Exists($heartbeatPath))
    if ([IO.File]::Exists($heartbeatPath)) {
        $heartbeat = Get-Content -LiteralPath $heartbeatPath -Raw | ConvertFrom-Json
        Assert-Equal 'independent heartbeat instance' $probeWorkerState.instanceId $heartbeat.instanceId
        Assert-Equal 'independent heartbeat timestamp' $true (-not [string]::IsNullOrWhiteSpace($heartbeat.heartbeatUtc))
    }
    $script:server.StatusDelayMilliseconds = 0

    $state = New-WorkerState 'rejected-loop'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"ret_code":1}')
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'worker rejection one login' ($before + 1) $script:server.LoginRequestCount
    $events = @(Read-ActivityEvents $state)
    Assert-Equal 'rejection journaled once' 1 @($events -eq 'Login/Rejected/Auto').Count
    Assert-Equal 'automatic submission journaled once' 1 @($events -eq 'Login/Submitted/Auto').Count
    Assert-Equal 'worker rejection paused state' $true $workerState.paused
    Assert-Equal 'worker rejection second outcome' 'Paused' $workerState.lastAuthOutcome
    Assert-Equal 'worker continues detection while paused' $true ($workerState.lastCheckUtc -ne '')
    Assert-Equal 'worker paused status probes continue' $true (@($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count -ge 2)
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')

    $state = New-WorkerState 'unknown-loop'
    $script:activeStatePath = $state.StatePath
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>unknown</html>')
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'worker unknown zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'worker unknown stage' 'Unknown' $workerState.networkStage
    Assert-Equal 'worker unknown two checks' 2 $result.Iterations
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-WorkerState 'unreliable-config'
    [IO.File]::WriteAllText($state.ConfigPath, '{bad', [Text.UTF8Encoding]::new($false))
    $script:activeStatePath = $state.StatePath
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 1
    $workerState = Read-WorkerState $state
    Assert-Equal 'unreliable config zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'unreliable config detection only' 'DetectionOnly' $workerState.lastAuthOutcome
    Assert-Equal 'unreliable config state' 'Invalid' $workerState.configState

    $state = New-WorkerState 'request-timeout-boundary'
    Write-TestConfig $state.ConfigPath $true 30 60
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $result = Start-TestWorker $state 1
    Assert-Equal 'request timeout 60 accepted by config' 'Valid' (Get-CampusConfig $state.ConfigPath).State
    Assert-Equal 'request timeout 60 worker stays alive' 'Stopped' $result.Outcome
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-WorkerState 'online-single-round'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $statusBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $loginBefore = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 1
    $statusAfter = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    Assert-Equal 'online round one status request' ($statusBefore + 1) $statusAfter
    Assert-Equal 'online round zero login requests' $loginBefore $script:server.LoginRequestCount
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-WorkerState 'hot-reload'
    Write-TestConfig $state.ConfigPath $false
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'reload'
    $script:reloaded = $false
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 2
    Assert-Equal 'hot reload one login' ($before + 1) $script:server.LoginRequestCount
    $workerState = Read-WorkerState $state
    Assert-Equal 'hot reload second outcome' 'Accepted' $workerState.lastAuthOutcome

    $state = New-WorkerState 'disable-race'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.DisableConfigPathOnStatus = $state.ConfigPath
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 1
    $workerState = Read-WorkerState $state
    Assert-Equal 'disable race zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'disable race locked policy outcome' 'WorkerDisabled' $workerState.lastAuthOutcome
    $script:server.DisableConfigPathOnStatus = $null

    $state = New-WorkerState 'disable-race-before-send'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.DisableConfigPathOnStatus = $state.ConfigPath
    $script:server.DisableConfigPathOnStatusNumber = 2
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 1
    $workerState = Read-WorkerState $state
    Assert-Equal 'late disable race zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'late disable race locked policy outcome' 'WorkerDisabled' $workerState.lastAuthOutcome
    $script:server.DisableConfigPathOnStatus = $null
    $script:server.DisableConfigPathOnStatusNumber = 0

    $state = New-WorkerState 'signal'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'signal'
    $script:waitStarted = [DateTime]::UtcNow
    $result = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'injected signal advances check' 5 ($workerState.lastCheckElapsedMs / 1000.0)

    $state = New-WorkerState 'stop'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'stop'
    $result = Start-TestWorker $state 0
    Assert-Equal 'injected stop outcome' 'Stopped' $result.Outcome
    Assert-Equal 'injected stop one iteration' 1 $result.Iterations

    $state = New-WorkerState 'lost-short-schedule'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $script:server.LoginCloseWithoutResponse = $true
    $null = Start-TestWorker $state 1
    $shortState = Read-WorkerState $state
    Assert-Equal 'short pending confirmation deadline displayed' 15 (([DateTime]::Parse($shortState.nextAllowedUtc).ToUniversalTime() - [DateTime]::Parse($shortState.lastCheckUtc).ToUniversalTime()).TotalSeconds)
    Assert-Equal 'short pending confirmation advances check' 15 (([DateTime]::Parse($shortState.nextCheckUtc).ToUniversalTime() - [DateTime]::Parse($shortState.lastCheckUtc).ToUniversalTime()).TotalSeconds)
    $script:server.LoginCloseWithoutResponse = $false

    $state = New-WorkerState 'lost-response-backoff'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'recover-after-backoff'
    $script:server.LoginCloseWithoutResponse = $true
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 3
    $workerState = Read-WorkerState $state
    Assert-Equal 'worker lost response one login' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'worker long backoff keeps regular detection' 30 (([DateTime]::Parse($script:backoffNextCheck).ToUniversalTime() - [DateTime]::Parse($script:backoffLastCheck).ToUniversalTime()).TotalSeconds)
    Assert-Equal 'worker backoff deadline displayed' 60 (([DateTime]::Parse($script:backoffAllowed).ToUniversalTime() - [DateTime]::Parse($script:backoffLastCheck).ToUniversalTime()).TotalSeconds)
    Assert-Equal 'worker recovers during long backoff' 'Online' $workerState.networkStage
    Assert-Equal 'worker recovery no new login' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'worker recovery outcome' 'AlreadyOnline' $workerState.lastAuthOutcome
    Assert-Equal 'confirmed recovery drops long backoff' '' $workerState.nextAllowedUtc
    $script:server.LoginCloseWithoutResponse = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')

    # Reproduce the previous day's unanswered login surviving hours of internet access.
    foreach ($pending in @($true, $false)) {
        $state = New-WorkerState "internet-recovered-$pending"
        $script:activeStatePath = $state.StatePath
        $script:waitMode = ''
        $record = & (@(Get-Module CampusAuthentication)[0]) { New-AuthRecord }
        $record.attemptId = [Guid]::NewGuid().ToString('N')
        $record.pending = $pending
        $record.outcome = 'Unconfirmed'
        $record.consecutiveFailures = 7
        $record.lastAttemptUtc = [DateTime]::UtcNow.AddHours(-4).ToString('o')
        $record.cooldownUntilUtc = if ($pending) { [DateTime]::UtcNow.AddHours(-3).ToString('o') } else { [DateTime]::UtcNow.AddMinutes(14).ToString('o') }
        $record.lastReason = if ($pending) { 'UnconfirmedReply' } else { 'UnconfirmedOfflineBackoff' }
        Write-CampusAtomicJson $state.RecordPath $record
        $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
        $before = $script:server.LoginRequestCount
        $null = Start-TestWorker $state 1
        $workerState = Read-WorkerState $state
        Assert-Equal 'internet alone does not imply campus login' 'ExternalAvailable' $workerState.networkStage
        Assert-Equal 'usable internet avoids authentication' $before $script:server.LoginRequestCount
        Assert-Equal 'no stale deadline displayed' '' $workerState.nextAllowedUtc
        $saved = Read-CampusJson $state.RecordPath
        Assert-Equal 'internet recovery clears unresolved attempt' $false $saved.pending
        Assert-Equal 'internet recovery resets failure count' 0 $saved.consecutiveFailures
        Assert-Equal 'internet recovery not marked authenticated' 'InternetRestored' $saved.lastReason
        $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
        $null = Start-TestWorker $state 1
        Assert-Equal 'next outage first valid probe submits once' ($before + 1) $script:server.LoginRequestCount
    }
    $state = New-WorkerState 'manual-during-backoff'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-authenticate'
    $record.lastAttemptUtc = [DateTime]::UtcNow.AddSeconds(-40).ToString('o')
    Write-CampusAtomicJson $state.RecordPath $record
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'manual click bypasses auto backoff' 'Accepted' $workerState.lastCommandOutcome
    Assert-Equal 'no automatic duplicate during backoff' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'submission came from click' $true (@(Read-ActivityEvents $state) -contains 'Login/Submitted/Manual')
    $savedStatus = $script:server.StatusBody
    $savedInternet = $script:server.InternetBody
    $savedLogin = $script:server.LoginBody
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"msg":"  test-reply + [7]\nline 2.  "}')
    foreach ($online in 0,1) {
        $state = New-WorkerState "manual-usable-$online"
        $script:activeStatePath = $state.StatePath
        $script:waitMode = 'command-authenticate'
        $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
        $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":' + $online + ',"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
        $before = $script:server.LoginRequestCount
        $null = Start-TestWorker $state 2
        $ws = Read-WorkerState $state
        Assert-Equal "manual login with working Internet, online=$online" 'Accepted' $ws.lastCommandOutcome
        Assert-Equal "manual login confirms connectivity immediately, online=$online" $(if ($online -eq 1) { 'Online' } else { 'ExternalAvailable' }) $ws.networkStage
        Assert-Equal "exactly one form request, online=$online" ($before + 1) $script:server.LoginRequestCount
        Assert-Equal "explicit source, online=$online" $true (@(Read-ActivityEvents $state) -contains 'Login/Submitted/Manual')
        Assert-Equal 'reply command matches' $ws.lastCommandId $ws.lastLoginReply.commandId
        Assert-Equal 'reply instance matches' $ws.instanceId $ws.lastLoginReply.instanceId
        Assert-Equal 'worker reply exact' ('  test-reply + [7]' + [char]10 + 'line 2.  ') ([AHU.CampusNetwork.PortalReply]::Open($ws.lastLoginReply.protectedText))
        Assert-Equal 'no plaintext message on disk' $false ([IO.File]::ReadAllText($state.StatePath).Contains('test-reply'))
    }
    # Manual login when portal chkstatus returns result=0 while terminal IP is already online (ret_code=2) & Internet works
    $state = New-WorkerState 'manual-already-online-external'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-authenticate'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"ret_code":2,"msg":"IP already online!"}')
    $null = Start-TestWorker $state 2
    $wsAo = Read-WorkerState $state
    Assert-Equal 'manual AlreadyOnline preserves outcome' 'AlreadyOnline' $wsAo.lastCommandOutcome
    Assert-Equal 'manual AlreadyOnline transitions immediately to ExternalAvailable' 'ExternalAvailable' $wsAo.networkStage
    Assert-Equal 'manual AlreadyOnline records InternetAvailable detection' 'InternetAvailable' $wsAo.lastDetectionKind
    Assert-Equal 'manual AlreadyOnline keeps exact reply' 'IP already online!' ([AHU.CampusNetwork.PortalReply]::Open($wsAo.lastLoginReply.protectedText))

    # Manual Accepted when firewall takes a moment to open under long 1800s checkIntervalSeconds must recheck in <= 5s
    $state = New-WorkerState 'manual-accepted-fast-confirm-1800s'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","checkIntervalSeconds":1800,"internetCheckSeconds":1800,"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":10,"networkReadyTimeoutSeconds":120}}', [Text.UTF8Encoding]::new($false))
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-authenticate'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"msg":"ok"}')
    $null = Start-TestWorker $state 2
    $wsFast = Read-WorkerState $state
    Assert-Equal 'manual Accepted under 1800s interval still succeeds' 'Accepted' $wsFast.lastCommandOutcome
    Assert-Equal 'manual Accepted unconfirmed post-probe caps follow-up check to 5s' 5000 ($wsFast.nextCheckElapsedMs - $wsFast.lastCheckElapsedMs)
    $script:server.LoginBody = $savedLogin
    $script:server.StatusBody = $savedStatus
    $script:server.InternetBody = $savedInternet
    foreach ($mode in @('backoff','pending','accepted')) {
        $state = New-WorkerState "detect-preserves-$mode"
        $script:activeStatePath = $state.StatePath
        $script:waitMode = 'command-detect'
        $before = $script:server.LoginRequestCount
        if ($mode -eq 'backoff') { Write-CampusAtomicJson $state.RecordPath $record }
        $script:server.LoginCloseWithoutResponse = $mode -eq 'pending'
        $null = Start-TestWorker $state 2
        $ws = Read-WorkerState $state
        $expected = switch ($mode) { 'backoff' { 'Cooldown' } 'pending' { 'UnconfirmedCooldown' } 'accepted' { 'Accepted' } }
        Assert-Equal "detect preserves $mode" $expected $ws.lastAuthOutcome
        Assert-Equal "detect preserves $mode reason" (Read-CampusJson $state.RecordPath).lastReason $ws.lastReason
        Assert-Equal "detect still acknowledged during $mode" 'Detected' $ws.lastCommandOutcome
        Assert-Equal "detect does not submit during $mode" ($before + [int]($mode -ne 'backoff')) $script:server.LoginRequestCount
        Assert-Equal "detect preserves previous schedule during $mode" $(if ($mode -eq 'pending') { 15000 } else { 30000 }) $ws.nextCheckElapsedMs
    }
    $script:server.LoginCloseWithoutResponse = $false
    $state = New-WorkerState 'detect-deadline'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'detect-at-deadline'
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 3
    $ws = Read-WorkerState $state
    Assert-Equal 'overdue auto check follows read-only command after 200ms' 30210 $ws.lastCheckElapsedMs
    Assert-Equal 'overdue command is read-only' $false (@(Read-ActivityEvents $state) -contains 'Login/Submitted/Manual')
    Assert-Equal 'overdue check automatically submitted once' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'overdue check logged as automatic' $true (@(Read-ActivityEvents $state) -contains 'Login/Submitted/Auto')
    $script:waitMode = ''

    $state = New-WorkerState 'post-submit-disk-failure'
    $script:activeStatePath = $state.StatePath
    $script:server.ReplaceRecordWithDirectoryOnLogin = $state.RecordPath
    $before = $script:server.LoginRequestCount
    $result = Start-TestWorker $state 2
    Assert-Equal 'worker post-submit disk failure one login' ($before + 1) $script:server.LoginRequestCount
    $script:server.ReplaceRecordWithDirectoryOnLogin = $null

    $events = [AHU.CampusNetwork.CampusWindowsEventSource]::new()
    Assert-Equal 'real Windows event listener running' $true $events.IsRunning
    $events.InjectEventForTest('Network')
    Assert-Equal 'real event source synthetic network signal' 'Network' $events.WaitOne(1000)
    $events.InjectEventForTest('Resume')
    Assert-Equal 'real event source synthetic resume signal' 'Resume' $events.WaitOne(1000)
    Assert-Equal 'real event source wake timestamp' $true ($events.LastWakeTimeUtc -ne [DateTime]::MinValue)
    $events.Dispose()
    Assert-Equal 'real Windows event listener released' $false $events.IsRunning
    $fastRelease = $true
    for ($i = 0; $i -lt 5; $i++) {
        $quickEvents = [AHU.CampusNetwork.CampusWindowsEventSource]::new()
        $quickEvents.Dispose()
        if ($quickEvents.IsRunning) { $fastRelease = $false }
    }
    Assert-Equal 'event listener fast start release' $true $fastRelease

    $state = New-WorkerState 'event-debounce'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'event'
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'network event debounce check time' 7.5 ($workerState.lastCheckElapsedMs / 1000.0)

    $state = New-WorkerState 'continuous-events'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'continuous-event'
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'continuous events capped debounce' $true ($workerState.lastCheckElapsedMs -ge 2500 -and $workerState.lastCheckElapsedMs -le 2700)

    $state = New-WorkerState 'resume-disabled'
    Write-TestConfig $state.ConfigPath $true 30 10 120 $false
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'resume'
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'resume disabled keeps periodic check' 30 ($workerState.lastCheckElapsedMs / 1000.0)
    Assert-Equal 'resume timestamp reported' $true (-not [string]::IsNullOrWhiteSpace($workerState.lastWakeUtc))

    $state = New-WorkerState 'command-protocol'
    $commandPath = Join-Path $state.Directory 'command.json'
    $firstCommand = Send-CampusWorkerCommand -CommandPath $commandPath -StatePath $state.StatePath -Action Detect -TargetInstanceId 'instance-a' -Clock { $script:clock }
    $secondBlocked = $false
    try { $null = Send-CampusWorkerCommand -CommandPath $commandPath -StatePath $state.StatePath -Action Stop -TargetInstanceId 'instance-a' -Clock { $script:clock } }
    catch { $secondBlocked = $true }
    Assert-Equal 'command protocol one in flight' $true $secondBlocked
    Remove-Item -LiteralPath $commandPath -Confirm:$false

    $state = New-WorkerState 'command-stop'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-stop'
    $result = Start-TestWorker $state 0
    $workerState = Read-WorkerState $state
    Assert-Equal 'stop command outcome' 'Stopped' $result.Outcome
    Assert-Equal 'stop command acknowledged' 'Stopped' $workerState.lastCommandOutcome
    Assert-Equal 'stop command one iteration' 1 $result.Iterations

    $state = New-WorkerState 'command-detect'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-detect'
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'detect command acknowledged' 'Detected' $workerState.lastCommandOutcome
    Assert-Equal 'detect command read only' $before $script:server.LoginRequestCount
    Assert-Equal 'detect command reason' 'ReadOnlyCommand' $workerState.lastReason
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-WorkerState 'detect-forces-external'
    $record = & (@(Get-Module CampusAuthentication)[0]) { New-AuthRecord }
    $record.attemptId = [Guid]::NewGuid().ToString('N')
    $record.pending = $true
    $record.outcome = 'Pending'
    $record.lastReason = 'AttemptRecorded'
    & (@(Get-Module CampusAuthentication)[0]) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $recordBefore = [IO.File]::ReadAllText($state.RecordPath)
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-detect-online-failure'
    $externalBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    $null = Start-TestWorker $state 2
    $externalAfter = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    $workerState = Read-WorkerState $state
    Assert-Equal 'manual Detect forces external probe' ($externalBefore + 2) $externalAfter
    Assert-Equal 'manual Detect sees external failure' 'OnlineExternalFailure' $workerState.networkStage
    Assert-Equal 'manual Detect leaves auth record unchanged' $script:recordBeforeDetect ([IO.File]::ReadAllText($state.RecordPath))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')

    $state = New-WorkerState 'command-duplicate'
    Write-TestConfig $state.ConfigPath $false
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-duplicate'
    $null = Start-TestWorker $state 3
    $workerState = Read-WorkerState $state
    Assert-Equal 'duplicate command acknowledged' 'Duplicate' $workerState.lastCommandOutcome

    $state = New-WorkerState 'command-authenticate'
    Write-TestConfig $state.ConfigPath $false
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-authenticate'
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'manual command acknowledged' 'Accepted' $workerState.lastCommandOutcome
    Assert-Equal 'manual command uses admission and submits once' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'manual submission marked' $true (@(Read-ActivityEvents $state) -contains 'Login/Submitted/Manual')

    $state = New-WorkerState 'command-pause-resume'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-pauseresume'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $null = Start-TestWorker $state 3
    $workerState = Read-WorkerState $state
    Assert-Equal 'resume command acknowledged' 'Resumed' $workerState.lastCommandOutcome
    Assert-Equal 'pause then resume clears pause' $false $workerState.paused
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-WorkerState 'command-reject-resume'
    $script:activeStatePath = $state.StatePath
    $script:waitMode = 'command-reject-resume'
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"ret_code":1}')
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 2
    $workerState = Read-WorkerState $state
    Assert-Equal 'resume after rejection two logins' ($before + 2) $script:server.LoginRequestCount
    Assert-Equal 'resume after rejection final auth' 'Accepted' $workerState.lastAuthOutcome
    Assert-Equal 'resume after rejection not paused' $false $workerState.paused
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')

    $state = New-WorkerState 'detect-online-pending'
    $instanceId = [Guid]::NewGuid().ToString('N')
    $record = & (@(Get-Module CampusAuthentication)[0]) { New-AuthRecord }
    $record.attemptId = [Guid]::NewGuid().ToString('N')
    $record.pending = $true
    $record.outcome = 'Pending'
    $record.lastReason = 'AttemptRecorded'
    & (@(Get-Module CampusAuthentication)[0]) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $recordBefore = [IO.File]::ReadAllText($state.RecordPath)
    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
        -Action Detect -TargetInstanceId $instanceId -Clock { $script:clock }
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $before = $script:server.LoginRequestCount
    $null = Start-TestWorker $state 1 -InstanceId $instanceId
    Assert-Equal 'detect online pending zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'detect online pending record unchanged' $recordBefore ([IO.File]::ReadAllText($state.RecordPath))
    $workerState = Read-WorkerState $state
    Assert-Equal 'detect online pending final command' 'Detected' $workerState.lastCommandOutcome
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-WorkerState 'independent-publisher'
    $senderScript = Join-Path $state.Directory 'Send-Command.ps1'
    [IO.File]::WriteAllText($senderScript, @'
param($SourceRoot, $CommandPath, $StatePath, $Action, $TargetInstanceId, $ResultPath)
Import-Module (Join-Path $SourceRoot 'CampusCommands.psm1') -Force
$command = Send-CampusWorkerCommand -CommandPath $CommandPath -StatePath $StatePath -Action $Action -TargetInstanceId $TargetInstanceId
$command | ConvertTo-Json | Set-Content -LiteralPath $ResultPath -Encoding UTF8
'@, [Text.UTF8Encoding]::new($false))
    $commandPath = Join-Path $state.Directory 'command.json'
    $firstResult = Join-Path $state.Directory 'first-command.json'
    $firstSender = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $senderScript,
        '-SourceRoot', $sourceRoot, '-CommandPath', $commandPath, '-StatePath', $state.StatePath,
        '-Action', 'Detect', '-TargetInstanceId', 'instance-independent', '-ResultPath', $firstResult)
    $null = Wait-Process -Id $firstSender.Id -ErrorAction SilentlyContinue
    $firstCommand = Get-Content -LiteralPath $firstResult -Raw | ConvertFrom-Json
    [IO.File]::WriteAllText($state.StatePath, ('{{"schemaVersion":1,"lastCommandId":"{0}","lastCommandOutcome":"Detected"}}' -f $firstCommand.commandId), [Text.UTF8Encoding]::new($false))
    $secondResult = Join-Path $state.Directory 'second-command.json'
    $secondSender = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $senderScript,
        '-SourceRoot', $sourceRoot, '-CommandPath', $commandPath, '-StatePath', $state.StatePath,
        '-Action', 'Pause', '-TargetInstanceId', 'instance-independent', '-ResultPath', $secondResult)
    $null = Wait-Process -Id $secondSender.Id -ErrorAction SilentlyContinue
    $secondCommand = Get-Content -LiteralPath $secondResult -Raw | ConvertFrom-Json
    $preserved = Get-Content -LiteralPath $commandPath -Raw | ConvertFrom-Json
    Assert-Equal 'independent publisher replaces completed command' $secondCommand.commandId $preserved.commandId
    Assert-Equal 'independent publisher preserves action' 'Pause' $preserved.action

    $state = New-WorkerState 'command-stale-target'
    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
        -Action Stop -TargetInstanceId 'old-instance' -Clock { $script:clock }
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $null = Start-TestWorker $state 1
    $workerState = Read-WorkerState $state
    Assert-Equal 'old instance command ignored' 'IgnoredTarget' $workerState.lastCommandOutcome

    $state = New-WorkerState 'command-expired'
    $expired = [pscustomobject]@{
        schemaVersion = 1; commandId = [Guid]::NewGuid().ToString('N'); action = 'Stop'
        issuedUtc = $script:clock.AddMinutes(-2).ToString('o'); expiresUtc = $script:clock.AddMinutes(-1).ToString('o')
        targetInstanceId = 'any'
    }
    Write-CampusAtomicJson (Join-Path $state.Directory 'command.json') $expired
    $script:activeStatePath = $state.StatePath
    $script:waitMode = ''
    $null = Start-TestWorker $state 1
    $workerState = Read-WorkerState $state
    Assert-Equal 'expired command ignored' 'IgnoredExpired' $workerState.lastCommandOutcome

    # --- v1.0.2 WLAN state machine, capped backoff, radio probe, recovery & manual retry regressions ---
    function Write-WlanTestConfig {
        param([string]$Path, [bool]$ReconnectWifi = $true, [string]$Profile = 'Synthetic-WiFi', [bool]$Enabled = $true)
        [IO.File]::WriteAllText($Path,
            ('{{"schemaVersion":1,"worker":{{"enabled":{0},"checkIntervalSeconds":30,"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":10,"networkReadyTimeoutSeconds":120,"checkAfterResume":true,"reconnectWifi":{1},"targetWifiProfile":"{2}"}}}}' -f
                $(if ($Enabled) { 'true' } else { 'false' }),
                $(if ($ReconnectWifi) { 'true' } else { 'false' }),
                $Profile), [Text.UTF8Encoding]::new($false))
    }

    # 1. Capped backoff 60/120/240s continues retrying past 3 failures (DEF-1 fixed) & auth reason does not overwrite WLAN reason (DEF-2 fixed)
    $state = New-WorkerState 'wlan-capped-backoff-continues'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $diagWlan.ConnectAccepted = $false
    $diagWlan.ConnectOutcomeCode = 'ConnectFailed'
    $diagWlan.ConnectWin32Error = 1168
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $before = $script:server.LoginRequestCount
    # 16 iterations x 30s = 450s -> attempts at t=0 (1), t=60 (2), t=180 (3), t=420 (4, past old 3-failure lockout!)
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 16 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'wlan continues past 3 failures (4 attempts in 450s)' 4 $diagWlan.RequestCount
    Assert-Equal 'wlan failure count reaches 4' 4 $ws.wlanFailures
    Assert-Equal 'wlan reason preserved independently of auth reason' 'ConnectFailed' $ws.wlanReason
    Assert-Equal 'auth reason still NoCandidateForSubmission' 'NoCandidateForSubmission' $ws.lastReason
    Assert-Equal 'wlan nextAttemptUtc populated in cooldown' $true (-not [string]::IsNullOrWhiteSpace($ws.wlanNextAttemptUtc))
    Assert-Equal 'wlan failure backoff capped at 240s' 240 ([int][Math]::Round(([DateTime]::Parse($ws.wlanNextAttemptUtc).ToUniversalTime() - [DateTime]::Parse($ws.wlanLastAttemptUtc).ToUniversalTime()).TotalSeconds))
    Assert-Equal 'wlan failed attempts zero logins' $before $script:server.LoginRequestCount

    # 2. 3 failures -> manual network recovery -> re-disconnect resets failure count & retries immediately
    $state = New-WorkerState 'wlan-recovery-resets-failures'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.ConnectAccepted = $false
    $diagWlan.ConnectOutcomeCode = 'ConnectFailed'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; SawReset = $false; RequestsAtRecovery = -1 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 10 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            # After 3 failures (t >= 180s), simulate manual user recovery to online network at t=210s, then disconnect again at t=240s
            if ($ctx.Elapsed -ge 200000 -and $ctx.Elapsed -lt 235000) {
                $mutRoute.Current = $route
            } elseif ($ctx.Elapsed -ge 235000) {
                if (-not $ctx.SawReset) {
                    $curSt = Read-WorkerState $state
                    if ($curSt.wlanFailures -eq 0 -and $curSt.wlanReason -eq 'NetworkRecovered') {
                        $ctx.SawReset = $true
                        $ctx.RequestsAtRecovery = $diagWlan.RequestCount
                    }
                }
                $mutRoute.Current = $down
                $diagWlan.ConnectAccepted = $true
                $diagWlan.ConnectOutcomeCode = 'RequestAccepted'
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'wlan recovery reset failures to 0' $true $ctx.SawReset
    Assert-Equal 'wlan retries immediately after re-disconnect without waiting 240s' ($ctx.RequestsAtRecovery + 1) $diagWlan.RequestCount
    Assert-Equal 'wlan post-recovery reconnect accepted' 'RequestAccepted' $ws.wlanStatus
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')

    # 3. Changing targetWifiProfile clears old failure count & cooldown and retries new profile immediately
    $state = New-WorkerState 'wlan-target-profile-change'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.ConnectAccepted = $false
    $diagWlan.ConnectOutcomeCode = 'ProfileNotFound'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Switched = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.Switched -and $ctx.Elapsed -ge 5000) {
                $ctx.Switched = $true
                Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi-B'
                $diagWlan.ConnectAccepted = $true
                $diagWlan.ConnectOutcomeCode = 'RequestAccepted'
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'target profile change triggers immediate retry inside old cooldown' 2 $diagWlan.RequestCount
    Assert-Equal 'target profile change uses new profile' 'Synthetic-WiFi-B' $diagWlan.LastProfile
    Assert-Equal 'target profile change clears failures' 0 $ws.wlanFailures
    Assert-Equal 'target profile change accepted' 'RequestAccepted' $ws.wlanStatus

    # 4. Radio OFF (SoftwareOff / HardwareOff / NoInterface) = 0 connect calls & 0 logins; OFF -> ON recovers immediately
    foreach ($offCase in @(
        @{ State = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff; Detail = 'SoftwareRadioOff'; Status = 'RadioOff' },
        @{ State = [AHU.CampusNetwork.CampusWlanRadioState]::HardwareOff; Detail = 'HardwareRadioOff'; Status = 'RadioOff' },
        @{ State = [AHU.CampusNetwork.CampusWlanRadioState]::NoInterface; Detail = 'NoWirelessInterface'; Status = 'Unavailable' }
    )) {
        $state = New-WorkerState ('wlan-radio-' + $offCase.Detail)
        Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
        $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $diagWlan.RadioState = $offCase.State
        $diagWlan.ProbeAnyReady = $false
        $diagWlan.ProbeDetailCode = $offCase.Detail
        $before = $script:server.LoginRequestCount
        $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 2 `
            -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
            -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
        $ws = Read-WorkerState $state
        Assert-Equal ($offCase.Detail + ' zero connect calls') 0 $diagWlan.RequestCount
        Assert-Equal ($offCase.Detail + ' zero logins') $before $script:server.LoginRequestCount
        Assert-Equal ($offCase.Detail + ' status') $offCase.Status $ws.wlanStatus
        Assert-Equal ($offCase.Detail + ' reason') $offCase.Detail $ws.wlanReason
    }

    # Radio OFF -> ON transition clears old failure cooldown and recovers immediately
    $state = New-WorkerState 'wlan-radio-off-to-on'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.ProbeDetailCode = 'SoftwareRadioOff'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; TurnedOn = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.TurnedOn -and $ctx.Elapsed -ge 5000) {
                $ctx.TurnedOn = $true
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $diagWlan.ProbeAnyReady = $true
                $diagWlan.ProbeDetailCode = 'RadioOn'
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'radio off then on requests connect once' 1 $diagWlan.RequestCount
    Assert-Equal 'radio off then on status RequestAccepted' 'RequestAccepted' $ws.wlanStatus
    Assert-Equal 'radio off then on radioState On' 'On' $ws.wlanRadioState

    # 5. Async WlanConnect accepted waits for IPv4 (0 logins until IPv4 ready), then explicit offline submits ONLY once
    $state = New-WorkerState 'wlan-async-wait-ipv4-then-auth-once'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.ConnectAccepted = $true
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $script:server.OnlineAfterLogin = $true
    $before = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; LoginsAfterConnectCycle = -1; LoginsWhileStillNoIp = -1 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 4 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -eq 100 -and $ctx.LoginsAfterConnectCycle -lt 0) { $ctx.LoginsAfterConnectCycle = $script:server.LoginRequestCount }
            if ($ctx.Elapsed -eq 30100 -and $ctx.LoginsWhileStillNoIp -lt 0) { $ctx.LoginsWhileStillNoIp = $script:server.LoginRequestCount }
            if ($ctx.Elapsed -ge 55000) { $mutRoute.Current = $route }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $script:server.OnlineAfterLogin = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    Assert-Equal 'async wlan connect zero logins on connect cycle' $before $ctx.LoginsAfterConnectCycle
    Assert-Equal 'async wlan connect zero logins while still waiting IPv4' $before $ctx.LoginsWhileStillNoIp
    Assert-Equal 'async wlan connect requests once before IPv4' 1 $diagWlan.RequestCount
    Assert-Equal 'async wlan connect submits exactly once after IPv4 ready' ($before + 1) $script:server.LoginRequestCount

    # 6. Suppression checks: disabled, empty profile, paused, and event storm bounded
    $state = New-WorkerState 'wlan-disabled-empty-paused'
    Write-WlanTestConfig $state.ConfigPath $false 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 1 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'wlan disabled zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'wlan disabled status' 'Disabled' (Read-WorkerState $state).wlanStatus

    Write-WlanTestConfig $state.ConfigPath $true ''
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 1 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'wlan empty profile zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'wlan empty profile status' 'NoTargetProfile' (Read-WorkerState $state).wlanStatus

    # Event storm bounded by WLAN cooldown (at most 1 connect call across rapid network events in 20s)
    $state = New-WorkerState 'wlan-event-storm'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.ConnectAccepted = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 4 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; if ($ctx.Elapsed -lt 20000) { return 'Network' } return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'wlan event storm bounded to 1 attempt in cooldown' 1 $diagWlan.RequestCount

    # Manual Pause suppresses automatic WLAN reconnect
    $state = New-WorkerState 'wlan-manual-pause-suppress'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $pauseInst = [Guid]::NewGuid().ToString('N')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
        -Action Pause -TargetInstanceId $pauseInst -Clock { $ctx.Clock }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 1 -InstanceId $pauseInst `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'wlan manual pause zero auto connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'wlan manual pause status' 'SkippedPaused' (Read-WorkerState $state).wlanStatus

    # 7. Manual ReconnectWifi skips cooldown, enforces 5s rate-limit, records bound snapshot, and never submits login
    $state = New-WorkerState 'wlan-manual-retry-and-ratelimit'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.ConnectAccepted = $false
    $diagWlan.ConnectOutcomeCode = 'ConnectFailed'
    $retryInst = [Guid]::NewGuid().ToString('N')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Stage = 0; Cmd1Id = ''; Cmd2Id = ''; Cmd1Outcome = '' }
    $before = $script:server.LoginRequestCount
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 3 -InstanceId $retryInst `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Stage -eq 0 -and $ctx.Elapsed -ge 10000) {
                $ctx.Stage = 1
                $diagWlan.ConnectAccepted = $true
                $diagWlan.ConnectOutcomeCode = 'RequestAccepted'
                $c1 = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action ReconnectWifi -TargetInstanceId $retryInst -Clock { $ctx.Clock }
                $ctx.Cmd1Id = $c1.commandId
            } elseif ($ctx.Stage -eq 1 -and $ctx.Elapsed -ge 12000) {
                $ctx.Stage = 2
                $stMid = Read-WorkerState $state
                if ($null -ne $stMid.lastWlanRetryResult -and $stMid.lastWlanRetryResult.commandId -eq $ctx.Cmd1Id) {
                    $ctx.Cmd1Outcome = $stMid.lastWlanRetryResult.outcome
                }
                $c2 = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action ReconnectWifi -TargetInstanceId $retryInst -Clock { $ctx.Clock }
                $ctx.Cmd2Id = $c2.commandId
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'manual ReconnectWifi skips 60s cooldown' 'RequestAccepted' $ctx.Cmd1Outcome
    Assert-Equal 'manual ReconnectWifi rapid second click rate-limited' 'RateLimited' $ws.lastWlanRetryResult.outcome
    Assert-Equal 'manual ReconnectWifi second commandId bound' $ctx.Cmd2Id $ws.lastWlanRetryResult.commandId
    Assert-Equal 'manual ReconnectWifi instanceId bound' $retryInst $ws.lastWlanRetryResult.instanceId
    Assert-Equal 'manual ReconnectWifi rate-limit prevented 3rd connect call' 2 $diagWlan.RequestCount
    Assert-Equal 'manual ReconnectWifi zero logins' $before $script:server.LoginRequestCount

    # Manual ReconnectWifi when campus network is already connected (CandidateForRecheck) MUST NOT submit login
    $state = New-WorkerState 'wlan-manual-retry-no-login-on-candidate'
    Write-WlanTestConfig $state.ConfigPath $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $candInst = [Guid]::NewGuid().ToString('N')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $cCand = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
        -Action ReconnectWifi -TargetInstanceId $candInst -Clock { $ctx.Clock }
    $before = $script:server.LoginRequestCount
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 1 -InstanceId $candInst `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'manual ReconnectWifi on CandidateForRecheck zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'manual ReconnectWifi on CandidateForRecheck zero wlan connects' 0 $diagWlan.RequestCount
    Assert-Equal 'manual ReconnectWifi on CandidateForRecheck outcome' 'NetworkAlreadyConnected' $ws.lastWlanRetryResult.outcome
    Assert-Equal 'manual ReconnectWifi on CandidateForRecheck commandId' $cCand.commandId $ws.lastWlanRetryResult.commandId
    Assert-Equal 'first turn wifi command leaves initial automatic check due' 200 $ws.nextCheckElapsedMs

    # --- v1.0.3 auto-enable Wi-Fi when no broadband, PPPoE/wired deferral, async wait, failures, and rate-limiting ---
    function Write-AutoEnableConfig {
        param(
            [string]$Path,
            [bool]$ReconnectWifi = $true,
            [bool]$AutoEnable = $true,
            [string]$Profile = 'Synthetic-WiFi',
            [bool]$Enabled = $true,
            $DelaySeconds = $null,
            [int]$WifiRadioSeconds = 30,
            [int]$WifiConnectSeconds = 30
        )
        $delayFragment = if ($null -ne $DelaySeconds) { (',"autoEnableWifiDelaySeconds":{0}' -f [int]$DelaySeconds) } else { '' }
        [IO.File]::WriteAllText($Path,
            ('{{"schemaVersion":1,"worker":{{"enabled":{0},"wifiRadioCheckSeconds":{5},"wifiConnectCheckSeconds":{6},"checkIntervalSeconds":30,"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":10,"networkReadyTimeoutSeconds":120,"checkAfterResume":true,"reconnectWifi":{1},"autoEnableWifiWhenNoBroadband":{2}{4},"targetWifiProfile":"{3}"}}}}' -f
                $(if ($Enabled) { 'true' } else { 'false' }),
                $(if ($ReconnectWifi) { 'true' } else { 'false' }),
                $(if ($AutoEnable) { 'true' } else { 'false' }),
                $Profile,
                $delayFragment,
                $WifiRadioSeconds,
                $WifiConnectSeconds), [Text.UTF8Encoding]::new($false))
    }

    function New-UsageSnapshot {
        param(
            [bool]$Broadband = $false,
            [bool]$Other = $false,
            [bool]$Unknown = $false,
            [string]$Kind = 'None',
            [string]$Detail = 'None'
        )
        return [pscustomobject]@{
            HasActiveBroadband = $Broadband
            HasOtherActiveNetwork = $Other
            StatusUnknown = $Unknown
            Kind = $Kind
            DetailCode = $Detail
            RasError = [uint32]0
        }
    }

    # A. Broadband connected (PhysicalWired and ActivePppoeBroadband) + SoftwareOff => 0 radio enable, 0 connect, 0 login
    foreach ($bbCase in @(
        @{ Name = 'wired'; Kind = 'PhysicalWired'; Detail = 'PhysicalWiredActive' },
        @{ Name = 'pppoe'; Kind = 'ActivePppoeBroadband'; Detail = 'PppoeBroadbandActive' }
    )) {
        $state = New-WorkerState ('v103-broadband-' + $bbCase.Name)
        Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
        $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $diagWlan.ProbeAnyReady = $false
        $diagWlan.ProbeDetailCode = 'SoftwareRadioOff'
        $before = $script:server.LoginRequestCount
        $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
        $usage = New-UsageSnapshot -Broadband $true -Other $true -Kind $bbCase.Kind -Detail $bbCase.Detail
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $diagWlan -NetworkUsageInspector { $usage } -MutexName $state.MutexName -MaxIterations 2 `
            -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
            -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
        $ws = Read-WorkerState $state
        Assert-Equal ($bbCase.Name + ' broadband zero radio enable calls') 0 $diagWlan.RadioEnableCount
        Assert-Equal ($bbCase.Name + ' broadband zero connect calls') 0 $diagWlan.RequestCount
        Assert-Equal ($bbCase.Name + ' broadband zero logins') $before $script:server.LoginRequestCount
        Assert-Equal ($bbCase.Name + ' broadband wlanStatus') 'SkippedBroadband' $ws.wlanStatus
        Assert-Equal ($bbCase.Name + ' broadband wlanReason') $bbCase.Detail $ws.wlanReason
        Assert-Equal ($bbCase.Name + ' broadband phase') 'DeferredBroadband' $ws.wlanAutoEnablePhase
    }

    # B. Pure EvaluateNetworkUsage matrix: wired router, active PPPoE without underlying Ethernet IPv4, saved/disconnected PPPoE, VPN/virtual NIC, RAS unknown
    $wiredNic = [AHU.CampusNetwork.CampusAdapterSnapshot]@{
        Name = 'Ethernet'; Description = 'Realtek PCIe GbE'; InterfaceType = [Net.NetworkInformation.NetworkInterfaceType]::Ethernet
        OperationalStatus = [Net.NetworkInformation.OperationalStatus]::Up; IPv4Addresses = @('192.168.1.50')
    }
    $ethNoIpNic = [AHU.CampusNetwork.CampusAdapterSnapshot]@{
        Name = 'Ethernet'; Description = 'Realtek PCIe GbE'; InterfaceType = [Net.NetworkInformation.NetworkInterfaceType]::Ethernet
        OperationalStatus = [Net.NetworkInformation.OperationalStatus]::Up; IPv4Addresses = @('169.254.12.34')
    }
    $virtualVpnNic = [AHU.CampusNetwork.CampusAdapterSnapshot]@{
        Name = 'Clash'; Description = 'Wintun Userspace Tunnel'; InterfaceType = [Net.NetworkInformation.NetworkInterfaceType]::Ethernet
        OperationalStatus = [Net.NetworkInformation.OperationalStatus]::Up; IPv4Addresses = @('198.18.0.1')
    }
    $hotspotNic = [AHU.CampusNetwork.CampusAdapterSnapshot]@{
        Name = 'WLAN'; Description = 'Intel Wi-Fi 6'; InterfaceType = [Net.NetworkInformation.NetworkInterfaceType]::Wireless80211
        OperationalStatus = [Net.NetworkInformation.OperationalStatus]::Up; IPv4Addresses = @('172.20.10.2')
    }
    $rasEmpty = [AHU.CampusNetwork.CampusRasProbeResult]::new(); $rasEmpty.Succeeded = $true
    $rasPppoeActive = [AHU.CampusNetwork.CampusRasProbeResult]::new(); $rasPppoeActive.Succeeded = $true
    $rasPppoeActive.Connections.Add([AHU.CampusNetwork.CampusRasConnectionInfo]@{
        EntryName = 'HomeBroadband'; DeviceType = 'PPPoE'; DeviceName = 'WAN Miniport (PPPOE)'
        ConnectState = [AHU.CampusNetwork.CampusRasAbi]::RascsConnected; ErrorCode = 0
    })
    $rasPppoeDisc = [AHU.CampusNetwork.CampusRasProbeResult]::new(); $rasPppoeDisc.Succeeded = $true
    $rasPppoeDisc.Connections.Add([AHU.CampusNetwork.CampusRasConnectionInfo]@{
        EntryName = 'HomeBroadband'; DeviceType = 'PPPoE'; DeviceName = 'WAN Miniport (PPPOE)'
        ConnectState = [AHU.CampusNetwork.CampusRasAbi]::RascsDisconnected; ErrorCode = 0
    })
    $rasVpnActive = [AHU.CampusNetwork.CampusRasProbeResult]::new(); $rasVpnActive.Succeeded = $true
    $rasVpnActive.Connections.Add([AHU.CampusNetwork.CampusRasConnectionInfo]@{
        EntryName = 'WorkVPN'; DeviceType = 'vpn'; DeviceName = 'WAN Miniport (IKEv2)'
        ConnectState = [AHU.CampusNetwork.CampusRasAbi]::RascsConnected; ErrorCode = 0
    })
    $rasFailed = [AHU.CampusNetwork.CampusRasProbeResult]::new(); $rasFailed.Succeeded = $false; $rasFailed.Win32Error = 632

    $evWired = [AHU.CampusNetwork.CampusWlanPolicy]::EvaluateNetworkUsage([AHU.CampusNetwork.CampusAdapterSnapshot[]]@($wiredNic), $rasEmpty)
    Assert-Equal 'policy wired router is active broadband' $true $evWired.HasActiveBroadband
    Assert-Equal 'policy wired router detail' 'PhysicalWiredActive' $evWired.DetailCode

    $evPppoe = [AHU.CampusNetwork.CampusWlanPolicy]::EvaluateNetworkUsage([AHU.CampusNetwork.CampusAdapterSnapshot[]]@($ethNoIpNic), $rasPppoeActive)
    Assert-Equal 'policy active PPPoE without Ethernet IPv4 is broadband' $true $evPppoe.HasActiveBroadband
    Assert-Equal 'policy active PPPoE detail' 'PppoeBroadbandActive' $evPppoe.DetailCode

    $evPppoeDisc = [AHU.CampusNetwork.CampusWlanPolicy]::EvaluateNetworkUsage([AHU.CampusNetwork.CampusAdapterSnapshot[]]@($ethNoIpNic), $rasPppoeDisc)
    Assert-Equal 'policy disconnected PPPoE does not block' $false $evPppoeDisc.HasOtherActiveNetwork

    $evVpnVirtual = [AHU.CampusNetwork.CampusWlanPolicy]::EvaluateNetworkUsage([AHU.CampusNetwork.CampusAdapterSnapshot[]]@($ethNoIpNic, $virtualVpnNic), $rasVpnActive)
    Assert-Equal 'policy RAS VPN and virtual Wintun NIC do not block' $false $evVpnVirtual.HasOtherActiveNetwork

    $evHotspot = [AHU.CampusNetwork.CampusWlanPolicy]::EvaluateNetworkUsage([AHU.CampusNetwork.CampusAdapterSnapshot[]]@($hotspotNic), $rasEmpty)
    Assert-Equal 'policy active hotspot protected' $true $evHotspot.HasOtherActiveNetwork
    Assert-Equal 'policy active hotspot not broadband' $false $evHotspot.HasActiveBroadband

    $evRasFail = [AHU.CampusNetwork.CampusWlanPolicy]::EvaluateNetworkUsage([AHU.CampusNetwork.CampusAdapterSnapshot[]]@($ethNoIpNic), $rasFailed)
    Assert-Equal 'policy RAS failure fails safe' $true $evRasFail.HasOtherActiveNetwork
    Assert-Equal 'policy RAS failure marks unknown' $true $evRasFail.StatusUnknown
    Assert-Equal 'policy RAS failure detail' 'RasQueryUnknown' $evRasFail.DetailCode

    # C. Disconnected PPPoE + VPN/virtual NIC do NOT block auto-enable; radio already On does NOT call WlanSetInterface
    $state = New-WorkerState 'v103-already-on-no-toggle'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evVpnVirtual } -MutexName $state.MutexName -MaxIterations 1 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'radio already On zero radio-enable calls' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'radio already On proceeds to connect' 1 $diagWlan.RequestCount

    # D. Option OFF (autoEnableWifiWhenNoBroadband=false) + SoftwareOff => 0 radio enable, 0 connect, 0 login
    $state = New-WorkerState 'v103-option-off-zero-toggle'
    Write-AutoEnableConfig $state.ConfigPath $true $false 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.ProbeDetailCode = 'SoftwareRadioOff'
    $before = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'option off zero radio enable calls' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'option off zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'option off zero logins' $before $script:server.LoginRequestCount

    # E. HardwareOff, AirplaneModeOn, AccessDenied, SystemRejected, ProfileNotFound
    $state = New-WorkerState 'v103-airplane-mode-blocked'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'airplane mode zero radio enable calls' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'airplane mode zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'airplane mode reason' 'AirplaneModeOn' $ws.wlanReason
    Assert-Equal 'airplane mode phase' 'BlockedAirplaneMode' $ws.wlanAutoEnablePhase

    $state = New-WorkerState 'v103-hardware-off-blocked'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::HardwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.ProbeDetailCode = 'HardwareRadioOff'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'hardware off zero radio enable calls' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'hardware off zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'hardware off phase' 'BlockedHardwareOff' $ws.wlanAutoEnablePhase

    foreach ($errCase in @(
        @{ Name = 'access-denied'; Code = 'AccessDenied'; Win32 = 5 },
        @{ Name = 'system-rejected'; Code = 'SystemRejected'; Win32 = 50 }
    )) {
        $state = New-WorkerState ('v103-' + $errCase.Name)
        Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
        $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $diagWlan.ProbeAnyReady = $false
        $diagWlan.EnableAccepted = $false
        $diagWlan.EnableOutcomeCode = $errCase.Code
        $diagWlan.EnableWin32Error = [uint32]$errCase.Win32
        $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
        # 2 iterations within 30s -> 60s backoff prevents repeating on 2nd iteration
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
            -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
            -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
        $ws = Read-WorkerState $state
        Assert-Equal ($errCase.Name + ' single enable attempt inside backoff') 1 $diagWlan.RadioEnableCount
        Assert-Equal ($errCase.Name + ' zero connect calls') 0 $diagWlan.RequestCount
        Assert-Equal ($errCase.Name + ' status RadioEnableFailed') 'RadioEnableFailed' $ws.wlanStatus
        Assert-Equal ($errCase.Name + ' reason') $errCase.Code $ws.wlanReason
        Assert-Equal ($errCase.Name + ' next attempt scheduled') $true (-not [string]::IsNullOrWhiteSpace($ws.wlanRadioEnableNextAttemptUtc))
    }

    $state = New-WorkerState 'v103-profile-not-found'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Missing-Campus-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.ProbeProfileFound = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 1 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'missing profile skips WlanSetInterface' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'missing profile zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'missing profile status' 'ProfileNotFound' $ws.wlanStatus

    # F. Full 3-stage flow: SoftwareOff -> async RadioEnableRequested -> wait confirm On -> connect -> wait IPv4 -> auth ONCE (+ startup coexistence still 1 login!)
    $state = New-WorkerState 'v103-full-3stage-flow'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.EnableAccepted = $true
    $diagWlan.ConnectAccepted = $true
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $script:server.OnlineAfterLogin = $true
    $before = $script:server.LoginRequestCount
    $ctx = @{
        Clock = [DateTime]::UtcNow; Elapsed = [long]0
        Stage1Status = ''; Stage1Connects = -1; Stage1Logins = -1
        Stage2Status = ''; Stage2Enables = -1; Stage2Connects = -1
        Stage3Status = ''; Stage3Connects = -1; Stage3Logins = -1
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evVpnVirtual } -MutexName $state.MutexName -MaxIterations 6 `
        -RadioEnablePollIntervalMs 2000 -RadioEnableWaitTimeoutMs 15000 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -eq 100 -and -not $ctx.Stage1Status) {
                $s1 = Read-WorkerState $state
                $ctx.Stage1Status = $s1.wlanStatus
                $ctx.Stage1Connects = $diagWlan.RequestCount
                $ctx.Stage1Logins = $script:server.LoginRequestCount
            }
            if ($ctx.Elapsed -eq 2100 -and -not $ctx.Stage2Status) {
                $s2 = Read-WorkerState $state
                $ctx.Stage2Status = $s2.wlanStatus
                $ctx.Stage2Enables = $diagWlan.RadioEnableCount
                $ctx.Stage2Connects = $diagWlan.RequestCount
                # Now Windows confirms radio is On!
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $diagWlan.ProbeAnyReady = $true
                $diagWlan.ProbeDetailCode = 'RadioOn'
            }
            if ($ctx.Elapsed -eq 4100 -and -not $ctx.Stage3Status) {
                $s3 = Read-WorkerState $state
                $ctx.Stage3Status = $s3.wlanStatus
                $ctx.Stage3Connects = $diagWlan.RequestCount
                $ctx.Stage3Logins = $script:server.LoginRequestCount
            }
            # IPv4 & campus route arrive at t=30s (before iteration 4 at t=34s)
            if ($ctx.Elapsed -ge 30000) { $mutRoute.Current = $route }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    # Verify boot-time Startup entrypoint sharing the same auth ledger submits 0 extra logins
    $startupAfter = Invoke-CampusStartupLogin -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $mutRoute -HttpClient $script:client -Now { $ctx.Clock } -ElapsedMilliseconds { 0 } -Sleep { param($Ms) }
    $script:server.OnlineAfterLogin = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    Assert-Equal '3stage iter1 EnablingRadio' 'EnablingRadio' $ctx.Stage1Status
    Assert-Equal '3stage iter1 zero connect before radio confirmed On' 0 $ctx.Stage1Connects
    Assert-Equal '3stage iter1 zero login' $before $ctx.Stage1Logins
    Assert-Equal '3stage iter2 still waiting radio On' 'EnablingRadio' $ctx.Stage2Status
    Assert-Equal '3stage iter2 no duplicate WlanSetInterface' 1 $ctx.Stage2Enables
    Assert-Equal '3stage iter2 still zero connect' 0 $ctx.Stage2Connects
    Assert-Equal '3stage iter3 RequestAccepted after radio confirmed On' 'RequestAccepted' $ctx.Stage3Status
    Assert-Equal '3stage iter3 exactly one connect' 1 $ctx.Stage3Connects
    Assert-Equal '3stage iter3 zero login while waiting IPv4' $before $ctx.Stage3Logins
    Assert-Equal '3stage total radio enable calls' 1 $diagWlan.RadioEnableCount
    Assert-Equal '3stage total logins exactly once' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal '3stage startup coexistence zero extra logins' 0 $startupAfter.Submissions
    $events = @(Read-ActivityEvents $state)
    $prior = -1
    foreach ($expected in @('Radio/SoftwareOff/Auto', 'EnableRadio/Requested/Auto', 'EnableRadio/RadioEnableRequested/Auto',
        'Radio/On/Auto', 'Connect/Requested/Auto', 'Connect/RequestAccepted/Auto', 'Link/Ready/Auto',
        'Detection/CandidateForRecheck/Auto', 'Login/Submitted/Auto', 'Login/Accepted/Auto', 'Detection/OnlineExternalFailure/Auto',
        'Detection/AlreadyOnline/Startup')) {
        $index = [array]::IndexOf($events, $expected)
        Assert-Equal ('activity sequence ' + $expected) $true ($index -gt $prior)
        $prior = $index
    }
    Assert-Equal 'no repeated radio-off events' 1 @($events -eq 'Radio/SoftwareOff/Auto').Count
    Assert-Equal 'no false online recovery' 0 @($events -eq 'Detection/AlreadyOnline/Auto').Count
    Assert-Equal 'no repeated offline polls' 1 @($events -eq 'Detection/NoUsableRoute/Auto').Count
    $activity = [IO.File]::ReadAllText((Join-Path $state.Directory 'campus-activity.log'))
    Assert-Equal 'no activity secrets' $false ($activity -match 'synthetic|127\.0\.0\.1|AABBCCDDEEFF|http:|password|v46ip')

    # G. Broadband recovers mid-wait (after RadioEnableRequested, before connect) => cancels subsequent connect & login
    $state = New-WorkerState 'v103-broadband-midwait-cancel'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $before = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Usage = $evPppoeDisc }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $ctx.Usage } -MutexName $state.MutexName -MaxIterations 3 `
        -RadioEnablePollIntervalMs 2000 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -ge 1000) {
                # Broadband PPPoE connects while radio is turning on!
                $ctx.Usage = $evPppoe
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $diagWlan.ProbeAnyReady = $true
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'midwait broadband recovery zero connect calls' 0 $diagWlan.RequestCount
    Assert-Equal 'midwait broadband recovery zero logins' $before $script:server.LoginRequestCount
    Assert-Equal 'midwait broadband recovery status SkippedBroadband' 'SkippedBroadband' $ws.wlanStatus
    Assert-Equal 'midwait broadband recovery reason PppoeBroadbandActive' 'PppoeBroadbandActive' $ws.wlanReason

    # H. Event storm during radio-enable wait & AccessDenied cooldown is strictly rate-limited (<= 1 call)
    $state = New-WorkerState 'v103-event-storm-rate-limit'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.EnableAccepted = $false
    $diagWlan.EnableOutcomeCode = 'AccessDenied'
    $diagWlan.EnableWin32Error = 5
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 4 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; if ($ctx.Elapsed -lt 20000) { return 'Network' } return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'event storm radio enable bounded to 1 attempt in cooldown' 1 $diagWlan.RadioEnableCount

    # I. Manual Wi-Fi turn-off with default (legacy omitted = 0s) or explicit 0s requests enable in the SAME round (no 60s wait)
    foreach ($delayMode in @($null, 0)) {
        $label = if ($null -eq $delayMode) { 'legacy-omitted' } else { 'explicit-0' }
        $state = New-WorkerState ('v1013-manual-off-immediate-' + $label)
        Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true $delayMode
        $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
        $diagWlan.ConnectAccepted = $false
        $diagWlan.ConnectOutcomeCode = 'ConnectFailed'
        $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; TurnedOff = $false }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
            -WaitForSignal {
                param($Ms)
                $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
                $ctx.Elapsed += $Ms
                if (-not $ctx.TurnedOff -and $ctx.Elapsed -ge 5000) {
                    $ctx.TurnedOff = $true
                    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
                    $diagWlan.ProbeAnyReady = $false
                }
                return $null
            } `
            -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
        $ws = Read-WorkerState $state
        Assert-Equal ($label + ' manual turn-off requests enable in same round') 1 $diagWlan.RadioEnableCount
        Assert-Equal ($label + ' manual turn-off status EnablingRadio') 'EnablingRadio' $ws.wlanStatus
        Assert-Equal ($label + ' manual turn-off zero fake failures') 0 $ws.wlanRadioEnableFailures
        Assert-Equal ($label + ' effective delay reported as 0') 0 $ws.wlanAutoEnableDelaySeconds
    }

    # J. Read-only Detect never calls TryEnableSoftwareRadio even when option is enabled + SoftwareOff
    $state = New-WorkerState 'v103-detect-readonly-no-enable'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi'
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $detInst = [Guid]::NewGuid().ToString('N')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
        -Action Detect -TargetInstanceId $detInst -Clock { $ctx.Clock }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 1 -InstanceId $detInst `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'read-only Detect zero radio enable calls' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'read-only Detect zero connect calls' 0 $diagWlan.RequestCount

    # --- v1.0.13 auto-enable delay scheduling, event storm, hot-reload, failure separation, and radio state sync ---

    # K. Shorter-than-poll delay (5s with 30s check interval) schedules exact 5s monotonic wake (not swallowed by 30s poll)
    $state = New-WorkerState 'v1013-short-delay-5s'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 5
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $diagWlan.ConnectAccepted = $false
    $diagWlan.ConnectOutcomeCode = 'ConnectFailed'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; TurnedOff = $false; SnapAfterOff = $null }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 3 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.TurnedOff -and $ctx.Elapsed -ge 5000) {
                $ctx.TurnedOff = $true
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
                $diagWlan.ProbeAnyReady = $false
            }
            if ($ctx.Elapsed -eq 30100 -and $null -eq $ctx.SnapAfterOff) {
                $ctx.SnapAfterOff = Read-WorkerState $state
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal '5s delay waits on off detection' 'SoftwareRadioOffAutoEnableDelay' $ctx.SnapAfterOff.wlanReason
    Assert-Equal '5s delay phase WaitingDelay' 'WaitingDelay' $ctx.SnapAfterOff.wlanAutoEnablePhase
    Assert-Equal '5s delay zero fake failure count' 0 $ctx.SnapAfterOff.wlanRadioEnableFailures
    Assert-Equal '5s delay schedules 35000ms wake instead of 60000ms' 35000 $ctx.SnapAfterOff.nextCheckElapsedMs
    Assert-Equal '5s delay fires at exact 35000ms' 35000 $ws.lastCheckElapsedMs
    Assert-Equal '5s delay calls enable once after deadline' 1 $diagWlan.RadioEnableCount
    Assert-Equal '5s delay status EnablingRadio after fire' 'EnablingRadio' $ws.wlanStatus
    $events5s = @(Read-ActivityEvents $state)
    Assert-Equal '5s delay logs SoftwareRadioOffAutoEnableDelay' $true ($events5s -contains 'WifiPolicy/SoftwareRadioOffAutoEnableDelay/Auto')
    Assert-Equal '5s delay logs EnableRadio Requested' $true ($events5s -contains 'EnableRadio/Requested/Auto')

    # L. Custom delays: 12s (< 30s) and 45s (> 30s check interval, must fire at 45s not 60s)
    $state = New-WorkerState 'v1013-custom-delay-45s'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 45
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; EnablesAt30s = -1; NextAt30s = -1 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 3 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -eq 30100 -and $ctx.EnablesAt30s -lt 0) {
                $ctx.EnablesAt30s = $diagWlan.RadioEnableCount
                $ctx.NextAt30s = (Read-WorkerState $state).nextCheckElapsedMs
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal '45s custom delay still waiting at 30s check' 0 $ctx.EnablesAt30s
    Assert-Equal '45s custom delay schedules next check at exact 45000ms' 45000 $ctx.NextAt30s
    Assert-Equal '45s custom delay fires at exact 45000ms (not 60s)' 45000 $ws.lastCheckElapsedMs
    Assert-Equal '45s custom delay enables once' 1 $diagWlan.RadioEnableCount

    # M. Event storm during 15s delay MUST NOT postpone the 15s monotonic deadline
    $state = New-WorkerState 'v1013-delay-event-storm'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 15
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; EnablesBeforeDeadline = -1; FireElapsed = -1 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 8 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($diagWlan.RadioEnableCount -gt 0 -and $ctx.FireElapsed -lt 0) {
                $ctx.FireElapsed = (Read-WorkerState $state).lastCheckElapsedMs
            }
            if ($ctx.Elapsed -eq 14500) { $ctx.EnablesBeforeDeadline = $diagWlan.RadioEnableCount }
            if ($ctx.Elapsed -lt 14800 -and ($ctx.Elapsed % 1000) -eq 0) { return 'Network' }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'event storm zero enables before 15s deadline' 0 $ctx.EnablesBeforeDeadline
    Assert-Equal 'event storm enables once at exact 15s deadline' 1 $diagWlan.RadioEnableCount
    Assert-Equal 'event storm did not postpone 15s deadline' 15000 $ctx.FireElapsed

    # N. Hot-reload setting changes during active delay (60s -> 0s fires immediately; disabling auto-enable cancels)
    $state = New-WorkerState 'v1013-hot-reload-delay-to-0'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 60
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Changed = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.Changed -and $ctx.Elapsed -ge 5000) {
                $ctx.Changed = $true
                Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 0
                return 'Network'
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'hot-reload 60s to 0s enables immediately' 1 $diagWlan.RadioEnableCount
    Assert-Equal 'hot-reload 60s to 0s fires before 60s' $true ((Read-WorkerState $state).lastCheckElapsedMs -lt 15000)

    $state = New-WorkerState 'v1013-hot-reload-disable-cancels-delay'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 10
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Disabled = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.Disabled -and $ctx.Elapsed -ge 4000) {
                $ctx.Disabled = $true
                Write-AutoEnableConfig $state.ConfigPath $true $false 'Synthetic-WiFi' $true 10
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'disabling autoEnable before deadline cancels enable' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'disabling autoEnable sets SoftwareRadioOff reason' 'SoftwareRadioOff' (Read-WorkerState $state).wlanReason

    # O. Re-verify safety boundaries at deadline (broadband/airplane) & failure backoff separated from user delay
    $state = New-WorkerState 'v1013-delay-deadline-reverify-broadband'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 10
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Usage = $evPppoeDisc }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $ctx.Usage } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -ge 5000) { $ctx.Usage = $evWired }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'broadband arrival before delay deadline cancels enable' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'broadband arrival sets SkippedBroadband' 'SkippedBroadband' (Read-WorkerState $state).wlanStatus

    # Failure backoff (60s) separated from user delay (5s): real failure waits 60s, then retries without adding extra 5s
    $state = New-WorkerState 'v1013-delay-vs-failure-backoff'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 5
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $diagWlan.EnableAccepted = $false
    $diagWlan.EnableOutcomeCode = 'AccessDenied'
    $diagWlan.EnableWin32Error = 5
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; EnablesAt35s = -1 }
    # Iter 1 (t=0): starts 5s delay. Iter 2 (t=5s): tries & fails (AccessDenied -> 60s backoff until t=65s).
    # Iter 3 (t=30s) & Iter 4 (t=60s): still in 60s failure backoff (0 extra tries). Iter 5 (t=65s): backoff expires -> retries directly (2nd try)!
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 5 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -eq 35100 -and $ctx.EnablesAt35s -lt 0) { $ctx.EnablesAt35s = $diagWlan.RadioEnableCount }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $ws = Read-WorkerState $state
    Assert-Equal 'failure backoff holds at 1 try during 60s window' 1 $ctx.EnablesAt35s
    Assert-Equal 'failure backoff retries directly after 60s without extra 5s' 2 $diagWlan.RadioEnableCount
    Assert-Equal 'failure backoff wakes at exact 65000ms' 65000 $ws.lastCheckElapsedMs
    Assert-Equal 'failure backoff increments real failure count' 2 $ws.wlanRadioEnableFailures
    Assert-Equal 'failure backoff status RadioEnableFailed' 'RadioEnableFailed' $ws.wlanStatus

    # P. Requirement 2: External recovery with route updates worker-state.json wlanRadioState=On (no manual retry) AND handles turn-off AGAIN
    $state = New-WorkerState 'v1013-external-recovery-sync-and-reoff'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 15
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($route)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{
        Clock = [DateTime]::UtcNow; Elapsed = [long]0; Phase = 0
        SnapOff = $null; SnapRecovered = $null; SnapReOff = $null
    }
    # Iter 1 (t=0): routed + Radio On
    # Iter 2 (t=30s): SoftwareOff + NoUsableRoute -> enters 15s delay (deadline t=45s), wlanRadioState=SoftwareOff
    # Before t=45s (at t=35s): external switch turns Radio On + route recovers (InternetAvailable) + Network event
    # Iter 3 (t=37.5s): routed + Radio On -> MUST update worker-state.json wlanRadioState=On & log Radio/On without manual retry!
    # At t=42s: external switch turns SoftwareOff AGAIN + NoUsableRoute + Network event
    # Iter 4 (t=44.5s): NoUsableRoute + SoftwareOff -> enters fresh 15s delay (deadline t=59.5s), wlanRadioState=SoftwareOff
    # Iter 5 (t=59.5s): delay expires -> calls TryEnableSoftwareRadio once!
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 5 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Phase -eq 0 -and $ctx.Elapsed -ge 10000) {
                $ctx.Phase = 1
                $mutRoute.Current = $down
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
                $diagWlan.ProbeAnyReady = $false
            } elseif ($ctx.Phase -eq 1 -and $ctx.Elapsed -ge 35000) {
                $ctx.Phase = 2
                $ctx.SnapOff = Read-WorkerState $state
                $mutRoute.Current = $route
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $diagWlan.ProbeAnyReady = $true
                return 'Network'
            } elseif ($ctx.Phase -eq 2 -and $ctx.Elapsed -ge 42000) {
                $ctx.Phase = 3
                $ctx.SnapRecovered = Read-WorkerState $state
                $mutRoute.Current = $down
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
                $diagWlan.ProbeAnyReady = $false
                return 'Network'
            } elseif ($ctx.Phase -eq 3 -and $ctx.Elapsed -ge 46000 -and $null -eq $ctx.SnapReOff) {
                $ctx.SnapReOff = Read-WorkerState $state
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsFinal = Read-WorkerState $state
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    Assert-Equal 'external recovery phase1 SoftwareOff recorded' 'SoftwareOff' $ctx.SnapOff.wlanRadioState
    Assert-Equal 'external recovery phase2 updates wlanRadioState to On without manual retry' 'On' $ctx.SnapRecovered.wlanRadioState
    Assert-Equal 'external recovery phase2 clears wlanStatus to Idle' 'Idle' $ctx.SnapRecovered.wlanStatus
    Assert-Equal 'external recovery phase2 sets NetworkRecovered' 'NetworkRecovered' $ctx.SnapRecovered.wlanReason
    Assert-Equal 'external recovery phase2 clears delay phase' 'Idle' $ctx.SnapRecovered.wlanAutoEnablePhase
    Assert-Equal 'external recovery phase2 clears nextAttemptUtc' '' $ctx.SnapRecovered.wlanRadioEnableNextAttemptUtc
    Assert-Equal 're-off after recovery sets wlanRadioState SoftwareOff' 'SoftwareOff' $ctx.SnapReOff.wlanRadioState
    Assert-Equal 're-off after recovery enters fresh user delay' 'SoftwareRadioOffAutoEnableDelay' $ctx.SnapReOff.wlanReason
    Assert-Equal 're-off after recovery enables at fresh deadline' 1 $diagWlan.RadioEnableCount
    Assert-Equal 're-off final status EnablingRadio' 'EnablingRadio' $wsFinal.wlanStatus
    $syncEvents = @(Read-ActivityEvents $state)
    Assert-Equal 'activity log matches state with two Radio/SoftwareOff events' 2 @($syncEvents -eq 'Radio/SoftwareOff/Auto').Count
    Assert-Equal 'activity log matches state with two Radio/On events' 2 @($syncEvents -eq 'Radio/On/Auto').Count

    # Q. Requirement 2: Wired recovery while Wi-Fi stays SoftwareOff MUST NOT misjudge radio as On; turning Wi-Fi On while wired updates state without control action
    $state = New-WorkerState 'v1013-wired-recovery-wifi-still-off'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 30
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Stage = 0; SnapWiredOff = $null }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 3 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Stage -eq 0 -and $ctx.Elapsed -ge 5000) {
                $ctx.Stage = 1
                # Wired Ethernet connects while Wi-Fi switch stays SoftwareOff
                $mutRoute.Current = $route
                return 'Network'
            } elseif ($ctx.Stage -eq 1 -and $ctx.Elapsed -ge 15000) {
                $ctx.Stage = 2
                $ctx.SnapWiredOff = Read-WorkerState $state
                # Now user flips Wi-Fi switch On while staying on wired Ethernet
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $diagWlan.ProbeAnyReady = $true
                return 'Network'
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsWiredOn = Read-WorkerState $state
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    Assert-Equal 'wired recovery keeps wlanRadioState SoftwareOff (never falsely On)' 'SoftwareOff' $ctx.SnapWiredOff.wlanRadioState
    Assert-Equal 'wired recovery sets Idle NetworkRecovered' 'NetworkRecovered' $ctx.SnapWiredOff.wlanReason
    Assert-Equal 'wired wifi turned On updates wlanRadioState to On' 'On' $wsWiredOn.wlanRadioState
    Assert-Equal 'wired wifi state sync triggers zero radio enables' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'wired wifi state sync triggers zero connect calls' 0 $diagWlan.RequestCount

    # R. Requirement 2: Invalid/throwing probe & read-only Detect do not break state, delay schedule, or policy
    $state = New-WorkerState 'v1013-invalid-probe-and-readonly-detect'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 15
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $roInst = [Guid]::NewGuid().ToString('N')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Step = 0; SnapAfterThrow = $null; SnapAfterDetect = $null }
    # Iter 1 (t=0): SoftwareOff -> starts 15s delay (nextCheck=15000)
    # At t=3s: ThrowOnProbe=$true + Network event -> Iter 2 (t=5.5s): probe throws -> must keep SoftwareOff, 0 connects, nextCheck=15000!
    # At t=8s: ThrowOnProbe=$false + send Detect -> Iter 3 (t=8s): read-only Detect -> must NOT enable, nextCheck STILL 15000!
    # Iter 4 (t=15s): deadline expires -> enables once!
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 4 -InstanceId $roInst `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Step -eq 0 -and $ctx.Elapsed -ge 3000) {
                $ctx.Step = 1
                $diagWlan.ThrowOnProbe = $true
                return 'Network'
            } elseif ($ctx.Step -eq 1 -and $ctx.Elapsed -ge 8000) {
                $ctx.Step = 2
                $ctx.SnapAfterThrow = Read-WorkerState $state
                $diagWlan.ThrowOnProbe = $false
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action Detect -TargetInstanceId $roInst -Clock { $ctx.Clock }
            } elseif ($ctx.Step -eq 2 -and $ctx.Elapsed -ge 10000 -and $null -eq $ctx.SnapAfterDetect) {
                $ctx.SnapAfterDetect = Read-WorkerState $state
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsAfterAll = Read-WorkerState $state
    Assert-Equal 'throwing probe preserves wlanRadioState SoftwareOff' 'SoftwareOff' $ctx.SnapAfterThrow.wlanRadioState
    Assert-Equal 'throwing probe preserves 15s delay schedule' 15000 $ctx.SnapAfterThrow.nextCheckElapsedMs
    Assert-Equal 'throwing probe never blindly connects' 0 $diagWlan.RequestCount
    Assert-Equal 'read-only Detect preserves 15s delay schedule' 15000 $ctx.SnapAfterDetect.nextCheckElapsedMs
    Assert-Equal 'delay still fires cleanly at exact 15s after throw and Detect' 15000 $wsAfterAll.lastCheckElapsedMs
    Assert-Equal 'delay enables once after throw and Detect' 1 $diagWlan.RadioEnableCount

    # S. Switching targetWifiProfile during active delay resets the delay cleanly for the new target
    $state = New-WorkerState 'v1013-target-change-resets-delay'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 15
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Switched = $false; SnapAfterSwitch = $null }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 3 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.Switched -and $ctx.Elapsed -ge 5000) {
                $ctx.Switched = $true
                Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi-B' $true 15
                return 'Network'
            }
            if ($ctx.Switched -and $ctx.Elapsed -ge 8000 -and $null -eq $ctx.SnapAfterSwitch) {
                $ctx.SnapAfterSwitch = Read-WorkerState $state
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsSwitch = Read-WorkerState $state
    Assert-Equal 'target change restarts 15s delay from switch check (22500ms)' 22500 $ctx.SnapAfterSwitch.nextCheckElapsedMs
    Assert-Equal 'target change fires at new deadline' 22500 $wsSwitch.lastCheckElapsedMs
    Assert-Equal 'target change enables with new profile' 'Synthetic-WiFi-B' $diagWlan.LastEnableProfile
    Assert-Equal 'target change enables once' 1 $diagWlan.RadioEnableCount

    # T. AirplaneMode turning On before delay deadline cancels enable cleanly
    $state = New-WorkerState 'v1013-airplane-mode-cancels-delay'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 10
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -ge 5000) { $diagWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsAir = Read-WorkerState $state
    Assert-Equal 'airplane mode before delay deadline zero enables' 0 $diagWlan.RadioEnableCount
    Assert-Equal 'airplane mode before delay deadline phase BlockedAirplaneMode' 'BlockedAirplaneMode' $wsAir.wlanAutoEnablePhase

    # U. Read-only Detect on routed recovery updates wlanRadioState without prematurely clearing policy state
    $state = New-WorkerState 'v1013-detect-routed-readonly-policy'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 30
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlan.ProbeAnyReady = $false
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $roRouteInst = [Guid]::NewGuid().ToString('N')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Sent = $false; SnapAfterDetect = $null }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 3 -InstanceId $roRouteInst `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms)
            $ctx.Elapsed += $Ms
            if (-not $ctx.Sent -and $ctx.Elapsed -ge 5000) {
                $ctx.Sent = $true
                $mutRoute.Current = $route
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $diagWlan.ProbeAnyReady = $true
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action Detect -TargetInstanceId $roRouteInst -Clock { $ctx.Clock }
            } elseif ($ctx.Sent -and $ctx.Elapsed -ge 8000 -and $null -eq $ctx.SnapAfterDetect) {
                $ctx.SnapAfterDetect = Read-WorkerState $state
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsAfterAuto = Read-WorkerState $state
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    Assert-Equal 'routed Detect observes wlanRadioState On' 'On' $ctx.SnapAfterDetect.wlanRadioState
    Assert-Equal 'routed Detect preserves policy wlanStatus RadioOff' 'RadioOff' $ctx.SnapAfterDetect.wlanStatus
    Assert-Equal 'routed Detect preserves scheduled check' 30000 $ctx.SnapAfterDetect.nextCheckElapsedMs
    Assert-Equal 'subsequent auto check transitions policy to Idle NetworkRecovered' 'NetworkRecovered' $wsAfterAuto.wlanReason
    Assert-Equal 'subsequent auto check keeps wlanRadioState On' 'On' $wsAfterAuto.wlanRadioState

    $loginEntry = Get-Command (Join-Path $repoRoot 'src\Login.ps1')
    $workerEntry = Get-Command (Join-Path $repoRoot 'src\Worker.ps1')
    Assert-Equal 'login entry no destination override' $false ($loginEntry.Parameters.ContainsKey('PortalUri') -or $loginEntry.Parameters.ContainsKey('Uri'))
    Assert-Equal 'worker entry no destination override' $false ($workerEntry.Parameters.ContainsKey('PortalUri') -or $workerEntry.Parameters.ContainsKey('Uri'))

    # --- Independent Detection Intervals, Presets, Throttling, Events, Hot-Reload & Low Idle Overhead ---

    # 1. Presets, defaults, validation & legacy compatibility
    $presets = Get-CampusIntervalPresets
    Assert-Equal 'powerSaving preset 9 values' '30,30,60,120,600,3,0,120,120' (@(
        $presets.powerSaving.wifiRadioCheckSeconds, $presets.powerSaving.wifiConnectCheckSeconds, $presets.powerSaving.wiredBroadbandCheckSeconds,
        $presets.powerSaving.checkIntervalSeconds, $presets.powerSaving.internetCheckSeconds, $presets.powerSaving.networkChangeDebounceSeconds,
        $presets.powerSaving.autoEnableWifiDelaySeconds, $presets.powerSaving.wifiRetryBaseSeconds, $presets.powerSaving.retryBaseSeconds) -join ',')
    Assert-Equal 'balanced preset 9 values' '10,15,30,30,180,2.5,0,60,60' (@(
        $presets.balanced.wifiRadioCheckSeconds, $presets.balanced.wifiConnectCheckSeconds, $presets.balanced.wiredBroadbandCheckSeconds,
        $presets.balanced.checkIntervalSeconds, $presets.balanced.internetCheckSeconds, $presets.balanced.networkChangeDebounceSeconds,
        $presets.balanced.autoEnableWifiDelaySeconds, $presets.balanced.wifiRetryBaseSeconds, $presets.balanced.retryBaseSeconds) -join ',')
    Assert-Equal 'fast preset 9 values' '5,5,15,15,60,1,0,30,30' (@(
        $presets.fast.wifiRadioCheckSeconds, $presets.fast.wifiConnectCheckSeconds, $presets.fast.wiredBroadbandCheckSeconds,
        $presets.fast.checkIntervalSeconds, $presets.fast.internetCheckSeconds, $presets.fast.networkChangeDebounceSeconds,
        $presets.fast.autoEnableWifiDelaySeconds, $presets.fast.wifiRetryBaseSeconds, $presets.fast.retryBaseSeconds) -join ',')

    $defCfg = New-DefaultCampusConfig
    Assert-Equal 'default preset is balanced' 'balanced' $defCfg.Worker.intervalPreset
    Assert-Equal 'default advanced values' '2,15,240,900,10,120,15,5' (@(
        $defCfg.Worker.wifiEnablePollSeconds, $defCfg.Worker.wifiEnableTimeoutSeconds, $defCfg.Worker.wifiRetryMaxSeconds,
        $defCfg.Worker.retryMaxSeconds, $defCfg.Worker.requestTimeoutSeconds, $defCfg.Worker.networkReadyTimeoutSeconds,
        $defCfg.Worker.heartbeatIntervalSeconds, $defCfg.App.uiRefreshIntervalSeconds) -join ',')

    $ivCfgPath = Join-Path $testRoot 'intervals-validation.json'
    [IO.File]::WriteAllText($ivCfgPath, '{"schemaVersion":1,"unknownTop":"keep","worker":{"checkIntervalSeconds":45,"retryBaseSeconds":1,"retryMaxSeconds":86400,"requestTimeoutSeconds":1,"networkReadyTimeoutSeconds":1,"unknownNested":"keep"}}', [Text.UTF8Encoding]::new($false))
    $legacyRead = Get-CampusConfig $ivCfgPath
    Assert-Equal 'legacy wide-range custom config valid' 'Valid' $legacyRead.State
    Assert-Equal 'legacy custom resolves to custom preset' 'custom' $legacyRead.Worker.intervalPreset
    Assert-Equal 'legacy missing fields default to balanced' 10 $legacyRead.Worker.wifiRadioCheckSeconds
    Assert-Equal 'legacy missing heartbeat defaults to 15' 15 $legacyRead.Worker.heartbeatIntervalSeconds
    Assert-Equal 'legacy missing uiRefresh defaults to 5' 5 $legacyRead.App.uiRefreshIntervalSeconds
    Assert-Equal 'legacy missing themeMode defaults to system' 'system' $legacyRead.App.themeMode

    $badIntervalConfigs = @(
        '{"schemaVersion":1,"worker":{"intervalPreset":"turbo"}}',
        '{"schemaVersion":1,"worker":{"wifiRadioCheckSeconds":1}}',
        '{"schemaVersion":1,"worker":{"wifiConnectCheckSeconds":301}}',
        '{"schemaVersion":1,"worker":{"wiredBroadbandCheckSeconds":4}}',
        '{"schemaVersion":1,"worker":{"internetCheckSeconds":29}}',
        '{"schemaVersion":1,"worker":{"networkChangeDebounceSeconds":0.4}}',
        '{"schemaVersion":1,"worker":{"networkChangeDebounceSeconds":"2.5"}}',
        '{"schemaVersion":1,"worker":{"wifiRetryBaseSeconds":300,"wifiRetryMaxSeconds":240}}',
        '{"schemaVersion":1,"worker":{"wifiEnablePollSeconds":11}}',
        '{"schemaVersion":1,"worker":{"wifiEnableTimeoutSeconds":4}}',
        '{"schemaVersion":1,"worker":{"heartbeatIntervalSeconds":4}}',
        '{"schemaVersion":1,"worker":{"heartbeatIntervalSeconds":61}}',
        '{"schemaVersion":1,"worker":{},"app":{"uiRefreshIntervalSeconds":1}}',
        '{"schemaVersion":1,"worker":{},"app":{"uiRefreshIntervalSeconds":61}}',
        '{"schemaVersion":1,"worker":{},"app":{"themeMode":"neon"}}'
    )
    foreach ($badIv in $badIntervalConfigs) {
        [IO.File]::WriteAllText($ivCfgPath, $badIv, [Text.UTF8Encoding]::new($false))
        Assert-Equal ('invalid interval config rejected: ' + $badIv) 'Invalid' (Get-CampusConfig $ivCfgPath).State
    }

    # 2. Local Wi-Fi radio/connect polls MUST NOT trigger school portal or external internet HTTP requests
    $state = New-WorkerState 'iv-local-wifi-no-remote-poll'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"powerSaving","wifiRadioCheckSeconds":30,"wifiConnectCheckSeconds":30,"wiredBroadbandCheckSeconds":60,"checkIntervalSeconds":120,"internetCheckSeconds":600,"networkChangeDebounceSeconds":3,"autoEnableWifiDelaySeconds":0,"wifiRetryBaseSeconds":120,"retryBaseSeconds":120,"heartbeatIntervalSeconds":15}}', [Text.UTF8Encoding]::new($false))
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $statusBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $extBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $statusAfter = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $extAfter = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    Assert-Equal 'powerSaving local radio probed 5 times in 120s (0/30/60/90/120)' 5 $diagWlan.ProbeCount
    Assert-Equal 'powerSaving local radio ticks caused ZERO extra portal polls (only 2 at 0s and 120s)' ($statusBefore + 2) $statusAfter
    Assert-Equal 'powerSaving external probe only ran once in 120s (<600s)' ($extBefore + 1) $extAfter

    # 3. Stable InternetAvailable (portal offline, external OK) throttles BOTH external AND campus portal requests
    $state = New-WorkerState 'iv-stable-internet-available-throttle'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"balanced","wifiRadioCheckSeconds":10,"wifiConnectCheckSeconds":15,"wiredBroadbandCheckSeconds":30,"checkIntervalSeconds":30,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5,"autoEnableWifiDelaySeconds":0,"wifiRetryBaseSeconds":60,"retryBaseSeconds":60,"heartbeatIntervalSeconds":15}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $statusBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $extBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    $loginBefore = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    # 4 iterations: t=0 (1p+1e), t=30s (1p+0e -> enters stable throttle), t=180s (1p+1e), t=360s (1p+1e)
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -MutexName $state.MutexName -MaxIterations 4 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $statusAfter = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $extAfter = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    Assert-Equal 'stable InternetAvailable spans 360s in 4 checks' 360000 $ctx.Elapsed
    Assert-Equal 'stable InternetAvailable throttled portal requests to 4 (not 13)' ($statusBefore + 4) $statusAfter
    Assert-Equal 'stable InternetAvailable throttled external requests to 3 (not 13)' ($extBefore + 3) $extAfter
    Assert-Equal 'stable InternetAvailable zero logins' $loginBefore $script:server.LoginRequestCount

    # 4. NoUsableRoute skips ALL remote HTTP requests
    $state = New-WorkerState 'iv-no-route-zero-http'
    $statusBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $extBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0 }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -MutexName $state.MutexName -MaxIterations 3 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'no route zero portal HTTP requests' $statusBefore @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    Assert-Equal 'no route zero external HTTP requests' $extBefore @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count

    # 5. Network switch clears stale InternetAvailable cache immediately & authenticates
    $state = New-WorkerState 'iv-network-switch-clears-cache'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":30,"wifiConnectCheckSeconds":5,"wiredBroadbandCheckSeconds":30,"checkIntervalSeconds":120,"internetCheckSeconds":600,"networkChangeDebounceSeconds":1}}', [Text.UTF8Encoding]::new($false))
    $route2 = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
    $route2.InterfaceIndex = 22; $route2.InterfaceName = 'synthetic-campus-2'; $route2.InterfaceDescription = 'switched adapter'
    $route2.InterfaceType = 71; $route2.OperationalStatus = 1; $route2.SourceIPv4 = '127.0.0.1'; $route2.IsPhysicalAdapter = $true
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($route)
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $loginBefore = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Switched = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Switched -and $ctx.Elapsed -ge 4000) {
                $ctx.Switched = $true
                $mutRoute.Current = $route2
                $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'network switch detected at 5s local link check (well before 120s/600s)' 5000 $ctx.Elapsed
    Assert-Equal 'network switch cleared cache and authenticated once' ($loginBefore + 1) $script:server.LoginRequestCount

    # 6. Short-term connecting/IP-wait boost catches new IPv4 within 2s (instead of waiting 30s)
    $state = New-WorkerState 'iv-connecting-boost'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":30,"wifiConnectCheckSeconds":30,"wiredBroadbandCheckSeconds":30,"checkIntervalSeconds":60,"internetCheckSeconds":180,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi"}}', [Text.UTF8Encoding]::new($false))
    $mutRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.ConnectAccepted = $true
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $loginBefore = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; GotIp = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.GotIp -and $ctx.Elapsed -ge 3500) {
                $ctx.GotIp = $true
                $mutRoute.Current = $route
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'connecting boost caught IPv4 at 4s instead of 30s' 4000 $ctx.Elapsed
    Assert-Equal 'connecting boost authenticated once upon IPv4 ready' ($loginBefore + 1) $script:server.LoginRequestCount

    # 7. Native WLAN notification mapping (verified against Windows SDK l2cmn.h / wlanapi.h) & WlanRadio event on wired route makes ZERO remote HTTP calls
    Assert-Equal 'WLAN ACM 9 -> WlanConnecting' 'WlanConnecting' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 9))
    Assert-Equal 'WLAN ACM 10 -> WlanConnected' 'WlanConnected' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 10))
    Assert-Equal 'WLAN ACM 11 -> WlanDisconnected' 'WlanDisconnected' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 11))
    Assert-Equal 'WLAN ACM 13 -> WlanInterface' 'WlanInterface' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 13))
    Assert-Equal 'WLAN ACM 14 -> WlanInterface' 'WlanInterface' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 14))
    Assert-Equal 'WLAN ACM 20 -> WlanDisconnected' 'WlanDisconnected' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 20))
    Assert-Equal 'WLAN ACM 21 -> WlanDisconnected' 'WlanDisconnected' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 21))
    Assert-Equal 'WLAN MSM 4 (connected) -> WlanConnected' 'WlanConnected' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 4))
    Assert-Equal 'WLAN MSM 7 (radio_state_change) -> WlanRadio' 'WlanRadio' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 7))
    Assert-Equal 'WLAN MSM 10 (disconnected) -> WlanDisconnected' 'WlanDisconnected' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 10))
    Assert-Equal 'WLAN MSM 13 (adapter_removal) -> WlanInterface' 'WlanInterface' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 13))
    Assert-Equal 'WLAN MSM 14 (adapter_operation_mode_change) -> WlanOperationMode' 'WlanOperationMode' ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 14))
    Assert-Equal 'WLAN MSM 2 (associated) ignored' $null ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 2))
    Assert-Equal 'WLAN MSM 59 (invalid old code) ignored' $null ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, 59))
    Assert-Equal 'WLAN noisy ACM 19 ignored' $null ([AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(8, 19))

    $state = New-WorkerState 'iv-wlan-radio-event-local-only'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":30,"wifiConnectCheckSeconds":30,"checkIntervalSeconds":120,"internetCheckSeconds":600,"networkChangeDebounceSeconds":1}}', [Text.UTF8Encoding]::new($false))
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $statusBefore = @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; SentRadio = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 1 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.SentRadio -and $ctx.Elapsed -ge 5000) {
                $ctx.SentRadio = $true
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
                return 'WlanRadio'
            }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 10000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'WlanRadio event on routed connection zero extra portal probes' ($statusBefore + 1) @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count

    # 8. Hot-reload without restart: PowerSaving (120s campus / 30s hb) -> Fast (15s campus / 5s hb / 1s debounce) + no redundant state writes during idle
    $state = New-WorkerState 'iv-hot-reload-and-no-redundant-state-write'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"powerSaving","wifiRadioCheckSeconds":30,"wifiConnectCheckSeconds":30,"wiredBroadbandCheckSeconds":60,"checkIntervalSeconds":120,"internetCheckSeconds":600,"networkChangeDebounceSeconds":3,"wifiRetryBaseSeconds":120,"wifiRetryMaxSeconds":240,"heartbeatIntervalSeconds":10}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Switched = $false; IdleStateStamp0 = ''; IdleStateStamp8 = ''; HbCount = 0; LastHb = '' }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -MutexName $state.MutexName -MaxIterations 2 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if ($ctx.Elapsed -eq 1000) { $ctx.IdleStateStamp0 = [IO.File]::ReadAllText($state.StatePath) }
            if ($ctx.Elapsed -eq 12000) { $ctx.IdleStateStamp8 = [IO.File]::ReadAllText($state.StatePath) }
            $hbF = $state.StatePath + '.heartbeat.json'
            if ([IO.File]::Exists($hbF)) {
                $hbNow = (Get-Content -LiteralPath $hbF -Raw | ConvertFrom-Json).heartbeatUtc
                if ($hbNow -ne $ctx.LastHb) { $ctx.LastHb = $hbNow; $ctx.HbCount++ }
            }
            if (-not $ctx.Switched -and $ctx.Elapsed -ge 13000) {
                $ctx.Switched = $true
                [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"fast","wifiRadioCheckSeconds":5,"wifiConnectCheckSeconds":5,"wiredBroadbandCheckSeconds":15,"checkIntervalSeconds":15,"internetCheckSeconds":60,"networkChangeDebounceSeconds":1,"autoEnableWifiDelaySeconds":0,"wifiRetryBaseSeconds":30,"retryBaseSeconds":30,"wifiRetryMaxSeconds":120,"heartbeatIntervalSeconds":5}}', [Text.UTF8Encoding]::new($false))
                return 'Config'
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsHot = Read-WorkerState $state
    Assert-Equal 'idle wait does not rewrite worker-state.json across heartbeat' $ctx.IdleStateStamp0 $ctx.IdleStateStamp8
    Assert-Equal 'hot-reload 120s->15s fires second check at 15s (not 120s)' 15000 $wsHot.lastCheckElapsedMs
    Assert-Equal 'hot-reload updates reported preset to fast' 'fast' $wsHot.intervalPreset
    Assert-Equal 'hot-reload updates reported heartbeatIntervalSeconds to 5' 5 $wsHot.heartbeatIntervalSeconds

    # 9. Balanced 10s independent radio poll catches Wi-Fi turn-off at 10s (5s delay fires at 15s, not 35s)
    $state = New-WorkerState 'iv-balanced-10s-radio-5s-delay'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 5 10 15
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $diagWlan.ConnectAccepted = $false
    $diagWlan.ConnectOutcomeCode = 'ConnectFailed'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; TurnedOff = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 3 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.TurnedOff -and $ctx.Elapsed -ge 5000) {
                $ctx.TurnedOff = $true
                $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
                $diagWlan.ProbeAnyReady = $false
            }
            return $null
        } `
        -StopRequested { $false } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    $wsBal = Read-WorkerState $state
    Assert-Equal 'balanced 10s radio poll fires 5s delay at 15000ms (not 35000ms)' 15000 $wsBal.lastCheckElapsedMs
    Assert-Equal 'balanced 10s radio poll enables once' 1 $diagWlan.RadioEnableCount

    # 10. Real OS event wakeup for manual command & config signal (with slow 5s fallback)
    $evRoot = New-WorkerState 'iv-os-event-wakeup'
    $evCmdPath = Join-Path $evRoot.Directory 'command.json'
    $realEvents = [AHU.CampusNetwork.CampusWindowsEventSource]::new($evCmdPath, $evRoot.ConfigPath)
    try {
        $null = Send-CampusWorkerCommand -CommandPath $evCmdPath -StatePath $evRoot.StatePath -Action Detect -TargetInstanceId 'inst-wake'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $sigCmd = $realEvents.WaitOne(5000)
        $sw.Stop()
        Assert-Equal 'real OS command signal wakes immediately' 'Command' $sigCmd
        Assert-Equal 'real OS command signal latency under 500ms' $true ($sw.ElapsedMilliseconds -lt 500)

        $cfgObj = Get-CampusConfig $evRoot.ConfigPath
        Write-CampusConfig $evRoot.ConfigPath $cfgObj
        $sw2 = [Diagnostics.Stopwatch]::StartNew()
        $sigCfg = $realEvents.WaitOne(5000)
        $sw2.Stop()
        Assert-Equal 'real OS config signal wakes immediately' 'Config' $sigCfg
        Assert-Equal 'real OS config signal latency under 500ms' $true ($sw2.ElapsedMilliseconds -lt 500)
    } finally {
        $realEvents.Dispose()
    }
    Assert-Equal 'real OS event source disposed cleanly' $false $realEvents.IsRunning

    # === Round 2 Regression Suite: Exact Timestamps, Counts, Deadlines, Disk Writes & Event/Hot-Reload Edge Cases ===
    $getStatusCount = { @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/drcom/chkstatus') }).Count }
    $getExtCount = { @($script:server.paths.ToArray() | Where-Object { $_.StartsWith('/connecttest.txt') }).Count }
    $joinMs = { param($list) ($list -join ',') }

    # R1 (P1-B): Invalid portal HTML (Unknown) MUST NOT amplify school requests on 2s local radio ticks
    $state = New-WorkerState 'reg-invalid-portal-no-amplification'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":2,"wifiConnectCheckSeconds":15,"wiredBroadbandCheckSeconds":30,"checkIntervalSeconds":60,"internetCheckSeconds":120,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>invalid-portal</html>')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new() }
    $sampleR1 = {
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
        $ne = & $getExtCount; while ($ctx.PrevE -lt $ne) { $ctx.E.Add($ctx.Elapsed); $ctx.PrevE++ }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR1; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 65000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR1
    Assert-Equal 'P1-B invalid portal school timestamps only at 0 and 60000' '0,60000' (& $joinMs $ctx.S)
    Assert-Equal 'P1-B invalid portal external count is 0' 0 $ctx.E.Count

    # R2 (P1-C schoolSlow + P2-5 same): campus=120s, internet=30s -> independent external probes, 0 extra school polls, 0 identical state rewrites
    $state = New-WorkerState 'reg-school-slow-independent-internet'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":30,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $diagWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{
        Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount)
        S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new()
        MidNextCheck = -1; StateStampAfterT0 = 0L; StateStampAt95s = 0L
    }
    $sampleR2 = {
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
        $ne = & $getExtCount; while ($ctx.PrevE -lt $ne) { $ctx.E.Add($ctx.Elapsed); $ctx.PrevE++ }
        if ($ctx.Elapsed -eq 1000 -and $ctx.StateStampAfterT0 -eq 0L -and [IO.File]::Exists($state.StatePath)) {
            $ctx.StateStampAfterT0 = ([IO.FileInfo]::new($state.StatePath)).LastWriteTimeUtc.Ticks
        }
        if ($ctx.Elapsed -eq 95000 -and $ctx.MidNextCheck -lt 0) {
            $ctx.MidNextCheck = (Read-WorkerState $state).nextCheckElapsedMs
            $ctx.StateStampAt95s = ([IO.FileInfo]::new($state.StatePath)).LastWriteTimeUtc.Ticks
        }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR2; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 121000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR2
    Assert-Equal 'P1-C schoolSlow school timestamps' '0,120000' (& $joinMs $ctx.S)
    Assert-Equal 'P1-C schoolSlow internet timestamps' '0,30000,60000,90000,120000' (& $joinMs $ctx.E)
    Assert-Equal 'P1-C schoolSlow next campus due stays 120000 at 95s' 120000 $ctx.MidNextCheck
    Assert-Equal 'P2-5 no identical worker-state.json rewrites across unchanged ticks' $ctx.StateStampAfterT0 $ctx.StateStampAt95s

    # R3 (P1-C stagger): campus=45s, internet=60s -> zero cross-rescheduling
    $state = New-WorkerState 'reg-stagger-campus-internet'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":45,"internetCheckSeconds":60,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new() }
    $sampleR3 = {
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
        $ne = & $getExtCount; while ($ctx.PrevE -lt $ne) { $ctx.E.Add($ctx.Elapsed); $ctx.PrevE++ }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR3; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 100000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR3
    Assert-Equal 'P1-C stagger school timestamps' '0,45000,90000' (& $joinMs $ctx.S)
    Assert-Equal 'P1-C stagger internet timestamps' '0,60000' (& $joinMs $ctx.E)
    Assert-Equal 'P1-C stagger next campus due is 135000' 135000 (Read-WorkerState $state).nextCheckElapsedMs

    # R4 (External Failure Policy): missedDue (campus=120s, internet=30s) & failShort (campus=15s, internet=3600s)
    $state = New-WorkerState 'reg-external-failure-missedDue'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":30,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new(); Stage35 = ''; Stage65 = '' }
    $sampleR4a = {
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
        $ne = & $getExtCount; while ($ctx.PrevE -lt $ne) { $ctx.E.Add($ctx.Elapsed); $ctx.PrevE++ }
        if ($ctx.Elapsed -eq 35000 -and -not $ctx.Stage35) { $ctx.Stage35 = (Read-WorkerState $state).networkStage }
        if ($ctx.Elapsed -eq 55000) { $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test') }
        if ($ctx.Elapsed -eq 65000 -and -not $ctx.Stage65) { $ctx.Stage65 = (Read-WorkerState $state).networkStage }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR4a; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 95000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR4a
    Assert-Equal 'ExtFailure missedDue school only at 0' '0' (& $joinMs $ctx.S)
    Assert-Equal 'ExtFailure missedDue internet at 0,30000,60000,90000' '0,30000,60000,90000' (& $joinMs $ctx.E)
    Assert-Equal 'ExtFailure missedDue stage at 35s is OnlineExternalFailure' 'OnlineExternalFailure' $ctx.Stage35
    Assert-Equal 'ExtFailure missedDue recovers to Online at 60s' 'Online' $ctx.Stage65

    $state = New-WorkerState 'reg-external-failure-failShort'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":15,"internetCheckSeconds":3600,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new() }
    $sampleR4b = {
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
        $ne = & $getExtCount; while ($ctx.PrevE -lt $ne) { $ctx.E.Add($ctx.Elapsed); $ctx.PrevE++ }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR4b; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 50000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR4b
    Assert-Equal 'ExtFailure failShort school at 0,15000,30000,45000' '0,15000,30000,45000' (& $joinMs $ctx.S)
    Assert-Equal 'ExtFailure failShort internet only at 0 (respects 3600s)' '0' (& $joinMs $ctx.E)
    Assert-Equal 'ExtFailure failShort stage stays OnlineExternalFailure' 'OnlineExternalFailure' (Read-WorkerState $state).networkStage

    # R5 (P1-C freeExp + drop escalation): InternetAvailable checks external independently, escalates to auth immediately on drop
    $state = New-WorkerState 'reg-internet-available-drop-escalation'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":30,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $script:server.OnlineAfterLogin = $true
    $loginBefore = $script:server.LoginRequestCount
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new(); SchoolAt35 = -1 }
    $sampleR5 = {
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
        $ne = & $getExtCount; while ($ctx.PrevE -lt $ne) { $ctx.E.Add($ctx.Elapsed); $ctx.PrevE++ }
        if ($ctx.Elapsed -eq 35000 -and $ctx.SchoolAt35 -lt 0) { $ctx.SchoolAt35 = $ctx.S.Count }
        if ($ctx.Elapsed -eq 55000) { $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable') }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR5; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 70000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR5
    $script:server.OnlineAfterLogin = $false
    Assert-Equal 'P1-C freeExp 30s external check does NOT call school portal' 1 $ctx.SchoolAt35
    Assert-Equal 'P1-C freeExp external drop at 60s escalates and submits auth once' ($loginBefore + 1) $script:server.LoginRequestCount
    Assert-Equal 'P1-C freeExp escalation happens at 60000ms (not delayed to 120s)' $true ($ctx.S.Contains([long]60000))

    # R6 (P1-D retry120): 5s local radio ticks MUST NOT postpone Wi-Fi connect/retry deadline to 120s
    $state = New-WorkerState 'reg-wifi-retry-independent-of-radio'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":5,"wifiConnectCheckSeconds":17,"wiredBroadbandCheckSeconds":60,"checkIntervalSeconds":120,"internetCheckSeconds":180,"wifiRetryBaseSeconds":30,"wifiRetryMaxSeconds":240}}', [Text.UTF8Encoding]::new($false))
    $diagWlanRetry = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlanRetry.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $diagWlanRetry.ConnectAccepted = $false
    $diagWlanRetry.ConnectOutcomeCode = 'ConnectFailed'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevC = 0; PrevS = (& $getStatusCount); C = [Collections.Generic.List[long]]::new() }
    $sampleR6 = { while ($ctx.PrevC -lt $diagWlanRetry.RequestCount) { $ctx.C.Add($ctx.Elapsed); $ctx.PrevC++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlanRetry -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR6; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 100000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR6
    Assert-Equal 'P1-D Wi-Fi connect retry timestamps exact 0,30000,90000' '0,30000,90000' (& $joinMs $ctx.C)
    Assert-Equal 'P1-D Wi-Fi retry makes zero HTTP requests' $ctx.PrevS (& $getStatusCount)

    # R7 (P2-1 debounceEdge): route switch + Network + WlanConnected coalesced; 5s radio tick MUST NOT pierce debounce
    $state = New-WorkerState 'reg-route-switch-respects-debounce'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":5,"wifiConnectCheckSeconds":15,"wiredBroadbandCheckSeconds":30,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $mutRouteDeb = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($route)
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new(); Ev1 = $false; Ev2 = $false }
    $sampleR7 = { $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutRouteDeb -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal {
            param($Ms)
            & $sampleR7
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Ev1 -and $ctx.Elapsed -eq 4000) { $ctx.Ev1 = $true; $mutRouteDeb.Current = $route2; return 'Network' }
            if (-not $ctx.Ev2 -and $ctx.Elapsed -eq 4100) { $ctx.Ev2 = $true; return 'WlanConnected' }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 10000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR7
    Assert-Equal 'P2-1 route switch respects debounce (only 0 and 6500, no piercing at 4000/5000)' '0,6500' (& $joinMs $ctx.S)

    # R8 (P2-2 pureDelayReload): pure Config hot-reload of autoEnableWifiDelaySeconds 45->0 fires immediately at 1000ms
    $state = New-WorkerState 'reg-pure-delay-hot-reload'
    Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 45 30 30
    $diagWlanDelay = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWlanDelay.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWlanDelay.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Reloaded = $false; EnableAt = -1L }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlanDelay -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal {
            param($Ms)
            if ($diagWlanDelay.RadioEnableCount -gt 0 -and $ctx.EnableAt -lt 0) { $ctx.EnableAt = $ctx.Elapsed }
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Reloaded -and $ctx.Elapsed -eq 1000) {
                $ctx.Reloaded = $true
                Write-AutoEnableConfig $state.ConfigPath $true $true 'Synthetic-WiFi' $true 0 30 30
                return 'Config'
            }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 5000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    if ($diagWlanDelay.RadioEnableCount -gt 0 -and $ctx.EnableAt -lt 0) { $ctx.EnableAt = $ctx.Elapsed }
    Assert-Equal 'P2-2 pure Config hot-reload 45s->0s enables once' 1 $diagWlanDelay.RadioEnableCount
    Assert-Equal 'P2-2 pure Config hot-reload fires immediately at 1000ms' 1000 $ctx.EnableAt

    # R9 (P2-3 wlanDebounce & badDebounce): lengthening & shortening active debounce via Config hot-reload
    $state = New-WorkerState 'reg-debounce-hot-reload-lengthen'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2}}', [Text.UTF8Encoding]::new($false))
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new(); Ev = $false; Cfg = $false }
    $sampleR9a = { $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal {
            param($Ms)
            & $sampleR9a
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Ev -and $ctx.Elapsed -eq 1000) { $ctx.Ev = $true; return 'WlanConnected' }
            if (-not $ctx.Cfg -and $ctx.Elapsed -eq 2000) {
                $ctx.Cfg = $true
                [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":20}}', [Text.UTF8Encoding]::new($false))
                return 'Config'
            }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 25000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR9a
    Assert-Equal 'P2-3 lengthening debounce 2s->20s fires at 21000 (not 3000)' '0,21000' (& $joinMs $ctx.S)

    $state = New-WorkerState 'reg-debounce-hot-reload-shorten'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":10}}', [Text.UTF8Encoding]::new($false))
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new(); Ev = $false; Cfg = $false }
    $sampleR9b = { $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal {
            param($Ms)
            & $sampleR9b
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Ev -and $ctx.Elapsed -eq 1000) { $ctx.Ev = $true; return 'Network' }
            if (-not $ctx.Cfg -and $ctx.Elapsed -eq 3000) {
                $ctx.Cfg = $true
                [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":120,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":1}}', [Text.UTF8Encoding]::new($false))
                return 'Config'
            }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 5000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR9b
    Assert-Equal 'P2-3 shortening debounce 10s->1s fires immediately at 3000' '0,3000' (& $joinMs $ctx.S)

    # R10 (P2-4 schoolFast, wiredShort, wiredRouted): independent radio & broadband schedules
    $state = New-WorkerState 'reg-schoolFast-independent-radio'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":300,"wifiConnectCheckSeconds":300,"wiredBroadbandCheckSeconds":300,"checkIntervalSeconds":15,"internetCheckSeconds":300}}', [Text.UTF8Encoding]::new($false))
    $diagFast = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagFast.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new() }
    $sampleR10a = { $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagFast -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) & $sampleR10a; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 65000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleR10a
    Assert-Equal 'P2-4 schoolFast school timestamps' '0,15000,30000,45000,60000' (& $joinMs $ctx.S)
    Assert-Equal 'P2-4 schoolFast radio probed only once (at 0s, not every 15s)' 1 $diagFast.ProbeCount

    $state = New-WorkerState 'reg-wiredShort-unrouted'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":5,"checkIntervalSeconds":120,"internetCheckSeconds":180}}', [Text.UTF8Encoding]::new($false))
    $diagWiredShort = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWiredShort.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $diagWiredShort.ProbeAnyReady = $false
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; U = [Collections.Generic.List[long]]::new() }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWiredShort -NetworkUsageInspector { $ctx.U.Add($ctx.Elapsed); return $evWired } -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 22000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'P2-4 wiredShort usage inspect at 0,5000,10000,15000,20000' '0,5000,10000,15000,20000' (& $joinMs $ctx.U)
    Assert-Equal 'P2-4 wiredShort radio probed only once (not on every 5s broadband tick)' 1 $diagWiredShort.ProbeCount
    Assert-Equal 'P2-4 wiredShort zero connects while broadband active' 0 $diagWiredShort.RequestCount

    $state = New-WorkerState 'reg-wiredRouted-independent'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":120,"wifiConnectCheckSeconds":120,"wiredBroadbandCheckSeconds":5,"checkIntervalSeconds":120,"internetCheckSeconds":180}}', [Text.UTF8Encoding]::new($false))
    $diagWiredRouted = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $diagWiredRouted.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); U = [Collections.Generic.List[long]]::new() }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWiredRouted -NetworkUsageInspector { $ctx.U.Add($ctx.Elapsed); return $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal { param($Ms) $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 22000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'P2-4 wiredRouted usage inspect at 0,5000,10000,15000,20000' '0,5000,10000,15000,20000' (& $joinMs $ctx.U)
    Assert-Equal 'P2-4 wiredRouted zero extra school polls' ($ctx.PrevS + 1) (& $getStatusCount)
    Assert-Equal 'P2-4 wiredRouted zero extra internet polls' ($ctx.PrevE + 1) (& $getExtCount)
    Assert-Equal 'P2-4 wiredRouted radio probed only once' 1 $diagWiredRouted.ProbeCount

    # R11 (Zero-progress & event-storm protection): expired campus deadline during active debounce & stalled clock never spins forever
    $state = New-WorkerState 'reg-zero-progress-and-event-storm'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":10,"wifiConnectCheckSeconds":15,"wiredBroadbandCheckSeconds":30,"checkIntervalSeconds":15,"internetCheckSeconds":180,"networkChangeDebounceSeconds":5}}', [Text.UTF8Encoding]::new($false))
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; WaitCalls = 0; Ev = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 `
        -WaitForSignal {
            param($Ms)
            $ctx.WaitCalls++
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Ev -and $ctx.Elapsed -eq 13000) { $ctx.Ev = $true; return 'Network' }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 20000 -or $ctx.WaitCalls -ge 5000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'zero-progress guard: expired campus due during active debounce completes cleanly' $true ($ctx.Elapsed -ge 20000 -and $ctx.WaitCalls -lt 1000)

    # === Round 3 Regression Suite: P1-1..P1-5 (Real-Clock Expired Delay, Non-Divisible Cooldowns, 15s Auth Recheck, Confirm-Poll, Boost Hot-Reload, Silent Airplane/HW-Off) ===

    # R12 (P1-1): Expired autoEnableWifiDelay under live Stopwatch (ThrowOnProbe, Unknown, and route-recovery during debounce) MUST yield positive waits, zero spin, and timely stop
    foreach ($clockMode in @('throws', 'unknown', 'becameRouted')) {
        $state = New-WorkerState ('reg-clock-' + $clockMode)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","autoEnableWifiWhenNoBroadband":true,"autoEnableWifiDelaySeconds":1,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"networkChangeDebounceSeconds":4}}', [Text.UTF8Encoding]::new($false))
        $mutClockRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
        $clockWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $clockWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $clockWlan.ProbeAnyReady = $false
        $cctx = @{ Sim = [long]0; Watch = $null; Waits = 0; Stops = 0; Peak = 0; Loop = 0; Base = [DateTime]::UtcNow }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutClockRoute -HttpClient $script:client `
            -WlanReconnector $clockWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 75 -IdlePollStepMs 150 `
            -WaitForSignal {
                param($Ms)
                if ($Ms -le 0) { throw 'non-positive wait' }
                if ($null -eq $cctx.Watch) {
                    $cctx.Sim += $Ms
                    if ($cctx.Sim -ge 500 -and $clockMode -eq 'becameRouted' -and $mutClockRoute.Current -eq $down) {
                        $mutClockRoute.Current = $route
                        return 'Network'
                    }
                    if ($cctx.Sim -ge 1000) {
                        if ($clockMode -eq 'throws') { $clockWlan.ThrowOnProbe = $true }
                        if ($clockMode -eq 'unknown') { $clockWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::Unknown }
                        $cctx.Watch = [Diagnostics.Stopwatch]::StartNew()
                    }
                    return $null
                }
                $cctx.Waits++
                if ($cctx.Loop -gt $cctx.Peak) { $cctx.Peak = $cctx.Loop }
                $cctx.Loop = 0
                Start-Sleep -Milliseconds ([Math]::Min(120, $Ms))
                return $null
            } `
            -Now { $cctx.Base.AddMilliseconds($cctx.Sim) } `
            -ElapsedMilliseconds {
                if ($null -ne $cctx.Watch) { $cctx.Loop++; $cctx.Sim = 1000L + $cctx.Watch.ElapsedMilliseconds }
                return $cctx.Sim
            } `
            -StopRequested {
                if ($null -ne $cctx.Watch) { $cctx.Stops++; return ($cctx.Watch.ElapsedMilliseconds -ge 650) }
                return $false
            } -Jitter { 1 }
        Assert-Equal ('P1-1 clock ' + $clockMode + ' zero spin (radio probes <= 3)') $true ($clockWlan.ProbeCount -le 3)
        Assert-Equal ('P1-1 clock ' + $clockMode + ' performs positive waits (>= 3)') $true ($cctx.Waits -ge 3)
        Assert-Equal ('P1-1 clock ' + $clockMode + ' stops promptly (< 2000ms)') $true ($cctx.Watch.ElapsedMilliseconds -lt 2000)
        Assert-Equal ('P1-1 clock ' + $clockMode + ' zero false enables') 0 $clockWlan.RadioEnableCount
    }

    # R13 (P1-1 timeout shrink): shrinking wifiEnableTimeoutSeconds 15->5 while poll=10 fires timeout at exact 5s (or immediately if already past)
    $state = New-WorkerState 'reg-radio-timeout-shrink'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","autoEnableWifiWhenNoBroadband":true,"autoEnableWifiDelaySeconds":0,"wifiEnablePollSeconds":10,"wifiEnableTimeoutSeconds":15,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120}}', [Text.UTF8Encoding]::new($false))
    $shrinkWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $shrinkWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $shrinkWlan.ProbeAnyReady = $false
    $shrinkWlan.EnableAccepted = $true
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Shrunk = $false; PrevP = 0; P = [Collections.Generic.List[long]]::new() }
    $sampleShrink = { while ($ctx.PrevP -lt $shrinkWlan.ProbeCount) { $ctx.P.Add($ctx.Elapsed); $ctx.PrevP++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $shrinkWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            & $sampleShrink
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.Shrunk -and $ctx.Elapsed -eq 4000) {
                $ctx.Shrunk = $true
                [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","autoEnableWifiWhenNoBroadband":true,"autoEnableWifiDelaySeconds":0,"wifiEnablePollSeconds":10,"wifiEnableTimeoutSeconds":5,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120}}', [Text.UTF8Encoding]::new($false))
                return 'Config'
            }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 12000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleShrink
    Assert-Equal 'P1-1 radio timeout shrink probes at 0,5000 (not 10000)' '0,5000' (& $joinMs $ctx.P)
    Assert-Equal 'P1-1 radio timeout shrink sets RadioEnableTimeout' 'RadioEnableTimeout' (Read-WorkerState $state).wlanReason

    # R14 (P1-2): Non-divisible periods (7/19/61s) Wi-Fi/radio 30s retry AND unconfirmed login 15s recheck + subsequent backoff
    $state = New-WorkerState 'reg-nondivisible-wifi-retry'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":7,"wifiConnectCheckSeconds":19,"wiredBroadbandCheckSeconds":61,"checkIntervalSeconds":120,"internetCheckSeconds":600,"wifiRetryBaseSeconds":30,"wifiRetryMaxSeconds":240}}', [Text.UTF8Encoding]::new($false))
    $nonDivWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $nonDivWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $nonDivWlan.ConnectAccepted = $false
    $nonDivWlan.ConnectOutcomeCode = 'ConnectFailed'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevC = 0; C = [Collections.Generic.List[long]]::new() }
    $sampleNonDiv = { while ($ctx.PrevC -lt $nonDivWlan.RequestCount) { $ctx.C.Add($ctx.Elapsed); $ctx.PrevC++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $nonDivWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal { param($Ms) & $sampleNonDiv; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 100000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleNonDiv
    Assert-Equal 'P1-2 non-divisible 7/19/61s Wi-Fi retry exact at 0,30000,90000' '0,30000,90000' (& $joinMs $ctx.C)

    $state = New-WorkerState 'reg-unconfirmed-login-15s-recheck'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"internetCheckSeconds":300,"retryBaseSeconds":30,"retryMaxSeconds":60}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('<html>unconfirmed</html>')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevL = $script:server.LoginRequestCount; PrevS = (& $getStatusCount); L = [Collections.Generic.List[long]]::new(); S = [Collections.Generic.List[long]]::new() }
    $sampleUnconf = {
        $nl = $script:server.LoginRequestCount; while ($ctx.PrevL -lt $nl) { $ctx.L.Add($ctx.Elapsed); $ctx.PrevL++ }
        $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal { param($Ms) & $sampleUnconf; $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms; return $null } `
        -StopRequested { $ctx.Elapsed -ge 130000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleUnconf
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')
    Assert-Equal 'P1-2 unconfirmed login submits at exact 0,45000,120000' '0,45000,120000' (& $joinMs $ctx.L)
    Assert-Equal 'P1-2 unconfirmed login performs 15s recheck at 15000ms' $true ($ctx.S.Contains([long]15000))
    Assert-Equal 'P1-2 unconfirmed login performs second 15s recheck at 60000ms' $true ($ctx.S.Contains([long]60000))

    # R15 (P1-4): 2s connect ticks MUST NOT push 5s confirm-poll to timeout; heartbeat hot-reload MUST preserve 2s IPv4 boost
    $state = New-WorkerState 'reg-confirm-poll-not-pushed-by-2s-connect'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","autoEnableWifiWhenNoBroadband":true,"autoEnableWifiDelaySeconds":0,"wifiEnablePollSeconds":5,"wifiEnableTimeoutSeconds":15,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":2,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120}}', [Text.UTF8Encoding]::new($false))
    $pollWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $pollWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $pollWlan.ProbeAnyReady = $false
    $pollWlan.EnableAccepted = $true
    $pollWlan.ConnectAccepted = $true
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevC = 0; C = [Collections.Generic.List[long]]::new(); OnSet = $false }
    $samplePoll = { while ($ctx.PrevC -lt $pollWlan.RequestCount) { $ctx.C.Add($ctx.Elapsed); $ctx.PrevC++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $pollWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            & $samplePoll
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.OnSet -and $ctx.Elapsed -eq 3000) {
                $ctx.OnSet = $true
                $pollWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $pollWlan.ProbeAnyReady = $true
            }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 18000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $samplePoll
    Assert-Equal 'P1-4 confirm-poll connects at exact 5000ms despite 2s connect ticks' '5000' (& $joinMs $ctx.C)

    $state = New-WorkerState 'reg-heartbeat-hot-reload-preserves-ipv4-boost'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"internetCheckSeconds":180,"heartbeatIntervalSeconds":15}}', [Text.UTF8Encoding]::new($false))
    $mutBoostRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($down)
    $boostWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $boostWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $boostWlan.ConnectAccepted = $true
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new(); HbChanged = $false; RouteUp = $false }
    $sampleBoost = { $ns = & $getStatusCount; while ($ctx.PrevS -lt $ns) { $ctx.S.Add($ctx.Elapsed); $ctx.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $mutBoostRoute -HttpClient $script:client `
        -WlanReconnector $boostWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            & $sampleBoost
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.HbChanged -and $ctx.Elapsed -eq 1000) {
                $ctx.HbChanged = $true
                [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"internetCheckSeconds":180,"heartbeatIntervalSeconds":6}}', [Text.UTF8Encoding]::new($false))
                return 'Config'
            }
            if (-not $ctx.RouteUp -and $ctx.Elapsed -ge 3000) { $ctx.RouteUp = $true; $mutBoostRoute.Current = $route }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 20000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    & $sampleBoost
    Assert-Equal 'P1-4 heartbeat hot-reload preserves 2s IPv4 boost (first school check at 4000ms, not 90000ms)' '4000' (& $joinMs $ctx.S)

    # R16 (P1-5): Silent airplane mode & hardware-off (no OS notification) MUST be caught by fresh pre-connect re-probe
    $state = New-WorkerState 'reg-airplane-no-event-blocked'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":15,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"wifiRetryBaseSeconds":30}}', [Text.UTF8Encoding]::new($false))
    $airWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $airWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $airWlan.ConnectAccepted = $false
    $airWlan.ConnectOutcomeCode = 'ConnectFailed'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; AirSet = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $airWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.AirSet -and $ctx.Elapsed -eq 20000) { $ctx.AirSet = $true; $airWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 40000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'P1-5 silent airplane mode blocks 30s connect retry (only 1 initial try at 0s)' 1 $airWlan.RequestCount
    Assert-Equal 'P1-5 silent airplane mode records AirplaneModeOn' 'AirplaneModeOn' (Read-WorkerState $state).wlanReason

    $state = New-WorkerState 'reg-hardware-off-no-event-blocked'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"reconnectWifi":true,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":2,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"wifiRetryBaseSeconds":30}}', [Text.UTF8Encoding]::new($false))
    $hwOffWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $hwOffWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $hwOffWlan.ConnectAccepted = $false
    $hwOffWlan.ConnectOutcomeCode = 'ConnectFailed'
    $ctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; OffSet = $false }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $hwOffWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            $ctx.Clock = $ctx.Clock.AddMilliseconds($Ms); $ctx.Elapsed += $Ms
            if (-not $ctx.OffSet -and $ctx.Elapsed -eq 21000) { $ctx.OffSet = $true; $hwOffWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::HardwareOff }
            return $null
        } `
        -StopRequested { $ctx.Elapsed -ge 35000 } -Now { $ctx.Clock } -ElapsedMilliseconds { $ctx.Elapsed } -Jitter { 1 }
    Assert-Equal 'P1-5 silent hardware-off blocks 30s connect retry (only 1 initial try at 0s)' 1 $hwOffWlan.RequestCount
    Assert-Equal 'P1-5 silent hardware-off records HardwareRadioOff' 'HardwareRadioOff' (Read-WorkerState $state).wlanReason

    # === Round 4 Regression Suite: Unconsumed WlanRadio / WlanOperationMode Across Periodic Checks, Presets, Live Clock, Mixed Events & Manual Commands ===

    # R17: WlanRadio (MSM 7) & WlanOperationMode (MSM 14) crossing 15s campus check, control at 10s, post-check at 16s, and 300s custom max14
    foreach ($rcCase in @(
        @{ Name = 'radio14'; Code = 7; At = 14000; Expected = 16500; Radio = 90; Conn = 90; Wired = 90 },
        @{ Name = 'radio10'; Code = 7; At = 10000; Expected = 12500; Radio = 90; Conn = 90; Wired = 90 },
        @{ Name = 'radio16'; Code = 7; At = 16000; Expected = 18500; Radio = 90; Conn = 90; Wired = 90 },
        @{ Name = 'opmode14'; Code = 14; At = 14000; Expected = 16500; Radio = 90; Conn = 90; Wired = 90 },
        @{ Name = 'max14'; Code = 7; At = 14000; Expected = 16500; Radio = 300; Conn = 300; Wired = 600 }
    )) {
        $state = New-WorkerState ('reg-r4-' + $rcCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, ('{{"schemaVersion":1,"worker":{{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":15,"wifiRadioCheckSeconds":{0},"wifiConnectCheckSeconds":{1},"wiredBroadbandCheckSeconds":{2},"networkChangeDebounceSeconds":2.5}}}}' -f $rcCase.Radio, $rcCase.Conn, $rcCase.Wired), [Text.UTF8Encoding]::new($false))
        $rcWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $rcWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $rcWlan.ProbeAnyReady = $false
        $rcWlan.ConnectAccepted = $true
        $rctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; FirstConn = -1L; PrevS = (& $getStatusCount); PrevP = 0; P = [Collections.Generic.List[long]]::new(); Sent = $false }
        $sampleR17 = {
            while ($rctx.PrevP -lt $rcWlan.ProbeCount) { $rctx.P.Add($rctx.Elapsed); $rctx.PrevP++ }
            if ($rcWlan.RequestCount -gt 0 -and $rctx.FirstConn -lt 0) { $rctx.FirstConn = $rctx.Elapsed }
        }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $rcWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 500 `
            -WaitForSignal {
                param($Ms)
                & $sampleR17
                $rctx.Clock = $rctx.Clock.AddMilliseconds($Ms); $rctx.Elapsed += $Ms
                if (-not $rctx.Sent -and $rctx.Elapsed -eq $rcCase.At) {
                    $rctx.Sent = $true
                    $rcWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                    $rcWlan.ProbeAnyReady = $true
                    return [AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, $rcCase.Code)
                }
                return $null
            } `
            -StopRequested { $rctx.Elapsed -ge 25000 } -Now { $rctx.Clock } -ElapsedMilliseconds { $rctx.Elapsed } -Jitter { 1 }
        & $sampleR17
        Assert-Equal ('R4 ' + $rcCase.Name + ' first connect at exact debounce deadline') $rcCase.Expected $rctx.FirstConn
        Assert-Equal ('R4 ' + $rcCase.Name + ' radio probed at 0 and deadline') ('0,' + $rcCase.Expected) (& $joinMs $rctx.P)
        Assert-Equal ('R4 ' + $rcCase.Name + ' zero HTTP requests') $rctx.PrevS (& $getStatusCount)
    }

    # R18: All 3 presets with Jitter=1.05 where WlanRadio crosses the campus check
    foreach ($prCase in @(
        @{ Name = 'powerSaving'; Radio = 30; Conn = 30; Wired = 60; Campus = 120; Internet = 600; Deb = 3; Retry = 120; At = 125000; Expected = 128000; End = 135000 },
        @{ Name = 'balanced'; Radio = 10; Conn = 15; Wired = 30; Campus = 30; Internet = 180; Deb = 2.5; Retry = 60; At = 30500; Expected = 33000; End = 38000 },
        @{ Name = 'fast'; Radio = 5; Conn = 5; Wired = 15; Campus = 15; Internet = 60; Deb = 1; Retry = 30; At = 15400; Expected = 16400; End = 19000 }
    )) {
        $state = New-WorkerState ('reg-r4-preset-' + $prCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, ('{{"schemaVersion":1,"worker":{{"enabled":true,"intervalPreset":"{0}","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","wifiRadioCheckSeconds":{1},"wifiConnectCheckSeconds":{2},"wiredBroadbandCheckSeconds":{3},"checkIntervalSeconds":{4},"internetCheckSeconds":{5},"networkChangeDebounceSeconds":{6},"wifiRetryBaseSeconds":{7},"retryBaseSeconds":{7}}}}}' -f $prCase.Name, $prCase.Radio, $prCase.Conn, $prCase.Wired, $prCase.Campus, $prCase.Internet, $prCase.Deb, $prCase.Retry), [Text.UTF8Encoding]::new($false))
        $prWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $prWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $prWlan.ProbeAnyReady = $false
        $prWlan.ConnectAccepted = $true
        $pctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; FirstConn = -1L; Sent = $false }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $prWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 100 `
            -WaitForSignal {
                param($Ms)
                if ($prWlan.RequestCount -gt 0 -and $pctx.FirstConn -lt 0) { $pctx.FirstConn = $pctx.Elapsed }
                $pctx.Clock = $pctx.Clock.AddMilliseconds($Ms); $pctx.Elapsed += $Ms
                if (-not $pctx.Sent -and $pctx.Elapsed -eq $prCase.At) {
                    $pctx.Sent = $true
                    $prWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                    $prWlan.ProbeAnyReady = $true
                    return 'WlanRadio'
                }
                return $null
            } `
            -StopRequested { $pctx.Elapsed -ge $prCase.End } -Now { $pctx.Clock } -ElapsedMilliseconds { $pctx.Elapsed } -Jitter { 1.05 }
        if ($prWlan.RequestCount -gt 0 -and $pctx.FirstConn -lt 0) { $pctx.FirstConn = $pctx.Elapsed }
        Assert-Equal ('R4 preset ' + $prCase.Name + ' connects at exact debounce deadline') $prCase.Expected $pctx.FirstConn
    }

    # R19: Live Stopwatch continuous-clock WlanRadio crossing 15s periodic check (fast-forward to 13.5s, then live Stopwatch across 14s -> 15s -> 16.5s)
    $state = New-WorkerState 'reg-r4-live-stopwatch-radio'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":15,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $liveWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $liveWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
    $liveWlan.ProbeAnyReady = $false
    $liveWlan.ConnectAccepted = $true
    $lctx = @{ Sim = [long]0; Watch = $null; Waits = 0; SignalMs = -1L; ConnMs = -1L; Base = [DateTime]::UtcNow }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $liveWlan -WlanEligible { $true } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 150 `
        -WaitForSignal {
            param($Ms)
            if ($Ms -le 0) { throw 'nonpositive wait' }
            if ($null -eq $lctx.Watch) {
                $lctx.Sim += $Ms
                if ($lctx.Sim -ge 13500) {
                    $lctx.Sim = 13500L
                    $lctx.Watch = [Diagnostics.Stopwatch]::StartNew()
                }
                return $null
            }
            $curMs = 13500L + $lctx.Watch.ElapsedMilliseconds
            if ($liveWlan.RequestCount -gt 0 -and $lctx.ConnMs -lt 0) { $lctx.ConnMs = $curMs }
            $lctx.Waits++
            Start-Sleep -Milliseconds ([Math]::Min(150, $Ms))
            $afterMs = 13500L + $lctx.Watch.ElapsedMilliseconds
            if ($lctx.SignalMs -lt 0 -and $afterMs -ge 14000) {
                $lctx.SignalMs = $afterMs
                $liveWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                $liveWlan.ProbeAnyReady = $true
                return 'WlanRadio'
            }
            return $null
        } `
        -StopRequested { $null -ne $lctx.Watch -and (13500L + $lctx.Watch.ElapsedMilliseconds) -ge 18000 } `
        -Now { $lctx.Base.AddMilliseconds($(if ($null -ne $lctx.Watch) { 13500L + $lctx.Watch.ElapsedMilliseconds } else { $lctx.Sim })) } `
        -ElapsedMilliseconds { if ($null -ne $lctx.Watch) { return (13500L + [long]$lctx.Watch.ElapsedMilliseconds) } else { return [long]$lctx.Sim } } -Jitter { 1 }
    if ($liveWlan.RequestCount -gt 0 -and $lctx.ConnMs -lt 0) { $lctx.ConnMs = 13500L + $lctx.Watch.ElapsedMilliseconds }
    $wsLive = Read-WorkerState $state
    Assert-Equal 'R4 live stopwatch radio connects once after crossing 15s check' 1 $liveWlan.RequestCount
    Assert-Equal 'R4 live stopwatch radio connects promptly after 2.5s debounce' $true ($lctx.ConnMs -ge ($lctx.SignalMs + 2450) -and $lctx.ConnMs -lt 18000)
    Assert-Equal 'R4 live stopwatch radio reports On' 'On' $wsLive.wlanRadioState
    Assert-Equal 'R4 live stopwatch positive waits (>= 10)' $true ($lctx.Waits -ge 10)

    # R20: Routed expiryWhileRadioEvent, manual Detect overlapping WlanRadio (before & exact deadline), mixed WlanRadio+Network, and Airplane/Broadband safety
    $state = New-WorkerState 'reg-r4-expiry-while-radio-event'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":15,"internetCheckSeconds":30,"networkChangeDebounceSeconds":8}}', [Text.UTF8Encoding]::new($false))
    $expWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $expWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ectx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevE = (& $getExtCount); PrevP = 0; S = [Collections.Generic.List[long]]::new(); E = [Collections.Generic.List[long]]::new(); P = [Collections.Generic.List[long]]::new(); Sent = $false }
    $sampleExp = {
        $ns = & $getStatusCount; while ($ectx.PrevS -lt $ns) { $ectx.S.Add($ectx.Elapsed); $ectx.PrevS++ }
        $ne = & $getExtCount; while ($ectx.PrevE -lt $ne) { $ectx.E.Add($ectx.Elapsed); $ectx.PrevE++ }
        while ($ectx.PrevP -lt $expWlan.ProbeCount) { $ectx.P.Add($ectx.Elapsed); $ectx.PrevP++ }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $expWlan -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            & $sampleExp
            $ectx.Clock = $ectx.Clock.AddMilliseconds($Ms); $ectx.Elapsed += $Ms
            if (-not $ectx.Sent -and $ectx.Elapsed -eq 28000) { $ectx.Sent = $true; return 'WlanRadio' }
            return $null
        } `
        -StopRequested { $ectx.Elapsed -ge 41000 } -Now { $ectx.Clock } -ElapsedMilliseconds { $ectx.Elapsed } -Jitter { 1 }
    & $sampleExp
    Assert-Equal 'R4 expiryWhileRadioEvent school stays on 0,15000,30000 (no extra HTTP at 36s)' '0,15000,30000' (& $joinMs $ectx.S)
    Assert-Equal 'R4 expiryWhileRadioEvent internet stays on 0,30000' '0,30000' (& $joinMs $ectx.E)
    Assert-Equal 'R4 expiryWhileRadioEvent radio probes at 0,36000 (not dropped by 30s check)' '0,36000' (& $joinMs $ectx.P)

    foreach ($detAt in @(14500, 16500)) {
        $state = New-WorkerState ('reg-r4-detect-overlap-' + $detAt)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":15,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
        $detWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $detWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $detWlan.ProbeAnyReady = $false
        $detWlan.ConnectAccepted = $true
        $detInst = [Guid]::NewGuid().ToString('N')
        $dctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; FirstConn = -1L; Ev = $false; Cmd = $false }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $detWlan -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $detInst -MaxIterations 0 -IdlePollStepMs 500 `
            -WaitForSignal {
                param($Ms)
                if ($detWlan.RequestCount -gt 0 -and $dctx.FirstConn -lt 0) { $dctx.FirstConn = $dctx.Elapsed }
                $dctx.Clock = $dctx.Clock.AddMilliseconds($Ms); $dctx.Elapsed += $Ms
                if (-not $dctx.Ev -and $dctx.Elapsed -eq 14000) {
                    $dctx.Ev = $true
                    $detWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                    $detWlan.ProbeAnyReady = $true
                    return 'WlanRadio'
                }
                if (-not $dctx.Cmd -and $dctx.Elapsed -eq $detAt) {
                    $dctx.Cmd = $true
                    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                        -Action Detect -TargetInstanceId $detInst -Clock { $dctx.Clock }
                    return 'Command'
                }
                return $null
            } `
            -StopRequested { $dctx.Elapsed -ge 20000 } -Now { $dctx.Clock } -ElapsedMilliseconds { $dctx.Elapsed } -Jitter { 1 }
        if ($detWlan.RequestCount -gt 0 -and $dctx.FirstConn -lt 0) { $dctx.FirstConn = $dctx.Elapsed }
        Assert-Equal ('R4 manual Detect at ' + $detAt + ' preserves WlanRadio connect at 16500') 16500 $dctx.FirstConn
        Assert-Equal ('R4 manual Detect at ' + $detAt + ' still ACKed') 'Detected' (Read-WorkerState $state).lastCommandOutcome
    }

    # Mixed WlanRadio (14s -> 16.5s) + Network (15s -> 17.5s) on routed link: no mutual overwrite, no extra remote
    $state = New-WorkerState 'reg-r4-mixed-radio-and-network'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $mixWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $mixWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $mctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevS = (& $getStatusCount); PrevP = 0; S = [Collections.Generic.List[long]]::new(); P = [Collections.Generic.List[long]]::new(); E1 = $false; E2 = $false }
    $sampleMix = {
        $ns = & $getStatusCount; while ($mctx.PrevS -lt $ns) { $mctx.S.Add($mctx.Elapsed); $mctx.PrevS++ }
        while ($mctx.PrevP -lt $mixWlan.ProbeCount) { $mctx.P.Add($mctx.Elapsed); $mctx.PrevP++ }
    }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $mixWlan -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 500 `
        -WaitForSignal {
            param($Ms)
            & $sampleMix
            $mctx.Clock = $mctx.Clock.AddMilliseconds($Ms); $mctx.Elapsed += $Ms
            if (-not $mctx.E1 -and $mctx.Elapsed -eq 14000) { $mctx.E1 = $true; return 'WlanRadio' }
            if (-not $mctx.E2 -and $mctx.Elapsed -eq 15000) { $mctx.E2 = $true; return 'Network' }
            return $null
        } `
        -StopRequested { $mctx.Elapsed -ge 22000 } -Now { $mctx.Clock } -ElapsedMilliseconds { $mctx.Elapsed } -Jitter { 1 }
    & $sampleMix
    Assert-Equal 'R4 mixed events school only at 0 and 17500 (not at 16500)' '0,17500' (& $joinMs $mctx.S)
    Assert-Equal 'R4 mixed events radio probed at 0,16500,17500' '0,16500,17500' (& $joinMs $mctx.P)

    # Safety boundary: WlanRadio at 14s under AirplaneMode=On or BroadbandActive MUST NOT connect
    foreach ($blockMode in @('airplane', 'broadband')) {
        $state = New-WorkerState ('reg-r4-safety-' + $blockMode)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":15,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
        $safeWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $safeWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $safeWlan.ProbeAnyReady = $false
        $safeUsage = if ($blockMode -eq 'broadband') { $evWired } else { $evPppoeDisc }
        $sctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Sent = $false }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $safeWlan -NetworkUsageInspector { $safeUsage } -MutexName $state.MutexName -MaxIterations 0 -IdlePollStepMs 500 `
            -WaitForSignal {
                param($Ms)
                $sctx.Clock = $sctx.Clock.AddMilliseconds($Ms); $sctx.Elapsed += $Ms
                if (-not $sctx.Sent -and $sctx.Elapsed -eq 14000) {
                    $sctx.Sent = $true
                    $safeWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                    $safeWlan.ProbeAnyReady = $true
                    if ($blockMode -eq 'airplane') { $safeWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On }
                    return 'WlanRadio'
                }
                return $null
            } `
            -StopRequested { $sctx.Elapsed -ge 20000 } -Now { $sctx.Clock } -ElapsedMilliseconds { $sctx.Elapsed } -Jitter { 1 }
        Assert-Equal ('R4 safety ' + $blockMode + ' zero connect requests') 0 $safeWlan.RequestCount
    }

    # === Round 5 Regression Suite: Read-Only Detect Isolation from Automatic Airplane-Exit Baseline, Confirm-Poll Clock & External Schedule ===

    # R21 (P1-1): AirplaneMode On->Off (Radio always On) + WlanRadio/WlanOperationMode at 14s + Detect at 15s or 16.5s MUST still connect once at 16500ms
    foreach ($airCase in @(
        @{ Name = 'air-base'; Code = 7; DetectAt = -1 },
        @{ Name = 'air-det15'; Code = 7; DetectAt = 15000 },
        @{ Name = 'air-det165'; Code = 7; DetectAt = 16500 },
        @{ Name = 'air-opmode-det15'; Code = 14; DetectAt = 15000 }
    )) {
        $state = New-WorkerState ('reg-r5-' + $airCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
        $airOverlapWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $airOverlapWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
        $airOverlapWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On
        $airOverlapWlan.ConnectAccepted = $true
        $airInst = [Guid]::NewGuid().ToString('N')
        $actx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; FirstConn = -1L; EvSent = $false; DetSent = $false; PrevS = (& $getStatusCount) }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $airOverlapWlan -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $airInst -MaxIterations 0 -IdlePollStepMs 500 `
            -WaitForSignal {
                param($Ms)
                if ($Ms -le 0) { throw 'nonpositive wait' }
                if ($airOverlapWlan.RequestCount -gt 0 -and $actx.FirstConn -lt 0) { $actx.FirstConn = $actx.Elapsed }
                $actx.Clock = $actx.Clock.AddMilliseconds($Ms); $actx.Elapsed += $Ms
                if (-not $actx.EvSent -and $actx.Elapsed -eq 14000) {
                    $actx.EvSent = $true
                    $airOverlapWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::Off
                    return [AHU.CampusNetwork.CampusWindowsEventSource]::ClassifyWlanNotification(16, $airCase.Code)
                }
                if ($airCase.DetectAt -gt 0 -and -not $actx.DetSent -and $actx.Elapsed -eq $airCase.DetectAt) {
                    $actx.DetSent = $true
                    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                        -Action Detect -TargetInstanceId $airInst -Clock { $actx.Clock }
                    return 'Command'
                }
                return $null
            } `
            -StopRequested { $actx.Elapsed -ge 25000 } -Now { $actx.Clock } -ElapsedMilliseconds { $actx.Elapsed } -Jitter { 1 }
        if ($airOverlapWlan.RequestCount -gt 0 -and $actx.FirstConn -lt 0) { $actx.FirstConn = $actx.Elapsed }
        $wsAir = Read-WorkerState $state
        Assert-Equal ('R5 ' + $airCase.Name + ' connects at exact 16500ms') 16500 $actx.FirstConn
        Assert-Equal ('R5 ' + $airCase.Name + ' connects exactly once in 25s') 1 $airOverlapWlan.RequestCount
        Assert-Equal ('R5 ' + $airCase.Name + ' displays AirplaneMode Off') 'Off' $wsAir.wlanAirplaneMode
        Assert-Equal ('R5 ' + $airCase.Name + ' zero HTTP') $actx.PrevS (& $getStatusCount)
        if ($airCase.DetectAt -gt 0) {
            Assert-Equal ('R5 ' + $airCase.Name + ' Detect ACKed') 'Detected' $wsAir.lastCommandOutcome
        }
    }

    # R21b: AirplaneMode On->Off at 14s, Detect at 15s, then re-enabled AirplaneMode or Broadband before 16.5s MUST still block connect
    foreach ($reblock in @('reAir', 'broadband')) {
        $state = New-WorkerState ('reg-r5-air-reblock-' + $reblock)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
        $rbWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $rbWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
        $rbWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On
        $rbInst = [Guid]::NewGuid().ToString('N')
        $rbCtx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Usage = $evPppoeDisc; Step = 0 }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $rbWlan -NetworkUsageInspector { $rbCtx.Usage } -MutexName $state.MutexName -InstanceId $rbInst -MaxIterations 0 -IdlePollStepMs 200 `
            -WaitForSignal {
                param($Ms)
                $rbCtx.Clock = $rbCtx.Clock.AddMilliseconds($Ms); $rbCtx.Elapsed += $Ms
                if ($rbCtx.Step -eq 0 -and $rbCtx.Elapsed -eq 14000) {
                    $rbCtx.Step = 1
                    $rbWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::Off
                    return 'WlanRadio'
                }
                if ($rbCtx.Step -eq 1 -and $rbCtx.Elapsed -eq 15000) {
                    $rbCtx.Step = 2
                    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                        -Action Detect -TargetInstanceId $rbInst -Clock { $rbCtx.Clock }
                    return 'Command'
                }
                if ($rbCtx.Step -eq 2 -and $rbCtx.Elapsed -eq 15600) {
                    $rbCtx.Step = 3
                    if ($reblock -eq 'reAir') { $rbWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On }
                    else { $rbCtx.Usage = $evWired }
                }
                return $null
            } `
            -StopRequested { $rbCtx.Elapsed -ge 22000 } -Now { $rbCtx.Clock } -ElapsedMilliseconds { $rbCtx.Elapsed } -Jitter { 1 }
        Assert-Equal ('R5 safety reblock ' + $reblock + ' zero connects') 0 $rbWlan.RequestCount
    }

    # R22 (P1-2): Confirm-poll (5s poll, 15s timeout, radio On at 3s without event) MUST connect at exact 5000ms despite single/same-tick/repeated Detect
    foreach ($enCase in @(
        @{ Name = 'poll-det1500'; Detects = @(1500) },
        @{ Name = 'poll-det4500'; Detects = @(4500) },
        @{ Name = 'poll-det5000'; Detects = @(5000) },
        @{ Name = 'poll-repeat'; Detects = @(4200, 8200, 12200) }
    )) {
        $state = New-WorkerState ('reg-r5-' + $enCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":true,"autoEnableWifiDelaySeconds":0,"wifiEnablePollSeconds":5,"wifiEnableTimeoutSeconds":15,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
        $enWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $enWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::SoftwareOff
        $enWlan.ProbeAnyReady = $false
        $enWlan.EnableAccepted = $true
        $enWlan.ConnectAccepted = $true
        $enInst = [Guid]::NewGuid().ToString('N')
        $ectx2 = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; FirstConn = -1L; TurnedOn = $false; Fired = @{} }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $enWlan -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $enInst -MaxIterations 0 -IdlePollStepMs 100 `
            -WaitForSignal {
                param($Ms)
                if ($Ms -le 0) { throw 'nonpositive wait' }
                if ($enWlan.RequestCount -gt 0 -and $ectx2.FirstConn -lt 0) { $ectx2.FirstConn = $ectx2.Elapsed }
                $ectx2.Clock = $ectx2.Clock.AddMilliseconds($Ms); $ectx2.Elapsed += $Ms
                if (-not $ectx2.TurnedOn -and $ectx2.Elapsed -ge 3000) {
                    $ectx2.TurnedOn = $true
                    $enWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
                    $enWlan.ProbeAnyReady = $true
                }
                if (($enCase.Detects -contains [int]$ectx2.Elapsed) -and -not $ectx2.Fired.ContainsKey([int]$ectx2.Elapsed)) {
                    $ectx2.Fired[[int]$ectx2.Elapsed] = $true
                    $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                        -Action Detect -TargetInstanceId $enInst -Clock { $ectx2.Clock }
                    return 'Command'
                }
                return $null
            } `
            -StopRequested { $ectx2.Elapsed -ge 16000 } -Now { $ectx2.Clock } -ElapsedMilliseconds { $ectx2.Elapsed } -Jitter { 1 }
        if ($enWlan.RequestCount -gt 0 -and $ectx2.FirstConn -lt 0) { $ectx2.FirstConn = $ectx2.Elapsed }
        $wsEn = Read-WorkerState $state
        Assert-Equal ('R5 ' + $enCase.Name + ' confirms and connects at exact 5000ms') 5000 $ectx2.FirstConn
        Assert-Equal ('R5 ' + $enCase.Name + ' exactly 1 enable') 1 $enWlan.RadioEnableCount
        Assert-Equal ('R5 ' + $enCase.Name + ' exactly 1 connect') 1 $enWlan.RequestCount
        Assert-Equal ('R5 ' + $enCase.Name + ' Detect ACKed') 'Detected' $wsEn.lastCommandOutcome
        Assert-Equal ('R5 ' + $enCase.Name + ' preserves 120s campus schedule') 120000 $wsEn.nextCheckElapsedMs
    }

    # R23: Live Stopwatch continuous-clock verification for both Airplane-exit + Detect and Confirm-poll + Detect
    $state = New-WorkerState 'reg-r5-live-air-detect'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"networkChangeDebounceSeconds":1.5}}', [Text.UTF8Encoding]::new($false))
    $laWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $laWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $laWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On
    $laWlan.ConnectAccepted = $true
    $laInst = [Guid]::NewGuid().ToString('N')
    $lactx = @{ Watch = $null; SigMs = -1L; DetMs = -1L; ConnMs = -1L; Waits = 0; Base = [DateTime]::UtcNow }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $laWlan -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $laInst -MaxIterations 0 -IdlePollStepMs 100 `
        -WaitForSignal {
            param($Ms)
            if ($Ms -le 0) { throw 'nonpositive wait' }
            if ($null -eq $lactx.Watch) { $lactx.Watch = [Diagnostics.Stopwatch]::StartNew() }
            $cur = 13500L + $lactx.Watch.ElapsedMilliseconds
            if ($laWlan.RequestCount -gt 0 -and $lactx.ConnMs -lt 0) { $lactx.ConnMs = $cur }
            $lactx.Waits++
            Start-Sleep -Milliseconds ([Math]::Min(100, $Ms))
            $nowMs = 13500L + $lactx.Watch.ElapsedMilliseconds
            if ($lactx.SigMs -lt 0 -and $nowMs -ge 14000) {
                $lactx.SigMs = $nowMs
                $laWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::Off
                return 'WlanRadio'
            }
            if ($lactx.SigMs -gt 0 -and $lactx.DetMs -lt 0 -and $nowMs -ge ($lactx.SigMs + 600)) {
                $lactx.DetMs = $nowMs
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action Detect -TargetInstanceId $laInst -Clock { $lactx.Base.AddMilliseconds($nowMs) }
                return 'Command'
            }
            return $null
        } `
        -StopRequested { $null -ne $lactx.Watch -and (13500L + $lactx.Watch.ElapsedMilliseconds) -ge 17200 } `
        -Now { $lactx.Base.AddMilliseconds($(if ($null -ne $lactx.Watch) { 13500L + $lactx.Watch.ElapsedMilliseconds } else { 13500L })) } `
        -ElapsedMilliseconds { if ($null -ne $lactx.Watch) { return (13500L + [long]$lactx.Watch.ElapsedMilliseconds) } else { return 13500L } } -Jitter { 1 }
    if ($laWlan.RequestCount -gt 0 -and $lactx.ConnMs -lt 0) { $lactx.ConnMs = 13500L + $lactx.Watch.ElapsedMilliseconds }
    Assert-Equal 'R5 live air+Detect connects once promptly at ~1.5s debounce' $true ($laWlan.RequestCount -eq 1 -and $lactx.ConnMs -ge ($lactx.SigMs + 1450) -and $lactx.ConnMs -lt 17200)
    Assert-Equal 'R5 live air+Detect ACKed' 'Detected' (Read-WorkerState $state).lastCommandOutcome

    # R24 (Section 3.2 shared-state isolation): Transient bad portal on read-only Detect preserves existing external connectivity schedule
    $state = New-WorkerState 'reg-r5-readonly-bad-portal-preserves-external-schedule'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"internetCheckSeconds":30,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $extPreserveInst = [Guid]::NewGuid().ToString('N')
    $epctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; PrevE = (& $getExtCount); E = [Collections.Generic.List[long]]::new(); Glitched = $false; Restored = $false }
    $sampleEp = { $ne = & $getExtCount; while ($epctx.PrevE -lt $ne) { $epctx.E.Add($epctx.Elapsed); $epctx.PrevE++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -InstanceId $extPreserveInst -MaxIterations 0 -IdlePollStepMs 500 `
        -WaitForSignal {
            param($Ms)
            & $sampleEp
            $epctx.Clock = $epctx.Clock.AddMilliseconds($Ms); $epctx.Elapsed += $Ms
            if (-not $epctx.Glitched -and $epctx.Elapsed -eq 29000) {
                $epctx.Glitched = $true
                $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>bad</html>')
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action Detect -TargetInstanceId $extPreserveInst -Clock { $epctx.Clock }
                return 'Command'
            }
            if (-not $epctx.Restored -and $epctx.Elapsed -eq 29500) {
                $epctx.Restored = $true
                $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
            }
            return $null
        } `
        -StopRequested { $epctx.Elapsed -ge 95000 } -Now { $epctx.Clock } -ElapsedMilliseconds { $epctx.Elapsed } -Jitter { 1 }
    & $sampleEp
    Assert-Equal 'R5 transient bad portal during Detect preserves 30s/60s/90s external probes' '0,30000,60000,90000' (& $joinMs $epctx.E)
    Assert-Equal 'R5 transient bad portal Detect still ACKed' 'Detected' (Read-WorkerState $state).lastCommandOutcome

    # --- Fifth-Round Audit Blockers (R25-R28): Co-queued notification + Detect, Co-tick hot-reload + Detect, Silent route loss/switch + Detect, and Default WaitOne live path ---

    # R25 (P1-A): Co-ready real CampusWindowsEventSource notification (WlanRadio, WlanOperationMode, Network) + Detect at 14s (and consecutive 14s+14.5s+16.5s) connects at 16500ms, never delayed to 90000ms
    foreach ($qCase in @(
        @{ Name = 'coqueue-wlanradio-14000'; Kind = 'WlanRadio'; Detects = @(14000L); ExpectNext = 120000L }
        @{ Name = 'coqueue-wlanop-14000'; Kind = 'WlanOperationMode'; Detects = @(14000L); ExpectNext = 120000L }
        @{ Name = 'coqueue-network-14000'; Kind = 'Network'; Detects = @(14000L); ExpectNext = 136500L }
        @{ Name = 'coqueue-wlanradio-multi'; Kind = 'WlanRadio'; Detects = @(14000L, 14500L, 16500L); ExpectNext = 120000L }
    )) {
        $state = New-WorkerState ('reg-r6-' + $qCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5,"wifiRetryBaseSeconds":30}}', [Text.UTF8Encoding]::new($false))
        $qCmdPath = Join-Path $state.Directory 'command.json'
        $qWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $qWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
        $qWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On
        $qWlan.ConnectAccepted = $true
        $qInst = [Guid]::NewGuid().ToString('N')
        $qEv = [AHU.CampusNetwork.CampusWindowsEventSource]::new($qCmdPath, $state.ConfigPath)
        $qctx = @{
            Clock = [DateTime]::UtcNow; Elapsed = [long]0; Injected = $false; Sent = @{}; AckCount = 0; FirstAck = -1L; FirstConn = -1L; Zero = 0
        }
        try {
            $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
                -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
                -WlanReconnector $qWlan -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $qInst -MaxIterations 0 -IdlePollStepMs 1000 `
                -EventSource $qEv `
                -WaitForSignal {
                    param($Ms)
                    if ($Ms -le 0) { $qctx.Zero++ }
                    if ($qWlan.RequestCount -gt 0 -and $qctx.FirstConn -lt 0) { $qctx.FirstConn = $qctx.Elapsed }
                    if ([IO.File]::Exists($state.StatePath)) {
                        $wsNow = Read-WorkerState $state
                        if ($wsNow.lastCommandOutcome -eq 'Detected' -and $qctx.FirstAck -lt 0) { $qctx.FirstAck = $qctx.Elapsed }
                    }
                    $gotNow = $qEv.WaitOne(0)
                    if ($null -ne $gotNow) { return $gotNow }
                    $target = $qctx.Elapsed + $Ms
                    foreach ($pt in (@(14000L) + $qCase.Detects)) {
                        if ($pt -gt $qctx.Elapsed -and $pt -lt $target) { $target = $pt }
                    }
                    $qctx.Clock = $qctx.Clock.AddMilliseconds($target - $qctx.Elapsed)
                    $qctx.Elapsed = $target
                    if (-not $qctx.Injected -and $qctx.Elapsed -eq 14000L) {
                        $qctx.Injected = $true
                        $qWlan.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::Off
                        $qEv.InjectEventForTest($qCase.Kind)
                    }
                    if (($qCase.Detects -contains $qctx.Elapsed) -and -not $qctx.Sent.ContainsKey($qctx.Elapsed)) {
                        $qctx.Sent[$qctx.Elapsed] = $true
                        $null = Send-CampusWorkerCommand -CommandPath $qCmdPath -StatePath $state.StatePath `
                            -Action Detect -TargetInstanceId $qInst -Clock { $qctx.Clock }
                    }
                    return $qEv.WaitOne(0)
                } `
                -StopRequested { $qctx.Elapsed -ge 25000L } -Now { $qctx.Clock } -ElapsedMilliseconds { $qctx.Elapsed } -Jitter { 1 }
        } finally {
            $qEv.Dispose()
        }
        if ($qWlan.RequestCount -gt 0 -and $qctx.FirstConn -lt 0) { $qctx.FirstConn = $qctx.Elapsed }
        $wsQ = Read-WorkerState $state
        Assert-Equal ('R6 ' + $qCase.Name + ' first connect at exact 16500ms') 16500 $qctx.FirstConn
        Assert-Equal ('R6 ' + $qCase.Name + ' first Detect ACK at 14000ms') 14000 $qctx.FirstAck
        Assert-Equal ('R6 ' + $qCase.Name + ' single connect within 25s window') 1 $qWlan.RequestCount
        Assert-Equal ('R6 ' + $qCase.Name + ' zero nonpositive waits') 0 $qctx.Zero
        Assert-Equal ('R6 ' + $qCase.Name + ' expected nextCheckElapsedMs') $qCase.ExpectNext $wsQ.nextCheckElapsedMs
    }

    # R26 (P1-B): Co-tick Config hot-reload (shorten 120->15 at 14s and 3.5s; lengthen 15->120 at 3.5s; lengthen 15->3600 and shorten 3600->15) + Detect preserves hot-reloaded schedule
    foreach ($hrCase in @(
        @{ Name = 'shorten-at-14000'; StartSec = 120; NewSec = 15; AtMs = 14000L; ExpectSchool = '0,14000,15000,30000,45000,60000,75000,90000'; ExpectNext = 105000L }
        @{ Name = 'shorten-at-3500'; StartSec = 120; NewSec = 15; AtMs = 3500L; ExpectSchool = '0,3500,15000,30000,45000,60000,75000,90000'; ExpectNext = 105000L }
        @{ Name = 'lengthen-at-3500'; StartSec = 15; NewSec = 120; AtMs = 3500L; ExpectSchool = '0,3500'; ExpectNext = 120000L }
        @{ Name = 'lengthen-to-3600'; StartSec = 15; NewSec = 3600; AtMs = 3500L; ExpectSchool = '0,3500'; ExpectNext = 3600000L }
        @{ Name = 'shorten-from-3600'; StartSec = 3600; NewSec = 15; AtMs = 14000L; ExpectSchool = '0,14000,15000,30000,45000,60000,75000,90000'; ExpectNext = 105000L }
    )) {
        $state = New-WorkerState ('reg-r6-hotreload-detect-' + $hrCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, ('{{"schemaVersion":1,"worker":{{"enabled":true,"intervalPreset":"custom","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":{0},"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5}}}}' -f $hrCase.StartSec), [Text.UTF8Encoding]::new($false))
        $hrCmdPath = Join-Path $state.Directory 'command.json'
        $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
        $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
        $hrInst = [Guid]::NewGuid().ToString('N')
        $hrEv = [AHU.CampusNetwork.CampusWindowsEventSource]::new($hrCmdPath, $state.ConfigPath)
        $hrctx = @{
            Clock = [DateTime]::UtcNow; Elapsed = [long]0; Fired = $false; AckMs = -1L; Zero = 0
            PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new()
        }
        $sampleHr = { $ns = & $getStatusCount; while ($hrctx.PrevS -lt $ns) { $hrctx.S.Add($hrctx.Elapsed); $hrctx.PrevS++ } }
        try {
            $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
                -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $script:provider -HttpClient $script:client `
                -WlanReconnector $diagWlan -MutexName $state.MutexName -InstanceId $hrInst -MaxIterations 0 -IdlePollStepMs 1000 `
                -EventSource $hrEv `
                -WaitForSignal {
                    param($Ms)
                    if ($Ms -le 0) { $hrctx.Zero++ }
                    & $sampleHr
                    if ([IO.File]::Exists($state.StatePath)) {
                        $wsNow = Read-WorkerState $state
                        if ($wsNow.lastCommandOutcome -eq 'Detected' -and $hrctx.AckMs -lt 0) { $hrctx.AckMs = $hrctx.Elapsed }
                    }
                    $gotNow = $hrEv.WaitOne(0)
                    if ($null -ne $gotNow) { return $gotNow }
                    $target = $hrctx.Elapsed + $Ms
                    if (-not $hrctx.Fired -and $hrCase.AtMs -gt $hrctx.Elapsed -and $hrCase.AtMs -lt $target) { $target = $hrCase.AtMs }
                    $hrctx.Clock = $hrctx.Clock.AddMilliseconds($target - $hrctx.Elapsed)
                    $hrctx.Elapsed = $target
                    if (-not $hrctx.Fired -and $hrctx.Elapsed -eq $hrCase.AtMs) {
                        $hrctx.Fired = $true
                        [IO.File]::WriteAllText($state.ConfigPath, ('{{"schemaVersion":1,"worker":{{"enabled":true,"intervalPreset":"custom","wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":{0},"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5}}}}' -f $hrCase.NewSec), [Text.UTF8Encoding]::new($false))
                        $null = [AHU.CampusNetwork.CampusWindowsEventSource]::PulseSignal('Config', $state.ConfigPath)
                        $null = Send-CampusWorkerCommand -CommandPath $hrCmdPath -StatePath $state.StatePath `
                            -Action Detect -TargetInstanceId $hrInst -Clock { $hrctx.Clock }
                    }
                    return $hrEv.WaitOne(0)
                } `
                -StopRequested { $hrctx.Elapsed -ge 91000L } -Now { $hrctx.Clock } -ElapsedMilliseconds { $hrctx.Elapsed } -Jitter { 1 }
        } finally {
            $hrEv.Dispose()
        }
        & $sampleHr
        $wsHr = Read-WorkerState $state
        Assert-Equal ('R6 ' + $hrCase.Name + ' school timestamps follow hot-reloaded interval') $hrCase.ExpectSchool (& $joinMs $hrctx.S)
        Assert-Equal ('R6 ' + $hrCase.Name + ' Detect ACK at trigger timestamp') $hrCase.AtMs $hrctx.AckMs
        Assert-Equal ('R6 ' + $hrCase.Name + ' nextCheckElapsedMs matches new schedule') $hrCase.ExpectNext $wsHr.nextCheckElapsedMs
        Assert-Equal ('R6 ' + $hrCase.Name + ' zero nonpositive waits') 0 $hrctx.Zero
    }

    # R27 (P1-C): Silent route loss (Up -> Down at 3.5s, no OS event) or silent interface switch (12 -> 22 + bad portal at 3.5s) pre-empted by read-only Detect still runs automatic recovery at 5000ms
    foreach ($sdCase in @(
        @{ Name = 'silent-down-detect-3500'; Detects = @(3500L) }
        @{ Name = 'silent-down-detect-4000'; Detects = @(4000L) }
        @{ Name = 'silent-down-detect-multi'; Detects = @(3500L, 4000L, 5000L) }
    )) {
        $state = New-WorkerState ('reg-r6-' + $sdCase.Name)
        [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":5,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5,"wifiRetryBaseSeconds":30}}', [Text.UTF8Encoding]::new($false))
        $sdRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($route)
        $sdWlan = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
        $sdWlan.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
        $sdWlan.ConnectAccepted = $true
        $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
        $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
        $sdInst = [Guid]::NewGuid().ToString('N')
        $sdCmdPath = Join-Path $state.Directory 'command.json'
        $sdctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Dropped = $false; Sent = @{}; FirstAck = -1L; FirstConn = -1L; Zero = 0 }
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $sdRoute -HttpClient $script:client `
            -WlanReconnector $sdWlan -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $sdInst -MaxIterations 0 -IdlePollStepMs 1000 `
            -WaitForSignal {
                param($Ms)
                if ($Ms -le 0) { $sdctx.Zero++ }
                if ($sdWlan.RequestCount -gt 0 -and $sdctx.FirstConn -lt 0) { $sdctx.FirstConn = $sdctx.Elapsed }
                if ([IO.File]::Exists($state.StatePath)) {
                    $wsNow = Read-WorkerState $state
                    if ($wsNow.lastCommandOutcome -eq 'Detected' -and $sdctx.FirstAck -lt 0) { $sdctx.FirstAck = $sdctx.Elapsed }
                }
                $target = $sdctx.Elapsed + $Ms
                foreach ($pt in (@(3500L) + $sdCase.Detects)) {
                    if ($pt -gt $sdctx.Elapsed -and $pt -lt $target) { $target = $pt }
                }
                $sdctx.Clock = $sdctx.Clock.AddMilliseconds($target - $sdctx.Elapsed)
                $sdctx.Elapsed = $target
                if (-not $sdctx.Dropped -and $sdctx.Elapsed -eq 3500L) {
                    $sdctx.Dropped = $true
                    $sdRoute.Current = $down
                }
                if (($sdCase.Detects -contains $sdctx.Elapsed) -and -not $sdctx.Sent.ContainsKey($sdctx.Elapsed)) {
                    $sdctx.Sent[$sdctx.Elapsed] = $true
                    $null = Send-CampusWorkerCommand -CommandPath $sdCmdPath -StatePath $state.StatePath `
                        -Action Detect -TargetInstanceId $sdInst -Clock { $sdctx.Clock }
                    return 'Command'
                }
                return $null
            } `
            -StopRequested { $sdctx.Elapsed -ge 20000L } -Now { $sdctx.Clock } -ElapsedMilliseconds { $sdctx.Elapsed } -Jitter { 1 }
        if ($sdWlan.RequestCount -gt 0 -and $sdctx.FirstConn -lt 0) { $sdctx.FirstConn = $sdctx.Elapsed }
        $wsSd = Read-WorkerState $state
        Assert-Equal ('R6 ' + $sdCase.Name + ' first connect at exact 5000ms') 5000 $sdctx.FirstConn
        Assert-Equal ('R6 ' + $sdCase.Name + ' first Detect ACK at first command timestamp') $sdCase.Detects[0] $sdctx.FirstAck
        Assert-Equal ('R6 ' + $sdCase.Name + ' single connect within 20s window') 1 $sdWlan.RequestCount
        Assert-Equal ('R6 ' + $sdCase.Name + ' nextCheckElapsedMs anchored at 125000') 125000 $wsSd.nextCheckElapsedMs
        Assert-Equal ('R6 ' + $sdCase.Name + ' zero nonpositive waits') 0 $sdctx.Zero
    }

    $state = New-WorkerState 'reg-r6-silent-switch-bad-portal-detect'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","wifiRadioCheckSeconds":5,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"checkIntervalSeconds":120,"internetCheckSeconds":180,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $route22 = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
    $route22.InterfaceIndex = 22
    $route22.InterfaceName = 'synthetic-campus-2'
    $route22.InterfaceDescription = 'synthetic adapter 2'
    $route22.InterfaceType = 71
    $route22.OperationalStatus = 1
    $route22.SourceIPv4 = '127.0.0.1'
    $route22.IsPhysicalAdapter = $true
    $swRoute = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($route)
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $swInst = [Guid]::NewGuid().ToString('N')
    $swctx = @{ Clock = [DateTime]::UtcNow; Elapsed = [long]0; Switched = $false; Restored = $false; PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new() }
    $sampleSw = { $ns = & $getStatusCount; while ($swctx.PrevS -lt $ns) { $swctx.S.Add($swctx.Elapsed); $swctx.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $swRoute -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state.MutexName -InstanceId $swInst -MaxIterations 0 -IdlePollStepMs 1000 `
        -WaitForSignal {
            param($Ms)
            & $sampleSw
            $target = $swctx.Elapsed + $Ms
            foreach ($pt in @(3500L, 4000L)) {
                if ($pt -gt $swctx.Elapsed -and $pt -lt $target) { $target = $pt }
            }
            $swctx.Clock = $swctx.Clock.AddMilliseconds($target - $swctx.Elapsed)
            $swctx.Elapsed = $target
            if (-not $swctx.Switched -and $swctx.Elapsed -eq 3500L) {
                $swctx.Switched = $true
                $swRoute.Current = $route22
                $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>bad</html>')
                $null = Send-CampusWorkerCommand -CommandPath (Join-Path $state.Directory 'command.json') -StatePath $state.StatePath `
                    -Action Detect -TargetInstanceId $swInst -Clock { $swctx.Clock }
                return 'Command'
            }
            if (-not $swctx.Restored -and $swctx.Elapsed -eq 4000L) {
                $swctx.Restored = $true
                $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
            }
            return $null
        } `
        -StopRequested { $swctx.Elapsed -ge 12000L } -Now { $swctx.Clock } -ElapsedMilliseconds { $swctx.Elapsed } -Jitter { 1 }
    & $sampleSw
    $wsSw = Read-WorkerState $state
    Assert-Equal 'R6 silent switch+Detect recovers at 5000ms automatic radio tick' '0,3500,5000' (& $joinMs $swctx.S)
    Assert-Equal 'R6 silent switch+Detect ends AlreadyOnline' 'AlreadyOnline' $wsSw.lastDetectionKind
    Assert-Equal 'R6 silent switch+Detect anchors nextCheckElapsedMs at 125000' 125000 $wsSw.nextCheckElapsedMs

    # R28: Default wait path (no custom WaitForSignal / ElapsedMilliseconds / Now) co-ready WlanRadio+Detect, silent Down+Detect, and Config+Detect
    $state = New-WorkerState 'reg-r6-default-wait-coqueue-wlanradio'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":90,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"internetCheckSeconds":180,"networkChangeDebounceSeconds":1.0}}', [Text.UTF8Encoding]::new($false))
    $dwCmd1 = Join-Path $state.Directory 'command.json'
    $dwWlan1 = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $dwWlan1.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $dwWlan1.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::On
    $dwWlan1.ConnectAccepted = $true
    $dwInst1 = [Guid]::NewGuid().ToString('N')
    $dwEv1 = [AHU.CampusNetwork.CampusWindowsEventSource]::new($dwCmd1, $state.ConfigPath)
    $dw1 = @{ Calls = 0; Watch = $null; CmdId = ''; AckMs = -1L; FirstMs = -1L }
    try {
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
            -WlanReconnector $dwWlan1 -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $dwInst1 -MaxIterations 20 -CommandFallbackPollMs 150 `
            -EventSource $dwEv1 -Jitter { 1 } `
            -StopRequested {
                $dw1.Calls++
                if ($dw1.Calls -gt 600) { throw 'default wait spin' }
                if ($dw1.Calls -eq 2) {
                    $dw1.Watch = [Diagnostics.Stopwatch]::StartNew()
                    $dwWlan1.AirplaneMode = [AHU.CampusNetwork.CampusAirplaneModeState]::Off
                    $dwEv1.InjectEventForTest('WlanRadio')
                    $dw1.CmdId = (Send-CampusWorkerCommand -CommandPath $dwCmd1 -StatePath $state.StatePath -Action Detect -TargetInstanceId $dwInst1).commandId
                }
                if ($null -ne $dw1.Watch) {
                    $ts = $dw1.Watch.ElapsedMilliseconds
                    if ($dwWlan1.RequestCount -gt 0 -and $dw1.FirstMs -lt 0) { $dw1.FirstMs = $ts }
                    if ($dw1.AckMs -lt 0 -and [IO.File]::Exists($state.StatePath)) {
                        $ws = Read-WorkerState $state
                        if ($ws.lastCommandOutcome -eq 'Detected' -and $ws.lastCommandId -eq $dw1.CmdId) { $dw1.AckMs = $ts }
                    }
                    return ($ts -ge 1800)
                }
                return $false
            }
    } finally {
        $dwEv1.Dispose()
    }
    Assert-Equal 'R6 default wait co-queued WlanRadio+Detect ACKed immediately' $true ($dw1.AckMs -ge 0 -and $dw1.AckMs -lt 700)
    Assert-Equal 'R6 default wait co-queued WlanRadio+Detect connects at ~1.0s debounce' $true ($dwWlan1.RequestCount -eq 1 -and $dw1.FirstMs -ge 900 -and $dw1.FirstMs -lt 1800)

    $state = New-WorkerState 'reg-r6-default-wait-silent-down-and-config'
    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":120,"wifiRadioCheckSeconds":2,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"internetCheckSeconds":180,"networkChangeDebounceSeconds":1.0}}', [Text.UTF8Encoding]::new($false))
    $dwCmd2 = Join-Path $state.Directory 'command.json'
    $dwRoute2 = [AHU.CampusNetwork.Tests.MutableRouteProvider]::new($route)
    $dwWlan2 = [AHU.CampusNetwork.Tests.FakeDiagnosticWlanReconnector]::new()
    $dwWlan2.RadioState = [AHU.CampusNetwork.CampusWlanRadioState]::On
    $dwWlan2.ConnectAccepted = $true
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $dwInst2 = [Guid]::NewGuid().ToString('N')
    $dwEv2 = [AHU.CampusNetwork.CampusWindowsEventSource]::new($dwCmd2, $state.ConfigPath)
    $dw2 = @{ Calls = 0; Watch = $null; CmdId = ''; AckMs = -1L; FirstMs = -1L }
    try {
        $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
            -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $dwRoute2 -HttpClient $script:client `
            -WlanReconnector $dwWlan2 -WlanEligible { $true } -MutexName $state.MutexName -InstanceId $dwInst2 -MaxIterations 20 -CommandFallbackPollMs 150 `
            -EventSource $dwEv2 -Jitter { 1 } `
            -StopRequested {
                $dw2.Calls++
                if ($dw2.Calls -gt 600) { throw 'default wait spin' }
                if ($dw2.Calls -eq 2) {
                    $dw2.Watch = [Diagnostics.Stopwatch]::StartNew()
                    $dwRoute2.Current = $down
                    [IO.File]::WriteAllText($state.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","reconnectWifi":true,"autoEnableWifiWhenNoBroadband":false,"targetWifiProfile":"Synthetic-WiFi","checkIntervalSeconds":15,"wifiRadioCheckSeconds":2,"wifiConnectCheckSeconds":90,"wiredBroadbandCheckSeconds":90,"internetCheckSeconds":180,"networkChangeDebounceSeconds":1.0}}', [Text.UTF8Encoding]::new($false))
                    $null = [AHU.CampusNetwork.CampusWindowsEventSource]::PulseSignal('Config', $state.ConfigPath)
                    $dw2.CmdId = (Send-CampusWorkerCommand -CommandPath $dwCmd2 -StatePath $state.StatePath -Action Detect -TargetInstanceId $dwInst2).commandId
                }
                if ($null -ne $dw2.Watch) {
                    $ts = $dw2.Watch.ElapsedMilliseconds
                    if ($dwWlan2.RequestCount -gt 0 -and $dw2.FirstMs -lt 0) { $dw2.FirstMs = $ts }
                    if ($dw2.AckMs -lt 0 -and [IO.File]::Exists($state.StatePath)) {
                        $ws = Read-WorkerState $state
                        if ($ws.lastCommandOutcome -eq 'Detected' -and $ws.lastCommandId -eq $dw2.CmdId) { $dw2.AckMs = $ts }
                    }
                    return ($ts -ge 2700)
                }
                return $false
            }
    } finally {
        $dwEv2.Dispose()
    }
    $wsDw2 = Read-WorkerState $state
    Assert-Equal 'R6 default wait silent Down+Config+Detect ACKed immediately' $true ($dw2.AckMs -ge 0 -and $dw2.AckMs -lt 700)
    Assert-Equal 'R6 default wait silent Down+Config+Detect connects at ~2s radio poll' $true ($dwWlan2.RequestCount -eq 1 -and $dw2.FirstMs -ge 1500 -and $dw2.FirstMs -lt 2700)
    Assert-Equal 'R6 default wait silent Down+Config+Detect uses hot-reloaded 15s campus interval' $true ($wsDw2.nextCheckElapsedMs -ge 15000 -and $wsDw2.nextCheckElapsedMs -lt 18500)

    # 3600s (1 hour) checkIntervalSeconds full-cycle scheduling without truncation or overflow
    $state3600 = New-WorkerState 'check-interval-3600-schedule'
    [IO.File]::WriteAllText($state3600.ConfigPath, '{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","wifiRadioCheckSeconds":300,"wifiConnectCheckSeconds":300,"wiredBroadbandCheckSeconds":600,"checkIntervalSeconds":3600,"internetCheckSeconds":3600,"networkChangeDebounceSeconds":2.5}}', [Text.UTF8Encoding]::new($false))
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $ctx3600 = @{
        Clock = [DateTime]::UtcNow; Elapsed = [long]0; Zero = 0; FirstNext = -1L
        PrevS = (& $getStatusCount); S = [Collections.Generic.List[long]]::new()
    }
    $sample3600 = { $ns = & $getStatusCount; while ($ctx3600.PrevS -lt $ns) { $ctx3600.S.Add($ctx3600.Elapsed); $ctx3600.PrevS++ } }
    $null = Start-CampusWorker -ConfigPath $state3600.ConfigPath -CredentialPath $state3600.CredentialPath `
        -RecordPath $state3600.RecordPath -StatePath $state3600.StatePath -RouteProvider $script:provider -HttpClient $script:client `
        -WlanReconnector $diagWlan -MutexName $state3600.MutexName -MaxIterations 2 -IdlePollStepMs 10000 `
        -WaitForSignal {
            param($Ms)
            if ($Ms -le 0) { $ctx3600.Zero++ }
            & $sample3600
            if ($ctx3600.FirstNext -lt 0 -and [IO.File]::Exists($state3600.StatePath)) {
                $ctx3600.FirstNext = (Read-WorkerState $state3600).nextCheckElapsedMs
            }
            $ctx3600.Clock = $ctx3600.Clock.AddMilliseconds($Ms)
            $ctx3600.Elapsed += $Ms
            return $null
        } `
        -StopRequested { $ctx3600.Elapsed -gt 3700000L } -Now { $ctx3600.Clock } -ElapsedMilliseconds { $ctx3600.Elapsed } -Jitter { 1 }
    & $sample3600
    $ws3600 = Read-WorkerState $state3600
    Assert-Equal '3600s checkIntervalSeconds first nextCheckElapsedMs is exact 3600000ms' 3600000 $ctx3600.FirstNext
    Assert-Equal '3600s checkIntervalSeconds school polls fire at 0ms and 3600000ms' '0,3600000' (& $joinMs $ctx3600.S)
    Assert-Equal '3600s checkIntervalSeconds second nextCheckElapsedMs is exact 7200000ms' 7200000 $ws3600.nextCheckElapsedMs
    Assert-Equal '3600s checkIntervalSeconds zero nonpositive waits' 0 $ctx3600.Zero

    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    if ($null -ne $script:server) { $script:server.Dispose() }
    Get-ChildItem -LiteralPath $testRoot -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue }
    Write-Output ('Loaded test assembly retained until process exit: ' + $testRoot)
}
