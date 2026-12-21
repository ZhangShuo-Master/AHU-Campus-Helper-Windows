[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:password = 'p&+=/' + [char]0x4E2D
$repoRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CampusAuthTests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$script:checks = 0
$script:failures = 0
$script:server = $null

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

function New-State {
    param([string]$Name)
    $directory = Join-Path $testRoot $Name
    New-Item -ItemType Directory -Path $directory | Out-Null
    $state = [pscustomobject]@{
        Directory = $directory
        ConfigPath = Join-Path $directory 'config.json'
        CredentialPath = Join-Path $directory 'credential.xml'
        RecordPath = Join-Path $directory 'auth-record.json'
        MutexName = 'Local\CampusAuthTest-' + [Guid]::NewGuid().ToString('N')
    }
    [IO.File]::WriteAllText($state.ConfigPath,
        '{"schemaVersion":1,"unknownField":"preserved","worker":{"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":10}}',
        [Text.UTF8Encoding]::new($false))
    Set-TestCredential $state $script:password
    return $state
}

function Set-TestCredential {
    param($State, [string]$Password)
    $secure = ConvertTo-SecureString $Password -AsPlainText -Force
    $credential = [Management.Automation.PSCredential]::new('test+user@example.com', $secure)
    $credential | Export-Clixml -LiteralPath $State.CredentialPath
}

function New-AuthProvider {
    param([object[]]$Routes)
        $snapshots = @()
        foreach ($route in $Routes) {
            $snapshot = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
            $snapshot.InterfaceIndex = $route.InterfaceIndex
            $snapshot.InterfaceName = $route.InterfaceName
            $snapshot.InterfaceDescription = $route.InterfaceDescription
            $snapshot.InterfaceType = $route.InterfaceType
            $snapshot.OperationalStatus = $route.OperationalStatus
            $snapshot.SourceIPv4 = $route.SourceIPv4
            $snapshot.IsPhysicalAdapter = $route.IsPhysicalAdapter
            $snapshots += $snapshot
        }
        return [AHU.CampusNetwork.Tests.LoopbackRouteProvider]::new([AHU.CampusNetwork.CampusRouteSnapshot[]]$snapshots)
}

function Invoke-TestAuth {
    param($State, [string]$RecordPath = '', $Provider = $null)
    if (-not $RecordPath) { $RecordPath = $State.RecordPath }
    if ($null -eq $Provider) { $Provider = $script:provider }
    return Invoke-CampusAuthentication -ConfigPath $State.ConfigPath -CredentialPath $State.CredentialPath `
        -RecordPath $RecordPath -RouteProvider $Provider -HttpClient $script:client -MutexName $State.MutexName `
        -StatusTimeoutMs 1000 -InternetTimeoutMs 300
}

function Start-AuthChild {
    param($State, [string]$ResultName, [ValidateSet('Auth', 'Crash')][string]$Mode = 'Auth')
    $child = Join-Path $repoRoot 'tests\fixtures\Invoke-AuthChild.ps1'
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $child + '"'),
        '-StateDirectory', ('"' + $State.Directory + '"'), '-SourceRoot', ('"' + $script:sourceRoot + '"'),
        '-ServerPort', [string]$script:server.Port,
        '-ResultName', $ResultName, '-MutexName', $State.MutexName, '-Mode', $Mode)
    return Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -PassThru -WindowStyle Hidden
}

function Read-ChildResult {
    param($State, [string]$Name)
    return Get-Content -LiteralPath (Join-Path $State.Directory ($Name + '.json')) -Raw | ConvertFrom-Json
}

function Set-Record {
    param($State, [scriptblock]$Initializer)
    $record = & (Get-Module CampusAuthentication) { New-AuthRecord }
    & $Initializer $record
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $State.RecordPath $record
}

function Assert-NoSecrets {
    param($State)
    $recordText = if (Test-Path -LiteralPath $State.RecordPath) { Get-Content -LiteralPath $State.RecordPath -Raw } else { '' }
    $resultFiles = Get-ChildItem -LiteralPath $State.Directory -Filter '*.json' | Where-Object { $_.Name -ne 'config.json' }
    $all = $recordText
    foreach ($file in $resultFiles) { $all += [IO.File]::ReadAllText($file.FullName) }
    Assert-Equal ($State.Directory + ': no account in persisted output') $false ($all.Contains('test+user@example.com'))
    Assert-Equal ($State.Directory + ': no password in persisted output') $false ($all.Contains($script:password))
    Assert-Equal ($State.Directory + ': no query string in persisted output') $false ($all.Contains('user_password='))
}

