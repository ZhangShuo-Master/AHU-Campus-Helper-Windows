[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    if ($Condition) {
        $script:Passed++
    } else {
        $script:Failed++
        Write-Error ("FAIL: {0}{1}" -f $Name, $(if ($Detail) { ' -> ' + $Detail } else { '' })) -ErrorAction Continue
    }
}

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    if ($Expected -ceq $Actual) {
        $script:Passed++
    } else {
        $script:Failed++
        Write-Error ("FAIL: {0} -> expected '{1}', actual '{2}'" -f $Name, $Expected, $Actual) -ErrorAction Continue
    }
}

function Format-Win32Arg {
    param([AllowEmptyString()][string]$Value)
    $s = if ($null -eq $Value) { '' } else { [string]$Value }
    $escaped = [regex]::Replace($s, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return ('"' + $escaped + '"')
}

function New-IsolatedPackageFromVersion {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)][string]$Version,
        [Security.Cryptography.X509Certificates.X509Certificate2]$SigningCertificate = $null
    )
    $copyRoot = Join-Path $WorkDir ('pkg-src-' + $Version)
    [void][IO.Directory]::CreateDirectory($copyRoot)
    $ps51 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'

    # Copy sources + already-built non-Tray binaries so we only recompile CampusTray.exe with the requested version
    foreach ($subdir in 'src', 'release') {
        $srcDir = Join-Path $repoRoot $subdir
        $files = @(Get-ChildItem -LiteralPath $srcDir -Recurse -File | Where-Object {
            $_.FullName -notlike '*\Tray\CampusTray.exe' -and $_.FullName -notlike '*\bin\TrayVersion.g.cs'
        })
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($repoRoot.Length + 1)
            $dst = Join-Path $copyRoot $rel
            $dstDir = Split-Path -Parent $dst
            if (-not [IO.Directory]::Exists($dstDir)) { [void][IO.Directory]::CreateDirectory($dstDir) }
            Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
        }
    }
    foreach ($top in @('Build-All.ps1', 'Package-Release.ps1')) {
        Copy-Item -LiteralPath (Join-Path $repoRoot $top) -Destination (Join-Path $copyRoot $top) -Force
    }

    # Build Tray EXE with requested version & optional pinned public certificate
    $trayArgs = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $copyRoot 'src\build\Build-CampusTray.ps1'), '-ReleaseVersion', $Version)
    if ($null -ne $SigningCertificate) {
        $trayArgs += @('-PublisherCertificate', [Convert]::ToBase64String($SigningCertificate.RawData))
    }
    & $ps51 @trayArgs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw ("Build-CampusTray failed for v" + $Version) }

    # Assemble official release ZIP layout identical to Package-Release.ps1
    $outDir = Join-Path $WorkDir ('dist-' + $Version)
    [void][IO.Directory]::CreateDirectory($outDir)
    $pkgName = 'AHU-Campus-Helper-Windows-v' + $Version
    $pkgStage = Join-Path $outDir $pkgName
    [void][IO.Directory]::CreateDirectory((Join-Path $pkgStage 'scripts'))
    [void][IO.Directory]::CreateDirectory((Join-Path $pkgStage 'payload\bin'))
    [void][IO.Directory]::CreateDirectory((Join-Path $pkgStage 'payload\Tray'))

    $utf8Bom = [Text.UTF8Encoding]::new($true)
    Copy-Item -LiteralPath (Join-Path $copyRoot 'release\安装.cmd') -Destination (Join-Path $pkgStage '安装.cmd') -Force
    Copy-Item -LiteralPath (Join-Path $copyRoot 'release\卸载.cmd') -Destination (Join-Path $pkgStage '卸载.cmd') -Force
    Copy-Item -LiteralPath (Join-Path $copyRoot 'release\使用说明.txt') -Destination (Join-Path $pkgStage '使用说明.txt') -Force
    Copy-Item -LiteralPath (Join-Path $copyRoot 'release\启动托盘.cmd') -Destination (Join-Path $pkgStage 'scripts\启动托盘.cmd') -Force
    Copy-Item -LiteralPath (Join-Path $copyRoot 'src\bin\CampusSetup.exe') -Destination (Join-Path $pkgStage 'scripts\CampusSetup.exe') -Force
    foreach ($sc in @('Install-Release.ps1', 'Uninstall-Release.ps1')) {
        $txt = [IO.File]::ReadAllText((Join-Path $copyRoot ('release\scripts\' + $sc)), [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText((Join-Path $pkgStage ('scripts\' + $sc)), $txt, $utf8Bom)
    }
    $payloadFiles = @(
        'CampusNetwork.psm1', 'CampusStorage.psm1', 'CampusConfig.psm1', 'CampusDetection.psm1',
        'CampusAuthentication.psm1', 'CampusCommands.psm1', 'CampusWorker.psm1', 'CampusDiagnostics.psm1',
        'CampusInstall.psm1', 'Login.ps1', 'Worker.ps1', 'Invoke-CampusAuthentication.ps1',
        'Runtime.ps1', 'Set-CampusCredential.ps1',
        'bin\CampusPortal.exe', 'bin\Microsoft.Web.WebView2.Core.dll', 'bin\WebView2-LICENSE.txt',
        'bin\x86\WebView2Loader.dll', 'bin\x64\WebView2Loader.dll', 'bin\arm64\WebView2Loader.dll',
        'bin\CampusNetwork.Core.dll', 'Tray\CampusTray.exe', 'Tray\CampusNetwork.Core.dll'
    )
    foreach ($rel in $payloadFiles) {
        $src = Join-Path $copyRoot ('src\' + $rel)
        $dst = Join-Path (Join-Path $pkgStage 'payload') $rel
        $dstDir = Split-Path -Parent $dst
        if (-not [IO.Directory]::Exists($dstDir)) { [void][IO.Directory]::CreateDirectory($dstDir) }
        if ($rel -match '\.(ps1|psm1)$') {
            [IO.File]::WriteAllText($dst, [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8), $utf8Bom)
        } else {
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
    }

    $zipPath = Join-Path $outDir ($pkgName + '.zip')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($pkgStage, $zipPath, [System.IO.Compression.CompressionLevel]::Fastest, $true)
    $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $shaPath = $zipPath + '.sha256'
    [IO.File]::WriteAllText($shaPath, ($hash + '  ' + [IO.Path]::GetFileName($zipPath) + "`r`n"), [Text.UTF8Encoding]::new($false))

    return [pscustomobject]@{
        Version = $Version
        PackageRoot = $pkgStage
        PayloadRoot = (Join-Path $pkgStage 'payload')
        ZipPath = $zipPath
        Sha256Path = $shaPath
        Sha256 = $hash
    }
}

function New-StagedTempPackage {
    param([Parameter(Mandatory)][string]$ZipPath, [Parameter(Mandatory)][string]$Version)
    $stageBase = Join-Path ([IO.Path]::GetTempPath()) ('AHU-UpdateStage-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($stageBase)
    $copiedZip = Join-Path $stageBase ([IO.Path]::GetFileName($ZipPath))
    Copy-Item -LiteralPath $ZipPath -Destination $copiedZip -Force
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($copiedZip, $stageBase)
    $pkgRoot = Join-Path $stageBase ('AHU-Campus-Helper-Windows-v' + $Version)
    return [pscustomobject]@{
        StageBase = $stageBase
        PackageRoot = $pkgRoot
        SetupExe = (Join-Path $pkgRoot 'scripts\CampusSetup.exe')
        ZipPath = $copiedZip
    }
}

function Seed-UserData {
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [bool]$StartWorkerOnLaunch = $false,
        [int]$CheckIntervalSeconds = 45
    )
    Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue

    # 1. Genuine multi-account DPAPI credential.xml (default + extra account via Set-CampusCredential.ps1)
    $credPath = Join-Path $RootPath 'credential.xml'
    $p1 = ConvertTo-SecureString 'Pass#OneClick-1' -AsPlainText -Force
    $p2 = ConvertTo-SecureString 'Pass#Second-2' -AsPlainText -Force
    $null = & (Join-Path $RootPath 'Set-CampusCredential.ps1') -Operation Save -UserName '20260001' -Password $p1 -CredentialPath $credPath
    $null = & (Join-Path $RootPath 'Set-CampusCredential.ps1') -Operation Add -UserName '20260002' -Password $p2 -CredentialPath $credPath

    # 2. Genuine DPAPI-encrypted wifi-target.bin (entropy: AHU.WifiTarget.v1)
    $wifiPayload = [Text.Encoding]::UTF8.GetBytes('<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>AHU-Synthetic-Upgrade-Test</name></WLANProfile>')
    $wifiEnc = [Security.Cryptography.ProtectedData]::Protect($wifiPayload, [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1'), [Security.Cryptography.DataProtectionScope]::CurrentUser)
    [IO.File]::WriteAllBytes((Join-Path $RootPath 'wifi-target.bin'), $wifiEnc)

    # 3. Custom config.json (worker.enabled=$false so live test worker never submits auth or touches WLAN; reconnectWifi=$true keeps wifi-target.bin)
    $cfgObj = [ordered]@{
        schemaVersion = 1
        userKeep = 'preserved-custom-top'
        worker = [ordered]@{
            enabled = $false
            intervalPreset = 'custom'
            wifiRadioCheckSeconds = 10
            wifiConnectCheckSeconds = 15
            wiredBroadbandCheckSeconds = 30
            checkIntervalSeconds = $CheckIntervalSeconds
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
            reconnectWifi = $true
            autoEnableWifiWhenNoBroadband = $false
            targetWifiProfile = 'AHU-Synthetic-Upgrade-Test'
        }
        app = [ordered]@{
            startWithWindows = $false
            loginScriptEnabled = $true
            startWorkerOnLaunch = $StartWorkerOnLaunch
            closeToTray = $true
            showNotifications = $true
            checkForUpdates = $true
            uiRefreshIntervalSeconds = 5
        }
        logging = [ordered]@{ retentionDays = 14; maxFileSizeMb = 5 }
    }
    [IO.File]::WriteAllText((Join-Path $RootPath 'config.json'), ($cfgObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))

    # 4. auth-record.json & campus-activity.log & personal file
    $authRec = '{"schemaVersion":1,"state":"Confirmed","updatedUtc":"2026-01-01T00:00:00Z"}'
    [IO.File]::WriteAllText((Join-Path $RootPath 'auth-record.json'), $authRec, [Text.UTF8Encoding]::new($false))
    $actLine = '{"utc":"2026-01-01T00:00:00Z","category":"helper","source":"auto","summary":"seed-log-entry"}' + "`r`n"
    [IO.File]::WriteAllText((Join-Path $RootPath 'campus-activity.log'), $actLine, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $RootPath 'personal-note.txt'), 'user-owned-note', [Text.UTF8Encoding]::new($false))
}

function Verify-UserDataPreserved {
    param(
        [Parameter(Mandatory)][string]$Prefix,
        [Parameter(Mandatory)][string]$RootPath,
        [int]$ExpectedInterval = 45
    )
    Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
    $credPath = Join-Path $RootPath 'credential.xml'
    Assert-True ($Prefix + ': credential.xml exists') ([IO.File]::Exists($credPath))
    $c = Import-Clixml -LiteralPath $credPath
    Assert-Equal ($Prefix + ': default username preserved') '20260001' $c.UserName
    Assert-Equal ($Prefix + ': default DPAPI password preserved') 'Pass#OneClick-1' $c.GetNetworkCredential().Password
    $extra = ([string]$c.CampusAccounts) | ConvertFrom-Json
    Assert-Equal ($Prefix + ': extra account preserved') '20260002' ([string]$extra.entries[0].user)
    $sec2 = ConvertTo-SecureString ([string]$extra.entries[0].cipher)
    $bstr2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec2)
    try { $p2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr2) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr2) }
    Assert-Equal ($Prefix + ': extra DPAPI password preserved') 'Pass#Second-2' $p2

    $wifiBytes = [IO.File]::ReadAllBytes((Join-Path $RootPath 'wifi-target.bin'))
    $wifiDec = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect($wifiBytes, [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1'), [Security.Cryptography.DataProtectionScope]::CurrentUser))
    Assert-True ($Prefix + ': wifi-target.bin decrypts intact') ($wifiDec -like '*AHU-Synthetic-Upgrade-Test*')

    $cfg = ([IO.File]::ReadAllText((Join-Path $RootPath 'config.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal ($Prefix + ': config custom interval preserved') $ExpectedInterval ([int]$cfg.worker.checkIntervalSeconds)
    Assert-Equal ($Prefix + ': config custom top field preserved') 'preserved-custom-top' ([string]$cfg.userKeep)

    $authText = [IO.File]::ReadAllText((Join-Path $RootPath 'auth-record.json'), [Text.Encoding]::UTF8)
    Assert-True ($Prefix + ': auth-record.json preserved') ($authText -like '*Confirmed*')
    $logText = [IO.File]::ReadAllText((Join-Path $RootPath 'campus-activity.log'), [Text.Encoding]::UTF8)
    Assert-True ($Prefix + ': campus-activity.log preserved') ($logText -like '*seed-log-entry*')
    $noteText = [IO.File]::ReadAllText((Join-Path $RootPath 'personal-note.txt'), [Text.UTF8Encoding]::new($false))
    Assert-Equal ($Prefix + ': personal note preserved') 'user-owned-note' $noteText
}

function Wait-PathRemoved {
    param([Parameter(Mandatory)][string]$Path, [int]$TimeoutMs = 8000)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (-not [IO.Directory]::Exists($Path) -and -not [IO.File]::Exists($Path)) { return $true }
        Start-Sleep -Milliseconds 120
    }
    return (-not [IO.Directory]::Exists($Path) -and -not [IO.File]::Exists($Path))
}

function Invoke-OneClickSetup {
    param(
        [Parameter(Mandatory)][string]$SetupExe,
        [Parameter(Mandatory)][string]$PackageRoot,
        [Parameter(Mandatory)][string]$UpgradeTarget,
        [Parameter(Mandatory)][string]$ExpectedVersion,
        [string]$DesktopDirectory = '',
        [string]$StartMenuDirectory = '',
        [string]$MockStateDirectory = '',
        [string]$CleanupStageDir = '',
        [int]$WaitPid = 0,
        [long]$WaitProcessStartTicks = 0,
        [string]$RestoreWorkerRunning = '',
        [switch]$NoLaunch,
        [Parameter(Mandatory)][hashtable]$AutomateSpec,
        [Parameter(Mandatory)][string]$ReportPath,
        [hashtable]$ExtraEnv = @{}
    )
    $specPath = $ReportPath + '.spec.json'
    [IO.File]::WriteAllText($specPath, ($AutomateSpec | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))

    $argList = [Collections.Generic.List[string]]::new()
    $argList.Add('-OneClickUpgrade')
    $argList.Add('-PackageRoot'); $argList.Add((Format-Win32Arg $PackageRoot))
    $argList.Add('-UpgradeTarget'); $argList.Add((Format-Win32Arg $UpgradeTarget))
    if ($ExpectedVersion) { $argList.Add('-ExpectedVersion'); $argList.Add((Format-Win32Arg $ExpectedVersion)) }
    if ($DesktopDirectory) { $argList.Add('-DesktopDirectory'); $argList.Add((Format-Win32Arg $DesktopDirectory)) }
    if ($StartMenuDirectory) { $argList.Add('-StartMenuDirectory'); $argList.Add((Format-Win32Arg $StartMenuDirectory)) }
    if ($MockStateDirectory) { $argList.Add('-MockStateDirectory'); $argList.Add((Format-Win32Arg $MockStateDirectory)) }
    if ($CleanupStageDir) { $argList.Add('-CleanupStageDir'); $argList.Add((Format-Win32Arg $CleanupStageDir)) }
    if ($WaitPid -gt 0) { $argList.Add('-WaitPid'); $argList.Add([string]$WaitPid) }
    if ($WaitProcessStartTicks -gt 0) { $argList.Add('-WaitProcessStartTicks'); $argList.Add([string]$WaitProcessStartTicks) }
    if ($RestoreWorkerRunning) { $argList.Add('-RestoreWorkerRunning'); $argList.Add($RestoreWorkerRunning) }
    $argList.Add('-PreserveExistingSystemEntries')
    if ($NoLaunch) { $argList.Add('-NoLaunch') }
    $argList.Add('-AutomateScript'); $argList.Add((Format-Win32Arg $specPath))
    $argList.Add('-ReportPath'); $argList.Add((Format-Win32Arg $ReportPath))

    $psi = [Diagnostics.ProcessStartInfo]::new($SetupExe, ($argList -join ' '))
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = [Environment]::SystemDirectory
    if ($MockStateDirectory) { $psi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $MockStateDirectory }
    foreach ($k in $ExtraEnv.Keys) {
        $psi.EnvironmentVariables[$k] = [string]$ExtraEnv[$k]
    }
    return [Diagnostics.Process]::Start($psi)
}

$workDir = Join-Path ([IO.Path]::GetTempPath()) ('AHU-UE-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($workDir)
$prevMockEnv = $env:CAMPUS_INSTALL_MOCK_STATE_DIR
$prevFaultEnv = $env:CAMPUS_INSTALL_MOCK_FAULT_STAGE
$rootsToStop = [Collections.Generic.List[string]]::new()
$stagesToCleanup = [Collections.Generic.List[string]]::new()

try {
    . (Join-Path $repoRoot 'src\Runtime.ps1')
    Import-Module (Join-Path $repoRoot 'src\CampusInstall.psm1') -Force

    $pkg129 = New-IsolatedPackageFromVersion -WorkDir $workDir -Version '1.2.9'
    $pkg1210 = New-IsolatedPackageFromVersion -WorkDir $workDir -Version '1.2.10'
    Assert-Equal 'built 1.2.9 tray ProductVersion' '1.2.9' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $pkg129.PayloadRoot 'Tray\CampusTray.exe')).ProductVersion)
    Assert-Equal 'built 1.2.10 tray ProductVersion' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $pkg1210.PayloadRoot 'Tray\CampusTray.exe')).ProductVersion)

    # =========================================================================
    # Scenario 1: Standard path, Worker RUNNING before upgrade, selective entries
    # (Desktop=OFF, StartMenu=ON, Task=ON, Run=OFF, Uninstall=ON)
    # =========================================================================
    $s1Mock = Join-Path $workDir 's1-mock'
    $s1Desk = Join-Path $workDir 's1-desk'
    $s1Start = Join-Path $workDir 's1-start'
    $s1Root = Join-Path $workDir 'AHUCampusHelper'
    $rootsToStop.Add($s1Root)
    [void][IO.Directory]::CreateDirectory($s1Mock)
    [void][IO.Directory]::CreateDirectory($s1Desk)
    [void][IO.Directory]::CreateDirectory($s1Start)

    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s1Mock
    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s1Root -PackageRoot $pkg129.PackageRoot `
        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
        -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterTask -RegisterUninstallEntry `
        -DesktopDirectory $s1Desk -StartMenuDirectory $s1Start

    # startWorkerOnLaunch = false in config, yet Worker IS running before upgrade -> must restore Worker running!
    Seed-UserData -RootPath $s1Root -StartWorkerOnLaunch $false -CheckIntervalSeconds 45

    $s1Diag = Join-Path $workDir 's1-tray-diag.json'
    $s1Cmd = Join-Path $workDir 's1-tray-cmd.txt'
    $oldTrayPsi = [Diagnostics.ProcessStartInfo]::new((Join-Path $s1Root 'Tray\CampusTray.exe'), '-StartWorker')
    $oldTrayPsi.UseShellExecute = $false
    $oldTrayPsi.WorkingDirectory = $s1Root
    $oldTrayPsi.EnvironmentVariables['CAMPUS_TRAY_DIAG_PATH'] = $s1Diag
    $oldTrayPsi.EnvironmentVariables['CAMPUS_TRAY_TEST_CMD_PATH'] = $s1Cmd
    $oldTrayProc = [Diagnostics.Process]::Start($oldTrayPsi)
    $oldTrayPid = $oldTrayProc.Id
    $oldTrayStartTicks = $oldTrayProc.StartTime.ToUniversalTime().Ticks

    # Wait until both old Tray and old Worker are live
    $liveReady = $false
    $swLive = [Diagnostics.Stopwatch]::StartNew()
    while ($swLive.ElapsedMilliseconds -lt 15000) {
        $procs = Get-CampusOwnedProcesses -RootPath $s1Root
        if ($procs.Tray.Count -eq 1 -and $procs.Worker.Count -eq 1 -and [IO.File]::Exists((Join-Path $s1Root 'worker-state.json'))) {
            $liveReady = $true
            break
        }
        Start-Sleep -Milliseconds 150
    }
    Assert-True 'S1: old v1.2.9 Tray and Worker started live' $liveReady
    $oldWorkerPid = if ($liveReady) { [int]((Get-CampusOwnedProcesses -RootPath $s1Root).Worker[0].ProcessId) } else { 0 }

    $s1Stage = New-StagedTempPackage -ZipPath $pkg1210.ZipPath -Version '1.2.10'
    $stagesToCleanup.Add($s1Stage.StageBase)
    $s1ReportPath = Join-Path $workDir 's1-report.json'

    $s1SetupProc = Invoke-OneClickSetup -SetupExe $s1Stage.SetupExe -PackageRoot $s1Stage.PackageRoot `
        -UpgradeTarget $s1Root -ExpectedVersion '1.2.10' `
        -DesktopDirectory $s1Desk -StartMenuDirectory $s1Start -MockStateDirectory $s1Mock `
        -CleanupStageDir $s1Stage.StageBase -WaitPid $oldTrayPid -WaitProcessStartTicks $oldTrayStartTicks `
        -RestoreWorkerRunning 'true' -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s1ReportPath

    # Simulate old Tray exiting right after handoff
    [IO.File]::WriteAllText($s1Cmd, 'Shutdown', [Text.UTF8Encoding]::new($false))
    $null = $s1SetupProc.WaitForExit(45000)
    Assert-True 'S1: CampusSetup exited in time' $s1SetupProc.HasExited
    Assert-Equal 'S1: CampusSetup exit 0' 0 $s1SetupProc.ExitCode
    Assert-True 'S1: old Tray exited' $oldTrayProc.HasExited

    $s1Rep = ([IO.File]::ReadAllText($s1ReportPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S1: finished on Finish page' 'Finish' ([string]$s1Rep.finalPage)
    Assert-Equal 'S1: report succeeded' $true ([bool]$s1Rep.succeeded)
    Assert-Equal 'S1: report previousVersion 1.2.9' '1.2.9' ([string]$s1Rep.previousVersion)
    Assert-Equal 'S1: report newVersion 1.2.10' '1.2.10' ([string]$s1Rep.newVersion)
    Assert-Equal 'S1: report preservedDesktop false' $false ([bool]$s1Rep.preservedDesktop)
    Assert-Equal 'S1: report preservedStartMenu true' $true ([bool]$s1Rep.preservedStartMenu)
    Assert-Equal 'S1: report preservedTask true' $true ([bool]$s1Rep.preservedTask)
    Assert-Equal 'S1: report preservedRun false' $false ([bool]$s1Rep.preservedRun)
    Assert-Equal 'S1: report preservedUninstallRegistry true' $true ([bool]$s1Rep.preservedUninstallRegistry)
    Assert-Equal 'S1: report effectiveRestoreWorker true' $true ([bool]$s1Rep.effectiveRestoreWorker)
    Assert-Equal 'S1: report launchedNewTray true' $true ([bool]$s1Rep.launchedNewTray)

    Assert-Equal 'S1: installed Tray upgraded to 1.2.10' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s1Root 'Tray\CampusTray.exe')).ProductVersion)
    $s1Man = ([IO.File]::ReadAllText((Join-Path $s1Root 'install-manifest.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S1: manifest appVersion updated to 1.2.10' '1.2.10' ([string]$s1Man.appVersion)
    $s1Uninst = ([IO.File]::ReadAllText((Join-Path $s1Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S1: mock Uninstall DisplayVersion updated to 1.2.10' '1.2.10' ([string]$s1Uninst.AHUCampusHelper.DisplayVersion)
    Assert-True 'S1: Desktop shortcut NOT newly added' (-not [IO.File]::Exists((Join-Path $s1Desk 'AHU 校园网助手.lnk')))
    Assert-True 'S1: StartMenu shortcut preserved' ([IO.File]::Exists((Join-Path $s1Start 'AHU 校园网助手.lnk')))
    Assert-True 'S1: StartMenu uninstall shortcut preserved' ([IO.File]::Exists((Join-Path $s1Start '卸载 AHU 校园网助手.lnk')))
    $s1RunExists = [IO.File]::Exists((Join-Path $s1Mock 'run-registry.json'))
    $s1HasRun = $false
    if ($s1RunExists) {
        $s1RunObj = ([IO.File]::ReadAllText((Join-Path $s1Mock 'run-registry.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json
        $s1HasRun = ($null -ne $s1RunObj.PSObject.Properties['AHUCampusHelperTray'])
    }
    Assert-True 'S1: Run startup NOT newly added' (-not $s1HasRun)

    Verify-UserDataPreserved -Prefix 'S1' -RootPath $s1Root -ExpectedInterval 45

    # Verify NEW v1.2.10 Tray AND NEW Worker are live (with new PIDs!)
    $s1RestoredLive = $false
    $swRest = [Diagnostics.Stopwatch]::StartNew()
    while ($swRest.ElapsedMilliseconds -lt 15000) {
        $afterProcs = Get-CampusOwnedProcesses -RootPath $s1Root
        if ($afterProcs.Tray.Count -eq 1 -and $afterProcs.Worker.Count -eq 1 -and
            [int]$afterProcs.Tray[0].ProcessId -ne $oldTrayPid -and [int]$afterProcs.Worker[0].ProcessId -ne $oldWorkerPid) {
            $s1RestoredLive = $true
            break
        }
        Start-Sleep -Milliseconds 150
    }
    Assert-True 'S1: new v1.2.10 Tray and Worker automatically resumed with fresh PIDs' $s1RestoredLive
    Assert-True 'S1: isolated stage directory completely cleaned' (Wait-PathRemoved -Path $s1Stage.StageBase -TimeoutMs 10000)

    $null = Stop-CampusOwnedProcesses -RootPath $s1Root

    # =========================================================================
    # Scenario 2: Custom Chinese + space path, Worker STOPPED before upgrade
    # (even with startWorkerOnLaunch: true in config.json!), ALL 5 entries ON
    # =========================================================================
    $s2Mock = Join-Path $workDir 's2-mock'
    $s2Desk = Join-Path $workDir 's2-desk'
    $s2Start = Join-Path $workDir 's2-start'
    $s2Root = Join-Path $workDir '自定义 安装 目录\AHU-Campus-Helper-Windows'
    $rootsToStop.Add($s2Root)
    [void][IO.Directory]::CreateDirectory($s2Mock)
    [void][IO.Directory]::CreateDirectory($s2Desk)
    [void][IO.Directory]::CreateDirectory($s2Start)

    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s2Mock
    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s2Root -PackageRoot $pkg129.PackageRoot `
        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
        -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut `
        -RegisterTask -StartWithWindows -RegisterUninstallEntry `
        -DesktopDirectory $s2Desk -StartMenuDirectory $s2Start

    # startWorkerOnLaunch = true in config, yet Worker is STOPPED before upgrade -> must NOT start Worker!
    Seed-UserData -RootPath $s2Root -StartWorkerOnLaunch $true -CheckIntervalSeconds 60
    [IO.File]::WriteAllText((Join-Path $s2Root 'worker-state.json'), '{"schemaVersion":1,"running":false,"lastCommandOutcome":"Stopped","pid":0}', [Text.UTF8Encoding]::new($false))

    $s2Cmd = Join-Path $workDir 's2-tray-cmd.txt'
    $s2OldTrayPsi = [Diagnostics.ProcessStartInfo]::new((Join-Path $s2Root 'Tray\CampusTray.exe'), '-NoAutoStartWorker')
    $s2OldTrayPsi.UseShellExecute = $false
    $s2OldTrayPsi.WorkingDirectory = $s2Root
    $s2OldTrayPsi.EnvironmentVariables['CAMPUS_TRAY_TEST_CMD_PATH'] = $s2Cmd
    $s2OldTray = [Diagnostics.Process]::Start($s2OldTrayPsi)
    $s2OldPid = $s2OldTray.Id
    $s2OldTicks = $s2OldTray.StartTime.ToUniversalTime().Ticks

    $swS2 = [Diagnostics.Stopwatch]::StartNew()
    while ($swS2.ElapsedMilliseconds -lt 8000) {
        if ((Get-CampusOwnedProcesses -RootPath $s2Root).Tray.Count -eq 1) { break }
        Start-Sleep -Milliseconds 100
    }
    Assert-Equal 'S2: pre-upgrade Worker stopped' 0 (Get-CampusOwnedProcesses -RootPath $s2Root).Worker.Count

    $s2Stage = New-StagedTempPackage -ZipPath $pkg1210.ZipPath -Version '1.2.10'
    $stagesToCleanup.Add($s2Stage.StageBase)
    $s2ReportPath = Join-Path $workDir 's2-report.json'

    $s2Setup = Invoke-OneClickSetup -SetupExe $s2Stage.SetupExe -PackageRoot $s2Stage.PackageRoot `
        -UpgradeTarget $s2Root -ExpectedVersion '1.2.10' `
        -DesktopDirectory $s2Desk -StartMenuDirectory $s2Start -MockStateDirectory $s2Mock `
        -CleanupStageDir $s2Stage.StageBase -WaitPid $s2OldPid -WaitProcessStartTicks $s2OldTicks `
        -RestoreWorkerRunning 'false' -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s2ReportPath

    [IO.File]::WriteAllText($s2Cmd, 'Shutdown', [Text.UTF8Encoding]::new($false))
    $null = $s2Setup.WaitForExit(45000)
    Assert-Equal 'S2: CampusSetup exit 0 on Chinese/space path' 0 $s2Setup.ExitCode
    $s2Rep = ([IO.File]::ReadAllText($s2ReportPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S2: effectiveRestoreWorker false' $false ([bool]$s2Rep.effectiveRestoreWorker)
    Assert-Equal 'S2: launchedNewTray true' $true ([bool]$s2Rep.launchedNewTray)
    Assert-Equal 'S2: all 5 entries preserved' $true ([bool]$s2Rep.preservedDesktop -and [bool]$s2Rep.preservedStartMenu -and [bool]$s2Rep.preservedTask -and [bool]$s2Rep.preservedRun -and [bool]$s2Rep.preservedUninstallRegistry)
    Assert-Equal 'S2: installed Tray upgraded to 1.2.10' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s2Root 'Tray\CampusTray.exe')).ProductVersion)
    Verify-UserDataPreserved -Prefix 'S2' -RootPath $s2Root -ExpectedInterval 60

    $s2NewTrayRunning = $false
    $swS2New = [Diagnostics.Stopwatch]::StartNew()
    while ($swS2New.ElapsedMilliseconds -lt 10000) {
        $p2 = Get-CampusOwnedProcesses -RootPath $s2Root
        if ($p2.Tray.Count -eq 1 -and [int]$p2.Tray[0].ProcessId -ne $s2OldPid) { $s2NewTrayRunning = $true; break }
        Start-Sleep -Milliseconds 120
    }
    Assert-True 'S2: new v1.2.10 Tray running on Chinese/space path' $s2NewTrayRunning
    Start-Sleep -Milliseconds 2200
    Assert-Equal 'S2: Worker stayed STOPPED despite startWorkerOnLaunch=true' 0 (Get-CampusOwnedProcesses -RootPath $s2Root).Worker.Count
    Assert-True 'S2: isolated stage directory completely cleaned' (Wait-PathRemoved -Path $s2Stage.StageBase -TimeoutMs 10000)

    $null = Stop-CampusOwnedProcesses -RootPath $s2Root

    # =========================================================================
    # Scenario 3: Rollback on AfterCopy, AfterSystemEntries, and File-Lock + Retry
    # =========================================================================
    $s3Mock = Join-Path $workDir 's3-mock'
    $s3Desk = Join-Path $workDir 's3-desk'
    $s3Start = Join-Path $workDir 's3-start'
    $s3Root = Join-Path $workDir 's3-rollback-root'
    $rootsToStop.Add($s3Root)
    [void][IO.Directory]::CreateDirectory($s3Mock)
    [void][IO.Directory]::CreateDirectory($s3Desk)
    [void][IO.Directory]::CreateDirectory($s3Start)
    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s3Mock

    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s3Root -PackageRoot $pkg129.PackageRoot `
        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
        -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut `
        -RegisterTask -StartWithWindows -RegisterUninstallEntry `
        -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start
    Seed-UserData -RootPath $s3Root -StartWorkerOnLaunch $true -CheckIntervalSeconds 55

    # 3a: AfterCopy fault rollback
    $s3aStage = New-StagedTempPackage -ZipPath $pkg1210.ZipPath -Version '1.2.10'
    $stagesToCleanup.Add($s3aStage.StageBase)
    $s3aRepPath = Join-Path $workDir 's3a-report.json'
    $s3aProc = Invoke-OneClickSetup -SetupExe $s3aStage.SetupExe -PackageRoot $s3aStage.PackageRoot `
        -UpgradeTarget $s3Root -ExpectedVersion '1.2.10' `
        -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start -MockStateDirectory $s3Mock `
        -CleanupStageDir $s3aStage.StageBase -NoLaunch `
        -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s3aRepPath `
        -ExtraEnv @{ 'CAMPUS_INSTALL_MOCK_FAULT_STAGE' = 'AfterCopy' }
    $null = $s3aProc.WaitForExit(30000)
    Assert-True 'S3a: AfterCopy fault exits non-zero' ($s3aProc.ExitCode -ne 0)
    $s3aRep = ([IO.File]::ReadAllText($s3aRepPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S3a: reached Error page' 'Error' ([string]$s3aRep.finalPage)
    Assert-True 'S3a: Chinese rollback headline shown' (([string]$s3aRep.errorHeadline) -like '*回滚*')
    Assert-Equal 'S3a: old Tray v1.2.9 restored' '1.2.9' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s3Root 'Tray\CampusTray.exe')).ProductVersion)
    Assert-Equal 'S3a: old manifest v1.2.9 restored' '1.2.9' ([string](([IO.File]::ReadAllText((Join-Path $s3Root 'install-manifest.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json).appVersion)
    Assert-Equal 'S3a: old mock Uninstall v1.2.9 restored' '1.2.9' ([string](([IO.File]::ReadAllText((Join-Path $s3Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json).AHUCampusHelper.DisplayVersion)
    Verify-UserDataPreserved -Prefix 'S3a' -RootPath $s3Root -ExpectedInterval 55
    Assert-True 'S3a: stage directory cleaned after AfterCopy rollback' (Wait-PathRemoved -Path $s3aStage.StageBase -TimeoutMs 10000)

    # 3b: AfterSystemEntries fault rollback + restore old Tray & Worker on Error close
    $s3bStage = New-StagedTempPackage -ZipPath $pkg1210.ZipPath -Version '1.2.10'
    $stagesToCleanup.Add($s3bStage.StageBase)
    $s3bRepPath = Join-Path $workDir 's3b-report.json'
    $s3bProc = Invoke-OneClickSetup -SetupExe $s3bStage.SetupExe -PackageRoot $s3bStage.PackageRoot `
        -UpgradeTarget $s3Root -ExpectedVersion '1.2.10' `
        -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start -MockStateDirectory $s3Mock `
        -CleanupStageDir $s3bStage.StageBase -RestoreWorkerRunning 'true' `
        -AutomateSpec @{ action = 'Upgrade'; restoreOldTrayOnError = $true } -ReportPath $s3bRepPath `
        -ExtraEnv @{ 'CAMPUS_INSTALL_MOCK_FAULT_STAGE' = 'AfterSystemEntries' }
    $null = $s3bProc.WaitForExit(30000)
    Assert-True 'S3b: AfterSystemEntries fault exits non-zero' ($s3bProc.ExitCode -ne 0)
    $s3bRep = ([IO.File]::ReadAllText($s3bRepPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S3b: restoreOldTray checkbox offered on rollback error' $true ([bool]$s3bRep.restoreOldTrayVisible)
    Assert-Equal 'S3b: restoredOldTray launched on close' $true ([bool]$s3bRep.restoredOldTray)
    Assert-Equal 'S3b: old Tray v1.2.9 restored' '1.2.9' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s3Root 'Tray\CampusTray.exe')).ProductVersion)
    Assert-Equal 'S3b: old manifest v1.2.9 restored' '1.2.9' ([string](([IO.File]::ReadAllText((Join-Path $s3Root 'install-manifest.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json).appVersion)
    Assert-Equal 'S3b: old mock Uninstall v1.2.9 restored' '1.2.9' ([string](([IO.File]::ReadAllText((Join-Path $s3Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json).AHUCampusHelper.DisplayVersion)
    $s3bOldLive = $false
    $sw3b = [Diagnostics.Stopwatch]::StartNew()
    while ($sw3b.ElapsedMilliseconds -lt 12000) {
        $p3b = Get-CampusOwnedProcesses -RootPath $s3Root
        if ($p3b.Tray.Count -eq 1 -and $p3b.Worker.Count -eq 1) { $s3bOldLive = $true; break }
        Start-Sleep -Milliseconds 120
    }
    Assert-True 'S3b: rolled-back old Tray and Worker resumed cleanly' $s3bOldLive
    $null = Stop-CampusOwnedProcesses -RootPath $s3Root
    Verify-UserDataPreserved -Prefix 'S3b' -RootPath $s3Root -ExpectedInterval 55
    Assert-True 'S3b: stage directory cleaned after AfterSystemEntries rollback' (Wait-PathRemoved -Path $s3bStage.StageBase -TimeoutMs 10000)

    # 3c: File-lock fault -> Error page -> release lock -> Retry succeeds!
    $s3cStage = New-StagedTempPackage -ZipPath $pkg1210.ZipPath -Version '1.2.10'
    $stagesToCleanup.Add($s3cStage.StageBase)
    $s3cRepPath = Join-Path $workDir 's3c-report.json'
    $s3cErrSig = Join-Path $workDir 's3c-err.sig'
    $s3cAckSig = Join-Path $workDir 's3c-ack.sig'
    $lockStream = [IO.File]::Open((Join-Path $s3Root 'bin\CampusPortal.exe'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        $s3cProc = Invoke-OneClickSetup -SetupExe $s3cStage.SetupExe -PackageRoot $s3cStage.PackageRoot `
            -UpgradeTarget $s3Root -ExpectedVersion '1.2.10' `
            -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start -MockStateDirectory $s3Mock `
            -CleanupStageDir $s3cStage.StageBase -NoLaunch `
            -AutomateSpec @{ action = 'Upgrade'; retryAfterError = $true; errorReachedSignalFile = $s3cErrSig; retryReadyAckFile = $s3cAckSig } `
            -ReportPath $s3cRepPath

        $swLock = [Diagnostics.Stopwatch]::StartNew()
        while ($swLock.ElapsedMilliseconds -lt 25000 -and (-not [IO.File]::Exists($s3cErrSig))) { Start-Sleep -Milliseconds 100 }
        Assert-True 'S3c: file lock triggered Error page' ([IO.File]::Exists($s3cErrSig))
        Assert-True 'S3c: error code is PROCESS_OR_FILE_IN_USE' (([IO.File]::ReadAllText($s3cErrSig, [Text.Encoding]::UTF8)) -like '*PROCESS_OR_FILE_IN_USE*')
        Assert-Equal 'S3c: old v1.2.9 untouched during lock error' '1.2.9' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s3Root 'Tray\CampusTray.exe')).ProductVersion)
    } finally {
        $lockStream.Dispose()
    }
    [IO.File]::WriteAllText($s3cAckSig, 'UNLOCKED', [Text.UTF8Encoding]::new($false))
    $null = $s3cProc.WaitForExit(30000)
    Assert-Equal 'S3c: retry after releasing lock succeeds (exit 0)' 0 $s3cProc.ExitCode
    Assert-Equal 'S3c: upgraded to v1.2.10 after retry' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s3Root 'Tray\CampusTray.exe')).ProductVersion)
    Assert-True 'S3c: stage directory cleaned after retry success' (Wait-PathRemoved -Path $s3cStage.StageBase -TimeoutMs 10000)

    # =========================================================================
    # Scenario 4: Security & Boundary Enforcement in CampusSetup -OneClickUpgrade
    # =========================================================================
    # 4a: Anti-downgrade (same version 1.2.10 -> 1.2.10 & older 1.2.10 -> 1.2.9)
    $s4SameStage = New-StagedTempPackage -ZipPath $pkg1210.ZipPath -Version '1.2.10'
    $stagesToCleanup.Add($s4SameStage.StageBase)
    $s4SameRep = Join-Path $workDir 's4-same.json'
    $s4SameProc = Invoke-OneClickSetup -SetupExe $s4SameStage.SetupExe -PackageRoot $s4SameStage.PackageRoot `
        -UpgradeTarget $s3Root -ExpectedVersion '1.2.10' -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start -MockStateDirectory $s3Mock `
        -CleanupStageDir $s4SameStage.StageBase -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s4SameRep
    $null = $s4SameProc.WaitForExit(20000)
    Assert-Equal 'S4a: same-version upgrade blocked (exit 12)' 12 $s4SameProc.ExitCode
    Assert-True 'S4a: same-version stage dir cleaned' (Wait-PathRemoved -Path $s4SameStage.StageBase -TimeoutMs 10000)

    $s4DownStage = New-StagedTempPackage -ZipPath $pkg129.ZipPath -Version '1.2.9'
    $stagesToCleanup.Add($s4DownStage.StageBase)
    $s4DownRep = Join-Path $workDir 's4-down.json'
    $s4DownProc = Invoke-OneClickSetup -SetupExe $s4DownStage.SetupExe -PackageRoot $s4DownStage.PackageRoot `
        -UpgradeTarget $s3Root -ExpectedVersion '1.2.9' -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start -MockStateDirectory $s3Mock `
        -CleanupStageDir $s4DownStage.StageBase -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s4DownRep
    $null = $s4DownProc.WaitForExit(20000)
    Assert-Equal 'S4a: downgrade blocked (exit 12)' 12 $s4DownProc.ExitCode
    Assert-Equal 'S4a: existing v1.2.10 untouched after downgrade attempt' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s3Root 'Tray\CampusTray.exe')).ProductVersion)
    Assert-True 'S4a: downgrade stage dir cleaned' (Wait-PathRemoved -Path $s4DownStage.StageBase -TimeoutMs 10000)

    # 4b: Source directory rejection
    $s4SrcRoot = Join-Path $workDir 's4-source-dir'
    [void][IO.Directory]::CreateDirectory($s4SrcRoot)
    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s4SrcRoot -PackageRoot $pkg129.PackageRoot `
        -DesktopDirectory $s3Desk -StartMenuDirectory $s3Start
    [IO.File]::WriteAllText((Join-Path $s4SrcRoot 'Build-All.ps1'), '# source marker')
    $s4SrcRep = Join-Path $workDir 's4-src.json'
    $s4SrcProc = Invoke-OneClickSetup -SetupExe (Join-Path $pkg1210.PackageRoot 'scripts\CampusSetup.exe') -PackageRoot $pkg1210.PackageRoot `
        -UpgradeTarget $s4SrcRoot -ExpectedVersion '1.2.10' -MockStateDirectory $s3Mock `
        -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s4SrcRep
    $null = $s4SrcProc.WaitForExit(20000)
    Assert-Equal 'S4b: source directory blocked (exit 10)' 10 $s4SrcProc.ExitCode
    Assert-Equal 'S4b: source directory Tray untouched' '1.2.9' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s4SrcRoot 'Tray\CampusTray.exe')).ProductVersion)

    # 4c: Non-owned CleanupStageDir & Junction CleanupStageDir protection
    $s4KeepDir = Join-Path ([IO.Path]::GetTempPath()) ('AHU-PersonalKeep-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($s4KeepDir)
    $s4KeepFile = Join-Path $s4KeepDir 'precious.txt'
    [IO.File]::WriteAllText($s4KeepFile, 'keep-safe')
    $s4NonOwnedRep = Join-Path $workDir 's4-nonowned.json'
    try {
        $s4NoProc = Invoke-OneClickSetup -SetupExe (Join-Path $pkg1210.PackageRoot 'scripts\CampusSetup.exe') -PackageRoot $pkg1210.PackageRoot `
            -UpgradeTarget $s3Root -ExpectedVersion '1.2.10' -MockStateDirectory $s3Mock `
            -CleanupStageDir $s4KeepDir -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s4NonOwnedRep
        $null = $s4NoProc.WaitForExit(20000)
        $s4NoRep = ([IO.File]::ReadAllText($s4NonOwnedRep, [Text.Encoding]::UTF8)) | ConvertFrom-Json
        Assert-Equal 'S4c: non-owned cleanup dir skipped' 'SkippedUnowned' ([string]$s4NoRep.stageCleanupStatus)
        Assert-True 'S4c: non-owned personal file untouched' ([IO.File]::Exists($s4KeepFile))

        $s4Junc = Join-Path ([IO.Path]::GetTempPath()) ('AHU-UpdateStage-' + [Guid]::NewGuid().ToString('N'))
        & cmd.exe /c ('mklink /J "' + $s4Junc + '" "' + $s4KeepDir + '"') | Out-Null
        try {
            $s4JuncRepPath = Join-Path $workDir 's4-junc.json'
            $s4JuncProc = Invoke-OneClickSetup -SetupExe (Join-Path $pkg1210.PackageRoot 'scripts\CampusSetup.exe') -PackageRoot $pkg1210.PackageRoot `
                -UpgradeTarget $s3Root -ExpectedVersion '1.2.10' -MockStateDirectory $s3Mock `
                -CleanupStageDir $s4Junc -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s4JuncRepPath
            $null = $s4JuncProc.WaitForExit(20000)
            $s4JuncRep = ([IO.File]::ReadAllText($s4JuncRepPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
            Assert-Equal 'S4c: junction stage dir skipped' 'SkippedUnowned' ([string]$s4JuncRep.stageCleanupStatus)
            Assert-True 'S4c: junction target file untouched' ([IO.File]::Exists($s4KeepFile))
        } finally {
            if ([IO.Directory]::Exists($s4Junc)) { [IO.Directory]::Delete($s4Junc, $false) }
        }
    } finally {
        Remove-Item -LiteralPath $s4KeepDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # =========================================================================
    # Scenario 5: Install-Release.ps1 -PreserveExistingSystemEntries -Quiet
    # =========================================================================
    $s5Mock = Join-Path $workDir 's5-mock'
    $s5Desk = Join-Path $workDir 's5-desk'
    $s5Start = Join-Path $workDir 's5-start'
    $s5Root = Join-Path $workDir 's5-cli-upgrade'
    [void][IO.Directory]::CreateDirectory($s5Mock)
    [void][IO.Directory]::CreateDirectory($s5Desk)
    [void][IO.Directory]::CreateDirectory($s5Start)
    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s5Mock

    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s5Root -PackageRoot $pkg129.PackageRoot `
        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
        -CreateDesktopShortcut -RegisterUninstallEntry `
        -DesktopDirectory $s5Desk -StartMenuDirectory $s5Start
    Seed-UserData -RootPath $s5Root -StartWorkerOnLaunch $false -CheckIntervalSeconds 35

    $ps51 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $ps51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $pkg1210.PackageRoot 'scripts\Install-Release.ps1') `
        -UpgradeTarget $s5Root -PreserveExistingSystemEntries -Quiet -NoLaunch `
        -DesktopDirectory $s5Desk -StartMenuDirectory $s5Start | Out-Null
    Assert-Equal 'S5: Install-Release.ps1 -PreserveExistingSystemEntries exit 0' 0 $LASTEXITCODE
    Assert-Equal 'S5: CLI upgraded Tray to 1.2.10' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s5Root 'Tray\CampusTray.exe')).ProductVersion)
    Assert-True 'S5: Desktop shortcut preserved' ([IO.File]::Exists((Join-Path $s5Desk 'AHU 校园网助手.lnk')))
    Assert-True 'S5: StartMenu shortcut NOT newly added' (-not [IO.File]::Exists((Join-Path $s5Start 'AHU 校园网助手.lnk')))
    Assert-Equal 'S5: Mock Uninstall DisplayVersion 1.2.10' '1.2.10' ([string](([IO.File]::ReadAllText((Join-Path $s5Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json).AHUCampusHelper.DisplayVersion)
    Verify-UserDataPreserved -Prefix 'S5' -RootPath $s5Root -ExpectedInterval 35

    # S5b: Install-Release.ps1 -OneClickUpgrade -Quiet blocks downgrade & cleans owned stage dir
    $s5DownStage = New-StagedTempPackage -ZipPath $pkg129.ZipPath -Version '1.2.9'
    $stagesToCleanup.Add($s5DownStage.StageBase)
    & $ps51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $s5DownStage.PackageRoot 'scripts\Install-Release.ps1') `
        -OneClickUpgrade -UpgradeTarget $s5Root -ExpectedVersion '1.2.9' -CleanupStageDir $s5DownStage.StageBase -Quiet -NoLaunch `
        -DesktopDirectory $s5Desk -StartMenuDirectory $s5Start | Out-Null
    Assert-Equal 'S5b: Install-Release.ps1 -OneClickUpgrade -Quiet blocks downgrade (exit 12)' 12 $LASTEXITCODE
    Assert-Equal 'S5b: installed Tray stays 1.2.10 after CLI downgrade block' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s5Root 'Tray\CampusTray.exe')).ProductVersion)
    Assert-True 'S5b: owned stage dir cleaned after CLI downgrade block' (Wait-PathRemoved -Path $s5DownStage.StageBase -TimeoutMs 5000)

    # =========================================================================
    # Scenario 6: P1-1, P2-2, P2-3 Adversarial & Parity Regression Tests
    # =========================================================================
    # 6a (P1-1): Curly single quotes U+2018..U+201B (e.g., O’Brien) in %TEMP% self-clean 100% cleanly with zero AST injection
    $q2018 = [char]0x2018
    $q2019 = [char]0x2019
    $q201A = [char]0x201A
    $q201B = [char]0x201B
    $curlyTemp = Join-Path $workDir ('O' + $q2019 + 'Brien' + $q2018 + $q201A + $q201B + ';$x=1')
    [void][IO.Directory]::CreateDirectory($curlyTemp)
    $s6Root = Join-Path $workDir 's6-curly-root'
    $s6Mock = Join-Path $workDir 's6-mock'
    $s6Desk = Join-Path $workDir 's6-desk'
    $s6Start = Join-Path $workDir 's6-start'
    [void][IO.Directory]::CreateDirectory($s6Mock)
    [void][IO.Directory]::CreateDirectory($s6Desk)
    [void][IO.Directory]::CreateDirectory($s6Start)
    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s6Mock
    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s6Root -PackageRoot $pkg129.PackageRoot `
        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
        -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
        -DesktopDirectory $s6Desk -StartMenuDirectory $s6Start
    Seed-UserData -RootPath $s6Root -StartWorkerOnLaunch $false -CheckIntervalSeconds 40

    # Also test P2-3 in 6a: delete ONLY StartMenu App shortcut, leaving ONLY StartMenu Uninstall shortcut!
    Remove-Item -LiteralPath (Join-Path $s6Start 'AHU 校园网助手.lnk') -Force
    Assert-True 'S6a: pre-upgrade StartMenu app shortcut removed' (-not [IO.File]::Exists((Join-Path $s6Start 'AHU 校园网助手.lnk')))
    Assert-True 'S6a: pre-upgrade StartMenu uninstall shortcut exists standalone' ([IO.File]::Exists((Join-Path $s6Start '卸载 AHU 校园网助手.lnk')))

    $curlyStageBase = Join-Path $curlyTemp ('AHU-UpdateStage-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($curlyStageBase)
    $curlyCopiedZip = Join-Path $curlyStageBase ([IO.Path]::GetFileName($pkg1210.ZipPath))
    Copy-Item -LiteralPath $pkg1210.ZipPath -Destination $curlyCopiedZip -Force
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($curlyCopiedZip, $curlyStageBase)
    $curlyPkgRoot = Join-Path $curlyStageBase 'AHU-Campus-Helper-Windows-v1.2.10'
    $curlySetupExe = Join-Path $curlyPkgRoot 'scripts\CampusSetup.exe'
    $s6aRepPath = Join-Path $workDir 's6a-report.json'

    $s6aProc = Invoke-OneClickSetup -SetupExe $curlySetupExe -PackageRoot $curlyPkgRoot `
        -UpgradeTarget $s6Root -ExpectedVersion '1.2.10' `
        -DesktopDirectory $s6Desk -StartMenuDirectory $s6Start -MockStateDirectory $s6Mock `
        -CleanupStageDir $curlyStageBase -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s6aRepPath `
        -ExtraEnv @{ 'TEMP' = $curlyTemp; 'TMP' = $curlyTemp }
    $null = $s6aProc.WaitForExit(35000)
    Assert-Equal 'S6a (P1-1): curly-quote TEMP upgrade exit 0' 0 $s6aProc.ExitCode
    $s6aRep = ([IO.File]::ReadAllText($s6aRepPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S6a (P1-1): ScheduledSelfClean triggered on curly-quote TEMP' 'ScheduledSelfClean' ([string]$s6aRep.stageCleanupStatus)
    Assert-True 'S6a (P1-1): curly-quote stage dir 100% cleaned (zero CampusSetup.exe residual)' (Wait-PathRemoved -Path $curlyStageBase -TimeoutMs 10000)
    Assert-Equal 'S6a (P2-3): standalone StartMenu uninstall shortcut detected' $true ([bool]$s6aRep.preservedStartMenuUninstall)
    Assert-Equal 'S6a (P2-3): StartMenu app shortcut stayed false' $false ([bool]$s6aRep.preservedStartMenu)
    Assert-True 'S6a (P2-3): StartMenu app shortcut NOT recreated' (-not [IO.File]::Exists((Join-Path $s6Start 'AHU 校园网助手.lnk')))
    Assert-True 'S6a (P2-3): standalone StartMenu uninstall shortcut preserved' ([IO.File]::Exists((Join-Path $s6Start '卸载 AHU 校园网助手.lnk')))
    $s6aMan = ([IO.File]::ReadAllText((Join-Path $s6Root 'install-manifest.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S6a (P2-3): manifest startMenuShortcut.requested is false' $false ([bool]$s6aMan.systemEntries.startMenuShortcut.requested)
    Assert-Equal 'S6a (P2-3): manifest startMenuUninstallShortcut.requested is true' $true ([bool]$s6aMan.systemEntries.startMenuUninstallShortcut.requested)
    Assert-Equal 'S6a (P2-3): manifest startMenuUninstallShortcut.status is Updated' 'Updated' ([string]$s6aMan.systemEntries.startMenuUninstallShortcut.status)

    # 6b (P1-1): Nested %TEMP%\<subdir>\AHU-UpdateStage-<32hex> refused by both CampusSetup & Install-Release.ps1
    $s6NestedParent = Join-Path ([IO.Path]::GetTempPath()) ('AHU-Nested-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $s6NestedStage = Join-Path $s6NestedParent ('AHU-UpdateStage-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($s6NestedStage)
    $s6NestedFile = Join-Path $s6NestedStage 'keep-nested.txt'
    [IO.File]::WriteAllText($s6NestedFile, 'nested-keep')
    try {
        $s6NestedRepPath = Join-Path $workDir 's6b-nested.json'
        $s6NestedProc = Invoke-OneClickSetup -SetupExe (Join-Path $pkg1210.PackageRoot 'scripts\CampusSetup.exe') -PackageRoot $pkg1210.PackageRoot `
            -UpgradeTarget $s6Root -ExpectedVersion '1.2.10' -MockStateDirectory $s6Mock `
            -CleanupStageDir $s6NestedStage -NoLaunch -AutomateSpec @{ action = 'Upgrade' } -ReportPath $s6NestedRepPath
        $null = $s6NestedProc.WaitForExit(20000)
        $s6NestedRep = ([IO.File]::ReadAllText($s6NestedRepPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
        Assert-Equal 'S6b (P1-1): CampusSetup refuses nested non-direct TEMP stage dir' 'SkippedUnowned' ([string]$s6NestedRep.stageCleanupStatus)
        Assert-True 'S6b (P1-1): CampusSetup left nested file untouched' ([IO.File]::Exists($s6NestedFile))

        & $ps51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $pkg129.PackageRoot 'scripts\Install-Release.ps1') `
            -OneClickUpgrade -UpgradeTarget $s6Root -ExpectedVersion '1.2.9' -CleanupStageDir $s6NestedStage -Quiet -NoLaunch `
            -DesktopDirectory $s6Desk -StartMenuDirectory $s6Start | Out-Null
        Assert-True 'S6b (P1-1): Install-Release.ps1 refused nested non-direct TEMP stage dir' ([IO.File]::Exists($s6NestedFile))
    } finally {
        Remove-Item -LiteralPath $s6NestedParent -Recurse -Force -ErrorAction SilentlyContinue
    }

    # 6c (P2-2): OneClickUpgradeWindow minimum size (560x460) and 150% font size layout self-test
    $s6cLayoutRepPath = Join-Path $workDir 's6c-layout.json'
    $s6cPsi = [Diagnostics.ProcessStartInfo]::new(
        (Join-Path $pkg1210.PackageRoot 'scripts\CampusSetup.exe'),
        ('-OneClickUpgrade -PackageRoot ' + (Format-Win32Arg $pkg1210.PackageRoot) + ' -SelfTest -ReportPath ' + (Format-Win32Arg $s6cLayoutRepPath)))
    $s6cPsi.UseShellExecute = $false
    $s6cPsi.WorkingDirectory = [Environment]::SystemDirectory
    $s6cProc = [Diagnostics.Process]::Start($s6cPsi)
    $null = $s6cProc.WaitForExit(20000)
    Assert-Equal 'S6c (P2-2): OneClickUpgrade -SelfTest exit 0' 0 $s6cProc.ExitCode
    $s6cRep = ([IO.File]::ReadAllText($s6cLayoutRepPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
    Assert-Equal 'S6c (P2-2): HeaderSubtitleText wraps cleanly' $true ([bool]$s6cRep.headerSubtitleWraps)
    Assert-Equal 'S6c (P2-2): 560x460 ProgressLogBox fits above footer' $true ([bool]$s6cRep.minSizeLogFitsAboveFooter)
    Assert-Equal 'S6c (P2-2): 150% font ProgressLogBox fits above footer' $true ([bool]$s6cRep.highDpiLogFitsAboveFooter)

    # 6d (P2-3): Install-Release.ps1 -WaitProcessStartTicks anti-PID-reuse & standalone uninstall shortcut CLI parity
    $s6dMock = Join-Path $workDir 's6d-mock'
    $s6dDesk = Join-Path $workDir 's6d-desk'
    $s6dStart = Join-Path $workDir 's6d-start'
    $s6dRoot = Join-Path $workDir 's6d-cli-root'
    [void][IO.Directory]::CreateDirectory($s6dMock)
    [void][IO.Directory]::CreateDirectory($s6dDesk)
    [void][IO.Directory]::CreateDirectory($s6dStart)
    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s6dMock
    $null = Install-CampusAutoLogin -SourceRoot $pkg129.PayloadRoot -RootPath $s6dRoot -PackageRoot $pkg129.PackageRoot `
        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
        -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
        -DesktopDirectory $s6dDesk -StartMenuDirectory $s6dStart
    Remove-Item -LiteralPath (Join-Path $s6dStart 'AHU 校园网助手.lnk') -Force

    # Spawn dummy process to simulate recycled PID; pass mismatched start ticks (1 hour earlier) -> must NOT wait 12s!
    $dummyPsi = [Diagnostics.ProcessStartInfo]::new($ps51, '-NoProfile -NonInteractive -WindowStyle Hidden -Command "Start-Sleep -Seconds 30"')
    $dummyPsi.UseShellExecute = $false
    $dummyPsi.CreateNoWindow = $true
    $dummyProc = [Diagnostics.Process]::Start($dummyPsi)
    try {
        $fakeOldTicks = $dummyProc.StartTime.ToUniversalTime().Ticks - [TimeSpan]::TicksPerHour
        $swPidReuse = [Diagnostics.Stopwatch]::StartNew()
        & $ps51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $pkg1210.PackageRoot 'scripts\Install-Release.ps1') `
            -OneClickUpgrade -UpgradeTarget $s6dRoot -ExpectedVersion '1.2.10' `
            -WaitPid $dummyProc.Id -WaitProcessStartTicks $fakeOldTicks -ShowWindowAfterUpgrade -Quiet -NoLaunch `
            -DesktopDirectory $s6dDesk -StartMenuDirectory $s6dStart | Out-Null
        $swPidReuse.Stop()
        Assert-Equal 'S6d (P2-3): Install-Release.ps1 -OneClickUpgrade -Quiet with WaitProcessStartTicks exit 0' 0 $LASTEXITCODE
        Assert-True ('S6d (P2-3): recycled PID did not stall 12s (elapsed ' + [Math]::Round($swPidReuse.Elapsed.TotalSeconds, 1) + 's)') ($swPidReuse.Elapsed.TotalSeconds -lt 10.0)
        Assert-Equal 'S6d (P2-3): CLI upgraded Tray to 1.2.10' '1.2.10' ([Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $s6dRoot 'Tray\CampusTray.exe')).ProductVersion)
        Assert-True 'S6d (P2-3): CLI did not recreate StartMenu app shortcut' (-not [IO.File]::Exists((Join-Path $s6dStart 'AHU 校园网助手.lnk')))
        Assert-True 'S6d (P2-3): CLI preserved standalone StartMenu uninstall shortcut' ([IO.File]::Exists((Join-Path $s6dStart '卸载 AHU 校园网助手.lnk')))
        $s6dMan = ([IO.File]::ReadAllText((Join-Path $s6dRoot 'install-manifest.json'), [Text.Encoding]::UTF8)) | ConvertFrom-Json
        Assert-Equal 'S6d (P2-3): CLI manifest startMenuShortcut.requested is false' $false ([bool]$s6dMan.systemEntries.startMenuShortcut.requested)
        Assert-Equal 'S6d (P2-3): CLI manifest startMenuUninstallShortcut.requested is true' $true ([bool]$s6dMan.systemEntries.startMenuUninstallShortcut.requested)
        Assert-Equal 'S6d (P2-3): CLI manifest startMenuUninstallShortcut.status is Updated' 'Updated' ([string]$s6dMan.systemEntries.startMenuUninstallShortcut.status)
    } finally {
        if (-not $dummyProc.HasExited) { try { $dummyProc.Kill() } catch { } }
        $dummyProc.Dispose()
    }

    Write-Output ("ReleaseUpgrade checks passed: {0}, failed: {1}" -f $script:Passed, $script:Failed)
    if ($script:Failed -gt 0) { exit 1 }
} finally {
    foreach ($r in $rootsToStop) {
        if ([IO.Directory]::Exists($r)) {
            try { $null = Stop-CampusOwnedProcesses -RootPath $r } catch { }
        }
    }
    foreach ($st in $stagesToCleanup) {
        if ([IO.Directory]::Exists($st)) {
            try { Remove-Item -LiteralPath $st -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
    $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $prevMockEnv
    $env:CAMPUS_INSTALL_MOCK_FAULT_STAGE = $prevFaultEnv
    if ([IO.Path]::GetDirectoryName($workDir).TrimEnd('\') -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($workDir) -match '^AHU-UE-[a-f0-9]{8}$') {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
