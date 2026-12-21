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
            $current = Get-Content -LiteralPath $script:activeStatePath -Raw | ConvertFrom-Json
            if ($current.heartbeatUtc -ne $script:lastHeartbeat) {
                $script:lastHeartbeat = $current.heartbeatUtc
                $script:heartbeatCount++
            }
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
        Assert-Equal "exactly one form request, online=$online" ($before + 1) $script:server.LoginRequestCount
        Assert-Equal "explicit source, online=$online" $true (@(Read-ActivityEvents $state) -contains 'Login/Submitted/Manual')
        Assert-Equal 'reply command matches' $ws.lastCommandId $ws.lastLoginReply.commandId
        Assert-Equal 'reply instance matches' $ws.instanceId $ws.lastLoginReply.instanceId
        Assert-Equal 'worker reply exact' ('  test-reply + [7]' + [char]10 + 'line 2.  ') ([AHU.CampusNetwork.PortalReply]::Open($ws.lastLoginReply.protectedText))
        Assert-Equal 'no plaintext message on disk' $false ([IO.File]::ReadAllText($state.StatePath).Contains('test-reply'))
    }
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
            $DelaySeconds = $null
        )
        $delayFragment = if ($null -ne $DelaySeconds) { (',"autoEnableWifiDelaySeconds":{0}' -f [int]$DelaySeconds) } else { '' }
        [IO.File]::WriteAllText($Path,
            ('{{"schemaVersion":1,"worker":{{"enabled":{0},"checkIntervalSeconds":30,"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":10,"networkReadyTimeoutSeconds":120,"checkAfterResume":true,"reconnectWifi":{1},"autoEnableWifiWhenNoBroadband":{2}{4},"targetWifiProfile":"{3}"}}}}' -f
                $(if ($Enabled) { 'true' } else { 'false' }),
                $(if ($ReconnectWifi) { 'true' } else { 'false' }),
                $(if ($AutoEnable) { 'true' } else { 'false' }),
                $Profile,
                $delayFragment), [Text.UTF8Encoding]::new($false))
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
    # Iter 3 (t=35s): still in 60s failure backoff (0 extra tries). Iter 4 (t=65s): backoff expires -> retries directly (2nd try)!
    $null = Start-CampusWorker -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath `
        -RecordPath $state.RecordPath -StatePath $state.StatePath -RouteProvider $downProvider -HttpClient $script:client `
        -WlanReconnector $diagWlan -NetworkUsageInspector { $evPppoeDisc } -MutexName $state.MutexName -MaxIterations 4 `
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

    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    if ($null -ne $script:server) { $script:server.Dispose() }
    Get-ChildItem -LiteralPath $testRoot -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue }
    Write-Output ('Loaded test assembly retained until process exit: ' + $testRoot)
}