try {
    $sourceRoot = Join-Path $testRoot 'src'
    $script:sourceRoot = $sourceRoot
    New-Item -ItemType Directory -Path $sourceRoot | Out-Null
    foreach ($name in @('CampusNetwork.psm1', 'CampusStorage.psm1', 'CampusConfig.psm1', 'CampusDetection.psm1', 'CampusAuthentication.psm1')) {
        Copy-Item -LiteralPath (Join-Path $repoRoot ('src\' + $name)) -Destination $sourceRoot
    }
    & (Join-Path $repoRoot 'src\build\Build-CampusCore.ps1') -OutputDirectory (Join-Path $sourceRoot 'bin') | Out-Null
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $compiler)) { $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    $fixturePath = Join-Path $sourceRoot 'CampusDetection.Fixtures.dll'
    $coreReference = Join-Path $sourceRoot 'bin\CampusNetwork.Core.dll'
    & $compiler /nologo /target:library /platform:anycpu /out:$fixturePath /r:$coreReference /r:System.Net.Http.dll /r:System.Management.dll (Join-Path $repoRoot 'tests\fixtures\CampusDetection.Fixtures.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Fixture compilation failed.' }
    Import-Module (Join-Path $sourceRoot 'CampusAuthentication.psm1') -Force
    Import-Module $fixturePath -Force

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

    $accounts = Join-Path $repoRoot 'src\Set-CampusCredential.ps1'
    $state = New-State 'multiple-accounts'
    $second = ConvertTo-SecureString 'Second+Password!' -AsPlainText -Force
    $originalRevision = (Get-FileHash $state.CredentialPath).Hash.ToLowerInvariant()
    Set-Record $state {
        param($Record)
        $Record.paused = $true
        $Record.outcome = 'Rejected'
        $Record.pauseCredentialVersion = $originalRevision
    }
    $null = & $accounts -CredentialPath $state.CredentialPath -Operation Add -UserName 'second@example' -Password $second
    Assert-Equal 'existing account remains default' 'test+user@example.com' (Import-Clixml $state.CredentialPath).UserName
    Assert-Equal 'nondefault save preserves rejection' 'Paused' (Invoke-TestAuth $state).Outcome
    $stale = $false
    try { & $accounts -CredentialPath $state.CredentialPath -Operation Default -SelectedUser 'second@example' -ExpectedRevision $originalRevision }
    catch { $stale = $_.Exception.Message -match 'AccountChanged' }
    Assert-Equal 'stale account management cannot overwrite newer changes' $true $stale
    $null = & $accounts -CredentialPath $state.CredentialPath -Operation Default -SelectedUser 'second@example'
    Assert-Equal 'worker picks changed default after rejection' 'Accepted' (Invoke-TestAuth $state).Outcome
    $sentPath = [string](@($script:server.paths.ToArray()) | Where-Object { $_.StartsWith('/eportal/') } | Select-Object -Last 1)
    $sentFields = [uri]::UnescapeDataString($sentPath.Split('?')[1]).Split('&')
    Assert-Equal 'only selected user sent to loopback' 'user_account=second@example' ($sentFields -like 'user_account=*' -join ',')
    Assert-Equal 'selected password matches the selected user' $true (($sentFields -like 'user_password=*' -join ',') -ceq 'user_password=Second+Password!')
    Assert-Equal 'old password still available after switch' $script:password ((& $accounts -CredentialPath $state.CredentialPath -Operation Read -SelectedUser 'test+user@example.com').GetNetworkCredential().Password)
    $state = New-State 'accepted'
    $script:server.RecordPathToCheckOnLogin = $state.RecordPath
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'accepted outcome' 'Accepted' $result.Outcome
    Assert-Equal 'accepted submissions' 1 $result.Submissions
    Assert-Equal 'accepted server count' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'attempt recorded before server receipt' $true $script:server.SawPendingRecordOnLogin
    Assert-Equal 'no atomic temporary files remain' 0 @(Get-ChildItem -LiteralPath $state.Directory -Filter '.auth-*.tmp').Count
    $script:server.RecordPathToCheckOnLogin = $null
    Assert-Equal 'first record becomes valid' 'Valid' $result.RecordState
    $loginPath = [string](@($script:server.paths.ToArray()) | Where-Object { $_.StartsWith('/eportal/') } | Select-Object -Last 1)
    Assert-Equal 'account URL encoding' $true ($loginPath.Contains('user_account=test%2Buser%40example.com'))
    Assert-Equal 'password URL encoding' $true ($loginPath.Contains('user_password=' + [uri]::EscapeDataString($script:password)))
    Assert-Equal 'client MAC submitted' $true ($loginPath.Contains('wlan_user_mac=AABBCCDDEEFF'))
    Assert-NoSecrets $state

    $state = New-State 'late-offline-recheck'
    Set-Record $state {
        param($Record)
        $Record.pending = $true
        $Record.outcome = 'Unconfirmed'
        $Record.consecutiveFailures = 7
        $Record.attemptId = [Guid]::NewGuid().ToString('N')
        $Record.lastAttemptUtc = [DateTime]::UtcNow.AddHours(-4).ToString('o')
        $Record.cooldownUntilUtc = [DateTime]::UtcNow.AddHours(-4).AddSeconds(15).ToString('o')
    }
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'hours-old pending does not start another 900s delay' 'Accepted' $result.Outcome
    Assert-Equal 'late probe sends once' ($before + 1) $script:server.LoginRequestCount

    $state = New-State 'missing-pending-deadline'
    Set-Record $state {
        param($Record)
        $Record.pending = $true
        $Record.outcome = 'Unconfirmed'
        $Record.consecutiveFailures = 7
        $Record.lastAttemptUtc = [DateTime]::UtcNow.AddHours(-4).ToString('o')
    }
    $result = Invoke-TestAuth $state
    Assert-Equal 'old pending missing deadline uses real attempt' 'Accepted' $result.Outcome
    Set-Record $state {
        param($Record)
        $Record.pending = $true
        $Record.lastAttemptUtc = [DateTime]::UtcNow.AddSeconds(-2).ToString('o')
    }
    $result = Invoke-TestAuth $state
    Assert-Equal 'fresh pending missing deadline still guarded' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'missing deadline no duplicate' ($before + 2) $script:server.LoginRequestCount

    $state = New-State 'manual-script'
    $direct = @{
        ConfigPath = $state.ConfigPath; CredentialPath = $state.CredentialPath; RecordPath = $state.RecordPath
        RouteProvider = $script:provider; HttpClient = $script:client; MutexName = $state.MutexName
    }
    Set-Record $state {
        param($Record)
        $Record.outcome = 'Unconfirmed'
        $Record.lastReason = 'UnconfirmedOfflineBackoff'
        $Record.consecutiveFailures = 7
        $Record.cooldownUntilUtc = [DateTime]::UtcNow.AddSeconds(860).ToString('o')
    }
    $before = $script:server.LoginRequestCount
    $result = Invoke-CampusAuthentication @direct -EntryPoint Startup
    Assert-Equal 'startup does not skip auto delay' 'Cooldown' $result.Outcome
    $result = Invoke-CampusAuthentication @direct -EntryPoint Manual
    Assert-Equal 'manual script can skip auto delay without resume' 'Accepted' $result.Outcome
    Set-Record $state {
        param($Record)
        $Record.paused = $true
        $Record.outcome = 'Rejected'
        $Record.pauseCredentialVersion = (Get-FileHash $state.CredentialPath).Hash.ToLowerInvariant()
    }
    $result = Invoke-CampusAuthentication @direct -EntryPoint Manual
    Assert-Equal 'script does not lift explicit rejection' 'Paused' $result.Outcome
    Assert-Equal 'manual script sent just once' ($before + 1) $script:server.LoginRequestCount

    $state = New-State 'manual-pending'
    $manual = @{
        ConfigPath = $state.ConfigPath; CredentialPath = $state.CredentialPath; RecordPath = $state.RecordPath
        RouteProvider = $script:provider; HttpClient = $script:client; MutexName = $state.MutexName
        EntryPoint = 'Manual'; ExplicitResume = $true
    }
    $script:server.LoginCloseWithoutResponse = $true
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    $script:server.LoginCloseWithoutResponse = $false
    Assert-Equal 'transport failure reason' 'LoginResponseUnavailable' $result.Reason
    $result = Invoke-CampusAuthentication @manual
    Assert-Equal 'click bypasses pending guard' 'Accepted' $result.Outcome
    $later = [DateTime]::UtcNow.AddSeconds(20)
    $result = Invoke-CampusAuthentication @manual -Clock { $later }
    Assert-Equal 'click after short guard retries pending' 'Accepted' $result.Outcome
    $result = Invoke-CampusAuthentication @manual -Clock { $later }
    Assert-Equal 'new click bypasses successful login guard' 'Accepted' $result.Outcome
    Assert-Equal 'one submission per click' ($before + 4) $script:server.LoginRequestCount
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"192.0.2.99"}')
    $result = Invoke-CampusAuthentication @manual
    Assert-Equal 'manual click blocks unrelated client' 0 $result.Submissions
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>unknown</html>')
    $result = Invoke-CampusAuthentication @manual
    Assert-Equal 'manual click blocks invalid portal' 0 $result.Submissions
    Assert-Equal 'unsafe clicks sent nothing' ($before + 4) $script:server.LoginRequestCount
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-State 'missing-config'
    Remove-Item -LiteralPath $state.ConfigPath -Confirm:$false
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'missing config first outcome' 'Accepted' $result.Outcome
    Assert-Equal 'missing config first submissions' 1 $result.Submissions
    $result = Invoke-TestAuth $state
    Assert-Equal 'missing config second outcome' 'Cooldown' $result.Outcome
    Assert-Equal 'missing config second record state' 'Valid' $result.RecordState
    Assert-Equal 'missing config second submissions' 0 $result.Submissions
    Assert-Equal 'missing config only one server login' ($before + 1) $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'missing config version marker' 'default' $record.configVersion

    $state = New-State 'already-online'
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"ret_code":2}')
    $result = Invoke-TestAuth $state
    Assert-Equal 'ret_code 2 outcome' 'AlreadyOnline' $result.Outcome
    Assert-Equal 'ret_code 2 submissions' 1 $result.Submissions
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')

    $state = New-State 'unknown-status'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>unknown</html>')
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'unknown status outcome' 'DetectionSkipped' $result.Outcome
    Assert-Equal 'unknown status zero submissions' 0 $result.Submissions
    Assert-Equal 'unknown status zero server logins' $before $script:server.LoginRequestCount
    $result = Invoke-CampusAuthentication -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client -MutexName $state.MutexName -StatusTimeoutMs 1000 -InternetTimeoutMs 300 -ExplicitResume
    Assert-Equal 'unknown status explicit resume zero submissions' 0 $result.Submissions
    Assert-Equal 'unknown status explicit resume zero server logins' $before $script:server.LoginRequestCount
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-State 'unwritable-record'
    $unwritablePath = Join-Path $state.Directory 'record-is-directory'
    New-Item -ItemType Directory -Path $unwritablePath | Out-Null
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state $unwritablePath
    Assert-Equal 'record write failure outcome' 'RecordUnavailable' $result.Outcome
    Assert-Equal 'record write failure zero submissions' 0 $result.Submissions
    Assert-Equal 'record write failure zero server logins' $before $script:server.LoginRequestCount

    $state = New-State 'corrupt-record'
    'not-json' | Set-Content -LiteralPath $state.RecordPath -Encoding UTF8
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'corrupt record outcome' 'RecordCorrupt' $result.Outcome
    Assert-Equal 'corrupt record state' 'Corrupt' $result.RecordState
    Assert-Equal 'corrupt record zero submissions' 0 $result.Submissions
    Assert-Equal 'corrupt record zero server logins' $before $script:server.LoginRequestCount

    $state = New-State 'rejected'
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"ret_code":1}')
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'rejected outcome' 'Rejected' $result.Outcome
    Assert-Equal 'rejected pause flag' $true $result.Paused
    Assert-Equal 'rejected server count' ($before + 1) $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'same-process pause outcome' 'Paused' $result.Outcome
    Assert-Equal 'same-process pause zero submissions' 0 $result.Submissions
    $child = Start-AuthChild $state 'restart-paused'
    $null = Wait-Process -Id $child.Id
    Assert-Equal 'restart child exit' 0 $child.ExitCode
    $result = Read-ChildResult $state 'restart-paused'
    if ($result.Outcome -eq 'ChildError') { Write-Output ('Restart child error: ' + $result.ErrorType + ' ' + $result.ErrorMessage) }
    Assert-Equal 'pause across restart outcome' 'Paused' $result.Outcome
    Assert-Equal 'pause across restart zero submissions' 0 $(if ($null -ne $result.PSObject.Properties['Submissions']) { [int]$result.Submissions } else { -1 })
    Assert-Equal 'pause across restart server count' ($before + 1) $script:server.LoginRequestCount
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')
    $result = Invoke-CampusAuthentication -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client -MutexName $state.MutexName -StatusTimeoutMs 1000 -InternetTimeoutMs 300 -ExplicitResume
    Assert-Equal 'direct Authenticate explicitly resumes rejection' 'Accepted' $result.Outcome
    Assert-Equal 'direct Authenticate resume one submission' 1 $result.Submissions
    Assert-Equal 'direct Authenticate resume server count' ($before + 2) $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    $record.cooldownUntilUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    Set-TestCredential $state 'new+synthetic=password'
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')
    $result = Invoke-TestAuth $state
    Assert-Equal 'credential update clears pause' 'Accepted' $result.Outcome
    Assert-Equal 'credential update submissions' 1 $result.Submissions
    Assert-NoSecrets $state

    $state = New-State 'explicit-resume'
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"ret_code":1}')
    $null = Invoke-TestAuth $state
    $resume = Clear-CampusAuthenticationPause -RecordPath $state.RecordPath -MutexName $state.MutexName
    Assert-Equal 'explicit resume outcome' 'Resumed' $resume.Outcome
    $script:server.LoginBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"ret_code":0}')
    $result = Invoke-TestAuth $state
    Assert-Equal 'explicit resume allows admission' 'Accepted' $result.Outcome

    $state = New-State 'lost-response'
    [IO.File]::WriteAllText($state.ConfigPath,
        '{"schemaVersion":1,"worker":{"retryBaseSeconds":2,"retryMaxSeconds":8,"requestTimeoutSeconds":10}}',
        [Text.UTF8Encoding]::new($false))
    $script:server.LoginCloseWithoutResponse = $true
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'lost response outcome' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'lost response one submission' 1 $result.Submissions
    Assert-Equal 'lost response pending' $true $result.Pending
    Assert-Equal 'lost response server count' ($before + 1) $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'lost response immediate repeat outcome' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'lost response immediate repeat zero submissions' 0 $result.Submissions
    Assert-Equal 'lost response no second server login' ($before + 1) $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    $record.cooldownUntilUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'expired pending outcome' 'UnconfirmedBackoff' $result.Outcome
    Assert-Equal 'expired pending zero submissions' 0 $result.Submissions
    Assert-Equal 'expired pending no server login' $before $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'expired pending clears pending' $false $record.pending
    Assert-Equal 'expired pending keeps failure count' 1 $record.consecutiveFailures
    $record.cooldownUntilUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'later lost response outcome' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'later lost response one submission' 1 $result.Submissions
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'exponential failure count' 2 $record.consecutiveFailures
    $retrySeconds = if ($record.cooldownUntilUtc -is [DateTime]) {
        ($record.cooldownUntilUtc.ToUniversalTime() - [DateTime]::UtcNow).TotalSeconds
    } else {
        ([DateTime]::Parse($record.cooldownUntilUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() - [DateTime]::UtcNow).TotalSeconds
    }
    Assert-Equal 'later lost response short confirmation delay' $true ([Math]::Abs(15 - $retrySeconds) -le 1)
    Assert-Equal 'later lost response server count' ($before + 1) $script:server.LoginRequestCount
    $record.cooldownUntilUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'second expired pending outcome' 'UnconfirmedBackoff' $result.Outcome
    Assert-Equal 'second expired pending zero submissions' 0 $result.Submissions
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    $retrySeconds = if ($record.cooldownUntilUtc -is [DateTime]) {
        ($record.cooldownUntilUtc.ToUniversalTime() - [DateTime]::UtcNow).TotalSeconds
    } else {
        ([DateTime]::Parse($record.cooldownUntilUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() - [DateTime]::UtcNow).TotalSeconds
    }
    Assert-Equal 'exponential retry delay' $true ([Math]::Abs(4 - $retrySeconds) -le 1)
    Assert-Equal 'second expired pending no login' $before $script:server.LoginRequestCount
    $script:server.LoginCloseWithoutResponse = $false

    $state = New-State 'two-round-recovery'
    $script:server.LoginCloseWithoutResponse = $true
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'two-round first outcome' 'UnconfirmedCooldown' $result.Outcome
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    $record.cooldownUntilUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $script:server.LoginCloseWithoutResponse = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $result = Invoke-TestAuth $state
    Assert-Equal 'two-round recovery outcome' 'ConfirmedOnline' $result.Outcome
    Assert-Equal 'two-round recovery zero submissions' 0 $result.Submissions
    Assert-Equal 'two-round recovery no new login' ($before + 1) $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'two-round recovery clears pending' $false $record.pending
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-State 'post-submit-record-failure'
    $script:server.ReplaceRecordWithDirectoryOnLogin = $state.RecordPath
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'post-submit record failure outcome' 'RecordWriteFailedAfterSubmission' $result.Outcome
    Assert-Equal 'post-submit record failure one submission' 1 $result.Submissions
    $result = Invoke-TestAuth $state
    Assert-Equal 'post-submit record failure repeat outcome' 'RecordUnavailable' $result.Outcome
    Assert-Equal 'post-submit record failure repeat zero submissions' 0 $result.Submissions
    Assert-Equal 'post-submit record failure no repeat login' ($before + 1) $script:server.LoginRequestCount
    $script:server.ReplaceRecordWithDirectoryOnLogin = $null

    $state = New-State 'stale-online-confirmation'
    Set-Record $state {
        param($Record)
        $Record.attemptId = [Guid]::NewGuid().ToString('N')
        $Record.pending = $true
        $Record.outcome = 'Pending'
        $Record.lastReason = 'AttemptRecorded'
    }
    $snapshot = Get-CampusAuthenticationSnapshot -RecordPath $state.RecordPath
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    $record.attemptId = [Guid]::NewGuid().ToString('N')
    & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } $state.RecordPath $record
    $confirmation = Confirm-CampusAuthenticationOnline -RecordPath $state.RecordPath -ExpectedAttemptId $snapshot.AttemptId
    Assert-Equal 'stale online confirmation outcome' 'RecordChanged' $confirmation.Outcome
    Assert-Equal 'stale online confirmation not updated' $false $confirmation.Updated
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'stale online confirmation preserves new pending' $true $record.pending

    $state = New-State 'budget-before-http'
    $script:budgetCalls = 0
    $before = $script:server.LoginRequestCount
    $result = Invoke-CampusAuthentication -ConfigPath $state.ConfigPath -CredentialPath $state.CredentialPath -RecordPath $state.RecordPath `
        -RouteProvider $script:provider -HttpClient $script:client -MutexName $state.MutexName -StatusTimeoutMs 1000 -InternetTimeoutMs 300 `
        -RemainingBudgetMs { $script:budgetCalls++; if ($script:budgetCalls -ge 4) { return 0 }; return 1000 }
    Assert-Equal 'budget before HTTP outcome' 'BudgetExhausted' $result.Outcome
    Assert-Equal 'budget before HTTP zero submissions' 0 $result.Submissions
    Assert-Equal 'budget before HTTP no login' $before $script:server.LoginRequestCount

    $state = New-State 'lost-response-online'
    $script:server.LoginCloseWithoutResponse = $true
    $script:server.OnlineAfterLogin = $true
    $result = Invoke-TestAuth $state
    Assert-Equal 'lost response confirmed online' 'ConfirmedOnline' $result.Outcome
    Assert-Equal 'lost response confirmed not pending' $false $result.Pending
    $script:server.LoginCloseWithoutResponse = $false
    $script:server.OnlineAfterLogin = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-State 'request-timeout'
    [IO.File]::WriteAllText($state.ConfigPath,
        '{"schemaVersion":1,"worker":{"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":1}}',
        [Text.UTF8Encoding]::new($false))
    $script:server.LoginDelayMilliseconds = 1500
    $before = $script:server.LoginRequestCount
    $timeoutClock = [Diagnostics.Stopwatch]::StartNew()
    $result = Invoke-TestAuth $state
    $timeoutClock.Stop()
    Assert-Equal 'configured login timeout outcome' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'configured login timeout one submission' 1 $result.Submissions
    Assert-Equal 'configured login timeout server count' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'configured login timeout bounded' $true ($timeoutClock.ElapsedMilliseconds -lt 2500)
    $script:server.LoginDelayMilliseconds = 0

    $state = New-State 'crash-after-record'
    $crash = Start-AuthChild $state 'unused' 'Crash'
    $null = Wait-Process -Id $crash.Id
    Assert-Equal 'simulated crash exit' 23 $crash.ExitCode
    $before = $script:server.LoginRequestCount
    $child = Start-AuthChild $state 'after-crash'
    $null = Wait-Process -Id $child.Id
    Assert-Equal 'after-crash child exit' 0 $child.ExitCode
    $result = Read-ChildResult $state 'after-crash'
    Assert-Equal 'crash pending outcome' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'crash pending zero submissions' 0 $result.Submissions
    Assert-Equal 'crash pending zero server logins' $before $script:server.LoginRequestCount

    $state = New-State 'concurrent'
    $before = $script:server.LoginRequestCount
    $first = Start-AuthChild $state 'concurrent-first'
    $second = Start-AuthChild $state 'concurrent-second'
    $null = Wait-Process -Id $first.Id, $second.Id
    Assert-Equal 'first concurrent child exit' 0 $first.ExitCode
    Assert-Equal 'second concurrent child exit' 0 $second.ExitCode
    $firstResult = Read-ChildResult $state 'concurrent-first'
    $secondResult = Read-ChildResult $state 'concurrent-second'
    Assert-Equal 'concurrent accepted count' 1 (@(@($firstResult.Outcome, $secondResult.Outcome) | Where-Object { $_ -eq 'Accepted' }).Count)
    Assert-Equal 'concurrent server login count' ($before + 1) $script:server.LoginRequestCount
    Assert-Equal 'concurrent total submissions' 1 ([int]$firstResult.Submissions + [int]$secondResult.Submissions)
    Assert-NoSecrets $state

    $state = New-State 'route-change-before-record'
    $changedRoute = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
    $changedRoute.InterfaceIndex = 13
    $changedRoute.InterfaceName = 'other-campus'
    $changedRoute.InterfaceType = 6
    $changedRoute.OperationalStatus = 1
    $changedRoute.SourceIPv4 = '127.0.0.1'
    $changedRoute.IsPhysicalAdapter = $true
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state -Provider (New-AuthProvider @($route, $route, $route, $changedRoute))
    Assert-Equal 'route change before record outcome' 'DetectionSkipped' $result.Outcome
    Assert-Equal 'route change before record zero submissions' 0 $result.Submissions
    Assert-Equal 'route change before record zero logins' $before $script:server.LoginRequestCount

    $state = New-State 'route-change-after-record'
    Set-Record $state {
        param($Record)
        $Record.outcome = 'Unconfirmed'
        $Record.consecutiveFailures = 7
    }
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state -Provider (New-AuthProvider @($route, $route, $route, $route, $changedRoute))
    Assert-Equal 'route change after record outcome' 'DetectionSkipped' $result.Outcome
    Assert-Equal 'route change after record zero submissions' 0 $result.Submissions
    Assert-Equal 'route change after record zero logins' $before $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'route change after record clears pending' $false $record.pending
    $snapshot = Get-CampusAuthenticationSnapshot -RecordPath $state.RecordPath -MutexName $state.MutexName
    Assert-Equal 'interrupted send eligible for recovery' $true $snapshot.NeedsRecovery
    $confirmation = Confirm-CampusAuthenticationOnline -RecordPath $state.RecordPath -MutexName $state.MutexName -ExpectedAttemptId $snapshot.AttemptId -InternetOnly
    Assert-Equal 'interrupted send recovery' $true $confirmation.Updated
    Assert-Equal 'interrupted send recovery clears count' 0 (Get-Content $state.RecordPath -Raw | ConvertFrom-Json).consecutiveFailures

    $state = New-State 'pending-online-mismatch'
    Set-Record $state {
        param($Record)
        $now = [DateTime]::UtcNow
        $Record.attemptId = [Guid]::NewGuid().ToString('N')
        $Record.pending = $true
        $Record.lastAttemptUtc = $now.ToString('o')
        $Record.cooldownUntilUtc = $now.AddSeconds(15).ToString('o')
        $Record.outcome = 'Pending'
        $Record.lastReason = 'AttemptRecorded'
    }
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"192.0.2.99","ss4":"AABBCCDDEEFF"}')
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'pending online mismatch outcome' 'DetectionSkipped' $result.Outcome
    Assert-Equal 'pending online mismatch kind' 'NetworkMismatch' $result.DetectionKind
    Assert-Equal 'pending online mismatch retains pending' $true $result.Pending
    Assert-Equal 'pending online mismatch zero submissions' 0 $result.Submissions
    Assert-Equal 'pending online mismatch zero logins' $before $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'pending online mismatch record pending' $true $record.pending

    $state = New-State 'pending-online-route-change'
    Set-Record $state {
        param($Record)
        $now = [DateTime]::UtcNow
        $Record.attemptId = [Guid]::NewGuid().ToString('N')
        $Record.pending = $true
        $Record.lastAttemptUtc = $now.ToString('o')
        $Record.cooldownUntilUtc = $now.AddSeconds(15).ToString('o')
        $Record.outcome = 'Pending'
        $Record.lastReason = 'AttemptRecorded'
    }
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state -Provider (New-AuthProvider @($route, $changedRoute))
    Assert-Equal 'pending online route change outcome' 'DetectionSkipped' $result.Outcome
    Assert-Equal 'pending online route change kind' 'RouteChanged' $result.DetectionKind
    Assert-Equal 'pending online route change retains pending' $true $result.Pending
    Assert-Equal 'pending online route change zero submissions' 0 $result.Submissions
    Assert-Equal 'pending online route change zero logins' $before $script:server.LoginRequestCount

    $state = New-State 'post-response-mismatch'
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')
    $script:server.LoginCloseWithoutResponse = $true
    $script:server.MismatchAfterLogin = $true
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'post-response mismatch outcome' 'UnconfirmedCooldown' $result.Outcome
    Assert-Equal 'post-response mismatch retains pending' $true $result.Pending
    Assert-Equal 'post-response mismatch one submission' 1 $result.Submissions
    Assert-Equal 'post-response mismatch server count' ($before + 1) $script:server.LoginRequestCount
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'post-response mismatch record pending' $true $record.pending
    $script:server.LoginCloseWithoutResponse = $false
    $script:server.MismatchAfterLogin = $false
    $script:server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1","ss4":"AABBCCDDEEFF"}')

    $state = New-State 'clock-rollback'
    Set-Record $state {
        param($Record)
        $future = [DateTime]::UtcNow.AddSeconds(100000)
        $Record.lastAttemptUtc = $future.ToString('o')
        $Record.cooldownUntilUtc = $future.ToString('o')
        $Record.lastReason = 'AttemptRecorded'
    }
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'clock rollback outcome' 'Cooldown' $result.Outcome
    Assert-Equal 'clock rollback zero submissions' 0 $result.Submissions
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    $deadline = [DateTime]::Parse($record.cooldownUntilUtc).ToUniversalTime()
    Assert-Equal 'clock rollback clamped' $true ($deadline -le [DateTime]::UtcNow.AddSeconds(901))
    Assert-Equal 'clock rollback zero server logins' $before $script:server.LoginRequestCount
    $firstDeadline = $record.cooldownUntilUtc
    $result = Invoke-TestAuth $state
    $record = Get-Content -LiteralPath $state.RecordPath -Raw | ConvertFrom-Json
    Assert-Equal 'clock rollback second outcome' 'Cooldown' $result.Outcome
    Assert-Equal 'clock rollback deadline does not move' $firstDeadline ([string]$record.cooldownUntilUtc)
    Assert-Equal 'clock rollback corrected marker' $true $record.clockRollbackCorrected
    Assert-Equal 'clock rollback second zero submissions' 0 $result.Submissions
    Assert-Equal 'clock change reason available to UI' 'ClockRollbackClamped' $result.Reason

    foreach ($entry in @('Worker', 'Manual')) {
        $state = New-State ('pending-clock-' + $entry)
        $t = [DateTime]::UtcNow
        Set-Record $state {
            param($Record)
            $Record.pending = $true
            $Record.attemptId = [Guid]::NewGuid().ToString('N')
            $Record.outcome = 'Unconfirmed'
            $Record.lastAttemptUtc = $t.AddSeconds(55).ToString('o')
            $Record.cooldownUntilUtc = $t.AddSeconds(70).ToString('o')
            $Record.consecutiveFailures = 7
        }
        $clockArgs = @{
            ConfigPath = $state.ConfigPath; CredentialPath = $state.CredentialPath; RecordPath = $state.RecordPath
            RouteProvider = $script:provider; HttpClient = $script:client; MutexName = $state.MutexName
            EntryPoint = $entry
        }
        $before = $script:server.LoginRequestCount
        $result = Invoke-CampusAuthentication @clockArgs -Clock { $t }
        Assert-Equal "$entry clock rollback guard" 'ClockRollbackClamped' $result.Reason
        $snapshot = Get-CampusAuthenticationSnapshot -RecordPath $state.RecordPath -MutexName $state.MutexName
        $confirmation = Confirm-CampusAuthenticationOnline -RecordPath $state.RecordPath -MutexName $state.MutexName -ExpectedAttemptId $snapshot.AttemptId -Clock { $t.AddSeconds(5) } -InternetOnly:($entry -eq 'Manual')
        Assert-Equal "$entry clock recovery" $true $confirmation.Updated
        $saved = Get-Content $state.RecordPath -Raw | ConvertFrom-Json
        Assert-Equal "$entry recovery clears clock flag" $false $saved.clockRollbackCorrected
        Assert-Equal "$entry recovery resets failures" 0 $saved.consecutiveFailures
        Assert-Equal "$entry preserves only remaining ten seconds" $t.AddSeconds(15).ToString('o') $confirmation.CooldownUntilUtc
        $result = Invoke-CampusAuthentication @clockArgs -Clock { $t.AddSeconds(8) }
        Assert-Equal "$entry remaining short guard" 0 $result.Submissions
        $result = Invoke-CampusAuthentication @clockArgs -Clock { $t.AddSeconds(65) }
        Assert-Equal "$entry can submit 60s after recovery" 1 $result.Submissions
        Assert-Equal "$entry single request after recovery" ($before + 1) $script:server.LoginRequestCount
    }

    $state = New-State 'invalid-config'
    '{bad' | Set-Content -LiteralPath $state.ConfigPath -Encoding UTF8
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'invalid config outcome' 'ConfigInvalid' $result.Outcome
    Assert-Equal 'invalid config zero submissions' 0 $result.Submissions
    Assert-Equal 'invalid config zero server logins' $before $script:server.LoginRequestCount

    $state = New-State 'unreadable-config'
    Remove-Item -LiteralPath $state.ConfigPath -Confirm:$false
    New-Item -ItemType Directory -Path $state.ConfigPath | Out-Null
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'unreadable config outcome' 'ConfigUnreadable' $result.Outcome
    Assert-Equal 'unreadable config zero submissions' 0 $result.Submissions
    Assert-Equal 'unreadable config zero server logins' $before $script:server.LoginRequestCount

    $state = New-State 'missing-credential'
    Remove-Item -LiteralPath $state.CredentialPath -Confirm:$false
    $before = $script:server.LoginRequestCount
    $result = Invoke-TestAuth $state
    Assert-Equal 'missing credential outcome' 'CredentialUnavailable' $result.Outcome
    Assert-Equal 'missing credential first record state' 'New' $result.RecordState
    Assert-Equal 'missing credential zero submissions' 0 $result.Submissions
    Assert-Equal 'missing credential zero server logins' $before $script:server.LoginRequestCount

    $entry = Get-Command (Join-Path $repoRoot 'src\Invoke-CampusAuthentication.ps1')
    Assert-Equal 'entry cannot override destination' $false ($entry.Parameters.ContainsKey('PortalUri') -or $entry.Parameters.ContainsKey('Uri'))
    Assert-Equal 'entry cannot override credential path' $false ($entry.Parameters.ContainsKey('CredentialPath'))

    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    if ($null -ne $script:server) { $script:server.Dispose() }
    Get-ChildItem -LiteralPath $testRoot -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue }
    Write-Output ('Loaded test assembly retained until process exit: ' + $testRoot)
}
