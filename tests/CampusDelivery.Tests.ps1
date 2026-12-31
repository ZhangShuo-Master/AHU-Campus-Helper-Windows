[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CampusDeliveryTests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$script:checks = 0
$script:failures = 0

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

try {
    Import-Module (Join-Path $repoRoot 'src\CampusInstall.psm1') -Force
    Import-Module (Join-Path $repoRoot 'src\CampusDiagnostics.psm1') -Force
    Import-Module (Join-Path $repoRoot 'src\bin\CampusNetwork.Core.dll') -Force

    $root = Join-Path $testRoot 'installed'
    New-Item -ItemType Directory -Path $root | Out-Null
    $secure = ConvertTo-SecureString 'synthetic-install-password' -AsPlainText -Force
    $null = & (Join-Path $repoRoot 'src\Set-CampusCredential.ps1') -Operation Save -UserName 'synthetic-install' -Password $secure -CredentialPath (Join-Path $root 'credential.xml')
    [IO.File]::WriteAllText((Join-Path $root 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}')
    [IO.File]::WriteAllText((Join-Path $root 'unrelated.txt'), 'keep-me')
    New-Item -ItemType Directory -Path (Join-Path $root 'backup-personal') | Out-Null
    [IO.File]::WriteAllText((Join-Path $root 'backup-personal\keep.txt'), 'personal')
    $installed = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $root
    foreach ($mode in '-SelfTest','-SelfTestOnline') {
        $response = & (Join-Path $root 'bin\CampusPortal.exe') $mode
        Assert-Equal "WebView2 $mode exit" 0 $LASTEXITCODE
        Assert-Equal "WebView2 $mode fills once with special characters" 'Submitted,Accepted' ($response -join ',')
    }
    Assert-Equal 'isolated install succeeds' $true $installed.Installed
    Assert-Equal 'install creates worker' $true ([IO.File]::Exists((Join-Path $root 'Worker.ps1')))
    Assert-Equal 'install creates tray' $true ([IO.File]::Exists((Join-Path $root 'Tray\CampusTray.exe')))
    Assert-Equal 'install backup created' $true ([IO.Directory]::Exists($installed.BackupPath))
    Assert-Equal 'upgrade preserves unrelated file' 'keep-me' ([IO.File]::ReadAllText((Join-Path $root 'unrelated.txt')))
    $credential = Import-Clixml -LiteralPath (Join-Path $root 'credential.xml')
    Assert-Equal 'upgrade preserves DPAPI credential' 'synthetic-install-password' $credential.GetNetworkCredential().Password
    $authModule = Import-Module (Join-Path $root 'CampusAuthentication.psm1') -Force -PassThru
    $pipeResult = & $authModule {
        param($folder)
        $route = [pscustomobject]@{ SourceIPv4 = '127.0.0.1'; InterfaceIndex = 1; InterfaceName = 'test'; OperationalStatus = 1; IsPhysicalAdapter = $true }
        $route | Add-Member -MemberType ScriptMethod -Name GetRoute -Value { return $this }
        $path = Join-Path $folder 'credential.xml'
        $password = "p&\'!" + [char]0x5bc6 + [char]0x7801
        $testCred = [Management.Automation.PSCredential]::new('sample+id@example.com', (ConvertTo-SecureString $password -AsPlainText -Force))
        $result = New-AuthResult
        $result.Outcome = Invoke-CampusPortalForm $route $route $testCred $path (Get-AuthFileHash $path) '' Manual $result 15000
        return $result
    } $root
    Assert-Equal 'installed form private pipe roundtrip' 'Accepted' $pipeResult.Outcome
    Assert-Equal 'live helper reports exactly one submission' 1 $pipeResult.Submissions
    $expectedReply = '  ' + [char]0x6821 + [char]0x65b9 + ' OK+&' + [char]10 + 'Line 2.  '
    Assert-Equal 'browser pipe preserves whitespace and unicode' $expectedReply ([AHU.CampusNetwork.PortalReply]::Open($pipeResult.ProtectedReply))
    Assert-Equal 'invalid reply ignored' '' ([AHU.CampusNetwork.PortalReply]::Open('not a ciphertext'))
    Remove-Module $authModule

    $trayReport = Join-Path $testRoot 'tray-report.json'
    $trayProcess = Start-Process -FilePath (Join-Path $root 'Tray\CampusTray.exe') -ArgumentList @('-SelfTest', '-ReportPath', $trayReport) -Wait -PassThru
    Assert-Equal 'installed WPF tray self-test exit' 0 $trayProcess.ExitCode
    $tray = Get-Content -LiteralPath $trayReport -Raw | ConvertFrom-Json
    Assert-Equal 'installed tray root' ([IO.Path]::GetFullPath($root)) ([IO.Path]::GetFullPath($tray.root))
    Assert-Equal 'installed tray config root' (Join-Path $root 'config.json') $tray.config
    Assert-Equal 'installed tray credential root' (Join-Path $root 'credential.xml') $tray.credential
    Assert-Equal 'installed tray state root' (Join-Path $root 'worker-state.json') $tray.state
    Assert-Equal 'installed tray worker root' (Join-Path $root 'Worker.ps1') $tray.worker
    Assert-Equal 'installed tray uses WPF' $true $tray.wpf
    Assert-Equal 'installed tray self-test verifies public internet copy and note' $true $tray.publicInternetCopyOk

    $uiConfig = Get-Content -LiteralPath (Join-Path $root 'config.json') -Raw | ConvertFrom-Json
    $uiConfig | Add-Member -NotePropertyName unknownTop -NotePropertyValue 'keep-ui' -Force
    $uiConfig.worker | Add-Member -NotePropertyName unknownNested -NotePropertyValue 'keep-nested' -Force
    $uiConfig | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $root 'config.json') -Encoding UTF8
    $uiReport = Join-Path $testRoot 'tray-ui-report.json'
    $uiProcess = Start-Process -FilePath (Join-Path $root 'Tray\CampusTray.exe') -ArgumentList @('-UISelfTest', '-ReportPath', $uiReport) -Wait -PassThru
    Assert-Equal 'installed WPF UI self-test exit' 0 $uiProcess.ExitCode
    $uiReportRaw = Get-Content -LiteralPath $uiReport -Raw -Encoding UTF8
    Assert-Equal 'UI self-test report excludes synthetic passwords' $false ($uiReportRaw.Contains('SyntheticPass#101') -or $uiReportRaw.Contains('SyntheticPass#202'))
    $ui = $uiReportRaw | ConvertFrom-Json
    Assert-Equal 'legacy settings enable automatic update checks' $true $ui.updateDefault
    Assert-Equal 'opt out of update checks survives settings reload' $true $ui.updateOptOut
    Assert-Equal 'tray menu order and grouping' $true $ui.trayMenuOrderAndGrouping
    Assert-Equal 'tray menu excludes Worker jargon' $true $ui.trayMenuNoWorkerJargon
    Assert-Equal 'command feedback translated to Chinese' $true $ui.commandFeedbackTranslated
    Assert-Equal 'tray shows exact portal message for matching click only' $true $ui.schoolReplyExact
    Assert-Equal 'separate manual retry and pending protection guidance' $true $ui.retryGuidance
    Assert-Equal 'pending tooltip and primary action' $true $ui.pendingTooltip
    Assert-Equal 'accepted tooltip and primary action' $true $ui.confirmingAccepted
    Assert-Equal 'already online tooltip and primary action' $true $ui.confirmingAlreadyOnline
    Assert-Equal 'clock change status and feedback' $true $ui.clockChangeGuidance
    Assert-Equal 'settings layout scrollable' $true $ui.scrollable
    Assert-Equal 'settings interactive control count' $true ($ui.controlCount -ge 16)
    Assert-Equal 'settings advanced section collapsed by default' $true $ui.settingsAdvancedCollapsedByDefault
    Assert-Equal 'settings groups present' $true $ui.settingsGroupsPresent
    Assert-Equal 'settings migrated timing fields linked to IntervalsWindow' $true $ui.settingsMigratedTimingLinksPresent
    Assert-Equal 'settings distinguishes one-shot logon vs background auto-connect' $true $ui.settingsDistinguishesStartupModes
    Assert-Equal 'settings keyboard default/cancel bindings' $true $ui.settingsKeyboardBindings
    Assert-Equal 'invalid settings save rejected' $true $ui.invalidSaveRejected
    Assert-Equal 'invalid settings save error is clear Chinese' $true $ui.invalidSaveChineseMessage
    Assert-Equal 'invalid settings save preserves old file' $true $ui.invalidSavePreservedFile
    Assert-Equal 'retry ordering error rejected in Chinese' $true $ui.retryOrderRejectedChinese
    Assert-Equal 'valid settings save succeeds' $true $ui.validSave
    Assert-Equal 'loginScriptEnabled saved in app' $true $ui.loginScriptInApp
    Assert-Equal 'autoEnableWifiWhenNoBroadband control present' $true $ui.autoEnableControlExists
    Assert-Equal 'autoEnableWifiWhenNoBroadband saved default false' $true $ui.autoEnableSavedDefaultFalse
    Assert-Equal 'intervals window structure and 17 controls' $true $ui.intervalsWindowStructure
    Assert-Equal 'intervals presets, edit-to-custom, and restore defaults' $true $ui.intervalsPresetsAndRestoreDefaults
    Assert-Equal 'intervals validation in Chinese and preserves file' $true $ui.intervalsValidationChinese
    Assert-Equal 'intervals custom checkIntervalSeconds 3600 saves and reloads' $true $ui.intervalsCheckInterval3600
    Assert-Equal 'cross-page Settings and Intervals saves never overwrite each other' $true $ui.crossPageNonOverwrite
    Assert-Equal 'intervals cancel preserves config file' $true $ui.intervalsCancelPreservesFile
    Assert-Equal 'settings unknown top-level field preserved' $true $ui.unknownFieldPreserved
    Assert-Equal 'settings unknown nested field preserved' $true $ui.unknownNestedFieldPreserved
    Assert-Equal 'settings and intervals legacy config compatible' $true $ui.legacyConfigCompatible
    Assert-Equal 'settings cancel preserves config file' $true $ui.settingsCancelPreservesFile
    Assert-Equal 'locked or corrupt config fails closed on both Settings and Intervals' $true $ui.configSaveFailClosed
    Assert-Equal 'UI refresh interval hot-reloads immediately' $true $ui.uiRefreshHotReload
    Assert-Equal 'tray heartbeat stale threshold adapts dynamically' $true $ui.adaptiveHeartbeatStale
    Assert-Equal 'credential missing state shows form' $true $ui.credMissingState
    Assert-Equal 'credential first-time save updates immediately' $true $ui.credFirstSaveOk
    Assert-Equal 'credential saved state shows username and hides password' $true $ui.credSavedShowsUserNotPass
    Assert-Equal 'editable password survives visibility toggle' $true $ui.credInputToggle
    Assert-Equal 'saved file excludes cleartext password' $true $ui.credEncrypted
    Assert-Equal 'saved password reveal is temporary and read-only' $true $ui.credSavedToggle
    Assert-Equal 'leaving the dialog masks the password' $true $ui.credMaskedOnLeave
    Assert-Equal 'account change invalidates saved password reveal' $true $ui.credChangedAccountMasked
    Assert-Equal 'visible edits save encrypted and reveal correctly' $true $ui.credReplacedToggle
    Assert-Equal 'closing clears revealed password' $true $ui.credCloseConceals
    Assert-Equal 'unreadable credentials cannot be revealed' $true $ui.credCorruptRevealBlocked
    Assert-Equal 'credential change prefills username with empty password' $true $ui.credChangePrefillsUserEmptyPass
    Assert-Equal 'credential empty password rejected and preserves file' $true $ui.credEmptyPasswordPreservesFile
    Assert-Equal 'credential cancel preserves existing file' $true $ui.credCancelPreservesFile
    Assert-Equal 'credential replace updates immediately' $true $ui.credReplaceUpdatesImmediately
    Assert-Equal 'credential unreadable file detected' $true $ui.credUnreadableDetected
    foreach ($key in 'credAddSecondary','credSelectMasks','credSelectDefault','credDuplicate','credEditSecondary','credAddDefault','credMultiReopen','credDeleteSecondary') {
        Assert-Equal "account manager $key" $true $ui.$key
    }
    Assert-Equal 'status troubleshooting collapsed by default' $true $ui.statusTroubleshootingCollapsedByDefault
    Assert-Equal 'local activity timeline and truncated row handling' $true $ui.activityTimeline
    Assert-Equal 'filter includes archived radio events' $true $ui.activityFilter
    Assert-Equal 'activity delay and waiting radio entries traceable' $true $ui.activityAutoEnableDelayTraceable
    Assert-Equal 'status scrollable and resizable' $true $ui.statusScrollableAndResizable
    Assert-Equal 'status top bar Intervals button order and real WPF layout no truncation' $true $ui.statusIntervalsButtonAndLayout
    Assert-Equal 'status ExternalAvailable honest and never claims campus logged in' $true $ui.statusExternalAvailableHonest
    Assert-Equal 'status OnlineExternalFailure clearly states public internet failure' $true $ui.statusOnlineExternalFailureClear
    Assert-Equal 'public internet terminology and fixed explanation note verified across UI' $true $ui.publicInternetTerminologyAndNote
    Assert-Equal 'public internet copy and explanation note layout no clipping across default narrow and high-DPI' $true $ui.publicInternetLayoutNoClip
    Assert-Equal 'status Rejected guides account change' $true $ui.statusRejectedGuidesAccountChange
    Assert-Equal 'manual Pause state immediately shows paused and Resume action' $true $ui.manualPauseShowsResume
    Assert-Equal 'status Online and other stages honest and jargon-free' $true $ui.statusOtherStagesHonestAndFriendly
    Assert-Equal 'status stopped worker does not claim logged in' $true $ui.statusStoppedDoesNotClaimOnline
    Assert-Equal 'status refresh preserves troubleshooting expander state' $true $ui.refreshPreservesExpanderState
    Assert-Equal 'tray status EnablingRadio chinese' $true $ui.statusEnablingRadio
    Assert-Equal 'tray status RadioOnWaitingConnect chinese' $true $ui.statusWaitingConnect
    Assert-Equal 'tray status SkippedBroadband chinese' $true $ui.statusDeferredBroadband
    Assert-Equal 'tray status AccessDenied chinese' $true $ui.statusAccessDenied
    Assert-Equal 'tray status SystemRejected chinese' $true $ui.statusSystemRejected
    Assert-Equal 'tray status AirplaneModeOn chinese' $true $ui.statusAirplaneMode
    Assert-Equal 'tray status auto-enable delay and recovery radio state' $true $ui.statusAutoEnableDelayAndRecovery
    Assert-Equal 'refresh button reads real state' $true $ui.refreshReadsState
    Assert-Equal 'Fluent Light/Dark theme switching works' $true $ui.themeSystemSwitching
    Assert-Equal 'single-window 7-page navigation works' $true $ui.singleWindowNavigation
    Assert-Equal 'tray left-click opens quick flyout and opens main window' $true $ui.trayFlyoutInteraction
    Assert-Equal 'flyout opens closed status window' $true $ui.closeReopen
    Assert-Equal 'tray double-click restores the same minimized window' $true $ui.trayLeftClickRestores
    Assert-Equal 'right click leaves the status window closed' $true $ui.trayRightClickKeepsStatusClosed
    Assert-Equal 'UI user and install-root isolation naming' $true $ui.userRootIsolationNames
    Assert-Equal 'UI launch switch parsing default silent and -ShowWindow active' $true $ui.launchSwitchParsing
    Assert-Equal 'UI hide-to-tray wake and close-to-null rebuild' $true $ui.hideAndCloseRebuildWake
    Assert-Equal 'stopped worker not restarted' $true $ui.stoppedNoRestart
    Assert-Equal 'wake grace prevents restart' $true $ui.wakeGraceNoRestart
    Assert-Equal 'UI self-test PSModulePath clean' $true $ui.psModulePathClean

    $otherLocalAppData = Join-Path $testRoot 'empty-localappdata'
    New-Item -ItemType Directory -Path $otherLocalAppData | Out-Null
    $originalLocalAppData = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $otherLocalAppData
    foreach ($entry in @('Login.ps1', 'Worker.ps1', 'Invoke-CampusAuthentication.ps1')) {
        $json = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $root $entry) -SelfTest
        $resolved = ($json -join "`n") | ConvertFrom-Json
        Assert-Equal ($entry + ' uses script root') ([IO.Path]::GetFullPath($root)) ([IO.Path]::GetFullPath($resolved.RootPath))
    }
    $env:LOCALAPPDATA = $originalLocalAppData

    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $sysPs51Path = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $goodTask = [pscustomobject]@{
        TaskPath = '\'
        TaskName = 'AHUCampusHelper'
        Principal = [pscustomobject]@{ UserId = $currentUser }
        Actions = @([pscustomobject]@{ Execute = $sysPs51Path; Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $root 'Login.ps1') + '"') })
    }
    $relativeExeTask = [pscustomobject]@{
        TaskPath = '\'
        TaskName = 'AHUCampusHelper'
        Principal = [pscustomobject]@{ UserId = $currentUser }
        Actions = @([pscustomobject]@{ Execute = 'powershell.exe'; Arguments = ('-File "' + (Join-Path $root 'Login.ps1') + '"') })
    }
    $badTask = [pscustomobject]@{
        TaskPath = '\'
        TaskName = 'AHUCampusHelper'
        Principal = [pscustomobject]@{ UserId = $currentUser }
        Actions = @([pscustomobject]@{ Execute = $sysPs51Path; Arguments = '-File "C:\ unrelated\Login.ps1"' })
    }
    Assert-Equal 'task definition accepts owned path with canonical PS5.1 exe' $true (Test-CampusTaskDefinition -Task $goodTask -ExpectedRoot $root -ExpectedTaskName 'AHUCampusHelper')
    Assert-Equal 'task definition rejects relative non-absolute interpreter' $false (Test-CampusTaskDefinition -Task $relativeExeTask -ExpectedRoot $root)
    Assert-Equal 'task definition rejects unrelated path' $false (Test-CampusTaskDefinition -Task $badTask -ExpectedRoot $root)
    Assert-Equal 'owned Run value accepted' $true (Test-CampusRunValueOwned ('"' + (Join-Path $root 'Tray\CampusTray.exe') + '"') $root)
    Assert-Equal 'unrelated Run value preserved' $false (Test-CampusRunValueOwned '"C:\other\app.exe"' $root)
    Assert-Equal 'virtual WLAN adapter filter' $true ([AHU.CampusNetwork.CampusWlanPolicy]::IsVirtualAdapter('VirtualBox Host', 'VirtualBox Ethernet'))
    Assert-Equal 'virtual VPN Wintun adapter filter' $true ([AHU.CampusNetwork.CampusWlanPolicy]::IsVirtualAdapter('Clash', 'Wintun Userspace Tunnel'))
    Assert-Equal 'virtual WireGuard adapter filter' $true ([AHU.CampusNetwork.CampusWlanPolicy]::IsVirtualAdapter('wg0', 'WireGuard Tunnel'))
    Assert-Equal 'physical WLAN adapter filter' $false ([AHU.CampusNetwork.CampusWlanPolicy]::IsVirtualAdapter('WLAN', 'Intel Wireless'))
    Assert-Equal 'WLAN list header fixed ABI size' 8 ([AHU.CampusNetwork.CampusWlanAbi]::ListHeaderSize)
    Assert-Equal 'WLAN profile pointer offset' ([IntPtr]::Size) ([AHU.CampusNetwork.CampusWlanAbi]::ProfilePointerOffset)
    Assert-Equal 'WLAN BSS list pointer offset' (3 * [IntPtr]::Size) ([AHU.CampusNetwork.CampusWlanAbi]::BssListPointerOffset)
    Assert-Equal 'WLAN BSS type offset' (4 * [IntPtr]::Size) ([AHU.CampusNetwork.CampusWlanAbi]::BssTypeOffset)
    Assert-Equal 'WLAN flags offset' (4 * [IntPtr]::Size + 4) ([AHU.CampusNetwork.CampusWlanAbi]::FlagsOffset)
    Assert-Equal 'WLAN connection parameter size' (4 * [IntPtr]::Size + 8) ([AHU.CampusNetwork.CampusWlanAbi]::ConnectionParameterSize)
    Assert-Equal 'WLAN PHY radio state ABI size' 12 ([AHU.CampusNetwork.CampusWlanAbi]::PhyRadioStateSize)
    Assert-Equal 'WLAN PHY index offset' 0 ([AHU.CampusNetwork.CampusWlanAbi]::PhyIndexOffset)
    Assert-Equal 'WLAN PHY software radio offset' 4 ([AHU.CampusNetwork.CampusWlanAbi]::SoftwareRadioStateOffset)
    Assert-Equal 'WLAN PHY hardware radio offset' 8 ([AHU.CampusNetwork.CampusWlanAbi]::HardwareRadioStateOffset)
    Assert-Equal 'RASCONNW ABI size' $(if ([IntPtr]::Size -eq 8) { 1388 } else { 1384 }) ([AHU.CampusNetwork.CampusRasAbi]::RasConnSize)
    Assert-Equal 'RASCONNW handle offset' 4 ([AHU.CampusNetwork.CampusRasAbi]::RasConnHandleOffset)
    Assert-Equal 'RASCONNSTATUSW ABI size' 564 ([AHU.CampusNetwork.CampusRasAbi]::RasConnStatusSize)
    Assert-Equal 'RASCONNSTATUSW state offset' 4 ([AHU.CampusNetwork.CampusRasAbi]::RasConnStatusStateOffset)
    Assert-Equal 'RASCS_Connected value' 8192 ([AHU.CampusNetwork.CampusRasAbi]::RascsConnected)
    Assert-Equal 'RASDT_PPPoE value' 'PPPoE' ([AHU.CampusNetwork.CampusRasAbi]::RasdtPppoe)
    # Read-only native RAS probe check (verifies live rasapi32.dll accepts our RASCONNW dwSize without ERROR_INVALID_SIZE 632)
    $liveRas = [AHU.CampusNetwork.NativeCampusRasProbe]::Probe()
    Assert-Equal 'live read-only RAS probe not ERROR_INVALID_SIZE (632)' $false ($liveRas.Win32Error -eq 632)
    $ownedShortcut = [pscustomobject]@{ TargetPath = 'powershell.exe'; Arguments = ('-File "' + (Join-Path $root 'Login.ps1') + '"') }
    $foreignShortcut = [pscustomobject]@{ TargetPath = 'powershell.exe'; Arguments = '-File "C:\other\Login.ps1"' }
    Assert-Equal 'old Startup shortcut ownership accepted' $true (Test-CampusShortcutOwned $ownedShortcut $root)
    Assert-Equal 'old Startup shortcut foreign rejected' $false (Test-CampusShortcutOwned $foreignShortcut $root)
    Test-CampusPrerequisites $root
    Assert-Equal 'install prerequisites and DPAPI validation' $true $true
    $nics = [Net.NetworkInformation.NetworkInterface[]](@($null) + @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()))
    $ipv4Nic = $nics | Where-Object { $null -ne $_ -and $null -ne $_.GetIPProperties().GetIPv4Properties() } | Select-Object -First 1
    if ($null -ne $ipv4Nic) {
        $found = [AHU.CampusNetwork.WindowsCampusRouteProvider]::FindInterfaceByIndex($nics, $ipv4Nic.GetIPProperties().GetIPv4Properties().Index)
        Assert-Equal 'route enumeration skips unusable entries' $ipv4Nic.Name $found.Name
    }

    $runtimeScript = Join-Path $testRoot 'Runtime-Check.ps1'
    [IO.File]::WriteAllText($runtimeScript, @'
param($RuntimePath, $OutputPath)
$env:PSModulePath = 'C:\Program Files\WindowsApps\Microsoft.PowerShell_7.5.0.0_x64__8wekyb3d8bbwe\Modules;C:\Program Files\PowerShell\7\Modules;C:\Users\fake\Documents\PowerShell\Modules;' + $env:PSModulePath
. $RuntimePath
[IO.File]::WriteAllText($OutputPath, $env:PSModulePath)
'@, [Text.UTF8Encoding]::new($false))
    $runtimeOutput = Join-Path $testRoot 'runtime-path.txt'
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runtimeScript -RuntimePath (Join-Path $root 'Runtime.ps1') -OutputPath $runtimeOutput
    Assert-Equal 'PS5 runtime polluted exit 0' 0 $LASTEXITCODE
    $cleanedPath = [IO.File]::ReadAllText($runtimeOutput)
    Assert-Equal 'PS5 runtime removes injected Store WindowsApps PS7 path' $false ($cleanedPath -like '*WindowsApps*')
    Assert-Equal 'PS5 runtime removes injected PS7 module path' $false ($cleanedPath -like '*\PowerShell\7\Modules*')
    Assert-Equal 'PS5 runtime removes Documents PowerShell path' $false ($cleanedPath -like '*Documents\PowerShell\Modules*')
    Assert-Equal 'PS5 runtime preserves system module path' $true ($cleanedPath -like '*WindowsPowerShell*')

    # Regression: repeatable DACL-only ACL compliance + install under polluted Store PS7 environment & PS7
    Assert-Equal 'ACL compliant after initial install' $true (Test-CampusDirectoryAclCompliant $root)
    $repeatInstall = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $root
    Assert-Equal 'repeatable install on compliant ACL succeeds' $true $repeatInstall.Installed
    Assert-Equal 'ACL still compliant after repeat install' $true (Test-CampusDirectoryAclCompliant $root)

    # Polluted environment + cleared PSExecutionPolicyPreference (simulating Explorer double-click on stock Restricted Windows)
    $pollutedModulePath = 'C:\Program Files\WindowsApps\Microsoft.PowerShell_7.5.0.0_x64__8wekyb3d8bbwe\Modules;C:\Program Files\PowerShell\7\Modules;' + $env:PSModulePath
    $pollutedReport = Join-Path $testRoot 'tray-polluted.json'
    $trayPsi = New-Object Diagnostics.ProcessStartInfo
    $trayPsi.FileName = Join-Path $root 'Tray\CampusTray.exe'
    $trayPsi.Arguments = '-UISelfTest -ReportPath "' + $pollutedReport + '"'
    $trayPsi.UseShellExecute = $false
    $trayPsi.EnvironmentVariables['PSModulePath'] = $pollutedModulePath
    if ($trayPsi.EnvironmentVariables.ContainsKey('PSExecutionPolicyPreference')) {
        $trayPsi.EnvironmentVariables.Remove('PSExecutionPolicyPreference')
    }
    $trayPollutedProc = [Diagnostics.Process]::Start($trayPsi)
    $null = $trayPollutedProc.WaitForExit(60000)
    if ($trayPollutedProc.ExitCode -ne 0 -and [IO.File]::Exists($pollutedReport)) {
        Write-Output ('POLLUTED_UI_ERROR=' + [IO.File]::ReadAllText($pollutedReport))
    }
    Assert-Equal 'polluted-env Tray UISelfTest exit 0' 0 $trayPollutedProc.ExitCode
    $pollutedUi = Get-Content -LiteralPath $pollutedReport -Raw | ConvertFrom-Json
    Assert-Equal 'polluted-env Tray valid save succeeds' $true $pollutedUi.validSave
    Assert-Equal 'polluted-env Tray cleans PSModulePath' $true $pollutedUi.psModulePathClean

    # Polluted environment -> Set-CampusCredential works in PS 5.1 (uses .NET SecureString before script runs, matching Tray)
    $pollutedCred = Join-Path $testRoot 'polluted-cred.xml'
    $credPsi = New-Object Diagnostics.ProcessStartInfo
    $credPsi.FileName = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $credPsi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$s = [Security.SecureString]::new(); ''PollutedPass!1''.ToCharArray() | ForEach-Object { $s.AppendChar($_) }; & ''' + (Join-Path $root 'Set-CampusCredential.ps1') + ''' -UserName ''polluted_u'' -Password $s -CredentialPath ''' + $pollutedCred + '''"'
    $credPsi.UseShellExecute = $false; $credPsi.CreateNoWindow = $true
    $credPsi.EnvironmentVariables['PSModulePath'] = $pollutedModulePath
    $credProc = [Diagnostics.Process]::Start($credPsi)
    $null = $credProc.WaitForExit(15000)
    Assert-Equal 'polluted-env Set-CampusCredential exit 0' 0 $credProc.ExitCode
    Assert-Equal 'polluted-env Set-CampusCredential decrypts' 'PollutedPass!1' ((Import-Clixml -LiteralPath $pollutedCred).GetNetworkCredential().Password)

    # Polluted environment -> real Worker.ps1 spawns, writes state + heartbeat, handles Stop cleanly
    $pollutedWorkerRoot = Join-Path $testRoot 'polluted-worker'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $pollutedWorkerRoot
    $wPsi = New-Object Diagnostics.ProcessStartInfo
    $wPsi.FileName = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $wPsi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $pollutedWorkerRoot 'Worker.ps1') + '"'
    $wPsi.UseShellExecute = $false; $wPsi.CreateNoWindow = $true; $wPsi.WorkingDirectory = $pollutedWorkerRoot
    $wPsi.EnvironmentVariables['PSModulePath'] = $pollutedModulePath
    $wProc = [Diagnostics.Process]::Start($wPsi)
    try {
        $wStatePath = Join-Path $pollutedWorkerRoot 'worker-state.json'
        $wHbPath = $wStatePath + '.heartbeat.json'
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while ([DateTime]::UtcNow -lt $deadline -and (-not [IO.File]::Exists($wStatePath) -or -not [IO.File]::Exists($wHbPath))) {
            Start-Sleep -Milliseconds 200
        }
        Assert-Equal 'polluted-env Worker stayed alive' $false $wProc.HasExited
        Assert-Equal 'polluted-env Worker wrote state' $true ([IO.File]::Exists($wStatePath))
        Assert-Equal 'polluted-env Worker wrote heartbeat' $true ([IO.File]::Exists($wHbPath))
        if ([IO.File]::Exists($wStatePath)) {
            Import-Module (Join-Path $repoRoot 'src\CampusCommands.psm1') -Force
            Import-Module (Join-Path $repoRoot 'src\CampusStorage.psm1') -Force
            $ws = Read-CampusJson $wStatePath
            $null = Send-CampusWorkerCommand -CommandPath (Join-Path $pollutedWorkerRoot 'command.json') -StatePath $wStatePath -Action Stop -TargetInstanceId $ws.instanceId
            $null = $wProc.WaitForExit(10000)
            Assert-Equal 'polluted-env Worker stopped cleanly on Stop command' $true $wProc.HasExited
        }
    } finally {
        if (-not $wProc.HasExited) { try { $wProc.Kill() } catch { } }
    }

    $missingSource = Join-Path $testRoot 'missing-source'
    $configBeforeRollback = [IO.File]::ReadAllText((Join-Path $root 'config.json'))
    New-Item -ItemType Directory -Path $missingSource | Out-Null
    $rollbackFailed = $false
    try { $null = Install-CampusAutoLogin -SourceRoot $missingSource -RootPath $root } catch { $rollbackFailed = $true }
    Assert-Equal 'missing source triggers rollback' $true $rollbackFailed
    Assert-Equal 'rollback preserves config' $configBeforeRollback ([IO.File]::ReadAllText((Join-Path $root 'config.json')))
    Assert-Equal 'rollback preserves unrelated' 'keep-me' ([IO.File]::ReadAllText((Join-Path $root 'unrelated.txt')))
    Assert-Equal 'rollback preserves credential file' $true ([IO.File]::Exists((Join-Path $root 'credential.xml')))

    $configBeforeFailure = [IO.File]::ReadAllText((Join-Path $root 'config.json'))
    [IO.File]::WriteAllText((Join-Path $root 'config.json'), '{bad', [Text.UTF8Encoding]::new($false))
    $loginFailure = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'Login.ps1'))
    $null = Wait-Process -Id $loginFailure.Id -ErrorAction SilentlyContinue
    Assert-Equal 'Login invalid config nonzero exit' 4 $loginFailure.ExitCode
    $startupLog = [IO.File]::ReadAllText((Join-Path $root 'campus-startup.log'))
    Assert-Equal 'Login writes Startup log' $true ($startupLog.Contains('Startup') -and $startupLog.Contains('LoginCompleted'))
    [IO.File]::WriteAllText((Join-Path $root 'config.json'), $configBeforeFailure, [Text.UTF8Encoding]::new($false))

    $concurrentPath = Join-Path $testRoot 'concurrent.json'
    $concurrencyScript = Join-Path $testRoot 'Concurrent-Storage.ps1'
    [IO.File]::WriteAllText($concurrencyScript, @'
param($ModulePath, $Path, $ResultPath)
Import-Module $ModulePath -Force
$errors = 0
for ($i = 0; $i -lt 15; $i++) {
    Write-CampusAtomicJson $Path ([pscustomobject]@{ schemaVersion = 1; writer = $i; payload = ('x' * 1000) })
}
for ($i = 0; $i -lt 25; $i++) {
    try { $null = Read-CampusJson $Path } catch { $errors++ }
}
[IO.File]::WriteAllText($ResultPath, [string]$errors)
'@, [Text.UTF8Encoding]::new($false))
    $workers = @()
    for ($i = 0; $i -lt 10; $i++) {
        $resultPath = Join-Path $testRoot ('concurrent-' + $i + '.txt')
        $workers += Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $concurrencyScript,
            '-ModulePath', (Join-Path $repoRoot 'src\CampusStorage.psm1'), '-Path', $concurrentPath, '-ResultPath', $resultPath)
    }
    foreach ($worker in $workers) { $null = $worker.WaitForExit(30000) }
    for ($wi = 0; $wi -lt 10; $wi++) { Assert-Equal ("concurrent worker $wi exit 0") 0 $workers[$wi].ExitCode }
    $readErrors = 0
    for ($i = 0; $i -lt 10; $i++) { $readErrors += [int]([IO.File]::ReadAllText((Join-Path $testRoot ('concurrent-' + $i + '.txt')))) }
    Assert-Equal '150 writes and 250 reads without share errors' 0 $readErrors
    $concurrent = Get-Content -LiteralPath $concurrentPath -Raw | ConvertFrom-Json
    Assert-Equal 'concurrent final JSON not torn' 1000 $concurrent.payload.Length

    $logPath = Join-Path $testRoot 'campus.log'
    Write-CampusLog -Path $logPath -Component Auth -Event 'AttemptRecorded' -Fields @{
        status = 'Pending'; submissions = 1; reason = 'http://secret.example/path?password=secret'; password = 'must-not-appear'; user_account = 'must-not-appear'; url = 'http://secret'
    }
    Write-CampusLog -Path $logPath -Component Worker -Event 'StateChecked' -Fields @{ status = 'Online' }
    $log = [IO.File]::ReadAllText((Join-Path $testRoot 'campus-auth.log')) + [IO.File]::ReadAllText((Join-Path $testRoot 'campus-worker.log'))
    Assert-Equal 'log excludes password field' $false ($log.Contains('must-not-appear'))
    Assert-Equal 'log excludes URL' $false ($log.Contains('http://secret'))
    Assert-Equal 'log contains safe event' $true ($log.Contains('AttemptRecorded'))
    Assert-Equal 'log redacts URL reason' $true ($log.Contains('Redacted'))

    $rotatePath = Join-Path $testRoot 'campus-worker.log'
    Write-CampusLog -Path $rotatePath -Component Worker -Event 'First'
    $oldDate = [DateTime]::UtcNow.AddDays(-2)
    [IO.File]::SetLastWriteTimeUtc($rotatePath, $oldDate)
    Write-CampusLog -Path $rotatePath -Component Worker -Event 'Second'
    Assert-Equal 'daily log archive created' $true ([IO.File]::Exists(($rotatePath + '.' + $oldDate.ToString('yyyyMMdd'))))
    [IO.File]::WriteAllBytes($rotatePath, [byte[]]::new(1100000))
    Write-CampusLog -Path $rotatePath -Component Worker -Event 'Rotated' -MaxFileSizeMb 1
    Assert-Equal 'size log archive created' $true ([IO.File]::Exists(($rotatePath + '.1')))

    $statePath = Join-Path $testRoot 'worker-state.json'
    [IO.File]::WriteAllText($statePath, '{"schemaVersion":1,"networkStage":"Online","lastLoginReply":{"protectedText":"must-not-appear"}}')
    $authPath = Join-Path $testRoot 'auth-record.json'
    [IO.File]::WriteAllText($authPath, '{"schemaVersion":1,"outcome":"Accepted"}')
    $diagnosticPath = Join-Path $testRoot 'diagnostic.json'
    Export-CampusDiagnostics -OutputPath $diagnosticPath -StatePath $statePath -AuthRecordPath $authPath -LogPath $testRoot
    $diagnostic = Get-Content -LiteralPath $diagnosticPath -Raw | ConvertFrom-Json
    Assert-Equal 'diagnostic includes worker state' 'Online' $diagnostic.workerState.networkStage
    Assert-Equal 'diagnostic excludes protected portal reply' $false ([bool]$diagnostic.workerState.PSObject.Properties['lastLoginReply'])
    Assert-Equal 'diagnostic excludes secrets' $false (([IO.File]::ReadAllText($diagnosticPath)).Contains('must-not-appear'))

    $credentialPath = Join-Path $testRoot 'credential.xml'
    & (Join-Path $repoRoot 'src\Set-CampusCredential.ps1') -UserName ' synthetic-user ' -Password $secure -CredentialPath $credentialPath | Out-Null
    $saved = Import-Clixml -LiteralPath $credentialPath
    Assert-Equal 'credential helper trims username' 'synthetic-user' $saved.UserName
    Assert-Equal 'credential helper preserves password' 'synthetic-install-password' $saved.GetNetworkCredential().Password

    # Regression: real WPF Tray Detect command path -> Chinese network result, commandId/instanceId binding, read-only, timeout & unavailable
    $detectRoot = Join-Path $testRoot 'detect-e2e'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $detectRoot
    $detCfg = Get-Content -LiteralPath (Join-Path $detectRoot 'config.json') -Raw | ConvertFrom-Json
    $detCfg.worker.enabled = $false
    $detCfg.worker.checkIntervalSeconds = 120
    [IO.File]::WriteAllText((Join-Path $detectRoot 'config.json'), ($detCfg | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $modeFile = Join-Path $detectRoot 'mock-mode.txt'
    [IO.File]::WriteAllText($modeFile, 'AlreadyOnline', [Text.UTF8Encoding]::new($false))
    $loginCountFile = Join-Path $detectRoot 'login-count.txt'
    [IO.File]::WriteAllText($loginCountFile, '0', [Text.UTF8Encoding]::new($false))
    $mockCsPath = Join-Path $testRoot 'DetMock.cs'
    [IO.File]::WriteAllText($mockCsPath, @'
using System;
using System.IO;
using System.Net;
using System.Text;
using AHU.CampusNetwork;
public class DetMockRoute : ICampusRouteProvider {
    public string ModePath;
    public CampusRouteSnapshot GetRoute() {
        string mode = File.ReadAllText(ModePath).Trim();
        if (mode == "NoUsableRoute") throw new InvalidOperationException("no route");
        return new CampusRouteSnapshot {
            InterfaceIndex = 9, InterfaceName = "WLAN", InterfaceDescription = "Mock WiFi",
            InterfaceType = 71, OperationalStatus = 1, SourceIPv4 = "10.10.3.4", IsPhysicalAdapter = true
        };
    }
}
public class DetMockHttp : ICampusHttpClient {
    public string ModePath;
    public string LoginCountPath;
    public byte[] GetBytes(Uri uri, TimeSpan timeout, IPAddress sourceAddress) {
        string mode = File.ReadAllText(ModePath).Trim();
        if (uri.AbsolutePath.Contains("eportal")) {
            int n = Int32.Parse(File.ReadAllText(LoginCountPath).Trim()) + 1;
            File.WriteAllText(LoginCountPath, n.ToString());
            return Encoding.ASCII.GetBytes("campusCheck({\"result\":\"1\"})");
        }
        if (uri.AbsolutePath.Contains("chkstatus")) {
            switch (mode) {
                case "InternetAvailable":
                case "CandidateForRecheck":
                    return Encoding.ASCII.GetBytes("campusCheck({\"result\":0,\"v46ip\":\"10.10.3.4\",\"ss4\":\"aabbccddeeff\"})");
                case "AlreadyOnline":
                case "OnlineExternalFailure":
                    return Encoding.ASCII.GetBytes("campusCheck({\"result\":1,\"v46ip\":\"10.10.3.4\"})");
                case "NetworkMismatch":
                    return Encoding.ASCII.GetBytes("campusCheck({\"result\":0,\"v46ip\":\"172.20.8.8\"})");
                default:
                    return Encoding.ASCII.GetBytes("<html>unknown</html>");
            }
        }
        if (mode == "InternetAvailable" || mode == "AlreadyOnline")
            return Encoding.ASCII.GetBytes("Microsoft Connect Test");
        return Encoding.ASCII.GetBytes("captive-portal");
    }
}
'@, [Text.UTF8Encoding]::new($false))
    $workerHarness = Join-Path $testRoot 'Detect-MockWorker.ps1'
    [IO.File]::WriteAllText($workerHarness, @'
param($RootDir, $MockCsPath, $ModePath, $LoginCountPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $RootDir 'Runtime.ps1')
Import-Module (Join-Path $RootDir 'CampusWorker.psm1') -Force
$coreDll = Join-Path $RootDir 'bin\CampusNetwork.Core.dll'
Add-Type -ReferencedAssemblies @($coreDll, 'System.dll') -Path $MockCsPath
$route = New-Object DetMockRoute; $route.ModePath = $ModePath
$http = New-Object DetMockHttp; $http.ModePath = $ModePath; $http.LoginCountPath = $LoginCountPath
Start-CampusWorker -ConfigPath (Join-Path $RootDir 'config.json') `
    -CredentialPath (Join-Path $RootDir 'credential.xml') -RecordPath (Join-Path $RootDir 'auth-record.json') `
    -StatePath (Join-Path $RootDir 'worker-state.json') -CommandPath (Join-Path $RootDir 'command.json') `
    -LogPath (Join-Path $RootDir 'campus.log') -RouteProvider $route -HttpClient $http `
    -MutexName ('Local\DetTestWorker-' + [Guid]::NewGuid().ToString('N')) -HeartbeatIntervalMs 1500 | Out-Null
'@, [Text.UTF8Encoding]::new($false))

    $detTrayExe = Join-Path $detectRoot 'Tray\CampusTray.exe'
    $expectedTitle = [regex]::Unescape('\u68c0\u6d4b\u6821\u56ed\u7f51')

    # Case 0: WorkerUnavailable before worker starts
    $unavailReport = Join-Path $testRoot 'det-unavail.json'
    $pUnavail = Start-Process -FilePath $detTrayExe -ArgumentList @('-DetectCommandTest', '-ReportPath', $unavailReport) -Wait -PassThru
    Assert-Equal 'detect WorkerUnavailable exit 0' 0 $pUnavail.ExitCode
    $rUnavail = Get-Content -LiteralPath $unavailReport -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal 'detect WorkerUnavailable title' $expectedTitle $rUnavail.title
    Assert-Equal 'detect WorkerUnavailable outcome' 'WorkerUnavailable' $rUnavail.outcome
    Assert-Equal 'detect WorkerUnavailable message' $true ($rUnavail.message.Contains([regex]::Unescape('\u672a\u8fd0\u884c\u6216\u4e0d\u53ef\u7528')))
    Assert-Equal 'detect WorkerUnavailable no Worker jargon' $false ($rUnavail.message.Contains('Worker'))

    # Start live mock worker process for all 7 network states
    $ps51Exe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $detWorker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $workerHarness,
        '-RootDir', $detectRoot, '-MockCsPath', $mockCsPath, '-ModePath', $modeFile, '-LoginCountPath', $loginCountFile)
    try {
        $detStatePath = Join-Path $detectRoot 'worker-state.json'
        $detWait = [DateTime]::UtcNow.AddSeconds(15)
        while ([DateTime]::UtcNow -lt $detWait -and -not [IO.File]::Exists($detStatePath)) { Start-Sleep -Milliseconds 150 }
        Assert-Equal 'detect mock worker wrote state' $true ([IO.File]::Exists($detStatePath))

        $stateMatrix = @(
            @{ Mode = 'InternetAvailable'; ExpectedKind = 'InternetAvailable'; Phrase = '\u5f53\u524d\u7f51\u7edc\u53ef\u4e0a\u7f51\uff0c\u6682\u65e0\u9700\u6821\u56ed\u7f51\u767b\u5f55' },
            @{ Mode = 'AlreadyOnline'; ExpectedKind = 'AlreadyOnline'; Phrase = '\u6821\u56ed\u7f51\u5df2\u767b\u5f55' },
            @{ Mode = 'OnlineExternalFailure'; ExpectedKind = 'OnlineExternalFailure'; Phrase = '\u6821\u56ed\u7f51\u5df2\u767b\u5f55\uff0c\u4f46\u5f53\u524d\u65e0\u6cd5\u8bbf\u95ee\u516c\u5171\u4e92\u8054\u7f51' },
            @{ Mode = 'CandidateForRecheck'; ExpectedKind = 'CandidateForRecheck'; Phrase = '\u6821\u56ed\u7f51\u672a\u767b\u5f55' },
            @{ Mode = 'NoUsableRoute'; ExpectedKind = 'NoUsableRoute'; Phrase = '\u5c1a\u672a\u8fde\u63a5\u5230\u6821\u56ed\u7f51\u7edc' },
            @{ Mode = 'NetworkMismatch'; ExpectedKind = 'NetworkMismatch'; Phrase = '\u4e0d\u662f\u6821\u56ed\u7f51\u76f4\u8fde' },
            @{ Mode = 'Unknown'; ExpectedKind = 'Unknown'; Phrase = '\u6682\u65f6\u65e0\u6cd5\u5224\u65ad' }
        )
        $lastDetCmdId = ''
        $lastDetInstId = ''
        foreach ($item in $stateMatrix) {
            [IO.File]::WriteAllText($modeFile, $item.Mode, [Text.UTF8Encoding]::new($false))
            $rep = Join-Path $testRoot ('det-' + $item.Mode + '.json')
            $procDet = Start-Process -FilePath $detTrayExe -ArgumentList @('-DetectCommandTest', '-ReportPath', $rep) -Wait -PassThru
            Assert-Equal ('detect ' + $item.Mode + ' exit 0') 0 $procDet.ExitCode
            $res = Get-Content -LiteralPath $rep -Raw -Encoding UTF8 | ConvertFrom-Json
            Assert-Equal ('detect ' + $item.Mode + ' title') $expectedTitle $res.title
            Assert-Equal ('detect ' + $item.Mode + ' snapshot matched') $true $res.snapshotMatched
            Assert-Equal ('detect ' + $item.Mode + ' kind') $item.ExpectedKind $res.detectionKind
            Assert-Equal ('detect ' + $item.Mode + ' chinese text') $true ($res.message.Contains([regex]::Unescape($item.Phrase)))
            Assert-Equal ('detect ' + $item.Mode + ' no raw english ack') $false ($res.message.Contains('Detected'))
            if ($item.Mode -eq 'InternetAvailable') {
                Assert-Equal 'detect InternetAvailable never claims campus logged in' $false ($res.message.Contains([regex]::Unescape('\u6821\u56ed\u7f51\u5df2\u767b\u5f55')))
            }
            $lastDetCmdId = $res.commandId
            $lastDetInstId = $res.targetInstanceId
        }
        Assert-Equal 'detect all modes stay strictly read-only (0 logins)' '0' ([IO.File]::ReadAllText($loginCountFile).Trim())

        # Verify Pause command does not overwrite lastDetectResult bound to previous Detect commandId/instanceId
        Import-Module (Join-Path $repoRoot 'src\CampusCommands.psm1') -Force
        Import-Module (Join-Path $repoRoot 'src\CampusStorage.psm1') -Force
        $pauseCmd = Send-CampusWorkerCommand -CommandPath (Join-Path $detectRoot 'command.json') -StatePath $detStatePath -Action Pause -TargetInstanceId $lastDetInstId
        $pWait = [DateTime]::UtcNow.AddSeconds(8)
        while ([DateTime]::UtcNow -lt $pWait) {
            $stNow = Read-CampusJson $detStatePath
            if ($stNow.lastCommandId -eq $pauseCmd.commandId -and $stNow.lastCommandOutcome -eq 'Paused') { break }
            Start-Sleep -Milliseconds 150
        }
        $stAfterPause = Read-CampusJson $detStatePath
        Assert-Equal 'detect snapshot commandId preserved after Pause' $lastDetCmdId $stAfterPause.lastDetectResult.commandId
        Assert-Equal 'detect snapshot instanceId preserved after Pause' $lastDetInstId $stAfterPause.lastDetectResult.instanceId
        Assert-Equal 'detect snapshot kind preserved after Pause' 'Unknown' $stAfterPause.lastDetectResult.detectionKind

        $null = Send-CampusWorkerCommand -CommandPath (Join-Path $detectRoot 'command.json') -StatePath $detStatePath -Action Stop -TargetInstanceId $lastDetInstId
        $null = $detWorker.WaitForExit(8000)
    } finally {
        if (-not $detWorker.HasExited) { try { $detWorker.Kill() } catch { } }
    }

    # Timeout scenario: alive process matches state pid+startedUtc, never processes command.json
    $timeoutRoot = Join-Path $testRoot 'detect-timeout'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $timeoutRoot
    $sleeper = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 20')
    try {
        $sStart = (Get-Process -Id $sleeper.Id).StartTime.ToUniversalTime().ToString('o')
        $toState = [ordered]@{
            schemaVersion = 1; instanceId = 'timeout-inst-1'; pid = $sleeper.Id; startedUtc = $sStart
            running = $true; heartbeatUtc = [DateTime]::UtcNow.ToString('o')
            lastCommandId = ''; lastCommandAction = ''; lastCommandOutcome = ''
            networkStage = 'Online'; lastDetectionKind = 'AlreadyOnline'; lastAuthOutcome = ''; lastReason = ''
        }
        [IO.File]::WriteAllText((Join-Path $timeoutRoot 'worker-state.json'), ($toState | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
        $toReport = Join-Path $testRoot 'det-timeout.json'
        $pTo = Start-Process -FilePath (Join-Path $timeoutRoot 'Tray\CampusTray.exe') -ArgumentList @('-DetectCommandTest', '-TimeoutMs', '1000', '-ReportPath', $toReport) -Wait -PassThru
        Assert-Equal 'detect timeout exit 0' 0 $pTo.ExitCode
        $rTo = Get-Content -LiteralPath $toReport -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'detect timeout title' $expectedTitle $rTo.title
        Assert-Equal 'detect timeout outcome' 'Timeout' $rTo.outcome
        Assert-Equal 'detect timeout snapshotMatched false' $false $rTo.snapshotMatched
        Assert-Equal 'detect timeout chinese text' $true ($rTo.message.Contains([regex]::Unescape('\u68c0\u6d4b\u8d85\u65f6')) -and $rTo.message.Contains([regex]::Unescape('\u65e0\u6cd5\u5224\u65ad')))
    } finally {
        if (-not $sleeper.HasExited) { try { $sleeper.Kill() } catch { } }
    }

    # --- Real compiled CampusTray.exe -WlanRetryCommandTest end-to-end suite ---
    $wlanRoot = Join-Path $testRoot 'wlan-retry-e2e'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $wlanRoot
    $wlanModeFile = Join-Path $testRoot 'wlan-retry-mode.txt'
    $wlanConnectCountFile = Join-Path $testRoot 'wlan-connect-count.txt'
    $wlanLoginCountFile = Join-Path $testRoot 'wlan-login-count.txt'
    $wlanEligibleFile = Join-Path $testRoot 'wlan-eligible.txt'
    [IO.File]::WriteAllText($wlanModeFile, 'SoftwareOff', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($wlanConnectCountFile, '0', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($wlanLoginCountFile, '0', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($wlanEligibleFile, 'true', [Text.UTF8Encoding]::new($false))

    function Write-WlanDeliveryConfig {
        param([string]$Dir, [bool]$ReconnectWifi, [string]$Profile)
        $cfg = '{"schemaVersion":1,"worker":{"enabled":true,"checkIntervalSeconds":300,"retryBaseSeconds":60,"retryMaxSeconds":900,"requestTimeoutSeconds":5,"networkReadyTimeoutSeconds":30,"checkAfterResume":true,"reconnectWifi":' + $(if ($ReconnectWifi) { 'true' } else { 'false' }) + ',"targetWifiProfile":"' + $Profile + '"},"app":{"startWithWindows":false,"loginScriptEnabled":true,"startWorkerOnLaunch":false,"closeToTray":true,"showNotifications":false},"logging":{"retentionDays":14,"maxFileSizeMb":5}}'
        [IO.File]::WriteAllText((Join-Path $Dir 'config.json'), $cfg, [Text.UTF8Encoding]::new($false))
    }
    Write-WlanDeliveryConfig $wlanRoot $true 'ahu.portal'

    $wlanMockCsPath = Join-Path $testRoot 'WlanMock.cs'
    [IO.File]::WriteAllText($wlanMockCsPath, @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;
using AHU.CampusNetwork;
public class WlanE2ERoute : ICampusRouteProvider {
    public CampusRouteSnapshot GetRoute() { throw new InvalidOperationException("no route"); }
}
public class WlanE2EHttp : ICampusHttpClient {
    public string LoginCountPath;
    public byte[] GetBytes(Uri uri, TimeSpan timeout, IPAddress sourceAddress) {
        if (uri.AbsolutePath.Contains("eportal")) {
            int n = Int32.Parse(File.ReadAllText(LoginCountPath).Trim()) + 1;
            File.WriteAllText(LoginCountPath, n.ToString());
        }
        return Encoding.ASCII.GetBytes("captive");
    }
}
public class WlanE2EReconnector : ICampusWlanReconnector, ICampusWlanDiagnosticsProvider {
    public string ModePath;
    public string ConnectCountPath;
    public CampusWlanProbeResult ProbeRadioState() {
        string mode = File.ReadAllText(ModePath).Trim();
        switch (mode) {
            case "SoftwareOff":
                return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.SoftwareOff, AnyInterfaceReady = false, DetailCode = "SoftwareRadioOff", InterfaceCount = 1 };
            case "HardwareOff":
                return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.HardwareOff, AnyInterfaceReady = false, DetailCode = "HardwareRadioOff", InterfaceCount = 1 };
            case "NoInterface":
                return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.NoInterface, AnyInterfaceReady = false, DetailCode = "NoWirelessInterface", InterfaceCount = 0 };
            default:
                return new CampusWlanProbeResult { RadioState = CampusWlanRadioState.On, AnyInterfaceReady = true, DetailCode = "RadioOn", InterfaceCount = 1 };
        }
    }
    public CampusWlanAttemptResult TryConnectDetailed(string profileName) {
        int n = Int32.Parse(File.ReadAllText(ConnectCountPath).Trim()) + 1;
        File.WriteAllText(ConnectCountPath, n.ToString());
        string mode = File.ReadAllText(ModePath).Trim();
        if (mode == "ConnectFail")
            return new CampusWlanAttemptResult { Accepted = false, RadioState = CampusWlanRadioState.On, Win32Error = 5023, OutcomeCode = "InvalidState" };
        return new CampusWlanAttemptResult { Accepted = true, RadioState = CampusWlanRadioState.On, Win32Error = 0, OutcomeCode = "RequestAccepted" };
    }
    public bool Connect(string profileName) { return TryConnectDetailed(profileName).Accepted; }
    public IList<string> GetSavedProfiles() { return new List<string> { "ahu.portal" }; }
}
'@, [Text.UTF8Encoding]::new($false))

    $wlanWorkerHarness = Join-Path $testRoot 'Wlan-MockWorker.ps1'
    [IO.File]::WriteAllText($wlanWorkerHarness, @'
param($RootDir, $MockCsPath, $ModePath, $ConnectCountPath, $LoginCountPath, $EligiblePath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $RootDir 'Runtime.ps1')
Import-Module (Join-Path $RootDir 'CampusWorker.psm1') -Force
$coreDll = Join-Path $RootDir 'bin\CampusNetwork.Core.dll'
Add-Type -ReferencedAssemblies @($coreDll, 'System.dll') -Path $MockCsPath
$route = New-Object WlanE2ERoute
$http = New-Object WlanE2EHttp; $http.LoginCountPath = $LoginCountPath
$wlan = New-Object WlanE2EReconnector; $wlan.ModePath = $ModePath; $wlan.ConnectCountPath = $ConnectCountPath
Start-CampusWorker -ConfigPath (Join-Path $RootDir 'config.json') `
    -CredentialPath (Join-Path $RootDir 'credential.xml') -RecordPath (Join-Path $RootDir 'auth-record.json') `
    -StatePath (Join-Path $RootDir 'worker-state.json') -CommandPath (Join-Path $RootDir 'command.json') `
    -LogPath (Join-Path $RootDir 'campus.log') -RouteProvider $route -HttpClient $http `
    -WlanReconnector $wlan -WlanEligible { ([IO.File]::ReadAllText($EligiblePath).Trim() -eq 'true') } `
    -MutexName ('Local\WlanE2EWorker-' + [Guid]::NewGuid().ToString('N')) -HeartbeatIntervalMs 1500 | Out-Null
'@, [Text.UTF8Encoding]::new($false))

    $wlanTrayExe = Join-Path $wlanRoot 'Tray\CampusTray.exe'
    $wlanTitle = [regex]::Unescape('\u91cd\u8bd5\u6821\u56ed Wi-Fi')

    # Case 0: WorkerUnavailable
    $wUnavailRep = Join-Path $testRoot 'wlan-unavail.json'
    $pWUnavail = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $wUnavailRep) -Wait -PassThru
    Assert-Equal 'wlan retry WorkerUnavailable exit 0' 0 $pWUnavail.ExitCode
    $rWUnavail = Get-Content -LiteralPath $wUnavailRep -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal 'wlan retry WorkerUnavailable title' $wlanTitle $rWUnavail.title
    Assert-Equal 'wlan retry WorkerUnavailable outcome' 'WorkerUnavailable' $rWUnavail.outcome
    Assert-Equal 'wlan retry WorkerUnavailable message' $true ($rWUnavail.message.Contains([regex]::Unescape('\u672a\u8fd0\u884c\u6216\u4e0d\u53ef\u7528')))

    $wlanWorker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $wlanWorkerHarness,
        '-RootDir', $wlanRoot, '-MockCsPath', $wlanMockCsPath, '-ModePath', $wlanModeFile,
        '-ConnectCountPath', $wlanConnectCountFile, '-LoginCountPath', $wlanLoginCountFile, '-EligiblePath', $wlanEligibleFile)
    try {
        $wlanStatePath = Join-Path $wlanRoot 'worker-state.json'
        $wWait = [DateTime]::UtcNow.AddSeconds(15)
        while ([DateTime]::UtcNow -lt $wWait -and -not [IO.File]::Exists($wlanStatePath)) { Start-Sleep -Milliseconds 150 }
        Assert-Equal 'wlan mock worker wrote state' $true ([IO.File]::Exists($wlanStatePath))

        # 1. SoftwareRadioOff -> 0 WlanConnect calls
        $repSwOff = Join-Path $testRoot 'wlan-swoff.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repSwOff) -Wait -PassThru
        $rSwOff = Get-Content -LiteralPath $repSwOff -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry SoftwareRadioOff outcome' 'SoftwareRadioOff' $rSwOff.outcome
        Assert-Equal 'wlan retry SoftwareRadioOff snapshot' $true $rSwOff.snapshotMatched
        Assert-Equal 'wlan retry SoftwareRadioOff chinese' $true ($rSwOff.message.Contains([regex]::Unescape('Wi-Fi \u5f00\u5173\u5f53\u524d\u5df2\u5173\u95ed')))
        Assert-Equal 'wlan retry SoftwareRadioOff zero connect calls' '0' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 2. HardwareRadioOff -> 0 WlanConnect calls
        [IO.File]::WriteAllText($wlanModeFile, 'HardwareOff', [Text.UTF8Encoding]::new($false))
        $repHwOff = Join-Path $testRoot 'wlan-hwoff.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repHwOff) -Wait -PassThru
        $rHwOff = Get-Content -LiteralPath $repHwOff -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry HardwareRadioOff outcome' 'HardwareRadioOff' $rHwOff.outcome
        Assert-Equal 'wlan retry HardwareRadioOff chinese' $true ($rHwOff.message.Contains([regex]::Unescape('\u98de\u884c\u6a21\u5f0f')))
        Assert-Equal 'wlan retry HardwareRadioOff zero connect calls' '0' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 3. NoWirelessInterface -> 0 WlanConnect calls
        [IO.File]::WriteAllText($wlanModeFile, 'NoInterface', [Text.UTF8Encoding]::new($false))
        $repNoIf = Join-Path $testRoot 'wlan-noif.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repNoIf) -Wait -PassThru
        $rNoIf = Get-Content -LiteralPath $repNoIf -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry NoWirelessInterface outcome' 'NoWirelessInterface' $rNoIf.outcome
        Assert-Equal 'wlan retry NoWirelessInterface chinese' $true ($rNoIf.message.Contains([regex]::Unescape('\u672a\u68c0\u6d4b\u5230\u53ef\u7528\u7684\u65e0\u7ebf\u7f51\u5361')))
        Assert-Equal 'wlan retry NoWirelessInterface zero connect calls' '0' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 4. OtherNetworkActive -> 0 WlanConnect calls
        [IO.File]::WriteAllText($wlanModeFile, 'Accept', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($wlanEligibleFile, 'false', [Text.UTF8Encoding]::new($false))
        $repOther = Join-Path $testRoot 'wlan-other.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repOther) -Wait -PassThru
        $rOther = Get-Content -LiteralPath $repOther -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry OtherNetworkActive outcome' 'OtherNetworkActive' $rOther.outcome
        Assert-Equal 'wlan retry OtherNetworkActive chinese' $true ($rOther.message.Contains([regex]::Unescape('\u907f\u514d\u62a2\u5360')))
        Assert-Equal 'wlan retry OtherNetworkActive zero connect calls' '0' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 5. Disabled (reconnectWifi=false) -> 0 WlanConnect calls
        [IO.File]::WriteAllText($wlanEligibleFile, 'true', [Text.UTF8Encoding]::new($false))
        Write-WlanDeliveryConfig $wlanRoot $false 'ahu.portal'
        $repDis = Join-Path $testRoot 'wlan-disabled.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repDis) -Wait -PassThru
        $rDis = Get-Content -LiteralPath $repDis -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry Disabled outcome' 'Disabled' $rDis.outcome
        Assert-Equal 'wlan retry Disabled chinese' $true ($rDis.message.Contains([regex]::Unescape('\u81ea\u52a8\u91cd\u8fde\u6821\u56ed Wi-Fi \u5f53\u524d\u5df2\u5173\u95ed')))
        Assert-Equal 'wlan retry Disabled zero connect calls' '0' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 6. NoTargetProfile -> 0 WlanConnect calls
        Write-WlanDeliveryConfig $wlanRoot $true ''
        $repNoProf = Join-Path $testRoot 'wlan-noprof.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repNoProf) -Wait -PassThru
        $rNoProf = Get-Content -LiteralPath $repNoProf -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry NoTargetProfile outcome' 'NoTargetProfile' $rNoProf.outcome
        Assert-Equal 'wlan retry NoTargetProfile chinese' $true ($rNoProf.message.Contains([regex]::Unescape('\u5c1a\u672a\u9009\u62e9\u76ee\u6807\u6821\u56ed Wi-Fi \u914d\u7f6e')))
        Assert-Equal 'wlan retry NoTargetProfile zero connect calls' '0' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 7. ConnectFail (InvalidState / Win32 5023) -> shows failure count & next attempt time
        Write-WlanDeliveryConfig $wlanRoot $true 'ahu.portal'
        [IO.File]::WriteAllText($wlanModeFile, 'ConnectFail', [Text.UTF8Encoding]::new($false))
        $repFail = Join-Path $testRoot 'wlan-fail.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repFail) -Wait -PassThru
        $rFail = Get-Content -LiteralPath $repFail -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry ConnectFail outcome' 'InvalidState' $rFail.outcome
        Assert-Equal 'wlan retry ConnectFail snapshot' $true $rFail.snapshotMatched
        Assert-Equal 'wlan retry ConnectFail failures' 1 $rFail.wlanFailures
        Assert-Equal 'wlan retry ConnectFail win32' 5023 $rFail.win32Error
        Assert-Equal 'wlan retry ConnectFail shows failure and next time' $true ($rFail.message.Contains([regex]::Unescape('\u8fde\u7eed\u5931\u8d25')) -and $rFail.message.Contains([regex]::Unescape('\u9884\u8ba1\u4e0b\u6b21\u81ea\u52a8\u91cd\u8bd5')))

        # 8. Immediate back-to-back click -> RateLimited (no extra WlanConnect call)
        $repRate = Join-Path $testRoot 'wlan-rate.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repRate) -Wait -PassThru
        $rRate = Get-Content -LiteralPath $repRate -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry RateLimited outcome' 'RateLimited' $rRate.outcome
        Assert-Equal 'wlan retry RateLimited chinese' $true ($rRate.message.Contains([regex]::Unescape('\u64cd\u4f5c\u8fc7\u4e8e\u9891\u7e41')))
        Assert-Equal 'wlan retry RateLimited no extra connect' '1' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())

        # 9. Wait >5s rate-limit, then RequestAccepted skips 60s auto cooldown and submits 0 logins
        Start-Sleep -Milliseconds 5300
        [IO.File]::WriteAllText($wlanModeFile, 'Accept', [Text.UTF8Encoding]::new($false))
        $repOk = Join-Path $testRoot 'wlan-ok.json'
        $null = Start-Process -FilePath $wlanTrayExe -ArgumentList @('-WlanRetryCommandTest', '-ReportPath', $repOk) -Wait -PassThru
        $rOk = Get-Content -LiteralPath $repOk -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry RequestAccepted outcome' 'RequestAccepted' $rOk.outcome
        Assert-Equal 'wlan retry RequestAccepted snapshot' $true $rOk.snapshotMatched
        Assert-Equal 'wlan retry RequestAccepted chinese' $true ($rOk.message.Contains([regex]::Unescape('\u5df2\u5411\u7cfb\u7edf\u63d0\u4ea4 Wi-Fi \u8fde\u63a5\u8bf7\u6c42')) -and $rOk.message.Contains([regex]::Unescape('\u672a\u76f4\u63a5\u63d0\u4ea4\u6821\u56ed\u7f51\u767b\u5f55')))
        Assert-Equal 'wlan retry RequestAccepted connect count 2' '2' ([IO.File]::ReadAllText($wlanConnectCountFile).Trim())
        Assert-Equal 'wlan retry all cases zero logins' '0' ([IO.File]::ReadAllText($wlanLoginCountFile).Trim())

        # 10. Pause command preserves bound lastWlanRetryResult (commandId + instanceId)
        $wPauseCmd = Send-CampusWorkerCommand -CommandPath (Join-Path $wlanRoot 'command.json') -StatePath $wlanStatePath -Action Pause -TargetInstanceId $rOk.targetInstanceId
        $wpWait = [DateTime]::UtcNow.AddSeconds(8)
        while ([DateTime]::UtcNow -lt $wpWait) {
            $wStNow = Read-CampusJson $wlanStatePath
            if ($wStNow.lastCommandId -eq $wPauseCmd.commandId -and $wStNow.lastCommandOutcome -eq 'Paused') { break }
            Start-Sleep -Milliseconds 150
        }
        $wStAfterPause = Read-CampusJson $wlanStatePath
        Assert-Equal 'wlan snapshot commandId preserved after Pause' $rOk.commandId $wStAfterPause.lastWlanRetryResult.commandId
        Assert-Equal 'wlan snapshot instanceId preserved after Pause' $rOk.targetInstanceId $wStAfterPause.lastWlanRetryResult.instanceId
        Assert-Equal 'wlan snapshot outcome preserved after Pause' 'RequestAccepted' $wStAfterPause.lastWlanRetryResult.outcome

        $null = Send-CampusWorkerCommand -CommandPath (Join-Path $wlanRoot 'command.json') -StatePath $wlanStatePath -Action Stop -TargetInstanceId $rOk.targetInstanceId
        $null = $wlanWorker.WaitForExit(8000)
    } finally {
        if (-not $wlanWorker.HasExited) { try { $wlanWorker.Kill() } catch { } }
    }

    # 11. Timeout scenario for WlanRetryCommandTest
    $wTimeoutRoot = Join-Path $testRoot 'wlan-retry-timeout'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $wTimeoutRoot
    $wSleeper = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 20')
    try {
        $wsStart = (Get-Process -Id $wSleeper.Id).StartTime.ToUniversalTime().ToString('o')
        $wToState = [ordered]@{
            schemaVersion = 1; instanceId = 'wlan-timeout-inst-1'; pid = $wSleeper.Id; startedUtc = $wsStart
            running = $true; heartbeatUtc = [DateTime]::UtcNow.ToString('o')
            lastCommandId = ''; lastCommandAction = ''; lastCommandOutcome = ''
            networkStage = 'WaitingForNetwork'; lastDetectionKind = 'NoUsableRoute'; lastAuthOutcome = ''; lastReason = ''
        }
        [IO.File]::WriteAllText((Join-Path $wTimeoutRoot 'worker-state.json'), ($wToState | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
        $wToReport = Join-Path $testRoot 'wlan-timeout.json'
        $pWTo = Start-Process -FilePath (Join-Path $wTimeoutRoot 'Tray\CampusTray.exe') -ArgumentList @('-WlanRetryCommandTest', '-TimeoutMs', '1000', '-ReportPath', $wToReport) -Wait -PassThru
        Assert-Equal 'wlan retry timeout exit 0' 0 $pWTo.ExitCode
        $rWTo = Get-Content -LiteralPath $wToReport -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal 'wlan retry timeout title' $wlanTitle $rWTo.title
        Assert-Equal 'wlan retry timeout outcome' 'Timeout' $rWTo.outcome
        Assert-Equal 'wlan retry timeout snapshotMatched false' $false $rWTo.snapshotMatched
        Assert-Equal 'wlan retry timeout chinese text' $true ($rWTo.message.Contains([regex]::Unescape('\u91cd\u8bd5\u6821\u56ed Wi-Fi \u8d85\u65f6')))
    } finally {
        if (-not $wSleeper.HasExited) { try { $wSleeper.Kill() } catch { } }
    }

    foreach ($oldScript in @('Setup.ps1', 'Install.ps1', 'ConfigureStartup.ps1', 'Uninstall.ps1', 'Setup.cmd', 'Uninstall.cmd')) {
        [IO.File]::WriteAllText((Join-Path $root $oldScript), '# CampusAutoLogin legacy script helper')
    }
    Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
    $synWifiXml = [Text.Encoding]::UTF8.GetBytes('<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>ahu-portal</name></WLANProfile>')
    $synWifiCipher = [Security.Cryptography.ProtectedData]::Protect($synWifiXml, [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1'), [Security.Cryptography.DataProtectionScope]::CurrentUser)
    [IO.File]::WriteAllBytes((Join-Path $root 'wifi-target.bin'), $synWifiCipher)
    [IO.File]::WriteAllText((Join-Path $root 'release-check.json'), '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":123}', [Text.UTF8Encoding]::new($false))
    Uninstall-CampusAutoLogin -RootPath $root
    Assert-Equal 'uninstall removes release cache' $false ([IO.File]::Exists((Join-Path $root 'release-check.json')))
    Assert-Equal 'uninstall removes saved target' $false ([IO.File]::Exists((Join-Path $root 'wifi-target.bin')))
    Assert-Equal 'uninstall removes old Setup script' $false ([IO.File]::Exists((Join-Path $root 'Setup.ps1')))
    Assert-Equal 'uninstall removes old Install script' $false ([IO.File]::Exists((Join-Path $root 'Install.ps1')))
    Assert-Equal 'uninstall removes old ConfigureStartup script' $false ([IO.File]::Exists((Join-Path $root 'ConfigureStartup.ps1')))
    Assert-Equal 'uninstall removes old Uninstall script' $false ([IO.File]::Exists((Join-Path $root 'Uninstall.ps1')))
    Assert-Equal 'uninstall removes credential' $false ([IO.File]::Exists((Join-Path $root 'credential.xml')))
    Assert-Equal 'uninstall removes worker' $false ([IO.File]::Exists((Join-Path $root 'Worker.ps1')))
    Assert-Equal 'uninstall preserves unrelated file' 'keep-me' ([IO.File]::ReadAllText((Join-Path $root 'unrelated.txt')))
    Assert-Equal 'uninstall preserves unrelated backup' 'personal' ([IO.File]::ReadAllText((Join-Path $root 'backup-personal\keep.txt')))

    # --- Stage 1: App Shortcut Ownership, Upgrade, Rollback, Uninstall & Real Multi-Process WPF Window Lifecycle ---
    $expectedShortcutName = [regex]::Unescape('AHU \u6821\u56ed\u7f51\u52a9\u624b.lnk')
    Assert-Equal 'app shortcut filename exact' $expectedShortcutName (Get-CampusAppShortcutName)

    $cnInstallRoot = Join-Path $testRoot ([regex]::Unescape('\u4e2d\u6587 \u7a7a\u683c \u5b89\u88c5\u76ee\u5f55\\AHU \u6821\u56ed\u7f51'))
    $cnOtherRoot = Join-Path $testRoot ([regex]::Unescape('\u53e6\u4e00\u4e2a \u5b9e\u4f8b\\AHU \u6821\u56ed\u7f51'))
    $cnDeskDir = Join-Path $testRoot ([regex]::Unescape('\u684c\u9762 \u4e34\u65f6\u76ee\u5f55'))
    $cnStartDir = Join-Path $testRoot ([regex]::Unescape('\u5f00\u59cb\u83dc\u5355 \u4e34\u65f6\u76ee\u5f55'))
    $cnTrayExe = Join-Path $cnInstallRoot 'Tray\CampusTray.exe'
    $otherTrayExe = Join-Path $cnOtherRoot 'Tray\CampusTray.exe'

    # 1. Pure object ownership matrix (target, args, workingDir, iconLocation, windowStyle)
    Assert-Equal 'shortcut owned official -ShowWindow' $true (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-ShowWindow'; WorkingDirectory = $cnInstallRoot; IconLocation = ($cnTrayExe + ',0'); WindowStyle = 1
    }) $cnInstallRoot)
    Assert-Equal 'shortcut owned manual no-arg' $true (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = ''; WorkingDirectory = (Join-Path $cnInstallRoot 'Tray'); IconLocation = ',0'; WindowStyle = 1
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects unrelated target' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = (Join-Path $env:WINDIR 'System32\notepad.exe'); Arguments = ''
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects other instance root' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $otherTrayExe; Arguments = '-ShowWindow'; WorkingDirectory = $cnOtherRoot
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects external modified args' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-SelfTest'; WorkingDirectory = $cnInstallRoot
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects external extra args' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-ShowWindow -Custom'; WorkingDirectory = $cnInstallRoot
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects external working directory' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-ShowWindow'; WorkingDirectory = $env:WINDIR
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects external icon file' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-ShowWindow'; WorkingDirectory = $cnInstallRoot; IconLocation = (Join-Path $env:WINDIR 'System32\shell32.dll,0')
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects external icon index' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-ShowWindow'; WorkingDirectory = $cnInstallRoot; IconLocation = ($cnTrayExe + ',1')
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects external minimized WindowStyle' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = $cnTrayExe; Arguments = '-ShowWindow'; WorkingDirectory = $cnInstallRoot; WindowStyle = 7
    }) $cnInstallRoot)
    Assert-Equal 'shortcut rejects empty unknown target' $false (Test-CampusAppShortcutOwned ([pscustomobject]@{
        TargetPath = ''; Arguments = ''
    }) $cnInstallRoot)

    # 2. Isolated install with Chinese + space paths creates Desktop & Start Menu shortcuts cleanly
    $scInstalled = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $cnInstallRoot `
        -CreateDesktopShortcut -CreateStartMenuShortcut -DesktopDirectory $cnDeskDir -StartMenuDirectory $cnStartDir
    Assert-Equal 'Chinese+space shortcut install succeeds' $true $scInstalled.Installed
    Assert-Equal 'Desktop shortcut status Created' 'Created' $scInstalled.DesktopShortcutStatus
    Assert-Equal 'StartMenu shortcut status Created' 'Created' $scInstalled.StartMenuShortcutStatus
    $deskLnkPath = Join-Path $cnDeskDir $expectedShortcutName
    $startLnkPath = Join-Path $cnStartDir $expectedShortcutName
    Assert-Equal 'Desktop lnk exists' $true ([IO.File]::Exists($deskLnkPath))
    Assert-Equal 'StartMenu lnk exists' $true ([IO.File]::Exists($startLnkPath))

    $deskInfo = Test-CampusAppShortcutFileOwned -ShortcutPath $deskLnkPath -RootPath $cnInstallRoot
    $startInfo = Test-CampusAppShortcutFileOwned -ShortcutPath $startLnkPath -RootPath $cnInstallRoot
    Assert-Equal 'Desktop lnk file owned' $true $deskInfo.Owned
    Assert-Equal 'Desktop lnk target exact' ([IO.Path]::GetFullPath($cnTrayExe)) ([IO.Path]::GetFullPath($deskInfo.TargetPath))
    Assert-Equal 'Desktop lnk args -ShowWindow' '-ShowWindow' $deskInfo.Arguments
    Assert-Equal 'Desktop lnk working directory install root' ([IO.Path]::GetFullPath($cnInstallRoot).TrimEnd('\')) ([IO.Path]::GetFullPath($deskInfo.WorkingDirectory).TrimEnd('\'))
    Assert-Equal 'Desktop lnk icon CampusTray.exe,0' ($cnTrayExe + ',0') $deskInfo.IconLocation
    Assert-Equal 'StartMenu lnk file owned' $true $startInfo.Owned
    Assert-Equal 'StartMenu lnk args -ShowWindow' '-ShowWindow' $startInfo.Arguments

    # Verify installed CampusTray.exe is pure Win32 GUI subsystem (2 = WINDOWS_GUI, no console black box) and has embedded icon
    $peBytes = [IO.File]::ReadAllBytes($cnTrayExe)
    $peOffset = [BitConverter]::ToInt32($peBytes, 0x3C)
    $peSubsystem = [BitConverter]::ToUInt16($peBytes, $peOffset + 0x5C)
    Assert-Equal 'CampusTray.exe PE subsystem is WINDOWS_GUI (2) no console flash' 2 ([int]$peSubsystem)
    Add-Type -AssemblyName System.Drawing
    $extractedIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($cnTrayExe)
    Assert-Equal 'CampusTray.exe embedded icon extractable' $true ($null -ne $extractedIcon -and $extractedIcon.Width -gt 0)
    if ($null -ne $extractedIcon) { $extractedIcon.Dispose() }

    # 3. Repeat install is idempotent on shortcuts
    $scRepeat = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $cnInstallRoot `
        -CreateDesktopShortcut -CreateStartMenuShortcut -DesktopDirectory $cnDeskDir -StartMenuDirectory $cnStartDir
    Assert-Equal 'repeat install Desktop shortcut Updated' 'Updated' $scRepeat.DesktopShortcutStatus
    Assert-Equal 'repeat install StartMenu shortcut Updated' 'Updated' $scRepeat.StartMenuShortcutStatus

    # 4. Pre-existing manual no-arg AHU shortcut compatibility: rollback on partial failure restores exact bytes, then valid upgrade upgrades it
    $wshTest = New-Object -ComObject WScript.Shell
    try {
        $manualSc = $wshTest.CreateShortcut($deskLnkPath)
        $manualSc.TargetPath = $cnTrayExe
        $manualSc.Arguments = ''
        $manualSc.WorkingDirectory = (Join-Path $cnInstallRoot 'Tray')
        $manualSc.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($wshTest)
    }
    $manualPreCheck = Test-CampusAppShortcutFileOwned -ShortcutPath $deskLnkPath -RootPath $cnInstallRoot
    Assert-Equal 'manual no-arg lnk recognized as owned' $true $manualPreCheck.Owned
    Assert-Equal 'manual no-arg lnk flagged IsLegacyNoArgs' $true $manualPreCheck.IsLegacyNoArgs
    $manualBytesBefore = [IO.File]::ReadAllBytes($deskLnkPath)
    Remove-Item -LiteralPath $startLnkPath -Force

    # Partial source (has Tray\CampusTray.exe so shortcuts write, then fails on missing CampusNetwork.psm1 -> triggers shortcut rollback!)
    $partialSrc = Join-Path $testRoot 'partial-shortcut-src'
    New-Item -ItemType Directory -Path (Join-Path $partialSrc 'Tray') -Force | Out-Null
    Copy-Item -LiteralPath $cnTrayExe -Destination (Join-Path $partialSrc 'Tray\CampusTray.exe') -Force
    $partialThrew = $false
    try {
        $null = Install-CampusAutoLogin -SourceRoot $partialSrc -RootPath $cnInstallRoot `
            -CreateDesktopShortcut -CreateStartMenuShortcut -DesktopDirectory $cnDeskDir -StartMenuDirectory $cnStartDir
    } catch { $partialThrew = $true }
    Assert-Equal 'partial source failure threw after shortcut step' $true $partialThrew
    $manualBytesAfterRollback = [IO.File]::ReadAllBytes($deskLnkPath)
    Assert-Equal 'rollback restored manual no-arg Desktop lnk byte-for-byte' $true ([System.Linq.Enumerable]::SequenceEqual($manualBytesBefore, $manualBytesAfterRollback))
    Assert-Equal 'rollback removed newly created StartMenu lnk' $false ([IO.File]::Exists($startLnkPath))

    # Failed fresh install also rolls back newly created shortcuts and leaves no orphan shortcut
    $freshFailRoot = Join-Path $testRoot 'fresh-fail-root'
    $freshFailDesk = Join-Path $testRoot 'fresh-fail-desk'
    $freshThrew = $false
    try {
        $null = Install-CampusAutoLogin -SourceRoot $partialSrc -RootPath $freshFailRoot `
            -CreateDesktopShortcut -DesktopDirectory $freshFailDesk
    } catch { $freshThrew = $true }
    Assert-Equal 'fresh failed install threw' $true $freshThrew
    Assert-Equal 'fresh failed install rolled back created Desktop lnk' $false ([IO.File]::Exists((Join-Path $freshFailDesk $expectedShortcutName)))

    # Now perform valid upgrade on manual no-arg shortcut -> upgrades to -ShowWindow & root WorkingDirectory
    $manualUpgraded = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $cnInstallRoot `
        -CreateDesktopShortcut -CreateStartMenuShortcut -DesktopDirectory $cnDeskDir -StartMenuDirectory $cnStartDir
    Assert-Equal 'manual no-arg Desktop lnk upgraded status' 'Updated' $manualUpgraded.DesktopShortcutStatus
    Assert-Equal 'missing StartMenu lnk recreated status' 'Created' $manualUpgraded.StartMenuShortcutStatus
    $upgradedCheck = Test-CampusAppShortcutFileOwned -ShortcutPath $deskLnkPath -RootPath $cnInstallRoot
    Assert-Equal 'upgraded manual lnk now has -ShowWindow' '-ShowWindow' $upgradedCheck.Arguments
    Assert-Equal 'upgraded manual lnk now has root WorkingDirectory' ([IO.Path]::GetFullPath($cnInstallRoot).TrimEnd('\')) ([IO.Path]::GetFullPath($upgradedCheck.WorkingDirectory).TrimEnd('\'))
    Assert-Equal 'upgraded manual lnk IsLegacyNoArgs now false' $false $upgradedCheck.IsLegacyNoArgs

    # 5. Foreign / externally-modified / other-instance / corrupt / directory shortcuts NEVER overwritten or deleted
    $foreignCasesDir = Join-Path $testRoot 'foreign-cases'
    $dirUnrelated = Join-Path $foreignCasesDir 'unrelated'
    $dirModified = Join-Path $foreignCasesDir 'modified'
    $dirOtherInst = Join-Path $foreignCasesDir 'other-inst'
    $dirCorrupt = Join-Path $foreignCasesDir 'corrupt'
    $dirFolderCollision = Join-Path $foreignCasesDir 'folder-collision'
    foreach ($d in @($dirUnrelated, $dirModified, $dirOtherInst, $dirCorrupt, $dirFolderCollision)) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }
    $wshForeign = New-Object -ComObject WScript.Shell
    try {
        $s1 = $wshForeign.CreateShortcut((Join-Path $dirUnrelated $expectedShortcutName))
        $s1.TargetPath = Join-Path $env:WINDIR 'System32\notepad.exe'
        $s1.Save()

        $s2 = $wshForeign.CreateShortcut((Join-Path $dirModified $expectedShortcutName))
        $s2.TargetPath = $cnTrayExe
        $s2.Arguments = '-CustomUserFlag'
        $s2.WorkingDirectory = $cnInstallRoot
        $s2.Save()

        $s3 = $wshForeign.CreateShortcut((Join-Path $dirOtherInst $expectedShortcutName))
        $s3.TargetPath = $otherTrayExe
        $s3.Arguments = '-ShowWindow'
        $s3.WorkingDirectory = $cnOtherRoot
        $s3.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($wshForeign)
    }
    [IO.File]::WriteAllText((Join-Path $dirCorrupt $expectedShortcutName), 'corrupt-non-lnk-payload', [Text.UTF8Encoding]::new($false))
    New-Item -ItemType Directory -Path (Join-Path $dirFolderCollision $expectedShortcutName) -Force | Out-Null

    foreach ($caseItem in @(
        @{ Name = 'unrelated'; Dir = $dirUnrelated },
        @{ Name = 'externally-modified'; Dir = $dirModified },
        @{ Name = 'other-instance'; Dir = $dirOtherInst },
        @{ Name = 'corrupt-unknown'; Dir = $dirCorrupt }
    )) {
        $lnkFile = Join-Path $caseItem.Dir $expectedShortcutName
        $bytesBefore = [IO.File]::ReadAllBytes($lnkFile)
        $resSkip = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $cnInstallRoot `
            -CreateDesktopShortcut -DesktopDirectory $caseItem.Dir
        Assert-Equal ($caseItem.Name + ' shortcut skipped on install') 'SkippedUnowned' $resSkip.DesktopShortcutStatus
        Assert-Equal ($caseItem.Name + ' shortcut bytes untouched on install') $true ([System.Linq.Enumerable]::SequenceEqual($bytesBefore, [IO.File]::ReadAllBytes($lnkFile)))
        $remRes = Remove-CampusAppShortcutIfOwned -Directory $caseItem.Dir -RootPath $cnInstallRoot
        Assert-Equal ($caseItem.Name + ' shortcut preserved on remove helper') 'PreservedUnowned' $remRes
        Assert-Equal ($caseItem.Name + ' shortcut bytes untouched after remove helper') $true ([System.Linq.Enumerable]::SequenceEqual($bytesBefore, [IO.File]::ReadAllBytes($lnkFile)))
    }
    $folderColRes = Set-CampusAppShortcut -Directory $dirFolderCollision -RootPath $cnInstallRoot
    Assert-Equal 'directory collision skipped on Set-CampusAppShortcut' 'SkippedUnowned' $folderColRes.Status
    Assert-Equal 'directory collision preserved on Remove-CampusAppShortcutIfOwned' 'PreservedUnowned' (Remove-CampusAppShortcutIfOwned -Directory $dirFolderCollision -RootPath $cnInstallRoot)

    # 6. Staged Release Package scripts (Install-Release.ps1 & Uninstall-Release.ps1): interactive defaults, uncheck desktop, user cancel, quiet isolation, and idempotent uninstall
    $miniPkg = Join-Path $testRoot 'staged-pkg'
    New-Item -ItemType Directory -Path (Join-Path $miniPkg 'scripts') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $miniPkg 'payload\bin') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $miniPkg 'payload\Tray') -Force | Out-Null
    $fnInstallCmd = [regex]::Unescape('\u5b89\u88c5.cmd')
    $fnUninstallCmd = [regex]::Unescape('\u5378\u8f7d.cmd')
    $fnManualTxt = [regex]::Unescape('\u4f7f\u7528\u8bf4\u660e.txt')
    $fnLaunchTrayCmd = [regex]::Unescape('\u542f\u52a8\u6258\u76d8.cmd')
    Copy-Item -LiteralPath (Join-Path (Join-Path $repoRoot 'release') $fnInstallCmd) -Destination (Join-Path $miniPkg $fnInstallCmd) -Force
    Copy-Item -LiteralPath (Join-Path (Join-Path $repoRoot 'release') $fnUninstallCmd) -Destination (Join-Path $miniPkg $fnUninstallCmd) -Force
    Copy-Item -LiteralPath (Join-Path (Join-Path $repoRoot 'release') $fnManualTxt) -Destination (Join-Path $miniPkg $fnManualTxt) -Force
    Copy-Item -LiteralPath (Join-Path (Join-Path $repoRoot 'release') $fnLaunchTrayCmd) -Destination (Join-Path (Join-Path $miniPkg 'scripts') $fnLaunchTrayCmd) -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\scripts\Install-Release.ps1') -Destination (Join-Path $miniPkg 'scripts\Install-Release.ps1') -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\scripts\Uninstall-Release.ps1') -Destination (Join-Path $miniPkg 'scripts\Uninstall-Release.ps1') -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\bin\CampusSetup.exe') -Destination (Join-Path $miniPkg 'scripts\CampusSetup.exe') -Force
    Get-ChildItem -LiteralPath (Join-Path $repoRoot 'src') -Force | Where-Object {
        $_.Name -notin @('build', 'native', 'Setup', 'credential.xml', 'config.json', 'auth-record.json', 'command.json', 'install-manifest.json') -and
        $_.Name -notlike 'worker-state.json*' -and $_.Name -notlike '*.log*' -and $_.Name -notlike 'campus-backup-*'
    } | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $miniPkg 'payload') -Recurse -Force
    }
    Remove-Item -LiteralPath (Join-Path $miniPkg 'payload\bin\CampusSetup.exe') -Force -ErrorAction SilentlyContinue

    function Invoke-IsolatedReleaseScript {
        param([string]$ScriptFile, [string[]]$ScriptArgs, [string]$StdInLines, [string]$FakeLocalAppData)
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = $ps51Exe
        $quotedArgs = ($ScriptArgs | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $ScriptFile + '" ' + $quotedArgs
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        if ($FakeLocalAppData) { $psi.EnvironmentVariables['LOCALAPPDATA'] = $FakeLocalAppData }
        $p = [Diagnostics.Process]::Start($psi)
        if ($null -ne $StdInLines) {
            $p.StandardInput.Write($StdInLines)
        }
        $p.StandardInput.Close()
        $stdout = $p.StandardOutput.ReadToEnd()
        $stderr = $p.StandardError.ReadToEnd()
        $null = $p.WaitForExit(30000)
        return [pscustomobject]@{ ExitCode = $p.ExitCode; StdOut = $stdout; StdErr = $stderr }
    }

    $installScript = Join-Path $miniPkg 'scripts\Install-Release.ps1'
    $uninstallScript = Join-Path $miniPkg 'scripts\Uninstall-Release.ps1'

    # 6a. User cancellation (Q at mode prompt, and 2 + NO at legacy migration prompt)
    $fakeLadCancel = Join-Path $testRoot 'lad-cancel'
    $cancelDesk = Join-Path $testRoot 'cancel-desk'
    $cancelStart = Join-Path $testRoot 'cancel-start'
    New-Item -ItemType Directory -Path $fakeLadCancel -Force | Out-Null
    $resCancelQ = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $cancelDesk, '-StartMenuDirectory', $cancelStart) `
        -StdInLines ("Q`r`n") -FakeLocalAppData $fakeLadCancel
    Assert-Equal 'interactive cancel Q exit 0' 0 $resCancelQ.ExitCode
    Assert-Equal 'interactive cancel Q creates no install dir' $false ([IO.Directory]::Exists((Join-Path $fakeLadCancel 'AHUCampusHelper')))
    Assert-Equal 'interactive cancel Q creates no Desktop shortcut' $false ([IO.File]::Exists((Join-Path $cancelDesk $expectedShortcutName)))
    Assert-Equal 'interactive cancel Q creates no StartMenu shortcut' $false ([IO.File]::Exists((Join-Path $cancelStart $expectedShortcutName)))

    $resCancelLegacy = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $cancelDesk, '-StartMenuDirectory', $cancelStart) `
        -StdInLines ("2`r`nNO`r`n") -FakeLocalAppData $fakeLadCancel
    Assert-Equal 'interactive cancel legacy NO exit 0' 0 $resCancelLegacy.ExitCode
    Assert-Equal 'interactive cancel legacy creates no CampusAutoLogin dir' $false ([IO.Directory]::Exists((Join-Path $fakeLadCancel 'CampusAutoLogin')))

    # 6b. Interactive formal install with default desktop shortcut (Enter -> Y) & automatic Start Menu shortcut (Task=n, Run=n, Launch=n)
    $fakeLadDefault = Join-Path $testRoot 'lad-default'
    $iDeskDefault = Join-Path $testRoot 'idesk-default'
    $iStartDefault = Join-Path $testRoot 'istart-default'
    New-Item -ItemType Directory -Path $fakeLadDefault -Force | Out-Null
    $resInteractiveDef = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $iDeskDefault, '-StartMenuDirectory', $iStartDefault) `
        -StdInLines ("`r`n`r`nn`r`nn`r`nn`r`n") -FakeLocalAppData $fakeLadDefault
    Assert-Equal 'interactive default install exit 0' 0 $resInteractiveDef.ExitCode
    Assert-Equal 'interactive default creates Desktop shortcut' $true ([IO.File]::Exists((Join-Path $iDeskDefault $expectedShortcutName)))
    Assert-Equal 'interactive default creates StartMenu shortcut automatically' $true ([IO.File]::Exists((Join-Path $iStartDefault $expectedShortcutName)))

    # 6c. Interactive formal install when user unchecks Desktop shortcut ('n') -> no Desktop shortcut, Start Menu shortcut still created
    $fakeLadUncheck = Join-Path $testRoot 'lad-uncheck'
    $iDeskUncheck = Join-Path $testRoot 'idesk-uncheck'
    $iStartUncheck = Join-Path $testRoot 'istart-uncheck'
    New-Item -ItemType Directory -Path $fakeLadUncheck -Force | Out-Null
    $resInteractiveNoDesk = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $iDeskUncheck, '-StartMenuDirectory', $iStartUncheck) `
        -StdInLines ("`r`nn`r`nn`r`nn`r`nn`r`n") -FakeLocalAppData $fakeLadUncheck
    Assert-Equal 'interactive unchecked desktop exit 0' 0 $resInteractiveNoDesk.ExitCode
    Assert-Equal 'interactive unchecked desktop skips Desktop shortcut' $false ([IO.File]::Exists((Join-Path $iDeskUncheck $expectedShortcutName)))
    Assert-Equal 'interactive unchecked desktop still creates StartMenu shortcut' $true ([IO.File]::Exists((Join-Path $iStartUncheck $expectedShortcutName)))

    # 6d. Quiet isolated install does NOT create shortcuts unless explicitly requested
    $quietIsoRoot = Join-Path $testRoot 'quiet-isolated'
    $quietDesk = Join-Path $testRoot 'quiet-desk'
    $quietStart = Join-Path $testRoot 'quiet-start'
    $resQuietIso = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-InstallRoot', $quietIsoRoot, '-DesktopDirectory', $quietDesk, '-StartMenuDirectory', $quietStart, '-Quiet', '-NoLaunch') `
        -StdInLines '' -FakeLocalAppData $fakeLadDefault
    Assert-Equal 'quiet isolated install exit 0' 0 $resQuietIso.ExitCode
    Assert-Equal 'quiet isolated install skips Desktop shortcut by default' $false ([IO.File]::Exists((Join-Path $quietDesk $expectedShortcutName)))
    Assert-Equal 'quiet isolated install skips StartMenu shortcut by default' $false ([IO.File]::Exists((Join-Path $quietStart $expectedShortcutName)))

    # 6e. Interactive uninstall cancel ('n') keeps shortcuts & files, then quiet uninstall removes owned shortcuts idempotently while keeping foreign shortcut
    $defInstalledRoot = Join-Path $fakeLadDefault 'AHUCampusHelper'
    $resUninstCancel = Invoke-IsolatedReleaseScript -ScriptFile $uninstallScript `
        -ScriptArgs @('-InstallRoot', $defInstalledRoot, '-DesktopDirectory', $iDeskDefault, '-StartMenuDirectory', $iStartDefault) `
        -StdInLines ("n`r`n") -FakeLocalAppData $fakeLadDefault
    Assert-Equal 'interactive uninstall cancel exit 0' 0 $resUninstCancel.ExitCode
    Assert-Equal 'interactive uninstall cancel preserves Desktop shortcut' $true ([IO.File]::Exists((Join-Path $iDeskDefault $expectedShortcutName)))
    Assert-Equal 'interactive uninstall cancel preserves StartMenu shortcut' $true ([IO.File]::Exists((Join-Path $iStartDefault $expectedShortcutName)))

    $resUninstOk = Invoke-IsolatedReleaseScript -ScriptFile $uninstallScript `
        -ScriptArgs @('-InstallRoot', $defInstalledRoot, '-DesktopDirectory', $iDeskDefault, '-StartMenuDirectory', $iStartDefault, '-Quiet') `
        -StdInLines '' -FakeLocalAppData $fakeLadDefault
    Assert-Equal 'quiet uninstall exit 0' 0 $resUninstOk.ExitCode
    Assert-Equal 'quiet uninstall removes owned Desktop shortcut' $false ([IO.File]::Exists((Join-Path $iDeskDefault $expectedShortcutName)))
    Assert-Equal 'quiet uninstall removes owned StartMenu shortcut' $false ([IO.File]::Exists((Join-Path $iStartDefault $expectedShortcutName)))

    $resUninstRepeat = Invoke-IsolatedReleaseScript -ScriptFile $uninstallScript `
        -ScriptArgs @('-InstallRoot', $defInstalledRoot, '-DesktopDirectory', $iDeskDefault, '-StartMenuDirectory', $iStartDefault, '-Quiet') `
        -StdInLines '' -FakeLocalAppData $fakeLadDefault
    Assert-Equal 'repeat quiet uninstall idempotent exit 0' 0 $resUninstRepeat.ExitCode

    # Foreign desktop shortcut preserved during Uninstall-CampusAutoLogin on cnInstallRoot, while owned StartMenu shortcut removed
    $foreignDeskForUninst = $dirUnrelated
    $foreignBytesPreUninst = [IO.File]::ReadAllBytes((Join-Path $foreignDeskForUninst $expectedShortcutName))
    Uninstall-CampusAutoLogin -RootPath $cnInstallRoot -DesktopDirectory $foreignDeskForUninst -StartMenuDirectory $cnStartDir
    Assert-Equal 'uninstall removes owned StartMenu lnk on cnInstallRoot' $false ([IO.File]::Exists($startLnkPath))
    Assert-Equal 'uninstall preserves unrelated Desktop lnk byte-for-byte' $true ([System.Linq.Enumerable]::SequenceEqual($foreignBytesPreUninst, [IO.File]::ReadAllBytes((Join-Path $foreignDeskForUninst $expectedShortcutName))))

    # 7. Real Live Multi-Process WPF Window & Shortcut E2E Verification
    if (-not ('CampusTrayWin32Probe' -as [Type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CampusTrayWin32Probe {
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
}
'@
    }

    function Set-IsolatedTrayTestConfig {
        param([string]$RootDir, [bool]$CloseToTray = $true)
        $closeJson = if ($CloseToTray) { 'true' } else { 'false' }
        $json = '{"schemaVersion":1,"worker":{"enabled":false,"checkIntervalSeconds":120},"app":{"startWithWindows":false,"loginScriptEnabled":false,"startWorkerOnLaunch":false,"closeToTray":' + $closeJson + ',"showNotifications":false,"uiRefreshIntervalSeconds":5},"logging":{"retentionDays":14,"maxFileSizeMb":5}}'
        [IO.File]::WriteAllText((Join-Path $RootDir 'config.json'), $json, [Text.UTF8Encoding]::new($false))
    }

    function Read-TrayDiagJson {
        param([string]$DiagPath)
        if (-not [IO.File]::Exists($DiagPath)) { return $null }
        for ($try = 0; $try -lt 10; $try++) {
            try {
                $raw = [IO.File]::ReadAllText($DiagPath, [Text.Encoding]::UTF8)
                if (-not [string]::IsNullOrWhiteSpace($raw)) { return ($raw | ConvertFrom-Json) }
            } catch { }
            Start-Sleep -Milliseconds 30
        }
        return $null
    }

    function Wait-TrayDiagCondition {
        param([string]$DiagPath, [scriptblock]$Predicate, [int]$TimeoutMs = 10000)
        $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
        $last = $null
        while ([DateTime]::UtcNow -lt $deadline) {
            $last = Read-TrayDiagJson $DiagPath
            if ($null -ne $last -and (& $Predicate $last)) { return $last }
            Start-Sleep -Milliseconds 50
        }
        return $last
    }

    function Start-IsolatedTrayProcess {
        param([string]$ExePath, [string]$WorkDir, [string]$Arguments = '', [string]$DiagPath = '', [string]$CmdPath = '')
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = $ExePath
        $psi.Arguments = $Arguments
        $psi.WorkingDirectory = $WorkDir
        $psi.UseShellExecute = $false
        if ($DiagPath) { $psi.EnvironmentVariables['CAMPUS_TRAY_DIAG_PATH'] = $DiagPath }
        if ($CmdPath) { $psi.EnvironmentVariables['CAMPUS_TRAY_TEST_CMD_PATH'] = $CmdPath }
        return [Diagnostics.Process]::Start($psi)
    }

    function Send-IsolatedTrayTestCmd {
        param([string]$CmdPath, [string]$CommandName)
        for ($attempt = 0; $attempt -lt 12; $attempt++) {
            $tmp = $CmdPath + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
            try {
                [IO.File]::WriteAllText($tmp, $CommandName, [Text.UTF8Encoding]::new($false))
                try { [IO.File]::Delete($CmdPath) } catch { }
                if ([IO.File]::Exists($CmdPath)) {
                    [IO.File]::Replace($tmp, $CmdPath, [NullString]::Value)
                } else {
                    [IO.File]::Move($tmp, $CmdPath)
                }
                return
            } catch {
                if ($attempt -eq 11) { throw }
                Start-Sleep -Milliseconds 15
            } finally {
                if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
            }
        }
    }

    $liveRootA = Join-Path $testRoot ([regex]::Unescape('live-wpf-\u5b9e\u4f8b A'))
    $liveDeskA = Join-Path $testRoot ([regex]::Unescape('live-desk-A \u7a7a\u683c'))
    $liveStartA = Join-Path $testRoot ([regex]::Unescape('live-start-A \u7a7a\u683c'))
    $liveRootB = Join-Path $testRoot 'live-wpf-instance-B'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $liveRootA `
        -CreateDesktopShortcut -CreateStartMenuShortcut -DesktopDirectory $liveDeskA -StartMenuDirectory $liveStartA
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $liveRootB
    Set-IsolatedTrayTestConfig -RootDir $liveRootA -CloseToTray $true
    Set-IsolatedTrayTestConfig -RootDir $liveRootB -CloseToTray $true

    $exeA = Join-Path $liveRootA 'Tray\CampusTray.exe'
    $exeB = Join-Path $liveRootB 'Tray\CampusTray.exe'
    $lnkDeskA = Join-Path $liveDeskA $expectedShortcutName
    $lnkStartA = Join-Path $liveStartA $expectedShortcutName
    $diagPathA = Join-Path $testRoot 'diag-A.json'
    $cmdPathA = Join-Path $testRoot 'cmd-A.txt'
    $diagPathB = Join-Path $testRoot 'diag-B.json'
    $cmdPathB = Join-Path $testRoot 'cmd-B.txt'

    $procA = $null
    $procB = $null
    try {
        # 7a. Silent startup (no args, matching HKCU Run / existing Run entry / silent launch) -> stays silent in tray
        $procA = Start-IsolatedTrayProcess -ExePath $exeA -WorkDir $liveRootA -Arguments '' -DiagPath $diagPathA -CmdPath $cmdPathA
        $procB = Start-IsolatedTrayProcess -ExePath $exeB -WorkDir $liveRootB -Arguments '' -DiagPath $diagPathB -CmdPath $cmdPathB

        $dA0 = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.ready -eq $true }
        $dB0 = Wait-TrayDiagCondition -DiagPath $diagPathB -Predicate { param($d) $d.ready -eq $true }
        Assert-Equal 'silent Tray A ready' $true ($null -ne $dA0 -and [bool]$dA0.ready)
        Assert-Equal 'silent Tray A does not show window on startup' $false ([bool]$dA0.windowVisible)
        Assert-Equal 'silent Tray A showCount 0' 0 ([int]$dA0.showCount)
        Assert-Equal 'independent Tray B runs simultaneously' $true ($null -ne $dB0 -and [bool]$dB0.ready -and -not $procB.HasExited)
        Assert-Equal 'independent Tray B also silent' $false ([bool]$dB0.windowVisible)

        # Duplicate silent startup exits 0 without waking window
        $dupSilent = Start-IsolatedTrayProcess -ExePath $exeA -WorkDir $liveRootA -Arguments ''
        $null = $dupSilent.WaitForExit(10000)
        Assert-Equal 'duplicate silent launch exits 0' 0 $dupSilent.ExitCode
        Start-Sleep -Milliseconds 150
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'Snapshot'
        $dAAfterSilent = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.ready -eq $true }
        Assert-Equal 'duplicate silent launch keeps window hidden' $false ([bool]$dAAfterSilent.windowVisible)
        Assert-Equal 'duplicate silent launch externalWakeCount 0' 0 ([int]$dAAfterSilent.externalWakeCount)

        # 7b. Real Desktop .lnk launch wakes existing silent Tray A main window while leaving Tray B silent
        $lnkWake1 = Start-Process -FilePath $lnkDeskA -PassThru -Wait
        Assert-Equal 'Desktop .lnk wake process exit 0' 0 $lnkWake1.ExitCode
        $dAWoke = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowVisible -eq $true -and [int64]$d.hwnd -ne 0 }
        Assert-Equal 'Desktop .lnk woke silent Tray A windowVisible' $true ([bool]$dAWoke.windowVisible)
        Assert-Equal 'Desktop .lnk woke same Tray A PID' $procA.Id ([int]$dAWoke.pid)
        Assert-Equal 'Desktop .lnk woke Win32 HWND visible' $true ([CampusTrayWin32Probe]::IsWindowVisible([IntPtr]::new([int64]$dAWoke.hwnd)))
        $firstWinInstId = [string]$dAWoke.windowInstanceId

        Send-IsolatedTrayTestCmd -CmdPath $cmdPathB -CommandName 'Snapshot'
        $dBCheck = Wait-TrayDiagCondition -DiagPath $diagPathB -Predicate { param($d) $d.ready -eq $true }
        Assert-Equal 'waking Tray A leaves independent Tray B silent' $false ([bool]$dBCheck.windowVisible)

        # 7c. Hide to tray (closeToTray = true) -> Start Menu .lnk wakes same window instance
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'CloseWindow'
        $dAHidden = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowVisible -eq $false -and $d.windowExists -eq $true }
        Assert-Equal 'closeToTray=true hides window without destroying it' $true (-not [bool]$dAHidden.windowVisible -and [bool]$dAHidden.windowExists)
        $lnkWake2 = Start-Process -FilePath $lnkStartA -PassThru -Wait
        Assert-Equal 'StartMenu .lnk wake hidden window exit 0' 0 $lnkWake2.ExitCode
        $dAUnhidden = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowVisible -eq $true -and [int]$d.externalWakeCount -ge 2 }
        Assert-Equal 'StartMenu .lnk restored hidden windowVisible' $true ([bool]$dAUnhidden.windowVisible)
        Assert-Equal 'StartMenu .lnk reused same StatusWindow instance' $firstWinInstId ([string]$dAUnhidden.windowInstanceId)

        # 7d. Minimize -> Desktop .lnk restores minimized window to Normal
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'Minimize'
        $dAMin = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowState -eq 'Minimized' }
        Assert-Equal 'StatusWindow minimized state' 'Minimized' ([string]$dAMin.windowState)
        Assert-Equal 'StatusWindow Win32 IsIconic when minimized' $true ([CampusTrayWin32Probe]::IsIconic([IntPtr]::new([int64]$dAMin.hwnd)))
        $lnkWake3 = Start-Process -FilePath $lnkDeskA -PassThru -Wait
        Assert-Equal 'Desktop .lnk restore minimized exit 0' 0 $lnkWake3.ExitCode
        $dARestored = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowState -eq 'Normal' -and -not $d.isIconic }
        Assert-Equal 'Desktop .lnk restored minimized window to Normal' 'Normal' ([string]$dARestored.windowState)
        Assert-Equal 'Desktop .lnk cleared Win32 IsIconic' $false ([CampusTrayWin32Probe]::IsIconic([IntPtr]::new([int64]$dARestored.hwnd)))
        Assert-Equal 'Desktop .lnk kept same windowInstanceId on restore' $firstWinInstId ([string]$dARestored.windowInstanceId)

        # 7e. closeToTray = false -> closing destroys window while Tray stays alive -> right-click keeps closed, .lnk rebuilds new window, left-click also rebuilds
        Set-IsolatedTrayTestConfig -RootDir $liveRootA -CloseToTray $false
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'CloseWindow'
        $dAClosed = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowExists -eq $false }
        Assert-Equal 'closeToTray=false permanently closes window while Tray lives' $true (-not [bool]$dAClosed.windowExists -and -not $procA.HasExited)

        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'TrayRightClick'
        Start-Sleep -Milliseconds 120
        $dAAfterRight = Read-TrayDiagJson $diagPathA
        Assert-Equal 'live tray right-click keeps closed window closed' $false ([bool]$dAAfterRight.windowExists)

        $lnkWake4 = Start-Process -FilePath $lnkDeskA -PassThru -Wait
        Assert-Equal 'Desktop .lnk rebuild closed window exit 0' 0 $lnkWake4.ExitCode
        $dARebuilt = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowExists -eq $true -and $d.windowVisible -eq $true }
        Assert-Equal 'Desktop .lnk rebuilt and showed closed StatusWindow' $true ([bool]$dARebuilt.windowVisible)
        Assert-Equal 'Desktop .lnk created fresh StatusWindow instance' $true ([string]$dARebuilt.windowInstanceId -ne $firstWinInstId -and [string]$dARebuilt.windowInstanceId -ne '')
        Assert-Equal 'rebuilt StatusWindow Win32 HWND visible' $true ([CampusTrayWin32Probe]::IsWindowVisible([IntPtr]::new([int64]$dARebuilt.hwnd)))

        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'CloseWindow'
        $null = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowExists -eq $false }
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'TrayLeftClick'
        $dAFlyout = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.flyoutVisible -eq $true }
        Assert-Equal 'live tray left-click opens quick flyout' $true ($null -ne $dAFlyout -and [bool]$dAFlyout.flyoutVisible)
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'FlyoutOpenMain'
        $dALeftRebuilt = Wait-TrayDiagCondition -DiagPath $diagPathA -Predicate { param($d) $d.windowExists -eq $true -and $d.windowVisible -eq $true }
        Assert-Equal 'flyout open-main reopens closed StatusWindow' $true ([bool]$dALeftRebuilt.windowVisible)
        Assert-Equal 'flyout open-main hides flyout' $false ([bool]$dALeftRebuilt.flyoutVisible)

        Assert-Equal 'Tray A triggered zero auth-record writes' $false ([IO.File]::Exists((Join-Path $liveRootA 'auth-record.json')))
        Assert-Equal 'Tray A triggered zero command.json writes' $false ([IO.File]::Exists((Join-Path $liveRootA 'command.json')))

        Send-IsolatedTrayTestCmd -CmdPath $cmdPathA -CommandName 'Shutdown'
        Send-IsolatedTrayTestCmd -CmdPath $cmdPathB -CommandName 'Shutdown'
        $null = $procA.WaitForExit(10000)
        $null = $procB.WaitForExit(10000)
        Assert-Equal 'Tray A clean graceful shutdown' $true $procA.HasExited
        Assert-Equal 'Tray B clean graceful shutdown' $true $procB.HasExited
    } finally {
        foreach ($tp in @($procA, $procB)) {
            if ($null -ne $tp -and -not $tp.HasExited) { try { $tp.Kill() } catch { } }
        }
    }

    # 7f. Cold first-launch via -ShowWindow / shortcut + concurrent startup race (5 simultaneous processes) + rapid repeated clicks
    $raceRoot = Join-Path $testRoot 'live-wpf-race'
    $raceDesk = Join-Path $testRoot 'live-race-desk'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $raceRoot `
        -CreateDesktopShortcut -DesktopDirectory $raceDesk
    Set-IsolatedTrayTestConfig -RootDir $raceRoot -CloseToTray $true
    $raceExe = Join-Path $raceRoot 'Tray\CampusTray.exe'
    $raceLnk = Join-Path $raceDesk $expectedShortcutName
    $raceDiag = Join-Path $testRoot 'diag-race.json'
    $raceCmd = Join-Path $testRoot 'cmd-race.txt'
    $raceProcs = [System.Collections.Generic.List[Diagnostics.Process]]::new()
    try {
        for ($r = 0; $r -lt 5; $r++) {
            $raceProcs.Add((Start-IsolatedTrayProcess -ExePath $raceExe -WorkDir $raceRoot -Arguments '-ShowWindow' -DiagPath $raceDiag -CmdPath $raceCmd))
        }
        $dRace = Wait-TrayDiagCondition -DiagPath $raceDiag -Predicate { param($d) $d.ready -eq $true -and $d.windowVisible -eq $true -and [int64]$d.hwnd -ne 0 } -TimeoutMs 15000
        $settleDeadline = [DateTime]::UtcNow.AddSeconds(8)
        while ([DateTime]::UtcNow -lt $settleDeadline -and @($raceProcs | Where-Object { -not $_.HasExited }).Count -gt 1) {
            Start-Sleep -Milliseconds 60
        }
        $aliveRace = @($raceProcs | Where-Object { -not $_.HasExited })
        $exitedRace = @($raceProcs | Where-Object { $_.HasExited })
        Assert-Equal 'concurrent startup race leaves exactly 1 Tray process alive' 1 $aliveRace.Count
        Assert-Equal 'concurrent startup race 4 contenders exited cleanly with 0' 4 @($exitedRace | Where-Object { $_.ExitCode -eq 0 }).Count
        Assert-Equal 'cold first launch immediately showed main window' $true ($null -ne $dRace -and [bool]$dRace.windowVisible)
        Assert-Equal 'cold first launch Win32 HWND visible' $true ([CampusTrayWin32Probe]::IsWindowVisible([IntPtr]::new([int64]$dRace.hwnd)))
        $raceWinInstId = [string]$dRace.windowInstanceId

        # Rapid repeated clicks (4 rapid .lnk / -ShowWindow launches)
        $rapidProcs = @()
        for ($rc = 0; $rc -lt 4; $rc++) {
            $rapidProcs += (Start-Process -FilePath $raceLnk -PassThru)
        }
        foreach ($rp in $rapidProcs) { $null = $rp.WaitForExit(10000) }
        Assert-Equal 'rapid repeated clicks all 4 exited 0' 4 @($rapidProcs | Where-Object { $_.ExitCode -eq 0 }).Count
        Assert-Equal 'rapid repeated clicks kept single primary Tray alive' $false $aliveRace[0].HasExited
        Send-IsolatedTrayTestCmd -CmdPath $raceCmd -CommandName 'Snapshot'
        $dAfterRapid = Wait-TrayDiagCondition -DiagPath $raceDiag -Predicate { param($d) $d.windowVisible -eq $true }
        Assert-Equal 'rapid repeated clicks kept same single StatusWindow' $raceWinInstId ([string]$dAfterRapid.windowInstanceId)
        Assert-Equal 'race & rapid clicks triggered zero extra logins' $false ([IO.File]::Exists((Join-Path $raceRoot 'auth-record.json')))

        Send-IsolatedTrayTestCmd -CmdPath $raceCmd -CommandName 'Shutdown'
        $null = $aliveRace[0].WaitForExit(10000)
        Assert-Equal 'race primary Tray clean graceful shutdown' $true $aliveRace[0].HasExited

        # Cold first-open directly via actual .lnk file (ShellExecute) verifies Win32 WS_VISIBLE even from hidden parent host
        Remove-Item -LiteralPath $raceDiag -Force -ErrorAction SilentlyContinue
        $prevDiagEnv = $env:CAMPUS_TRAY_DIAG_PATH
        $prevCmdEnv = $env:CAMPUS_TRAY_TEST_CMD_PATH
        $coldLnkPid = 0
        try {
            $env:CAMPUS_TRAY_DIAG_PATH = $raceDiag
            $env:CAMPUS_TRAY_TEST_CMD_PATH = $raceCmd
            $null = Start-Process -FilePath $raceLnk
            $dColdLnk = Wait-TrayDiagCondition -DiagPath $raceDiag -Predicate { param($d) $d.ready -eq $true -and $d.win32Visible -eq $true -and [int64]$d.hwnd -ne 0 } -TimeoutMs 12000
            Assert-Equal 'cold first-open via .lnk ShellExecute Win32 visible' $true ($null -ne $dColdLnk -and [bool]$dColdLnk.win32Visible)
            if ($null -ne $dColdLnk) {
                $coldLnkPid = [int]$dColdLnk.pid
                Assert-Equal 'cold first-open via .lnk IsWindowVisible(hwnd)' $true ([CampusTrayWin32Probe]::IsWindowVisible([IntPtr]::new([int64]$dColdLnk.hwnd)))
            }
            Send-IsolatedTrayTestCmd -CmdPath $raceCmd -CommandName 'Shutdown'
            if ($coldLnkPid -gt 0) {
                $pCold = Get-Process -Id $coldLnkPid -ErrorAction SilentlyContinue
                if ($null -ne $pCold) { $null = $pCold.WaitForExit(10000) }
                Assert-Equal 'cold .lnk primary Tray graceful shutdown' $true ($null -eq (Get-Process -Id $coldLnkPid -ErrorAction SilentlyContinue))
            }
        } finally {
            $env:CAMPUS_TRAY_DIAG_PATH = $prevDiagEnv
            $env:CAMPUS_TRAY_TEST_CMD_PATH = $prevCmdEnv
            if ($coldLnkPid -gt 0) {
                $pLeft = Get-Process -Id $coldLnkPid -ErrorAction SilentlyContinue
                if ($null -ne $pLeft) { try { $pLeft.Kill() } catch { } }
            }
        }
    } finally {
        foreach ($rp in $raceProcs) {
            if ($null -ne $rp -and -not $rp.HasExited) { try { $rp.Kill() } catch { } }
        }
    }

    # =========================================================================
    # Stage 2A: Unified Scheduled Task Ownership (SID, Short Name, Cross-Domain Ambiguity, TaskPath, Single Action, Absolute Interpreter, Exact Args & Pre-flight Lifecycle)
    # =========================================================================
    $liveId = [Security.Principal.WindowsIdentity]::GetCurrent()
    $liveSid = $liveId.User.Value
    $liveShortUser = ($liveId.Name -split '\\')[-1]
    $s2TaskRoot = Join-Path $testRoot ([regex]::Unescape('stage2-task-\u4e2d\u6587 \u7a7a\u683c'))
    New-Item -ItemType Directory -Path $s2TaskRoot -Force | Out-Null
    $s2Login = Join-Path $s2TaskRoot 'Login.ps1'
    $ps51Sys32 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $ps51Wow64 = Join-Path $env:WINDIR 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'

    function New-SyntheticTaskObject {
        param(
            [string]$TaskPath = '\',
            [string]$TaskName = 'AHUCampusHelper',
            [string]$UserId = $liveId.Name,
            [string]$GroupId = '',
            [string]$RunLevel = 'Limited',
            [string]$LogonType = 'Interactive',
            [object[]]$Actions = $null,
            [string]$Enabled = 'True'
        )
        if ($null -eq $Actions) {
            $Actions = @([pscustomobject]@{
                Execute = $ps51Sys32
                Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $s2Login + '"')
                WorkingDirectory = ''
            })
        }
        return [pscustomobject]@{
            TaskPath = $TaskPath
            TaskName = $TaskName
            Principal = [pscustomobject]@{
                UserId = $UserId
                GroupId = $GroupId
                RunLevel = $RunLevel
                LogonType = $LogonType
            }
            Actions = $Actions
            Settings = [pscustomobject]@{ Enabled = $Enabled }
        }
    }

    # 1. Real Windows LSA SID checks for current user (short username e.g. zs, MACHINE\user, .\user, explicit SID)
    Assert-Equal 'live short username task principal owned' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId $liveShortUser) -ExpectedRoot $s2TaskRoot -ExpectedTaskName 'AHUCampusHelper')
    Assert-Equal 'live qualified username task principal owned' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId $liveId.Name) -ExpectedRoot $s2TaskRoot -ExpectedTaskName 'AHUCampusHelper')
    Assert-Equal 'live dot-qualified username task principal owned' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId ('.\' + $liveShortUser)) -ExpectedRoot $s2TaskRoot -ExpectedTaskName 'AHUCampusHelper')
    Assert-Equal 'live explicit SID task principal owned' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId $liveSid) -ExpectedRoot $s2TaskRoot -ExpectedTaskName 'AHUCampusHelper')

    # 2. Simulated Gary & cross-domain SID resolution (proving NO naive tail comparison and strict ambiguity rejection)
    $sidLocalGary = 'S-1-5-21-111111111-222222222-333333333-1001'
    $sidCorpGary  = 'S-1-5-21-444444444-555555555-666666666-5102'
    $sidOtherGary = 'S-1-5-21-777777777-888888888-999999999-1001'

    $workgroupCtx = [pscustomobject]@{
        CurrentSid = $sidLocalGary
        CurrentName = 'LAPTOP01\Gary'
        CurrentAuthority = 'LAPTOP01'
        MachineName = 'LAPTOP01'
        CandidateAuthorities = @('LAPTOP01')
    }
    $workgroupResolver = {
        param([string]$acct)
        switch ($acct.ToLowerInvariant()) {
            'gary'          { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            'laptop01\gary' { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            'otherpc\gary'  { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidOtherGary } }
            $sidLocalGary.ToLowerInvariant() { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            default         { return [pscustomobject]@{ Status = 'NotFound'; Sid = '' } }
        }
    }
    Assert-Equal 'Gary short name on workgroup PC owned via SID' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $workgroupCtx -SidResolver $workgroupResolver)
    Assert-Equal 'LAPTOP01\Gary owned via SID' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'LAPTOP01\Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $workgroupCtx -SidResolver $workgroupResolver)
    Assert-Equal 'OTHERPC\Gary with same tail \Gary rejected via SID mismatch' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'OTHERPC\Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $workgroupCtx -SidResolver $workgroupResolver)

    # Same-name cross-domain collision: PC01 joined to CORP, BOTH PC01\Gary and CORP\Gary exist!
    $ambigLocalCtx = [pscustomobject]@{
        CurrentSid = $sidLocalGary; CurrentName = 'PC01\Gary'; CurrentAuthority = 'PC01'; MachineName = 'PC01'
        CandidateAuthorities = @('PC01', 'CORP')
    }
    $ambigDomainCtx = [pscustomobject]@{
        CurrentSid = $sidCorpGary; CurrentName = 'CORP\Gary'; CurrentAuthority = 'CORP'; MachineName = 'PC01'
        CandidateAuthorities = @('PC01', 'CORP')
    }
    $ambigResolver = {
        param([string]$acct)
        switch ($acct.ToLowerInvariant()) {
            'gary'                  { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            'pc01\gary'             { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            'corp\gary'             { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidCorpGary } }
            'gary@corp.example.com' { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidCorpGary } }
            $sidLocalGary.ToLowerInvariant() { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            $sidCorpGary.ToLowerInvariant()  { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidCorpGary } }
            default                 { return [pscustomobject]@{ Status = 'NotFound'; Sid = '' } }
        }
    }
    Assert-Equal 'short name Gary rejected on PC01\Gary when CORP\Gary also exists' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigLocalCtx -SidResolver $ambigResolver)
    Assert-Equal 'short name Gary rejected on CORP\Gary when PC01\Gary also exists' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigDomainCtx -SidResolver $ambigResolver)
    Assert-Equal 'qualified PC01\Gary accepted for PC01\Gary despite domain collision' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'PC01\Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigLocalCtx -SidResolver $ambigResolver)
    Assert-Equal 'qualified PC01\Gary rejected for CORP\Gary' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'PC01\Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigDomainCtx -SidResolver $ambigResolver)
    Assert-Equal 'qualified CORP\Gary accepted for CORP\Gary' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'CORP\Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigDomainCtx -SidResolver $ambigResolver)
    Assert-Equal 'UPN Gary@corp.example.com accepted for CORP\Gary' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'Gary@corp.example.com') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigDomainCtx -SidResolver $ambigResolver)
    Assert-Equal 'explicit CORP SID accepted for CORP\Gary' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId $sidCorpGary) -ExpectedRoot $s2TaskRoot -IdentityContext $ambigDomainCtx -SidResolver $ambigResolver)

    # Offline DC RPC error while checking domain collision -> fails closed on bare short name
    $offlineDcResolver = {
        param([string]$acct)
        switch ($acct.ToLowerInvariant()) {
            'gary'      { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            'pc01\gary' { return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidLocalGary } }
            'corp\gary' { return [pscustomobject]@{ Status = 'Error'; Sid = '' } }
            default     { return [pscustomobject]@{ Status = 'NotFound'; Sid = '' } }
        }
    }
    Assert-Equal 'short name Gary rejected when domain lookup errors offline' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId 'Gary') -ExpectedRoot $s2TaskRoot -IdentityContext $ambigLocalCtx -SidResolver $offlineDcResolver)
    Assert-Equal 'group principal task rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -UserId '' -GroupId 'S-1-5-32-545') -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'highest RunLevel admin task rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -RunLevel 'Highest') -ExpectedRoot $s2TaskRoot)

    # 3. Exact TaskPath, unique Action, allowed interpreter absolute path, evidenced historical arguments & prefix/extra-arg rejection
    Assert-Equal 'non-root TaskPath rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -TaskPath '\Vendor\') -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'mismatched TaskName rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -TaskName 'OtherTask') -ExpectedRoot $s2TaskRoot -ExpectedTaskName 'AHUCampusHelper')
    Assert-Equal 'SysWOW64 PS5.1 absolute interpreter accepted' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Wow64; Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $s2Login + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal '%SystemRoot% PS5.1 absolute interpreter accepted' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe'; Arguments = ('-NoProfile -NonInteractive -File "' + $s2Login + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'historical -NoProfile -NonInteractive -ExecutionPolicy Bypass -File accepted' $true (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $s2Login + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'fake C:\Temp\powershell.exe interpreter rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = 'C:\Temp\powershell.exe'; Arguments = ('-File "' + $s2Login + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'pwsh 7 interpreter rejected for PS5.1 task' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = 'C:\Program Files\PowerShell\7\pwsh.exe'; Arguments = ('-File "' + $s2Login + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'multi-action task with extra action rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @(
        [pscustomobject]@{ Execute = $ps51Sys32; Arguments = ('-File "' + $s2Login + '"') },
        [pscustomobject]@{ Execute = 'C:\Windows\System32\cmd.exe'; Arguments = '/c calc.exe' }
    )) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'directory prefix root2\Login.ps1 rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-File "' + ($s2TaskRoot + '2\Login.ps1') + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'filename prefix Login.ps1.evil.ps1 rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-File "' + ($s2Login + '.evil.ps1') + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'extra trailing argument after Login.ps1 rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-NoProfile -NonInteractive -File "' + $s2Login + '" -ExtraFlag')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal '-Command string containing Login.ps1 rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-NoProfile -Command "& ''' + $s2Login + '''"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'parent traversal ..\Other\Login.ps1 rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-File "' + (Join-Path $s2TaskRoot '..\Other\Login.ps1') + '"')
    })) -ExpectedRoot $s2TaskRoot)
    Assert-Equal 'mismatched WorkingDirectory rejected' $false (Test-CampusTaskDefinition -Task (New-SyntheticTaskObject -Actions @([pscustomobject]@{
        Execute = $ps51Sys32; Arguments = ('-File "' + $s2Login + '"'); WorkingDirectory = $env:WINDIR
    })) -ExpectedRoot $s2TaskRoot)

    # 4. Simulated Task & Run Registry Lifecycle across Set-CampusLoginTask, Install, Upgrade, Rollback & Uninstall (zero touch to real system)
    $simTasks = @{}
    $simRuns = @{}
    $simStartupDir = Join-Path $testRoot 'sim-startup'
    New-Item -ItemType Directory -Path $simStartupDir -Force | Out-Null

    $mockTaskProvider = [pscustomobject]@{
        GetTask = {
            param($name, $path)
            $key = ($path + $name).ToLowerInvariant()
            if ($simTasks.ContainsKey($key)) {
                return [pscustomobject]@{ QueryFailed = $false; ErrorMessage = ''; Tasks = @($simTasks[$key]) }
            }
            return [pscustomobject]@{ QueryFailed = $false; ErrorMessage = ''; Tasks = @() }
        }.GetNewClosure()
        RegisterTask = {
            param($name, $path, $exe, $argStr, $user)
            $key = ($path + $name).ToLowerInvariant()
            # Simulate Windows Task Scheduler normalizing local machine account to short username!
            $shortU = ($user -split '\\')[-1]
            $simTasks[$key] = [pscustomobject]@{
                TaskPath = $path; TaskName = $name
                Principal = [pscustomobject]@{ UserId = $shortU; GroupId = ''; RunLevel = 'Limited'; LogonType = 'Interactive' }
                Actions = @([pscustomobject]@{ Execute = $exe; Arguments = $argStr; WorkingDirectory = '' })
                Settings = [pscustomobject]@{ Enabled = 'True' }
            }
        }.GetNewClosure()
        RegisterTaskXml = {
            param($name, $path, $xml)
            $key = ($path + $name).ToLowerInvariant()
            $restored = $xml | ConvertFrom-Json
            $simTasks[$key] = $restored
        }.GetNewClosure()
        UnregisterTask = {
            param($name, $path)
            $key = ($path + $name).ToLowerInvariant()
            [void]$simTasks.Remove($key)
        }.GetNewClosure()
        EnableTask = {
            param($name, $path)
            $key = ($path + $name).ToLowerInvariant()
            if ($simTasks.ContainsKey($key)) { $simTasks[$key].Settings.Enabled = 'True' }
        }.GetNewClosure()
        DisableTask = {
            param($name, $path)
            $key = ($path + $name).ToLowerInvariant()
            if ($simTasks.ContainsKey($key)) { $simTasks[$key].Settings.Enabled = 'False' }
        }.GetNewClosure()
        ExportTask = {
            param($name, $path)
            $key = ($path + $name).ToLowerInvariant()
            return ($simTasks[$key] | ConvertTo-Json -Depth 6)
        }.GetNewClosure()
    }
    $mockRunProvider = [pscustomobject]@{
        GetValue = {
            param($valName)
            if ($simRuns.ContainsKey($valName)) { return [pscustomobject]@{ Exists = $true; Value = $simRuns[$valName] } }
            return [pscustomobject]@{ Exists = $false; Value = $null }
        }.GetNewClosure()
        SetValue = { param($valName, $valData) $simRuns[$valName] = [string]$valData }.GetNewClosure()
        RemoveValue = { param($valName) [void]$simRuns.Remove($valName) }.GetNewClosure()
    }

    try {
        Set-CampusInstallTestHooks -TaskProvider $mockTaskProvider -RunRegistryProvider $mockRunProvider -StartupDirectory $simStartupDir

        $simInstallRoot = Join-Path $testRoot 'sim-lifecycle-root'
        # Fresh install with -RegisterTask & -StartWithWindows -> simulated Task stores short username!
        $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $simInstallRoot `
            -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows
        $simTaskEntry = $simTasks['\ahucampushelper']
        Assert-Equal 'simulated task registered with short username' $liveShortUser $simTaskEntry.Principal.UserId
        Assert-Equal 'short-username task recognized as owned by Test-CampusTaskOwned' $true (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $simInstallRoot).Owned

        # Reinstall / upgrade over short-username task succeeds seamlessly!
        $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $simInstallRoot `
            -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows
        Assert-Equal 'reinstall over short-username task succeeds' $true ([IO.File]::Exists((Join-Path $simInstallRoot 'Worker.ps1')))

        # Replace simulated task with a foreign task and start a live Worker in $simInstallRoot ->
        # verify BOTH Install -RegisterTask and Uninstall -RegisterTask reject in pre-flight WITHOUT stopping live Worker or deleting files (no half-way modification)!
        $simTasks['\ahucampushelper'] = New-SyntheticTaskObject -Actions @([pscustomobject]@{
            Execute = $ps51Sys32; Arguments = '-File "C:\ForeignApp\Login.ps1"'
        })
        $guardWorker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $simInstallRoot 'Worker.ps1'))
        try {
            $gwWait = [DateTime]::UtcNow.AddSeconds(12)
            while ([DateTime]::UtcNow -lt $gwWait -and -not [IO.File]::Exists((Join-Path $simInstallRoot 'worker-state.json'))) {
                Start-Sleep -Milliseconds 100
            }
            $setTaskRejected = $false
            try { Set-CampusLoginTask -RootPath $simInstallRoot -TaskName 'AHUCampusHelper' } catch { $setTaskRejected = $true }
            Assert-Equal 'Set-CampusLoginTask rejects unowned task' $true $setTaskRejected

            $upgTaskRejected = $false
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $simInstallRoot -TaskName 'AHUCampusHelper' -RegisterTask
            } catch {
                $upgTaskRejected = ((Get-CampusInstallErrorCode $_) -eq 'OWNERSHIP_CONFLICT')
            }
            Assert-Equal 'upgrade pre-flight rejects unowned task with OWNERSHIP_CONFLICT' $true $upgTaskRejected
            Assert-Equal 'upgrade pre-flight conflict did NOT stop running Worker' $false $guardWorker.HasExited

            $uninstTaskRejected = $false
            try {
                Uninstall-CampusAutoLogin -RootPath $simInstallRoot -TaskName 'AHUCampusHelper' -RegisterTask
            } catch {
                $uninstTaskRejected = ((Get-CampusInstallErrorCode $_) -eq 'OWNERSHIP_CONFLICT')
            }
            Assert-Equal 'uninstall pre-flight rejects unowned task with OWNERSHIP_CONFLICT' $true $uninstTaskRejected
            Assert-Equal 'uninstall pre-flight conflict did NOT stop running Worker (zero half-way change)' $false $guardWorker.HasExited
            Assert-Equal 'uninstall pre-flight conflict kept Tray exe intact' $true ([IO.File]::Exists((Join-Path $simInstallRoot 'Tray\CampusTray.exe')))
            Assert-Equal 'uninstall pre-flight conflict kept Run entry intact' $true $simRuns.ContainsKey('AHUCampusHelperTray')
        } finally {
            if (-not $guardWorker.HasExited) { try { $guardWorker.Kill(); $null = $guardWorker.WaitForExit(5000) } catch { } }
        }

        # Restore owned short-username task -> clean uninstall removes task, Run entry, and files
        & $mockTaskProvider.RegisterTask 'AHUCampusHelper' '\' $ps51Sys32 ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $simInstallRoot 'Login.ps1') + '"') $liveId.Name
        Uninstall-CampusAutoLogin -RootPath $simInstallRoot -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask
        Assert-Equal 'owned short-username task removed on uninstall' $false $simTasks.ContainsKey('\ahucampushelper')
        Assert-Equal 'owned Run entry removed on uninstall' $false $simRuns.ContainsKey('AHUCampusHelperTray')
    } finally {
        Reset-CampusInstallTestHooks
    }

    # =========================================================================
    # Stage 2B: Ordered Process Stop (Tray -> Worker -> CampusPortal.exe), Unrelated Process Safety,
    #           Delayed Release, File Lock, Access Denied, Concurrency, Non-Destructive Rollback & Prior-State Recovery
    # =========================================================================
    $procRoot1 = Join-Path $testRoot 's2-proc-root'
    $procRootPrefix2 = Join-Path $testRoot 's2-proc-root2'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRootPrefix2
    Set-IsolatedTrayTestConfig -RootDir $procRoot1 -CloseToTray $true
    Set-IsolatedTrayTestConfig -RootDir $procRootPrefix2 -CloseToTray $true

    $unrelatedScriptPath = Join-Path $testRoot 'Unrelated-Watcher.ps1'
    [IO.File]::WriteAllText($unrelatedScriptPath, 'param($WatchTarget) Start-Sleep -Seconds 45', [Text.UTF8Encoding]::new($false))

    # 1. Start Tray + Worker + CampusPortal.exe in $procRoot1, PLUS 4 unrelated/other-install processes
    $p1Diag = Join-Path $testRoot 's2-p1-diag.json'
    $p1Tray = Start-IsolatedTrayProcess -ExePath (Join-Path $procRoot1 'Tray\CampusTray.exe') -WorkDir $procRoot1 -DiagPath $p1Diag
    $p1Worker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -WorkingDirectory $procRoot1 -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $procRoot1 'Worker.ps1'))
    $portalPsi = New-Object Diagnostics.ProcessStartInfo
    $portalPsi.FileName = Join-Path $procRoot1 'bin\CampusPortal.exe'
    $portalPsi.Arguments = '-SelfTestPipe'
    $portalPsi.WorkingDirectory = Join-Path $procRoot1 'bin'
    $portalPsi.UseShellExecute = $false
    $portalPsi.CreateNoWindow = $true
    $portalPsi.RedirectStandardInput = $true
    $portalPsi.RedirectStandardOutput = $true
    $p1Portal = [Diagnostics.Process]::Start($portalPsi)

    $p2Diag = Join-Path $testRoot 's2-p2-diag.json'
    $p2Cmd = Join-Path $testRoot 's2-p2-cmd.txt'
    $p2Tray = Start-IsolatedTrayProcess -ExePath (Join-Path $procRootPrefix2 'Tray\CampusTray.exe') -WorkDir $procRootPrefix2 -DiagPath $p2Diag -CmdPath $p2Cmd
    $p2Worker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -WorkingDirectory $procRootPrefix2 -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $procRootPrefix2 'Worker.ps1'))
    $unrelatedCmdShell = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-Command', ('Set-Location -LiteralPath "' + $procRoot1 + '"; Start-Sleep -Seconds 45'))
    $unrelatedArgScript = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $unrelatedScriptPath, '-WatchTarget', (Join-Path $procRoot1 'Worker.ps1'))

    try {
        $null = Wait-TrayDiagCondition -DiagPath $p1Diag -Predicate { param($d) $d.ready -eq $true }
        $null = Wait-TrayDiagCondition -DiagPath $p2Diag -Predicate { param($d) $d.ready -eq $true }
        $wDeadline = [DateTime]::UtcNow.AddSeconds(12)
        while ([DateTime]::UtcNow -lt $wDeadline -and (-not [IO.File]::Exists((Join-Path $procRoot1 'worker-state.json')) -or -not [IO.File]::Exists((Join-Path $procRootPrefix2 'worker-state.json')))) {
            Start-Sleep -Milliseconds 100
        }
        Assert-Equal 'all 3 target processes alive before Stop-CampusOwnedProcesses' $true ((-not $p1Tray.HasExited) -and (-not $p1Worker.HasExited) -and (-not $p1Portal.HasExited))

        $stopOut = Stop-CampusOwnedProcesses -RootPath $procRoot1
        Assert-Equal 'Stop-CampusOwnedProcesses stopped all 3 target processes' 3 $stopOut.StoppedCount
        Assert-Equal 'target Tray exited' $true $p1Tray.HasExited
        Assert-Equal 'target Worker exited' $true $p1Worker.HasExited
        Assert-Equal 'target CampusPortal exited' $true $p1Portal.HasExited
        $roleOrder = ($stopOut.StoppedSequence | ForEach-Object { $_.Role }) -join '->'
        Assert-Equal 'strict stop order Tray->Worker->Portal' 'Tray->Worker->Portal' $roleOrder
        Assert-Equal 'Tray exited gracefully via TrayExit signal' $true ([bool]$stopOut.StoppedSequence[0].Graceful)
        Assert-Equal 'Worker exited gracefully via Stop command' $true ([bool]$stopOut.StoppedSequence[1].Graceful)
        Assert-Equal 'kernel ExitTime Tray <= Worker' $true ($p1Tray.ExitTime -le $p1Worker.ExitTime)
        Assert-Equal 'kernel ExitTime Worker <= Portal' $true ($p1Worker.ExitTime -le $p1Portal.ExitTime)

        # Verify zero unrelated / prefix-install processes were harmed
        Assert-Equal 'other prefix-install Tray untouched' $false $p2Tray.HasExited
        Assert-Equal 'other prefix-install Worker untouched' $false $p2Worker.HasExited
        Assert-Equal 'unrelated -Command shell mentioning root dir untouched' $false $unrelatedCmdShell.HasExited
        Assert-Equal 'unrelated script passing Worker.ps1 as arg untouched' $false $unrelatedArgScript.HasExited
    } finally {
        Send-IsolatedTrayTestCmd -CmdPath $p2Cmd -CommandName 'Shutdown'
        if ($null -ne $p2Tray) { $null = $p2Tray.WaitForExit(5000) }
        foreach ($cleanupProc in @($p1Tray, $p1Worker, $p1Portal, $p2Tray, $p2Worker, $unrelatedCmdShell, $unrelatedArgScript)) {
            if ($null -ne $cleanupProc -and -not $cleanupProc.HasExited) { try { $cleanupProc.Kill() } catch { } }
        }
        try { $p1Portal.Dispose() } catch { }
    }

    # 2. Unverifiable metadata never mis-kills; Elevated/AccessDenied owned process fails closed in Chinese with zero file changes
    $unverifiableSleeper = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 30')
    try {
        $uPid = $unverifiableSleeper.Id
        Set-CampusInstallTestHooks -ProcessInspector ({
            return @(
                [pscustomobject]@{
                    ProcessId = $uPid; Name = 'CampusTray.exe'; ExecutablePath = ''; CommandLine = ''
                    StartUtc = [DateTime]::UtcNow; AccessDenied = $false; CimObject = $null; OwnerSid = ''; OwnerResolved = $true; CurrentSid = $liveSid
                },
                [pscustomobject]@{
                    ProcessId = $uPid; Name = 'powershell.exe'; ExecutablePath = $ps51Exe; CommandLine = ''
                    StartUtc = [DateTime]::UtcNow; AccessDenied = $false; CimObject = $null; OwnerSid = ''; OwnerResolved = $true; CurrentSid = $liveSid
                }
            )
        }.GetNewClosure())
        $unverStop = Stop-CampusOwnedProcesses -RootPath $procRoot1
        Assert-Equal 'unverifiable metadata stops 0 processes' 0 $unverStop.StoppedCount
        Assert-Equal 'unverifiable process never mis-killed' $false $unverifiableSleeper.HasExited

        # Elevated owned CampusTray.exe simulation (AccessDenied = true)
        $trayBytesBeforeElev = [IO.File]::ReadAllBytes((Join-Path $procRoot1 'Tray\CampusTray.exe'))
        Set-CampusInstallTestHooks -ProcessInspector ({
            return @(
                [pscustomobject]@{
                    ProcessId = $uPid; Name = 'CampusTray.exe'; ExecutablePath = (Join-Path $procRoot1 'Tray\CampusTray.exe')
                    CommandLine = ''; StartUtc = [DateTime]::UtcNow; AccessDenied = $true; CimObject = $null; OwnerSid = ''; OwnerResolved = $true; CurrentSid = $liveSid
                }
            )
        }.GetNewClosure())
        $elevErrCode = ''
        $elevErrMsg = ''
        try {
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1
        } catch {
            $elevErrCode = Get-CampusInstallErrorCode $_
            $elevErrMsg = $_.Exception.Message
        }
        Assert-Equal 'elevated owned process throws ACCESS_DENIED_OR_ELEVATED' 'ACCESS_DENIED_OR_ELEVATED' $elevErrCode
        Assert-Equal 'elevated error gives Chinese tray exit guidance' $true ($elevErrMsg.Contains([regex]::Unescape('\u9000\u51fa\u5e76\u505c\u6b62\u81ea\u52a8\u8fde\u63a5')))
        Assert-Equal 'elevated process untouched (not killed)' $false $unverifiableSleeper.HasExited
        Assert-Equal 'elevated failure kept Tray exe byte-for-byte intact' $true ([System.Linq.Enumerable]::SequenceEqual($trayBytesBeforeElev, [IO.File]::ReadAllBytes((Join-Path $procRoot1 'Tray\CampusTray.exe'))))
    } finally {
        Reset-CampusInstallTestHooks
        if (-not $unverifiableSleeper.HasExited) { try { $unverifiableSleeper.Kill() } catch { } }
    }

    # 3. Delayed file lock release (succeeds!) vs Persistent DLL lock while Worker running (aborts pre-overwrite, zero destructive wipe, restores running Worker!)
    $lockScript = Join-Path $testRoot 'Hold-FileLock.ps1'
    [IO.File]::WriteAllText($lockScript, @'
param([string]$TargetFile, [string]$ReadySignalFile, [int]$HoldMs)
$fs = [IO.File]::Open($TargetFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
try {
    [IO.File]::WriteAllText($ReadySignalFile, 'LOCKED')
    Start-Sleep -Milliseconds $HoldMs
} finally {
    $fs.Dispose()
}
'@, [Text.UTF8Encoding]::new($false))

    [IO.File]::WriteAllText((Join-Path $procRoot1 'personal-keep.txt'), 'never-wipe-me', [Text.UTF8Encoding]::new($false))
    $delayedSignal = Join-Path $testRoot 'delayed-lock.ready'
    $delayedHolder = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $lockScript,
        '-TargetFile', (Join-Path $procRoot1 'bin\CampusNetwork.Core.dll'), '-ReadySignalFile', $delayedSignal, '-HoldMs', '650')
    try {
        $sigWait = [DateTime]::UtcNow.AddSeconds(5)
        while ([DateTime]::UtcNow -lt $sigWait -and -not [IO.File]::Exists($delayedSignal)) { Start-Sleep -Milliseconds 30 }
        $delayedInstall = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1 -FileLockTimeoutMs 4000
        Assert-Equal 'delayed DLL release waited and succeeded' $true $delayedInstall.Installed
    } finally {
        if (-not $delayedHolder.HasExited) { try { $delayedHolder.Kill() } catch { } }
    }

    # Persistent lock on 23rd file (bin\CampusNetwork.Core.dll) while live Worker is running ->
    # stops Worker, detects lock BEFORE overwriting 1st file (Tray\CampusTray.exe), keeps personal-keep.txt, and RESTORES Worker to running!
    Remove-Item -LiteralPath (Join-Path $procRoot1 'worker-state.json') -Force -ErrorAction SilentlyContinue
    $liveUpgWorker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -WorkingDirectory $procRoot1 -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $procRoot1 'Worker.ps1'))
    $persistSignal = Join-Path $testRoot 'persist-lock.ready'
    $persistHolder = $null
    try {
        $wWait1 = [DateTime]::UtcNow.AddSeconds(12)
        while ([DateTime]::UtcNow -lt $wWait1 -and -not [IO.File]::Exists((Join-Path $procRoot1 'worker-state.json'))) {
            Start-Sleep -Milliseconds 80
        }
        $persistHolder = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $lockScript,
            '-TargetFile', (Join-Path $procRoot1 'bin\CampusNetwork.Core.dll'), '-ReadySignalFile', $persistSignal, '-HoldMs', '30000')
        $pWait1 = [DateTime]::UtcNow.AddSeconds(5)
        while ([DateTime]::UtcNow -lt $pWait1 -and -not [IO.File]::Exists($persistSignal)) {
            Start-Sleep -Milliseconds 40
        }
        $firstFilePath = Join-Path $procRoot1 'Tray\CampusTray.exe'
        $sentinelTime = [DateTime]::UtcNow.AddHours(-3)
        [IO.File]::SetLastWriteTimeUtc($firstFilePath, $sentinelTime)

        $lockErrCode = ''
        $lockErrMsg = ''
        try {
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1 -FileLockTimeoutMs 800
        } catch {
            $lockErrCode = Get-CampusInstallErrorCode $_
            $lockErrMsg = $_.Exception.Message
        }
        Assert-Equal 'persistent DLL lock throws PROCESS_OR_FILE_IN_USE' 'PROCESS_OR_FILE_IN_USE' $lockErrCode
        Assert-Equal 'persistent DLL lock names locked file in Chinese message' $true ($lockErrMsg.Contains('CampusNetwork.Core.dll'))
        Assert-Equal 'pre-overwrite lock check left 1st file untouched' $sentinelTime ([IO.File]::GetLastWriteTimeUtc($firstFilePath))
        Assert-Equal 'failed upgrade preserved personal-keep.txt (no destructive wipe)' 'never-wipe-me' ([IO.File]::ReadAllText((Join-Path $procRoot1 'personal-keep.txt')))

        # Wait up to 8s for restored Worker process to appear
        $restoredDeadline = [DateTime]::UtcNow.AddSeconds(8)
        $afterScan = $null
        while ([DateTime]::UtcNow -lt $restoredDeadline) {
            $afterScan = Get-CampusOwnedProcesses -RootPath $procRoot1
            if ($afterScan.Worker.Count -eq 1) { break }
            Start-Sleep -Milliseconds 150
        }
        Assert-Equal 'failed upgrade restored previously running Worker' 1 $afterScan.Worker.Count
    } finally {
        if ($null -ne $persistHolder -and -not $persistHolder.HasExited) { try { $persistHolder.Kill(); $null = $persistHolder.WaitForExit(3000) } catch { } }
        if (-not $liveUpgWorker.HasExited) { try { $liveUpgWorker.Kill() } catch { } }
        $null = Stop-CampusOwnedProcesses -RootPath $procRoot1
    }

    # 4. ReadOnly / AccessDenied file while originally stopped & disabled task -> fails closed, keeps task Disabled & starts ZERO processes
    $roTasks = @{}
    $roTaskKey = '\ahucampushelper'
    $roTasks[$roTaskKey] = [pscustomobject]@{
        TaskPath = '\'; TaskName = 'AHUCampusHelper'
        Principal = [pscustomobject]@{ UserId = $liveShortUser; GroupId = ''; RunLevel = 'Limited'; LogonType = 'Interactive' }
        Actions = @([pscustomobject]@{ Execute = $ps51Sys32; Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $procRoot1 'Login.ps1') + '"'); WorkingDirectory = '' })
        Settings = [pscustomobject]@{ Enabled = 'False' }
    }
    $roTaskProvider = [pscustomobject]@{
        GetTask = { param($n, $p) [pscustomobject]@{ QueryFailed = $false; ErrorMessage = ''; Tasks = @($roTasks[($p + $n).ToLowerInvariant()]) } }.GetNewClosure()
        RegisterTask = { param($n, $p, $e, $a, $u) }.GetNewClosure()
        RegisterTaskXml = { param($n, $p, $x) }.GetNewClosure()
        UnregisterTask = { param($n, $p) }.GetNewClosure()
        EnableTask = { param($n, $p) $roTasks[($p + $n).ToLowerInvariant()].Settings.Enabled = 'True' }.GetNewClosure()
        DisableTask = { param($n, $p) $roTasks[($p + $n).ToLowerInvariant()].Settings.Enabled = 'False' }.GetNewClosure()
        ExportTask = { param($n, $p) ($roTasks[($p + $n).ToLowerInvariant()] | ConvertTo-Json -Depth 6) }.GetNewClosure()
    }
    $roTarget = Join-Path $procRoot1 'bin\x64\WebView2Loader.dll'
    Set-ItemProperty -LiteralPath $roTarget -Name IsReadOnly -Value $true
    try {
        Set-CampusInstallTestHooks -TaskProvider $roTaskProvider
        $roErrCode = ''
        try {
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1 -TaskName 'AHUCampusHelper' -RegisterTask -FileLockTimeoutMs 400
        } catch {
            $roErrCode = Get-CampusInstallErrorCode $_
        }
        Assert-Equal 'ReadOnly target throws ACCESS_DENIED_OR_ELEVATED' 'ACCESS_DENIED_OR_ELEVATED' $roErrCode
        Assert-Equal 'originally Disabled task kept Disabled after failed upgrade' 'False' $roTasks[$roTaskKey].Settings.Enabled
        $postRoProcs = Get-CampusOwnedProcesses -RootPath $procRoot1
        Assert-Equal 'originally stopped state preserved (0 processes started on failure)' 0 $postRoProcs.TotalCount
    } finally {
        Reset-CampusInstallTestHooks
        Set-ItemProperty -LiteralPath $roTarget -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
    }

    # 5. Mid-transaction fault rollback (AfterCopyFaultHook) & Concurrent Install Mutex guard
    $sentinelLoginPath = Join-Path $procRoot1 'Login.ps1'
    $origLoginText = [IO.File]::ReadAllText($sentinelLoginPath, [Text.Encoding]::UTF8)
    $customOldLoginText = "# SENTINEL_OLD_LOGIN`r`n" + $origLoginText
    [IO.File]::WriteAllText($sentinelLoginPath, $customOldLoginText, [Text.UTF8Encoding]::new($true))
    try {
        Set-CampusInstallTestHooks -AfterCopyFaultHook { param($r) throw 'SimulatedMidTransactionFailure' }
        $midThrew = $false
        try {
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1
        } catch { $midThrew = $true }
        Assert-Equal 'mid-transaction fault threw' $true $midThrew
        Assert-Equal 'non-destructive rollback restored overwritten Login.ps1 content' $customOldLoginText ([IO.File]::ReadAllText($sentinelLoginPath, [Text.Encoding]::UTF8))
        Assert-Equal 'non-destructive rollback preserved personal-keep.txt' 'never-wipe-me' ([IO.File]::ReadAllText((Join-Path $procRoot1 'personal-keep.txt')))
    } finally {
        Reset-CampusInstallTestHooks
    }

    # Concurrent Install Mutex held by external process -> fails immediately with INSTALL_CONCURRENT_BUSY
    $normProcRoot1 = [IO.Path]::GetFullPath($procRoot1).TrimEnd('\')
    $rawMutexKey = ($liveSid.ToLowerInvariant() + '|' + $normProcRoot1.ToLowerInvariant())
    $shaM = [Security.Cryptography.SHA256]::Create()
    try {
        $mHex = [BitConverter]::ToString($shaM.ComputeHash([Text.Encoding]::UTF8.GetBytes($rawMutexKey))).Replace('-', '').Substring(0, 24)
    } finally { $shaM.Dispose() }
    $instMutexName = 'Local\AHUCampusHelper-Install-' + $mHex
    $mutexHoldScript = Join-Path $testRoot 'Hold-InstallMutex.ps1'
    $mutexReadyFile = Join-Path $testRoot 'install-mutex.ready'
    [IO.File]::WriteAllText($mutexHoldScript, @'
param([string]$MutexName, [string]$ReadyFile)
$m = [Threading.Mutex]::new($false, $MutexName)
$owned = $m.WaitOne(2000)
try {
    [IO.File]::WriteAllText($ReadyFile, 'HELD')
    Start-Sleep -Seconds 15
} finally {
    if ($owned) { $m.ReleaseMutex() }
    $m.Dispose()
}
'@, [Text.UTF8Encoding]::new($false))
    $mHolder = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $mutexHoldScript,
        '-MutexName', $instMutexName, '-ReadyFile', $mutexReadyFile)
    try {
        $mWait = [DateTime]::UtcNow.AddSeconds(5)
        while ([DateTime]::UtcNow -lt $mWait -and -not [IO.File]::Exists($mutexReadyFile)) { Start-Sleep -Milliseconds 30 }
        $busyCode = ''
        try {
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $procRoot1 -InstallMutexWaitMs 250
        } catch { $busyCode = Get-CampusInstallErrorCode $_ }
        Assert-Equal 'concurrent install mutex blocks with INSTALL_CONCURRENT_BUSY' 'INSTALL_CONCURRENT_BUSY' $busyCode
    } finally {
        if (-not $mHolder.HasExited) { try { $mHolder.Kill(); $null = $mHolder.WaitForExit(3000) } catch { } }
    }

    # =========================================================================
    # Stage 2C: Source-Tree & Incomplete Package Detection, Stable Exit Codes, Launch Choice & Input Whitespace Trimming
    # =========================================================================
    # 1. Source tree detection (Code -> Download ZIP / Source code layout) -> ExitCode 10, zero changes
    $fakeSourceRepo = Join-Path $testRoot 'AHU-Campus-Helper-Windows-main'
    New-Item -ItemType Directory -Path (Join-Path $fakeSourceRepo 'src\Tray') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $fakeSourceRepo 'release\scripts') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $fakeSourceRepo 'Package-Release.ps1'), '# source marker', [Text.UTF8Encoding]::new($false))
    Copy-Item -LiteralPath (Join-Path (Join-Path $repoRoot 'release') $fnInstallCmd) -Destination (Join-Path (Join-Path $fakeSourceRepo 'release') $fnInstallCmd) -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\scripts\Install-Release.ps1') -Destination (Join-Path $fakeSourceRepo 'release\scripts\Install-Release.ps1') -Force

    $fakeSrcLad = Join-Path $testRoot 'lad-src-guard'
    New-Item -ItemType Directory -Path $fakeSrcLad -Force | Out-Null
    $srcTreeRes = Invoke-IsolatedReleaseScript -ScriptFile (Join-Path $fakeSourceRepo 'release\scripts\Install-Release.ps1') `
        -ScriptArgs @('-Quiet') -StdInLines '' -FakeLocalAppData $fakeSrcLad
    Assert-Equal 'source tree Install-Release exits with code 10' 10 $srcTreeRes.ExitCode
    Assert-Equal 'source tree emits SOURCE_TREE_DETECTED token' $true ($srcTreeRes.StdOut.Contains('SOURCE_TREE_DETECTED'))
    Assert-Equal 'source tree guides to releases/latest URL' $true ($srcTreeRes.StdOut.Contains('https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest'))
    Assert-Equal 'source tree warns against Code Download ZIP and Source code' $true ($srcTreeRes.StdOut.Contains('Download ZIP') -and $srcTreeRes.StdOut.Contains('Source code'))
    Assert-Equal 'source tree creates zero install directories' $false ([IO.Directory]::Exists((Join-Path $fakeSrcLad 'AHUCampusHelper')))

    # 2. Incomplete extraction detection (both missing payload DLL -> ExitCode 11, and unextracted install.cmd alone -> ExitCode 11)
    $incompletePkg = Join-Path $testRoot 'incomplete-pkg'
    Copy-Item -LiteralPath $miniPkg -Destination $incompletePkg -Recurse -Force
    Remove-Item -LiteralPath (Join-Path $incompletePkg 'payload\bin\x64\WebView2Loader.dll') -Force
    $incRes = Invoke-IsolatedReleaseScript -ScriptFile (Join-Path $incompletePkg 'scripts\Install-Release.ps1') `
        -ScriptArgs @('-Quiet') -StdInLines '' -FakeLocalAppData $fakeSrcLad
    Assert-Equal 'incomplete package Install-Release exits with code 11' 11 $incRes.ExitCode
    Assert-Equal 'incomplete package emits INCOMPLETE_RELEASE_PACKAGE token' $true ($incRes.StdOut.Contains('INCOMPLETE_RELEASE_PACKAGE'))
    Assert-Equal 'incomplete package identifies missing WebView2Loader.dll' $true ($incRes.StdOut.Contains('WebView2Loader.dll'))
    Assert-Equal 'incomplete package creates zero install directories' $false ([IO.Directory]::Exists((Join-Path $fakeSrcLad 'AHUCampusHelper')))

    $aloneCmdDir = Join-Path $testRoot 'zip-preview-alone'
    New-Item -ItemType Directory -Path $aloneCmdDir -Force | Out-Null
    $aloneCmdFile = Join-Path $aloneCmdDir $fnInstallCmd
    Copy-Item -LiteralPath (Join-Path (Join-Path $repoRoot 'release') $fnInstallCmd) -Destination $aloneCmdFile -Force
    $cmdPsi = New-Object Diagnostics.ProcessStartInfo
    $cmdPsi.FileName = Join-Path $env:WINDIR 'System32\cmd.exe'
    $cmdPsi.Arguments = '/c ""' + $aloneCmdFile + '" -Quiet"'
    $cmdPsi.UseShellExecute = $false
    $cmdPsi.CreateNoWindow = $true
    $cmdPsi.RedirectStandardOutput = $true
    $cmdProc = [Diagnostics.Process]::Start($cmdPsi)
    $cmdOut = $cmdProc.StandardOutput.ReadToEnd()
    $null = $cmdProc.WaitForExit(10000)
    Assert-Equal 'unextracted alone install.cmd exits with code 11' 11 $cmdProc.ExitCode
    Assert-Equal 'unextracted alone install.cmd guides to releases/latest' $true ($cmdOut.Contains('releases/latest'))

    # 3. Install-Release.ps1 non-interactive error exit codes (14 on ReadOnly access denied)
    Set-ItemProperty -LiteralPath $roTarget -Name IsReadOnly -Value $true
    try {
        $roRelRes = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
            -ScriptArgs @('-InstallRoot', $procRoot1, '-Quiet', '-NoLaunch') -StdInLines '' -FakeLocalAppData $fakeSrcLad
        Assert-Equal 'Install-Release returns exit code 14 on ACCESS_DENIED_OR_ELEVATED' 14 $roRelRes.ExitCode
        Assert-Equal 'Install-Release prints ACCESS_DENIED_OR_ELEVATED token' $true ($roRelRes.StdOut.Contains('ACCESS_DENIED_OR_ELEVATED'))
    } finally {
        Set-ItemProperty -LiteralPath $roTarget -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
    }

    # 4. Success respects NoLaunch choice even when Worker was running prior to upgrade
    Remove-Item -LiteralPath (Join-Path $procRoot1 'worker-state.json') -Force -ErrorAction SilentlyContinue
    $choiceWorker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -WorkingDirectory $procRoot1 -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $procRoot1 'Worker.ps1'))
    try {
        $cwWait = [DateTime]::UtcNow.AddSeconds(12)
        while ([DateTime]::UtcNow -lt $cwWait -and -not [IO.File]::Exists((Join-Path $procRoot1 'worker-state.json'))) { Start-Sleep -Milliseconds 80 }
        $upgNoLaunchRes = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
            -ScriptArgs @('-InstallRoot', $procRoot1, '-Quiet', '-NoLaunch') -StdInLines '' -FakeLocalAppData $fakeSrcLad
        Assert-Equal 'upgrade with -NoLaunch exits 0' 0 $upgNoLaunchRes.ExitCode
        Assert-Equal 'prior Worker stopped during upgrade' $true $choiceWorker.HasExited
        $postUpgScan = Get-CampusOwnedProcesses -RootPath $procRoot1
        Assert-Equal 'successful upgrade respected -NoLaunch (0 processes running)' 0 $postUpgScan.TotalCount
    } finally {
        if (-not $choiceWorker.HasExited) { try { $choiceWorker.Kill() } catch { } }
        $null = Stop-CampusOwnedProcesses -RootPath $procRoot1
    }

    # 5. Interactive prompts with leading & trailing whitespace + uncompromised shortcut security
    $wsLad = Join-Path $testRoot 'lad-whitespace'
    $wsDesk = Join-Path $testRoot 'ws-desk'
    $wsStart = Join-Path $testRoot 'ws-start'
    New-Item -ItemType Directory -Path $wsLad -Force | Out-Null
    New-Item -ItemType Directory -Path $wsDesk -Force | Out-Null

    $resWsCancel = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $wsDesk, '-StartMenuDirectory', $wsStart) `
        -StdInLines ("   q   `r`n") -FakeLocalAppData $wsLad
    Assert-Equal 'whitespace-padded "   q   " cancels cleanly exit 0' 0 $resWsCancel.ExitCode
    Assert-Equal 'whitespace-padded cancel created no install dir' $false ([IO.Directory]::Exists((Join-Path $wsLad 'AHUCampusHelper')))

    $resWsNoDesk = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $wsDesk, '-StartMenuDirectory', $wsStart) `
        -StdInLines ("  1  `r`n  n  `r`n  n  `r`n  n  `r`n  n  `r`n") -FakeLocalAppData $wsLad
    Assert-Equal 'whitespace-padded interactive install exit 0' 0 $resWsNoDesk.ExitCode
    Assert-Equal 'whitespace-padded "  1  " installed AHUCampusHelper' $true ([IO.Directory]::Exists((Join-Path $wsLad 'AHUCampusHelper')))
    Assert-Equal 'whitespace-padded "  n  " respected unchecked Desktop shortcut' $false ([IO.File]::Exists((Join-Path $wsDesk $expectedShortcutName)))
    Assert-Equal 'whitespace-padded install still created StartMenu shortcut' $true ([IO.File]::Exists((Join-Path $wsStart $expectedShortcutName)))

    # Place a foreign shortcut in $wsDesk and re-run with whitespace-padded "  Y  " -> foreign shortcut MUST NOT be overwritten
    $wshWs = New-Object -ComObject WScript.Shell
    try {
        $fSc = $wshWs.CreateShortcut((Join-Path $wsDesk $expectedShortcutName))
        $fSc.TargetPath = Join-Path $env:WINDIR 'System32\notepad.exe'
        $fSc.Save()
    } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($wshWs) }
    $fBytesBefore = [IO.File]::ReadAllBytes((Join-Path $wsDesk $expectedShortcutName))
    $resWsForeignKeep = Invoke-IsolatedReleaseScript -ScriptFile $installScript `
        -ScriptArgs @('-DesktopDirectory', $wsDesk, '-StartMenuDirectory', $wsStart) `
        -StdInLines ("  1  `r`n  Y  `r`n  n  `r`n  n  `r`n  n  `r`n") -FakeLocalAppData $wsLad
    Assert-Equal 'whitespace-padded "  Y  " over foreign shortcut exit 0' 0 $resWsForeignKeep.ExitCode
    Assert-Equal 'shortcut security not relaxed: foreign Desktop lnk preserved byte-for-byte' $true ([System.Linq.Enumerable]::SequenceEqual($fBytesBefore, [IO.File]::ReadAllBytes((Join-Path $wsDesk $expectedShortcutName))))

    # README first-screen & Agent guidance contract check
    $readmeRaw = [IO.File]::ReadAllText((Join-Path $repoRoot 'README.md'), [Text.Encoding]::UTF8)
    Assert-Equal 'README contains official releases/latest URL' $true ($readmeRaw.Contains('https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest'))
    Assert-Equal 'README warns against Code Download ZIP and Source code' $true ($readmeRaw.Contains('Download ZIP') -and $readmeRaw.Contains('Source code'))
    Assert-Equal 'README provides discoverable AI Agent SHA-256 & non-prerelease spec' $true ($readmeRaw.Contains('AI Agent') -and $readmeRaw.Contains('prerelease') -and $readmeRaw.Contains('.sha256') -and $readmeRaw.Contains('SOURCE_TREE_DETECTED'))

    # =========================================================================
    # Stage 3A: Custom Target Path Resolution, No Double-Nesting, Parent ACL Protection,
    #           Protected/Reparse/Traversal/Unowned/Space Safety & Zero-Trust Manifest
    # =========================================================================
    $s3Base = Join-Path $testRoot ([regex]::Unescape('s3-\u81ea\u9009 \u8def\u5f84'))
    New-Item -ItemType Directory -Path $s3Base -Force | Out-Null

    $parentCn = Join-Path $s3Base ([regex]::Unescape('\u8f6f\u4ef6 \u76ee\u5f55'))
    New-Item -ItemType Directory -Path $parentCn -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $parentCn 'sibling-keep.txt'), 'keep-parent-sibling', [Text.UTF8Encoding]::new($false))
    $parentSddlBefore = (Get-Acl -LiteralPath $parentCn).Sddl

    $expectedDedicated = Join-Path $parentCn 'AHU-Campus-Helper-Windows'
    Assert-Equal 'Resolve-CampusInstallTargetPath appends dedicated folder' $expectedDedicated (Resolve-CampusInstallTargetPath -SelectedPath $parentCn)
    Assert-Equal 'Resolve-CampusInstallTargetPath avoids double nesting when dedicated folder chosen' $expectedDedicated (Resolve-CampusInstallTargetPath -SelectedPath $expectedDedicated)
    Assert-Equal 'Resolve-CampusInstallTargetPath drive root appends dedicated folder' 'C:\AHU-Campus-Helper-Windows' (Resolve-CampusInstallTargetPath -SelectedPath 'C:\')

    # Protected, traversal, UNC, device name, overlap, reparse point, low space, and unowned conflict checks
    Assert-Equal 'path safety rejects drive root directly' $false (Test-CampusInstallPathSafety -RootPath 'C:\').Valid
    Assert-Equal 'path safety rejects Program Files' $false (Test-CampusInstallPathSafety -RootPath (Join-Path $env:ProgramFiles 'AHU-Campus-Helper-Windows')).Valid
    Assert-Equal 'path safety rejects Windows directory' $false (Test-CampusInstallPathSafety -RootPath (Join-Path $env:WINDIR 'AHU-Campus-Helper-Windows')).Valid
    Assert-Equal 'path safety rejects bare USERPROFILE root' $false (Test-CampusInstallPathSafety -RootPath $env:USERPROFILE).Valid
    Assert-Equal 'path safety rejects bare LOCALAPPDATA root' $false (Test-CampusInstallPathSafety -RootPath $env:LOCALAPPDATA).Valid
    Assert-Equal 'path safety rejects directory traversal ..' $false (Test-CampusInstallPathSafety -RootPath ($parentCn + '\..\AHU-Campus-Helper-Windows')).Valid
    Assert-Equal 'path safety rejects UNC path' $false (Test-CampusInstallPathSafety -RootPath '\\server\share\AHU-Campus-Helper-Windows').Valid
    Assert-Equal 'path safety rejects reserved device name CON' $false (Test-CampusInstallPathSafety -RootPath (Join-Path $parentCn 'CON\AHU-Campus-Helper-Windows')).Valid
    Assert-Equal 'path safety rejects overlap with SourceRoot' $false (Test-CampusInstallPathSafety -RootPath (Join-Path $repoRoot 'src\sub') -SourceRoot (Join-Path $repoRoot 'src')).Valid
    Assert-Equal 'path safety rejects overlap with PackageRoot' $false (Test-CampusInstallPathSafety -RootPath (Join-Path $miniPkg 'nested') -PackageRoot $miniPkg).Valid
    Assert-Equal 'path safety rejects overlap with MigrateFromRoot' $false (Test-CampusInstallPathSafety -RootPath (Join-Path $expectedDedicated 'sub') -MigrateFromRoot $expectedDedicated).Valid

    # Real NTFS directory junction (reparse point) rejection
    $juncRealTarget = Join-Path $s3Base 'junc-real-target'
    $juncLinkParent = Join-Path $s3Base 'junc-link-parent'
    New-Item -ItemType Directory -Path $juncRealTarget -Force | Out-Null
    $null = & cmd.exe /c ('mklink /J "' + $juncLinkParent + '" "' + $juncRealTarget + '"') 2>&1
    if ([IO.Directory]::Exists($juncLinkParent)) {
        $juncSafety = Test-CampusInstallPathSafety -RootPath (Join-Path $juncLinkParent 'AHU-Campus-Helper-Windows')
        Assert-Equal 'path safety rejects NTFS junction ancestor' $false $juncSafety.Valid
        Assert-Equal 'path safety junction error code ACCESS_DENIED_OR_ELEVATED' 'ACCESS_DENIED_OR_ELEVATED' $juncSafety.Code
        & cmd.exe /c ('rmdir "' + $juncLinkParent + '"') | Out-Null
    }

    # Insufficient disk space check via hook
    try {
        Set-CampusInstallTestHooks -FreeSpaceBytesOverride 1048576L
        $lowSpace = Test-CampusInstallPathSafety -RootPath $expectedDedicated -SourceRoot (Join-Path $repoRoot 'src')
        Assert-Equal 'path safety rejects insufficient disk space' $false $lowSpace.Valid
        Assert-Equal 'path safety low disk space code PREREQUISITE_OR_CREDENTIAL_ERROR' 'PREREQUISITE_OR_CREDENTIAL_ERROR' $lowSpace.Code
    } finally {
        Reset-CampusInstallTestHooks
    }

    # Non-empty unowned directory conflict check -> refuses takeover, preserves unrelated files
    $unownedBusyDir = Join-Path $s3Base 'unowned-existing-folder'
    New-Item -ItemType Directory -Path $unownedBusyDir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $unownedBusyDir 'user-photo.dat'), 'precious-user-data', [Text.UTF8Encoding]::new($false))
    $unownedSafety = Test-CampusInstallPathSafety -RootPath $unownedBusyDir
    Assert-Equal 'path safety rejects non-empty unowned directory' $false $unownedSafety.Valid
    Assert-Equal 'path safety unowned code OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $unownedSafety.Code
    $unownedInstallCode = ''
    try {
        $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $unownedBusyDir
    } catch {
        $unownedInstallCode = Get-CampusInstallErrorCode $_
    }
    Assert-Equal 'Install-CampusAutoLogin refuses non-empty unowned root' 'OWNERSHIP_CONFLICT' $unownedInstallCode
    Assert-Equal 'unowned directory user-photo.dat untouched' 'precious-user-data' ([IO.File]::ReadAllText((Join-Path $unownedBusyDir 'user-photo.dat')))
    Assert-Equal 'unowned directory received zero Campus files' $false ([IO.File]::Exists((Join-Path $unownedBusyDir 'Worker.ps1')))

    # Install via -ParentDirectory into Chinese+space parent: protects parent ACL & sibling file, sets private DACL on dedicated child, writes valid manifest
    $s3CustomInst = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -ParentDirectory $parentCn -PackageRoot $miniPkg
    Assert-Equal 'ParentDirectory install succeeded' $true $s3CustomInst.Installed
    Assert-Equal 'ParentDirectory resolved dedicated child folder' $expectedDedicated $s3CustomInst.RootPath
    Assert-Equal 'ParentDirectory SDDL unchanged after install' $parentSddlBefore ((Get-Acl -LiteralPath $parentCn).Sddl)
    Assert-Equal 'ParentDirectory sibling file untouched' 'keep-parent-sibling' ([IO.File]::ReadAllText((Join-Path $parentCn 'sibling-keep.txt')))
    Assert-Equal 'dedicated child folder has compliant private DACL' $true (Test-CampusDirectoryAclCompliant -Path $expectedDedicated)

    # Co-located CampusPortal WebView2 self-test runs cleanly inside custom root and leaves no leftover cache folder
    $portalCustomOut = & (Join-Path $expectedDedicated 'bin\CampusPortal.exe') '-SelfTest'
    Assert-Equal 'custom-root CampusPortal -SelfTest exit 0' 0 $LASTEXITCODE
    Assert-Equal 'custom-root CampusPortal output' 'Submitted,Accepted' ($portalCustomOut -join ',')
    Assert-Equal 'custom-root temporary cache folder cleaned after exit' $false ([IO.Directory]::Exists((Join-Path $expectedDedicated 'cache')))

    # Zero-trust install-manifest.json verification & tamper/traversal defense
    $manValid = Read-CampusInstallManifest -RootPath $expectedDedicated
    Assert-Equal 'install-manifest.json exists and valid' $true ($manValid.Exists -and $manValid.Valid)
    $manRawPath = Join-Path $expectedDedicated 'install-manifest.json'
    $manOriginalText = [IO.File]::ReadAllText($manRawPath, [Text.Encoding]::UTF8)

    # Tamper 1: hash mismatch
    $manTamperHash = $manOriginalText | ConvertFrom-Json
    $manTamperHash.appVersion = '9.9.9'
    [IO.File]::WriteAllText($manRawPath, ($manTamperHash | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    Assert-Equal 'manifest rejects tampered integritySha256' 'IntegrityHashMismatch' (Read-CampusInstallManifest -RootPath $expectedDedicated).Reason

    # Tamper 2: path traversal & unauthorized personal file injection (even with recomputed digest!)
    $outsideVictim = Join-Path $parentCn 'outside-victim.txt'
    $insidePersonal = Join-Path $expectedDedicated 'my-thesis.docx'
    [IO.File]::WriteAllText($outsideVictim, 'do-not-delete-outside', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($insidePersonal, 'do-not-delete-personal', [Text.UTF8Encoding]::new($false))

    $manForgedTraversal = $manOriginalText | ConvertFrom-Json
    $manForgedTraversal.managedFiles += [pscustomobject]@{ relativePath = '..\outside-victim.txt'; sha256 = ('a' * 64); category = 'payload' }
    Assert-Equal 'manifest validator blocks .. traversal entry' $false (Test-CampusInstallManifest -Manifest $manForgedTraversal -ExpectedRoot $expectedDedicated).Valid

    $manForgedArbitrary = $manOriginalText | ConvertFrom-Json
    $manForgedArbitrary.managedFiles += [pscustomobject]@{ relativePath = 'my-thesis.docx'; sha256 = ('b' * 64); category = 'userData' }
    Assert-Equal 'manifest validator blocks non-whitelisted personal file' 'UnauthorizedManifestFile:my-thesis.docx' (Test-CampusInstallManifest -Manifest $manForgedArbitrary -ExpectedRoot $expectedDedicated).Reason
    [IO.File]::WriteAllText($manRawPath, ($manForgedArbitrary | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

    Uninstall-CampusAutoLogin -RootPath $expectedDedicated
    Assert-Equal 'forged manifest NEVER authorizes deleting outside file' 'do-not-delete-outside' ([IO.File]::ReadAllText($outsideVictim))
    Assert-Equal 'forged manifest NEVER authorizes deleting personal file in root' 'do-not-delete-personal' ([IO.File]::ReadAllText($insidePersonal))
    Remove-Item -LiteralPath $insidePersonal -Force
    Remove-Item -LiteralPath $expectedDedicated -Recurse -Force -ErrorAction SilentlyContinue

    # =========================================================================
    # Stage 3B: Existing Installation Discovery, Migration Pre-Flight, Multi-Account DPAPI,
    #           Stale Command Exclusion, Copy-Lock & Post-Switch Rollback, and Windows App Registry
    # =========================================================================
    $s3MockDir = Join-Path $s3Base 'mock-state'
    $s3FakeLad = Join-Path $s3Base 'fake-localappdata'
    $s3DeskDir = Join-Path $s3Base 'mock-desktop'
    $s3StartDir = Join-Path $s3Base 'mock-startmenu'
    New-Item -ItemType Directory -Path $s3MockDir, $s3FakeLad, $s3DeskDir, $s3StartDir -Force | Out-Null

    $prevMockEnv = $env:CAMPUS_INSTALL_MOCK_STATE_DIR
    $prevLadEnv = $env:LOCALAPPDATA
    try {
        $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s3MockDir
        $env:LOCALAPPDATA = $s3FakeLad

        # Seed legacy CampusAutoLogin AND Stage 1/2 default AHUCampusHelper
        $legacySeedRoot = Join-Path $s3FakeLad 'CampusAutoLogin'
        $oldDefaultRoot = Join-Path $s3FakeLad 'AHUCampusHelper'
        $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $legacySeedRoot -TaskName 'CampusAutoLogin' -RunValueName 'CampusAutoLoginTray' -RegisterTask
        $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $oldDefaultRoot -PackageRoot $miniPkg `
            -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
            -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
            -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir

        # Populate multi-account DPAPI credential.xml (2 accounts, switch default to second account!), wifi-target.bin, custom config, auth-record, logs, stale command.json, and personal file
        $credPathOld = Join-Path $oldDefaultRoot 'credential.xml'
        $secAcc1 = ConvertTo-SecureString 'PrimaryPass#11' -AsPlainText -Force
        $secAcc2 = ConvertTo-SecureString 'SecondDefaultPass#22' -AsPlainText -Force
        $null = & (Join-Path $oldDefaultRoot 'Set-CampusCredential.ps1') -Operation Save -UserName '20240001' -Password $secAcc1 -CredentialPath $credPathOld
        $null = & (Join-Path $oldDefaultRoot 'Set-CampusCredential.ps1') -Operation Add -UserName '20240002' -Password $secAcc2 -CredentialPath $credPathOld -MakeDefault
        Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
        $s3WifiXml = [Text.Encoding]::UTF8.GetBytes('<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>AHU-Stage3-Synthetic-SSID</name></WLANProfile>')
        $s3WifiCipher = [Security.Cryptography.ProtectedData]::Protect($s3WifiXml, [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1'), [Security.Cryptography.DataProtectionScope]::CurrentUser)
        [IO.File]::WriteAllBytes((Join-Path $oldDefaultRoot 'wifi-target.bin'), $s3WifiCipher)
        [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'auth-record.json'), '{"schemaVersion":1,"attemptId":"","pending":false,"lastAttemptUtc":"","cooldownUntilUtc":"","credentialVersion":"","configVersion":"","outcome":"ConfirmedOnline","consecutiveFailures":0,"paused":false,"pauseCredentialVersion":"","lastReason":"Confirmed","clockRollbackCorrected":false}', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'campus-activity.log'), '{"timeUtc":"2026-12-27T00:00:00Z","component":"Activity","level":"Info","event":"Login","fields":{"status":"Accepted"}}' + "`r`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'campus-worker.log'), '{"timeUtc":"2026-12-27T00:00:00Z","component":"Worker","level":"Info","event":"Started","fields":{}}' + "`r`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'command.json'), '{"schemaVersion":1,"commandId":"stale-init","action":"Authenticate","targetInstanceId":"00000000000000000000000000000000"}', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'old-personal-keep.txt'), 'keep-in-old-root', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false,"checkIntervalSeconds":120,"reconnectWifi":true,"targetWifiProfile":"AHU-Stage3-Synthetic-SSID"},"app":{"startWithWindows":true,"loginScriptEnabled":true,"startWorkerOnLaunch":false,"closeToTray":true,"showNotifications":false,"uiRefreshIntervalSeconds":7},"logging":{"retentionDays":14,"maxFileSizeMb":5}}', [Text.UTF8Encoding]::new($false))

        # Discovery check
        $foundList = @(Find-CampusExistingInstallations -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir)
        Assert-Equal 'Find-CampusExistingInstallations finds modern + legacy installs' 2 $foundList.Count
        $discModern = $foundList | Where-Object { -not $_.IsLegacyCampusAutoLogin } | Select-Object -First 1
        $discLegacy = $foundList | Where-Object { $_.IsLegacyCampusAutoLogin } | Select-Object -First 1
        Assert-Equal 'discovered modern install root' $oldDefaultRoot $discModern.RootPath
        Assert-Equal 'discovered modern multi-account count 2' 2 $discModern.AccountCount
        Assert-Equal 'discovered modern default user 20240002' '20240002' $discModern.DefaultUserName
        Assert-Equal 'discovered legacy install requires explicit confirmation' $true ($discLegacy.IsLegacyCampusAutoLogin -and $discLegacy.RequiresExplicitConfirmation)

        # Migration Failure 1: Transient/Persistent IOException during file copy maps to PROCESS_OR_FILE_IN_USE (Neon Stage 2 Observation #2) & restores live Worker + Task XML (Observation #3)
        $migTargetParent = Join-Path $s3Base ([regex]::Unescape('D\u76d8 \u8fc1\u79fb \u76ee\u6807'))
        New-Item -ItemType Directory -Path $migTargetParent -Force | Out-Null
        $migTargetRoot = Join-Path $migTargetParent 'AHU-Campus-Helper-Windows'

        Remove-Item -LiteralPath (Join-Path $oldDefaultRoot 'worker-state.json') -Force -ErrorAction SilentlyContinue
        $migOldWorker = Start-Process -FilePath $ps51Exe -WindowStyle Hidden -PassThru -WorkingDirectory $oldDefaultRoot -ArgumentList (
            '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $oldDefaultRoot 'Worker.ps1') + '"'
        )
        try {
            $mwWait = [DateTime]::UtcNow.AddSeconds(12)
            while ([DateTime]::UtcNow -lt $mwWait -and -not [IO.File]::Exists((Join-Path $oldDefaultRoot 'worker-state.json'))) { Start-Sleep -Milliseconds 80 }

            Set-CampusInstallTestHooks -CopyFaultHook ({
                param($Src, $Dst, $Rel)
                if ($Rel -eq 'bin\CampusNetwork.Core.dll') {
                    throw [IO.IOException]::new('Simulated mid-copy sharing violation on CampusNetwork.Core.dll')
                }
            }.GetNewClosure())

            $copyLockCode = ''
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $migTargetRoot -MigrateFrom $oldDefaultRoot `
                    -PackageRoot $miniPkg -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                    -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                    -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir
            } catch {
                $copyLockCode = Get-CampusInstallErrorCode $_
            }
            Reset-CampusInstallTestHooks

            Assert-Equal 'mid-copy IOException maps to PROCESS_OR_FILE_IN_USE' 'PROCESS_OR_FILE_IN_USE' $copyLockCode
            Assert-Equal 'failed migration cleaned newly created target root' $false ([IO.Directory]::Exists($migTargetRoot))
            Assert-Equal 'failed migration kept target parent directory intact' $true ([IO.Directory]::Exists($migTargetParent))
            Assert-Equal 'failed migration kept old task owned & enabled' $true (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $oldDefaultRoot).Owned

            $restoreWait1 = [DateTime]::UtcNow.AddSeconds(8)
            while ([DateTime]::UtcNow -lt $restoreWait1 -and (Get-CampusOwnedProcesses -RootPath $oldDefaultRoot).Worker.Count -lt 1) { Start-Sleep -Milliseconds 120 }
            Assert-Equal 'failed migration restored previously running Worker in old root' 1 (Get-CampusOwnedProcesses -RootPath $oldDefaultRoot).Worker.Count

            # Migration Failure 2: Post-switch AfterSystemEntries fault -> rolls back Task XML, Run, Uninstall Registry, Shortcuts, and Target files!
            $env:CAMPUS_INSTALL_MOCK_FAULT_STAGE = 'AfterSystemEntries'
            $postSwitchThrew = $false
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $migTargetRoot -MigrateFrom $oldDefaultRoot `
                    -PackageRoot $miniPkg -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                    -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                    -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir
            } catch {
                $postSwitchThrew = $true
            } finally {
                $env:CAMPUS_INSTALL_MOCK_FAULT_STAGE = $null
            }
            Assert-Equal 'AfterSystemEntries fault threw' $true $postSwitchThrew
            Assert-Equal 'AfterSystemEntries rollback removed new target root' $false ([IO.Directory]::Exists($migTargetRoot))
            Assert-Equal 'AfterSystemEntries rollback restored Task to old root' $true (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $oldDefaultRoot).Owned
            Assert-Equal 'AfterSystemEntries rollback restored Desktop lnk to old root' $true (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $s3DeskDir $expectedShortcutName) -RootPath $oldDefaultRoot).Owned
            Assert-Equal 'AfterSystemEntries rollback restored Uninstall registry to old root' $oldDefaultRoot (([IO.File]::ReadAllText((Join-Path $s3MockDir 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper.InstallLocation)
            Assert-Equal 'AfterSystemEntries rollback kept old root program files' $true ([IO.File]::Exists((Join-Path $oldDefaultRoot 'Tray\CampusTray.exe')))

            $restoreWait2 = [DateTime]::UtcNow.AddSeconds(8)
            while ([DateTime]::UtcNow -lt $restoreWait2 -and (Get-CampusOwnedProcesses -RootPath $oldDefaultRoot).Worker.Count -lt 1) { Start-Sleep -Milliseconds 120 }

            # Plant an expired/stale command.json in $oldDefaultRoot right before successful migration to prove stale commands are never copied
            [IO.File]::WriteAllText((Join-Path $oldDefaultRoot 'command.json'), '{"schemaVersion":1,"commandId":"stale-before-mig","action":"Authenticate","targetInstanceId":"00000000000000000000000000000000"}', [Text.UTF8Encoding]::new($false))

            # Now execute successful migration from $oldDefaultRoot -> $migTargetRoot!
            $migOk = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $migTargetRoot -MigrateFrom $oldDefaultRoot `
                -PackageRoot $miniPkg -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir

            Assert-Equal 'migration succeeded' $true ($migOk.Installed -and $migOk.IsMigration)
            Assert-Equal 'migration zero old processes left running (no dual-active)' 0 (Get-CampusOwnedProcesses -RootPath $oldDefaultRoot).TotalCount
            Assert-Equal 'migration preserved personal file in old root' 'keep-in-old-root' ([IO.File]::ReadAllText((Join-Path $oldDefaultRoot 'old-personal-keep.txt')))
            Assert-Equal 'migration cleaned owned CampusTray.exe from old root' $false ([IO.File]::Exists((Join-Path $oldDefaultRoot 'Tray\CampusTray.exe')))
            Assert-Equal 'migration cleaned owned credential.xml from old root' $false ([IO.File]::Exists((Join-Path $oldDefaultRoot 'credential.xml')))
            Assert-Equal 'migration OldRootCleanupStatus reports preserved personal file' 'CleanedOwnedFilesPreservedPersonal' $migOk.OldRootCleanupStatus

            # Verify migrated multi-account DPAPI, default user, secondary user decryption, wifi-target, auth-record, logs, and exclusion of stale command.json!
            $migCredPath = Join-Path $migTargetRoot 'credential.xml'
            $migList = @(& (Join-Path $migTargetRoot 'Set-CampusCredential.ps1') -Operation List -CredentialPath $migCredPath)
            Assert-Equal 'migrated DPAPI default account is 20240002' '20240002' $migList[1]
            Assert-Equal 'migrated DPAPI secondary account is 20240001' '20240001' $migList[2]
            $readDef = & (Join-Path $migTargetRoot 'Set-CampusCredential.ps1') -Operation Read -SelectedUser '20240002' -CredentialPath $migCredPath
            $readSec = & (Join-Path $migTargetRoot 'Set-CampusCredential.ps1') -Operation Read -SelectedUser '20240001' -CredentialPath $migCredPath
            Assert-Equal 'migrated default account password decrypts' 'SecondDefaultPass#22' $readDef.GetNetworkCredential().Password
            Assert-Equal 'migrated secondary account password decrypts' 'PrimaryPass#11' $readSec.GetNetworkCredential().Password
            Assert-Equal 'migrated wifi-target.bin preserved' $true ([Linq.Enumerable]::SequenceEqual($s3WifiCipher, [IO.File]::ReadAllBytes((Join-Path $migTargetRoot 'wifi-target.bin'))))
            Assert-Equal 'migrated auth-record.json preserved' $true ([IO.File]::Exists((Join-Path $migTargetRoot 'auth-record.json')))
            Assert-Equal 'migrated campus-activity.log preserved' $true ([IO.File]::Exists((Join-Path $migTargetRoot 'campus-activity.log')))
            Assert-Equal 'migrated campus-worker.log preserved' $true ([IO.File]::Exists((Join-Path $migTargetRoot 'campus-worker.log')))
            Assert-Equal 'migration excluded stale command.json' $false ([IO.File]::Exists((Join-Path $migTargetRoot 'command.json')))
            Assert-Equal 'migration excluded stale worker-state.json' $false ([IO.File]::Exists((Join-Path $migTargetRoot 'worker-state.json')))

            # Verify all system entries switched to $migTargetRoot
            Assert-Equal 'scheduled task switched to migrated custom root' $true (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $migTargetRoot).Owned
            $mockRuns = [IO.File]::ReadAllText((Join-Path $s3MockDir 'run-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
            Assert-Equal 'Run entry switched to migrated custom root' $true (Test-CampusRunValueOwned $mockRuns.AHUCampusHelperTray $migTargetRoot)
            Assert-Equal 'Desktop lnk switched to migrated custom root' $true (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $s3DeskDir $expectedShortcutName) -RootPath $migTargetRoot).Owned
            Assert-Equal 'StartMenu app lnk switched to migrated custom root' $true (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $s3StartDir $expectedShortcutName) -RootPath $migTargetRoot).Owned
            $expectedUninstLnkName = Get-CampusUninstallShortcutName
            Assert-Equal 'StartMenu uninstall lnk switched to migrated custom root' $true (Test-CampusUninstallShortcutFileOwned -ShortcutPath (Join-Path $s3StartDir $expectedUninstLnkName) -RootPath $migTargetRoot).Owned

            # =========================================================================
            # Stage 3C: Windows Installed Apps Registration & Custom-Root Self-Uninstall
            # =========================================================================
            $mockUninstReg = ([IO.File]::ReadAllText((Join-Path $s3MockDir 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper
            Assert-Equal 'Windows Installed Apps entry owned by migrated custom root' $true (Test-CampusUninstallRegistryOwned -Entry $mockUninstReg -RootPath $migTargetRoot)
            Assert-Equal 'Windows Installed Apps DisplayVersion 1.0.23' '1.0.23' ([string]$mockUninstReg.DisplayVersion)
            Assert-Equal 'Windows Installed Apps InstallLocation exact' $migTargetRoot ([string]$mockUninstReg.InstallLocation)
            Assert-Equal 'Windows Installed Apps DisplayIcon points to CampusTray.exe,0' ((Join-Path $migTargetRoot 'Tray\CampusTray.exe') + ',0') ([string]$mockUninstReg.DisplayIcon)
            Assert-Equal 'Windows Installed Apps UninstallString uses direct GUI CampusSetup.exe' ('"' + (Join-Path $migTargetRoot 'CampusSetup.exe') + '" -Uninstall -InstallRoot "' + $migTargetRoot + '"') ([string]$mockUninstReg.UninstallString)

            # Execute actual QuietUninstallString command line from registered Windows Installed Apps entry!
            $qTokens = Split-CampusWindowsCommandLine ([string]$mockUninstReg.QuietUninstallString)
            $qExe = $qTokens[0]
            $qArgTail = ([string]$mockUninstReg.QuietUninstallString).Substring($qExe.Length + 2).Trim()
            $qPsi = [Diagnostics.ProcessStartInfo]::new($qExe, ($qArgTail + ' -DesktopDirectory "' + $s3DeskDir + '" -StartMenuDirectory "' + $s3StartDir + '" -RemoveLogs'))
            $qPsi.UseShellExecute = $false
            $qPsi.CreateNoWindow = $true
            $qPsi.WorkingDirectory = (Join-Path $env:WINDIR 'System32')
            $qPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s3MockDir
            $qPsi.RedirectStandardOutput = $true
            $qPsi.RedirectStandardError = $true
            $qProc = [Diagnostics.Process]::Start($qPsi)
            $null = $qProc.StandardOutput.ReadToEnd()
            $qErr = $qProc.StandardError.ReadToEnd()
            $null = $qProc.WaitForExit(30000)
            Assert-Equal ('QuietUninstallString self-uninstall exits 0 (err=' + $qErr.Trim() + ')') 0 $qProc.ExitCode
            Assert-Equal 'QuietUninstallString removed owned Desktop lnk' $false ([IO.File]::Exists((Join-Path $s3DeskDir $expectedShortcutName)))
            Assert-Equal 'QuietUninstallString removed owned StartMenu app lnk' $false ([IO.File]::Exists((Join-Path $s3StartDir $expectedShortcutName)))
            Assert-Equal 'QuietUninstallString removed owned StartMenu uninstall lnk' $false ([IO.File]::Exists((Join-Path $s3StartDir $expectedUninstLnkName)))
            Assert-Equal 'QuietUninstallString removed mock scheduled task' $false (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $migTargetRoot).Exists
            $uRegJsonAfter = if ([IO.File]::Exists((Join-Path $s3MockDir 'uninstall-registry.json'))) { [IO.File]::ReadAllText((Join-Path $s3MockDir 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json } else { $null }
            Assert-Equal 'QuietUninstallString removed mock Uninstall registry entry' $false ($null -ne $uRegJsonAfter -and $null -ne $uRegJsonAfter.PSObject.Properties['AHUCampusHelper'])
            Assert-Equal 'QuietUninstallString removed empty custom install root' $false ([IO.Directory]::Exists($migTargetRoot))
            Assert-Equal 'QuietUninstallString preserved user parent folder' $true ([IO.Directory]::Exists($migTargetParent))

            # Unowned registry/task/shortcut preservation & explicit Chinese notice during interactive uninstall of custom root B while system entries belong to custom root A
            $custRootA = Join-Path $s3Base 'custom-A\AHU-Campus-Helper-Windows'
            $custRootB = Join-Path $s3Base 'custom-B\AHU-Campus-Helper-Windows'
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $custRootB -PackageRoot $miniPkg
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $custRootA -PackageRoot $miniPkg `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir

            $uInterCmd = '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); & "' + (Join-Path $custRootB 'Uninstall-Release.ps1') + '" -InstallRoot "' + $custRootB + '" -DesktopDirectory "' + $s3DeskDir + '" -StartMenuDirectory "' + $s3StartDir + '"; exit $LASTEXITCODE'
            $uInterPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -ExecutionPolicy Bypass -Command "' + ($uInterCmd -replace '"', '\"') + '"'))
            $uInterPsi.UseShellExecute = $false
            $uInterPsi.CreateNoWindow = $true
            $uInterPsi.RedirectStandardInput = $true
            $uInterPsi.RedirectStandardOutput = $true
            $uInterPsi.RedirectStandardError = $true
            $uInterPsi.StandardOutputEncoding = [Text.Encoding]::UTF8
            $uInterPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s3MockDir
            $uInterProc = [Diagnostics.Process]::Start($uInterPsi)
            $uInterProc.StandardInput.Write("Y`r`nY`r`n")
            $uInterProc.StandardInput.Close()
            $uInterOut = $uInterProc.StandardOutput.ReadToEnd()
            $null = $uInterProc.WaitForExit(30000)
            Assert-Equal 'interactive uninstall of secondary root B exits 0' 0 $uInterProc.ExitCode
            Assert-Equal 'interactive uninstall removed root B' $false ([IO.Directory]::Exists($custRootB))
            Assert-Equal 'interactive uninstall preserved root A task' $true (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $custRootA).Owned
            Assert-Equal 'interactive uninstall preserved root A Desktop lnk' $true (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $s3DeskDir $expectedShortcutName) -RootPath $custRootA).Owned
            Assert-Equal 'interactive uninstall informed user of preserved entries in Chinese' $true ($uInterOut.Contains([regex]::Unescape('\u5f52\u5c5e\u4fdd\u62a4\u4fdd\u7559\u9879')))

            # Clean up root A before Stage 3D wizard tests
            Uninstall-CampusAutoLogin -RootPath $custRootA -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RemoveUninstallEntry -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir -RemoveLogs
            Uninstall-CampusAutoLogin -RootPath $legacySeedRoot -TaskName 'CampusAutoLogin' -RunValueName 'CampusAutoLoginTray' -RegisterTask -NoShortcuts -RemoveLogs
        } finally {
            if ($null -ne $migOldWorker -and -not $migOldWorker.HasExited) { try { $migOldWorker.Kill() } catch { } }
            $null = Stop-CampusOwnedProcesses -RootPath $oldDefaultRoot
            Reset-CampusInstallTestHooks
        }

        # =========================================================================
        # Stage 3D: Real WPF Setup Wizard (CampusSetup.exe) Controls, Journeys, Cancel & Rollback
        # =========================================================================
        $wizExe = Join-Path $miniPkg 'scripts\CampusSetup.exe'
        $wizSelfReport = Join-Path $s3Base 'wiz-selftest.json'
        $wizSelfPsi = [Diagnostics.ProcessStartInfo]::new($wizExe, (
            '-PackageRoot "' + $miniPkg + '" -DesktopDirectory "' + $s3DeskDir + '" -StartMenuDirectory "' + $s3StartDir +
            '" -MockStateDirectory "' + $s3MockDir + '" -SelfTest -ReportPath "' + $wizSelfReport + '"'
        ))
        $wizSelfPsi.UseShellExecute = $false
        $wizSelfPsi.EnvironmentVariables['LOCALAPPDATA'] = $s3FakeLad
        $wizSelfPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s3MockDir
        $wizSelfProc = [Diagnostics.Process]::Start($wizSelfPsi)
        $null = $wizSelfProc.WaitForExit(30000)
        Assert-Equal 'CampusSetup.exe -SelfTest exit 0' 0 $wizSelfProc.ExitCode
        $wizSelf = [IO.File]::ReadAllText($wizSelfReport, [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal 'WPF wizard packageValid true' $true ([bool]$wizSelf.packageValid)
        Assert-Equal 'WPF wizard embedded icon loaded' $true ([bool]$wizSelf.hasIcon)
        Assert-Equal 'WPF wizard Desktop default checked' $true ([bool]$wizSelf.desktopDefaultChecked)
        Assert-Equal 'WPF wizard StartMenu default checked' $true ([bool]$wizSelf.startMenuDefaultChecked)
        Assert-Equal 'WPF wizard Task default checked' $true ([bool]$wizSelf.taskDefaultChecked)
        Assert-Equal 'WPF wizard Run default unchecked' $false ([bool]$wizSelf.runDefaultChecked)
        Assert-Equal 'WPF wizard preview avoids double nesting' $true ([bool]$wizSelf.noDoubleNesting)

        # Wizard source-tree guard (ExitCode 10)
        $wizSrcReport = Join-Path $s3Base 'wiz-srctree.json'
        $wizSrcPsi = [Diagnostics.ProcessStartInfo]::new($wizExe, (
            '-PackageRoot "' + (Join-Path $repoRoot 'release') + '" -SelfTest -ReportPath "' + $wizSrcReport + '"'
        ))
        $wizSrcPsi.UseShellExecute = $false
        $wizSrcPsi.EnvironmentVariables['LOCALAPPDATA'] = $s3FakeLad
        $wizSrcPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s3MockDir
        $wizSrcProc = [Diagnostics.Process]::Start($wizSrcPsi)
        $null = $wizSrcProc.WaitForExit(30000)
        Assert-Equal 'CampusSetup.exe source-tree precheck exits 10' 10 $wizSrcProc.ExitCode
        $wizSrcJson = [IO.File]::ReadAllText($wizSrcReport, [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal 'CampusSetup.exe source-tree reports SOURCE_TREE_DETECTED' 'SOURCE_TREE_DETECTED' ([string]$wizSrcJson.packageErrorCode)

        function Invoke-RealWpfWizardJourney {
            param([hashtable]$Spec, [string]$Tag, [string]$FaultStage = '')
            $specFile = Join-Path $s3Base ('wiz-spec-' + $Tag + '.json')
            $repFile = Join-Path $s3Base ('wiz-rep-' + $Tag + '.json')
            [IO.File]::WriteAllText($specFile, ($Spec | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
            $psi = [Diagnostics.ProcessStartInfo]::new($wizExe, (
                '-PackageRoot "' + $miniPkg + '" -DesktopDirectory "' + $s3DeskDir + '" -StartMenuDirectory "' + $s3StartDir +
                '" -MockStateDirectory "' + $s3MockDir + '" -NoLaunch -AutomateScript "' + $specFile + '" -ReportPath "' + $repFile + '"'
            ))
            $psi.UseShellExecute = $false
            $psi.EnvironmentVariables['LOCALAPPDATA'] = $s3FakeLad
            $psi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s3MockDir
            if ($FaultStage) { $psi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_FAULT_STAGE'] = $FaultStage }
            $proc = [Diagnostics.Process]::Start($psi)
            $finished = $proc.WaitForExit(45000)
            if (-not $finished) {
                try { $proc.Kill() } catch { }
                throw ("WPF Wizard journey timed out: " + $Tag)
            }
            $repObj = if ([IO.File]::Exists($repFile)) { [IO.File]::ReadAllText($repFile, [Text.Encoding]::UTF8) | ConvertFrom-Json } else { $null }
            return [pscustomobject]@{ ExitCode = $proc.ExitCode; Report = $repObj }
        }

        # Journey 1: User Cancel on Config page -> exit 0, zero side effects
        $wizParent1 = Join-Path $s3Base ([regex]::Unescape('wiz-\u65b0\u88c5 \u7236\u76ee\u5f55'))
        New-Item -ItemType Directory -Path $wizParent1 -Force | Out-Null
        $jCancelCfg = Invoke-RealWpfWizardJourney -Tag 'cancel-config' -Spec @{
            mode = 'Fresh'; parentPath = $wizParent1; action = 'CancelOnConfig'
        }
        Assert-Equal 'WPF wizard CancelOnConfig exits 0' 0 $jCancelCfg.ExitCode
        Assert-Equal 'WPF wizard CancelOnConfig created no directory' $false ([IO.Directory]::Exists((Join-Path $wizParent1 'AHU-Campus-Helper-Windows')))
        Assert-Equal 'WPF wizard clean machine hides InPlace radio' $false ([bool]$jCancelCfg.Report.initialDetectedInPlaceVisible)
        Assert-Equal 'WPF wizard clean machine hides Legacy radio' $false ([bool]$jCancelCfg.Report.initialDetectedLegacyVisible)

        # Journey 2: Fresh install into Chinese+space parent with custom option set (Desktop=false, StartMenu=true, Task=false, Run=true)
        $jFresh = Invoke-RealWpfWizardJourney -Tag 'fresh-custom' -Spec @{
            mode = 'Fresh'; parentPath = $wizParent1; desktopShortcut = $false; startMenuShortcut = $true
            registerTask = $false; startWithWindows = $true; launchAfterFinish = $false; action = 'Install'
        }
        $wizRoot1 = Join-Path $wizParent1 'AHU-Campus-Helper-Windows'
        Assert-Equal 'WPF wizard fresh custom install exits 0' 0 $jFresh.ExitCode
        Assert-Equal 'WPF wizard fresh custom reached Finish page' 'Finish' ([string]$jFresh.Report.finalPage)
        Assert-Equal 'WPF wizard fresh custom installed dedicated directory' $true ([IO.File]::Exists((Join-Path $wizRoot1 'Tray\CampusTray.exe')))
        Assert-Equal 'WPF wizard fresh custom respected unchecked Desktop' $false ([IO.File]::Exists((Join-Path $s3DeskDir $expectedShortcutName)))
        Assert-Equal 'WPF wizard fresh custom created StartMenu app & uninstall lnks' $true ([IO.File]::Exists((Join-Path $s3StartDir $expectedShortcutName)) -and [IO.File]::Exists((Join-Path $s3StartDir (Get-CampusUninstallShortcutName))))

        # Journey 3: Re-open WPF Wizard -> automatically discovers custom path, defaults to InPlace, preserves path AND options (Desktop=false, Task=false, Run=true)!
        $jInPlace = Invoke-RealWpfWizardJourney -Tag 'inplace-preserve' -Spec @{ action = 'Install' }
        Assert-Equal 'WPF wizard in-place upgrade exits 0' 0 $jInPlace.ExitCode
        Assert-Equal 'WPF wizard discovered existing custom install' $true ([bool]$jInPlace.Report.initialDetectedInPlaceVisible)
        Assert-Equal 'WPF wizard preserved custom path in preview' $wizRoot1 ([string]$jInPlace.Report.initialPreviewPath)
        Assert-Equal 'WPF wizard preserved unchecked Desktop option' $false ([bool]$jInPlace.Report.initialDesktopChecked)
        Assert-Equal 'WPF wizard preserved unchecked Task option' $false ([bool]$jInPlace.Report.initialTaskChecked)
        Assert-Equal 'WPF wizard preserved checked Run option' $true ([bool]$jInPlace.Report.initialRunChecked)

        # Journey 4: Mid-Progress User Cancellation during migration -> rolls back target, keeps $wizRoot1 & entries intact!
        $wizParent2 = Join-Path $s3Base ([regex]::Unescape('wiz-\u8fc1\u79fb \u65b0\u76ee\u5f55'))
        New-Item -ItemType Directory -Path $wizParent2 -Force | Out-Null
        $wizRoot2 = Join-Path $wizParent2 'AHU-Campus-Helper-Windows'
        $jCancelProg = Invoke-RealWpfWizardJourney -Tag 'cancel-progress' -Spec @{
            mode = 'Migrate'; parentPath = $wizParent2; action = 'CancelDuringProgress'
        }
        Assert-Equal 'WPF wizard mid-progress cancel exits 0' 0 $jCancelProg.ExitCode
        Assert-Equal 'WPF wizard mid-progress cancel flagged cancelled' $true ([bool]$jCancelProg.Report.cancelled)
        Assert-Equal 'WPF wizard mid-progress cancel rolled back target root' $false ([IO.Directory]::Exists($wizRoot2))
        Assert-Equal 'WPF wizard mid-progress cancel kept original install intact' $true ([IO.File]::Exists((Join-Path $wizRoot1 'Tray\CampusTray.exe')))

        # Journey 5: Unowned folder conflict disables Start button on Config page; Fault -> ErrorPage -> BackToConfig -> Retry Migration succeeds!
        $jBlockedConflict = Invoke-RealWpfWizardJourney -Tag 'blocked-unowned' -Spec @{
            mode = 'Migrate'; parentPath = $unownedBusyDir; action = 'ValidateOnly'
        }
        # Note: Selecting $unownedBusyDir appends \AHU-Campus-Helper-Windows unless $unownedBusyDir already ends in AHU-Campus-Helper-Windows; test exact dedicated collision!
        $unownedDedicatedCollision = Join-Path $s3Base 'collision-parent\AHU-Campus-Helper-Windows'
        New-Item -ItemType Directory -Path $unownedDedicatedCollision -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $unownedDedicatedCollision 'foreign.txt'), 'foreign', [Text.UTF8Encoding]::new($false))
        $jBlockedExact = Invoke-RealWpfWizardJourney -Tag 'blocked-exact-collision' -Spec @{
            mode = 'Migrate'; parentPath = (Join-Path $s3Base 'collision-parent'); action = 'Install'
        }
        Assert-Equal 'WPF wizard disables Start button on non-empty unowned target' $false ([bool]$jBlockedExact.Report.startButtonEnabled)
        Assert-Equal 'WPF wizard blocked unowned conflict exits 12' 12 $jBlockedExact.ExitCode

        $jFaultThenRetry = Invoke-RealWpfWizardJourney -Tag 'fault-then-retry' -FaultStage 'AfterCopy' -Spec @{
            mode = 'Migrate'; parentPath = $wizParent2; retryParentAfterError = $wizParent2; desktopShortcut = $true; action = 'Install'
        }
        Assert-Equal 'WPF wizard ErrorPage -> BackToConfig -> Retry Migration exits 0' 0 $jFaultThenRetry.ExitCode
        Assert-Equal 'WPF wizard retry migration reached Finish' 'Finish' ([string]$jFaultThenRetry.Report.finalPage)
        Assert-Equal 'WPF wizard retry migration showed From -> To preview banner' $true ([bool]$jFaultThenRetry.Report.migrationBannerVisible)
        Assert-Equal 'WPF wizard retry migration installed new root' $true ([IO.File]::Exists((Join-Path $wizRoot2 'Tray\CampusTray.exe')))
        Assert-Equal 'WPF wizard retry migration removed empty old root' $false ([IO.Directory]::Exists($wizRoot1))

        # Clean up $wizRoot2 and verify Legacy CampusAutoLogin explicit confirmation gate in WPF Wizard!
        Uninstall-CampusAutoLogin -RootPath $wizRoot2 -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RemoveUninstallEntry -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir -RemoveLogs

        $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $legacySeedRoot -TaskName 'CampusAutoLogin' -RunValueName 'CampusAutoLoginTray' -RegisterTask
        $jLegBlocked = Invoke-RealWpfWizardJourney -Tag 'legacy-unconfirmed' -Spec @{
            mode = 'LegacyMigrate'; parentPath = $wizParent1; legacyConfirm = $false; action = 'Install'
        }
        Assert-Equal 'WPF wizard blocks LegacyMigrate without explicit confirmation checkbox' $false ([bool]$jLegBlocked.Report.startButtonEnabled)
        Assert-Equal 'WPF wizard unconfirmed legacy left CampusAutoLogin untouched' $true ([IO.File]::Exists((Join-Path $legacySeedRoot 'Login.ps1')))

        $jLegConfirmed = Invoke-RealWpfWizardJourney -Tag 'legacy-confirmed' -Spec @{
            mode = 'LegacyMigrate'; parentPath = $wizParent1; legacyConfirm = $true; registerTask = $true; action = 'Install'
        }
        Assert-Equal 'WPF wizard confirmed LegacyMigrate exits 0' 0 $jLegConfirmed.ExitCode
        Assert-Equal 'WPF wizard confirmed LegacyMigrate retired old CampusAutoLogin task' $false (Test-CampusTaskOwned -TaskName 'CampusAutoLogin' -ExpectedRoot $legacySeedRoot).Exists
        Assert-Equal 'WPF wizard confirmed LegacyMigrate registered new AHUCampusHelper task' $true (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $wizRoot1).Owned

        Uninstall-CampusAutoLogin -RootPath $wizRoot1 -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RemoveUninstallEntry -DesktopDirectory $s3DeskDir -StartMenuDirectory $s3StartDir -RemoveLogs

        # =====================================================================
        # Stage 3E: Targeted Acceptance Regressions
        #   1) Unified MAX_PATH budget (161, 162, 189 fresh + WPF upgrade, 190 reject,
        #      198 existing long root compact upgrade + rollback, 218 existing long root
        #      pre-flight block without stopping live Worker + migration out)
        #   2) Uninstall.cmd with Chinese, spaces, single '!' & paired '!Pair!' (package & installed)
        #   3) Whitelist-only upgrade backup, deep personal dir, managed dir/leaf junctions,
        #      exclusive-locked external sentinels, forged valid-hash manifest, pre-Stage3 rollback
        #   4) -NoUninstallEntry explicit opt-out retention vs default ownership uninstall
        # =====================================================================
        $budget3E = Get-CampusInstallPathLengthBudget
        Assert-Equal 'unified length budget MaxInstallRootLength is 189' 189 ([int]$budget3E.MaxInstallRootLength)
        Assert-Equal 'unified length budget MaxExistingLongRootUpgradeLength is 214' 214 ([int]$budget3E.MaxExistingLongRootUpgradeLength)
        Assert-Equal 'unified length budget MaxMigrateSourceRootLength is 223' 223 ([int]$budget3E.MaxMigrateSourceRootLength)

        $curTempTrim = [IO.Path]::GetTempPath().TrimEnd('\')
        $sysTempForLen = if ($curTempTrim.Length -le 64 -and [IO.Directory]::Exists($curTempTrim)) {
            $curTempTrim
        } elseif ($env:USERPROFILE -and [IO.Directory]::Exists((Join-Path $env:USERPROFILE 'AppData\Local\Temp'))) {
            Join-Path $env:USERPROFILE 'AppData\Local\Temp'
        } else {
            $curTempTrim
        }
        $lenLab = Join-Path $sysTempForLen ('ahu-3e-' + [Guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Path $lenLab -Force | Out-Null
        $juncCleanupList = [Collections.Generic.List[string]]::new()
        $longProcCleanupList = [Collections.Generic.List[Diagnostics.Process]]::new()
        try {
            $dedLeaf = Get-CampusDedicatedFolderName

            # 3E-1a: Exact root lengths 161, 162, and 189 (upper boundary) fresh install + real WPF CampusSetup.exe in-place upgrade!
            foreach ($exactLen in @(161, 162, 189)) {
                $lenSubMock = Join-Path $lenLab ('m' + $exactLen)
                $lenSubDesk = Join-Path $lenLab ('d' + $exactLen)
                $lenSubStart = Join-Path $lenLab ('s' + $exactLen)
                New-Item -ItemType Directory -Path $lenSubMock, $lenSubDesk, $lenSubStart -Force | Out-Null
                $padChars = $exactLen - $lenLab.Length - 1 - 1 - $dedLeaf.Length
                Assert-Equal ("exactLen $exactLen pad positive") $true ($padChars -ge 2)
                $lenParent = Join-Path $lenLab ('L' + ('x' * ($padChars - 1)))
                New-Item -ItemType Directory -Path $lenParent -Force | Out-Null
                $lenRoot = Join-Path $lenParent $dedLeaf
                Assert-Equal ("exactLen $exactLen target length exact") $exactLen $lenRoot.Length

                $specF = Join-Path $lenLab ("wf-$exactLen.json")
                $repF = Join-Path $lenLab ("rf-$exactLen.json")
                [IO.File]::WriteAllText($specF, (@{ mode = 'Fresh'; parentPath = $lenParent; action = 'Install' } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
                $psiF = [Diagnostics.ProcessStartInfo]::new($wizExe, (
                    '-PackageRoot "' + $miniPkg + '" -DesktopDirectory "' + $lenSubDesk + '" -StartMenuDirectory "' + $lenSubStart +
                    '" -MockStateDirectory "' + $lenSubMock + '" -NoLaunch -AutomateScript "' + $specF + '" -ReportPath "' + $repF + '"'
                ))
                $psiF.UseShellExecute = $false
                $psiF.EnvironmentVariables['LOCALAPPDATA'] = $s3FakeLad
                $psiF.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $lenSubMock
                $pF = [Diagnostics.Process]::Start($psiF)
                $null = $pF.WaitForExit(45000)
                Assert-Equal ("WPF fresh install at len=$exactLen exits 0") 0 $pF.ExitCode

                $specU = Join-Path $lenLab ("wu-$exactLen.json")
                $repU = Join-Path $lenLab ("ru-$exactLen.json")
                [IO.File]::WriteAllText($specU, (@{ action = 'Install' } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
                $psiU = [Diagnostics.ProcessStartInfo]::new($wizExe, (
                    '-PackageRoot "' + $miniPkg + '" -DesktopDirectory "' + $lenSubDesk + '" -StartMenuDirectory "' + $lenSubStart +
                    '" -MockStateDirectory "' + $lenSubMock + '" -NoLaunch -AutomateScript "' + $specU + '" -ReportPath "' + $repU + '"'
                ))
                $psiU.UseShellExecute = $false
                $psiU.EnvironmentVariables['LOCALAPPDATA'] = $s3FakeLad
                $psiU.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $lenSubMock
                $pU = [Diagnostics.Process]::Start($psiU)
                $null = $pU.WaitForExit(45000)
                $repUJson = if ([IO.File]::Exists($repU)) { [IO.File]::ReadAllText($repU, [Text.Encoding]::UTF8) | ConvertFrom-Json } else { $null }
                Assert-Equal ("WPF in-place upgrade at len=$exactLen exits 0") 0 $pU.ExitCode
                Assert-Equal ("WPF in-place upgrade at len=$exactLen reached Finish") 'Finish' ([string]$repUJson.finalPage)
                $bakDirsAtLen = @(Get-ChildItem -LiteralPath $lenRoot -Directory -Filter 'campus-backup-*')
                Assert-Equal ("WPF in-place upgrade at len=$exactLen created backup") 1 $bakDirsAtLen.Count
                $overMaxItems = @(Get-ChildItem -LiteralPath $lenRoot -Recurse -Force | Where-Object { $_.FullName.Length -gt 259 })
                Assert-Equal ("WPF in-place upgrade at len=$exactLen all paths <= 259") 0 $overMaxItems.Count

                $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $lenSubMock
                Uninstall-CampusAutoLogin -RootPath $lenRoot -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RemoveUninstallEntry -DesktopDirectory $lenSubDesk -StartMenuDirectory $lenSubStart -RemoveLogs
                $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s3MockDir
            }

            # 3E-1b: Exact boundary 190 rejected pre-flight for new install in BOTH script & WPF wizard (zero writes)
            $pad190 = 190 - $lenLab.Length - 1 - 1 - $dedLeaf.Length
            $parent190 = Join-Path $lenLab ('N' + ('y' * ($pad190 - 1)))
            New-Item -ItemType Directory -Path $parent190 -Force | Out-Null
            $root190 = Join-Path $parent190 $dedLeaf
            Assert-Equal 'boundary 190 exact length' 190 $root190.Length
            $chk190 = Test-CampusInstallPathSafety -RootPath $root190 -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg
            Assert-Equal 'boundary 190 new install rejected by Test-CampusInstallPathSafety' $false $chk190.Valid
            Assert-Equal 'boundary 190 new install error code INVALID_PARAMETER_OR_CONFLICT' 'INVALID_PARAMETER_OR_CONFLICT' $chk190.Code
            $j190 = Invoke-RealWpfWizardJourney -Tag 'len-190-reject' -Spec @{ mode = 'Fresh'; parentPath = $parent190; action = 'Install' }
            Assert-Equal 'WPF wizard boundary 190 disables Start button' $false ([bool]$j190.Report.startButtonEnabled)
            Assert-Equal 'WPF wizard boundary 190 exits 12' 12 $j190.ExitCode
            Assert-Equal 'WPF wizard boundary 190 created zero target directory' $false ([IO.Directory]::Exists($root190))

            # Over-limit SourceRoot (> 223) rejected pre-flight before touching target
            $padLongSrc = 225 - $lenLab.Length - 1
            $overSrcDir = Join-Path $lenLab ('S' + ('z' * ($padLongSrc - 1)))
            New-Item -ItemType Directory -Path $overSrcDir -Force | Out-Null
            $chkOverSrc = Test-CampusInstallPathSafety -RootPath (Join-Path $lenLab 'short-dst\AHU-Campus-Helper-Windows') -SourceRoot $overSrcDir
            Assert-Equal 'over-limit SourceRoot (>223) rejected pre-flight' $false $chkOverSrc.Valid

            # 3E-1c: Existing owned long root (len=198) compatibility: compact backup upgrade + rollback + migration out!
            $pad198 = 198 - $lenLab.Length - 1 - 1 - $dedLeaf.Length
            $parent198 = Join-Path $lenLab ('E' + ('k' * ($pad198 - 1)))
            $root198 = Join-Path $parent198 $dedLeaf
            Assert-Equal 'existing long root exact length 198' 198 $root198.Length
            New-Item -ItemType Directory -Path (Join-Path $root198 'Tray'), (Join-Path $root198 'bin') -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $miniPkg 'payload\CampusInstall.psm1') -Destination (Join-Path $root198 'CampusInstall.psm1') -Force
            Copy-Item -LiteralPath (Join-Path $miniPkg 'payload\Worker.ps1') -Destination (Join-Path $root198 'Worker.ps1') -Force
            [IO.File]::WriteAllText((Join-Path $root198 'Login.ps1'), '# custom-long198-login', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $root198 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}', [Text.UTF8Encoding]::new($false))

            $chk198 = Test-CampusInstallPathSafety -RootPath $root198 -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg
            Assert-Equal 'existing owned 198-char root accepted for compatible upgrade' $true $chk198.Valid

            Set-CampusInstallTestHooks -AfterCopyFaultHook { param($r) throw 'FaultOnLong198Upgrade' }
            $long198Faulted = $false
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $root198 -PackageRoot $miniPkg
            } catch {
                $long198Faulted = $true
            } finally {
                Reset-CampusInstallTestHooks
            }
            Assert-Equal 'existing 198-char root fault threw' $true $long198Faulted
            Assert-Equal 'existing 198-char root compact backup restored Login.ps1' '# custom-long198-login' ([IO.File]::ReadAllText((Join-Path $root198 'Login.ps1'), [Text.Encoding]::UTF8))

            $upg198 = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $root198 -PackageRoot $miniPkg
            Assert-Equal 'existing 198-char root in-place upgrade succeeds' $true ([bool]$upg198.Installed)
            Assert-Equal 'existing 198-char root compact index.json created' $true ([IO.File]::Exists((Join-Path $upg198.BackupPath 'index.json')))
            $overMax198 = @(Get-ChildItem -LiteralPath $root198 -Recurse -Force | Where-Object { $_.FullName.Length -gt 259 })
            Assert-Equal 'existing 198-char root all paths <= 259' 0 $overMax198.Count
            Uninstall-CampusAutoLogin -RootPath $root198 -NoShortcuts -NoUninstallEntry -RemoveLogs

            # 3E-1d: Existing ultra-long owned root (len=218 > 214): refuses in-place upgrade BEFORE stopping live Worker, but allows migrating OUT!
            $pad218 = 218 - $lenLab.Length - 1 - 1 - $dedLeaf.Length
            $parent218 = Join-Path $lenLab ('U' + ('m' * ($pad218 - 1)))
            $root218 = Join-Path $parent218 $dedLeaf
            Assert-Equal 'existing ultra-long root exact length 218' 218 $root218.Length
            $null = & robocopy (Join-Path $miniPkg 'payload') $root218 /E /NFL /NDL /NJH /NJS /NC /NS /NP
            [IO.File]::WriteAllText((Join-Path $root218 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}', [Text.UTF8Encoding]::new($false))
            $sec218 = ConvertTo-SecureString 'UltraLong#218' -AsPlainText -Force
            $null = & (Join-Path $root218 'Set-CampusCredential.ps1') -Operation Save -UserName '2180001' -Password $sec218 -CredentialPath (Join-Path $root218 'credential.xml')

            $w218Psi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $root218 'Worker.ps1') + '"'))
            $w218Psi.UseShellExecute = $false; $w218Psi.CreateNoWindow = $true
            $w218Proc = [Diagnostics.Process]::Start($w218Psi)
            $longProcCleanupList.Add($w218Proc)
            $w218Wait = [DateTime]::UtcNow.AddSeconds(10)
            while ([DateTime]::UtcNow -lt $w218Wait -and (Get-CampusOwnedProcesses -RootPath $root218).Worker.Count -lt 1) { Start-Sleep -Milliseconds 100 }
            Assert-Equal 'ultra-long 218-char root Worker running before precheck' 1 (Get-CampusOwnedProcesses -RootPath $root218).Worker.Count

            $err218Code = ''
            $err218Msg = ''
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $root218 -PackageRoot $miniPkg
            } catch {
                $err218Code = Get-CampusInstallErrorCode $_
                $err218Msg = $_.Exception.Message
            }
            Assert-Equal 'ultra-long 218-char in-place upgrade blocked pre-flight' 'INVALID_PARAMETER_OR_CONFLICT' $err218Code
            Assert-Equal 'ultra-long 218-char block gives Chinese migration guidance' $true ($err218Msg.Contains([regex]::Unescape('\u8fc1\u79fb')))
            Assert-Equal 'ultra-long 218-char block did NOT stop running Worker' 1 (Get-CampusOwnedProcesses -RootPath $root218).Worker.Count
            Assert-Equal 'ultra-long 218-char block wrote zero backup dir' 0 @(Get-ChildItem -LiteralPath $root218 -Directory -Filter 'campus-backup-*').Count

            $shortMigOutRoot = Join-Path $lenLab 'migrated-out\AHU-Campus-Helper-Windows'
            $mig218Res = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $shortMigOutRoot -MigrateFrom $root218 -PackageRoot $miniPkg
            Assert-Equal 'ultra-long 218-char root migrates out to shorter path cleanly' $true ($mig218Res.Installed -and $mig218Res.IsMigration)
            Assert-Equal 'ultra-long 218-char migration stopped old Worker' 0 (Get-CampusOwnedProcesses -RootPath $root218).TotalCount
            Assert-Equal 'ultra-long 218-char migration preserved DPAPI password' 'UltraLong#218' ((& (Join-Path $shortMigOutRoot 'Set-CampusCredential.ps1') -Operation Read -SelectedUser '2180001' -CredentialPath (Join-Path $shortMigOutRoot 'credential.xml')).GetNetworkCredential().Password)
            Uninstall-CampusAutoLogin -RootPath $shortMigOutRoot -NoShortcuts -NoUninstallEntry -RemoveLogs

            # 3E-2: Uninstall.cmd with Chinese, spaces, single '!' AND paired '!Pair!' (both package entry & installed self-uninstall, args & exit codes)
            $fnUninstCmd = [regex]::Unescape('\u5378\u8f7d.cmd')
            $bangPkgDir = Join-Path $lenLab ([regex]::Unescape('Pkg \u4e2d\u6587!Single!Pair!Test'))
            $null = & robocopy $miniPkg $bangPkgDir /E /NFL /NDL /NJH /NJS /NC /NS /NP
            $pkgUninstCmd = Join-Path $bangPkgDir $fnUninstCmd

            foreach ($bangFolder in @(
                'Price$100!Test',
                ([regex]::Unescape('\u4e2d\u6587 \u7a7a\u683c!\u6210\u5bf9!Pair!\u611f\u53f9\u53f7'))
            )) {
                $bTag = if ($bangFolder.StartsWith('Price')) { 'single-bang' } else { 'paired-cn-bang' }
                $bParent = Join-Path $lenLab ($bTag + '\' + $bangFolder)
                $bRoot = Join-Path $bParent $dedLeaf
                $bMock = Join-Path $lenLab ('bmock-' + $bTag)
                $bDesk = Join-Path $lenLab ('bdesk-' + $bTag)
                $bStart = Join-Path $lenLab ('bstart-' + $bTag)
                New-Item -ItemType Directory -Path $bParent, $bMock, $bDesk, $bStart -Force | Out-Null

                $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $bMock
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $bangPkgDir 'payload') -RootPath $bRoot -PackageRoot $bangPkgDir `
                    -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                    -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                    -DesktopDirectory $bDesk -StartMenuDirectory $bStart

                # Package-root Uninstall.cmd conflict arg forwarding -> ExitCode 12 & package cmd not deleted
                $pConflictPsi = [Diagnostics.ProcessStartInfo]::new('cmd.exe', ('/c ""' + $pkgUninstCmd + '" -InstallRoot "' + $bRoot + '" -Quiet -RemoveUninstallEntry -NoUninstallEntry"'))
                $pConflictPsi.UseShellExecute = $false; $pConflictPsi.CreateNoWindow = $true
                $pConflictPsi.RedirectStandardOutput = $true; $pConflictPsi.RedirectStandardError = $true
                $pConflictPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $bMock
                $pConflict = [Diagnostics.Process]::Start($pConflictPsi)
                $null = $pConflict.StandardOutput.ReadToEnd(); $null = $pConflict.WaitForExit(30000)
                Assert-Equal ("package Uninstall.cmd conflict exit 12 [$bTag]") 12 $pConflict.ExitCode
                Assert-Equal ("package Uninstall.cmd preserved itself [$bTag]") $true ([IO.File]::Exists($pkgUninstCmd))

                # Package-root Uninstall.cmd with -NoUninstallEntry -> ExitCode 0, retains Uninstall registry, removes installed root
                $pPkgUnPsi = [Diagnostics.ProcessStartInfo]::new('cmd.exe', ('/c ""' + $pkgUninstCmd + '" -InstallRoot "' + $bRoot + '" -DesktopDirectory "' + $bDesk + '" -StartMenuDirectory "' + $bStart + '" -Quiet -NoUninstallEntry -RemoveLogs"'))
                $pPkgUnPsi.UseShellExecute = $false; $pPkgUnPsi.CreateNoWindow = $true
                $pPkgUnPsi.RedirectStandardOutput = $true; $pPkgUnPsi.RedirectStandardError = $true
                $pPkgUnPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $bMock
                $pPkgUn = [Diagnostics.Process]::Start($pPkgUnPsi)
                $null = $pPkgUn.StandardOutput.ReadToEnd(); $null = $pPkgUn.WaitForExit(30000)
                Assert-Equal ("package Uninstall.cmd -NoUninstallEntry exits 0 [$bTag]") 0 $pPkgUn.ExitCode
                Assert-Equal ("package Uninstall.cmd -NoUninstallEntry retained registry [$bTag]") $true ($null -ne (([IO.File]::ReadAllText((Join-Path $bMock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))
                Assert-Equal ("package Uninstall.cmd removed target root [$bTag]") $false ([IO.Directory]::Exists($bRoot))

                # Re-install and test installed self-uninstall <root>\CampusSetup.exe (and verify no 卸载.cmd in fresh install root) -> ExitCode 0, removes Uninstall registry & empty root, keeps parent
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $bangPkgDir 'payload') -RootPath $bRoot -PackageRoot $bangPkgDir `
                    -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                    -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                    -DesktopDirectory $bDesk -StartMenuDirectory $bStart
                Assert-Equal ("fresh install omits legacy Uninstall.cmd [$bTag]") $false ([IO.File]::Exists((Join-Path $bRoot $fnUninstCmd)))
                $instSetupExeBang = Join-Path $bRoot 'CampusSetup.exe'
                Assert-Equal ("fresh install includes graphical CampusSetup.exe [$bTag]") $true ([IO.File]::Exists($instSetupExeBang))
                $pSelfPsi = [Diagnostics.ProcessStartInfo]::new($instSetupExeBang, ('-Uninstall -InstallRoot "' + $bRoot + '" -DesktopDirectory "' + $bDesk + '" -StartMenuDirectory "' + $bStart + '" -Quiet -RemoveLogs'))
                $pSelfPsi.UseShellExecute = $false; $pSelfPsi.CreateNoWindow = $true
                $pSelfPsi.WorkingDirectory = (Join-Path $env:WINDIR 'System32')
                $pSelfPsi.RedirectStandardOutput = $true; $pSelfPsi.RedirectStandardError = $true
                $pSelfPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $bMock
                $pSelf = [Diagnostics.Process]::Start($pSelfPsi)
                $null = $pSelf.StandardOutput.ReadToEnd(); $null = $pSelf.WaitForExit(30000)
                $wBangSelfDel = [DateTime]::UtcNow.AddSeconds(4)
                while ([DateTime]::UtcNow -lt $wBangSelfDel -and [IO.Directory]::Exists($bRoot)) { Start-Sleep -Milliseconds 100 }
                Assert-Equal ("installed self CampusSetup.exe uninstall exits 0 [$bTag]") 0 $pSelf.ExitCode
                Assert-Equal ("installed self CampusSetup.exe removed empty root [$bTag]") $false ([IO.Directory]::Exists($bRoot))
                Assert-Equal ("installed self CampusSetup.exe kept parent [$bTag]") $true ([IO.Directory]::Exists($bParent))
                Assert-Equal ("installed self CampusSetup.exe removed owned registry [$bTag]") $false ($null -ne (([IO.File]::ReadAllText((Join-Path $bMock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))
                $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s3MockDir
            }

            # 3E-3: Whitelist-only backup, deep personal dir, managed dir/leaf junctions, exclusive-locked external sentinels, forged manifest & pre-Stage3 rollback
            $extDirPersonal = Join-Path $lenLab 'ext-sentinel-personal'
            $extDirManagedSub = Join-Path $lenLab 'ext-sentinel-managed-sub'
            $extDirManagedLeaf = Join-Path $lenLab 'ext-sentinel-managed-leaf'
            New-Item -ItemType Directory -Path $extDirPersonal, $extDirManagedSub, $extDirManagedLeaf -Force | Out-Null
            $extFilePersonal = Join-Path $extDirPersonal 'sentinel-personal.txt'
            $extFileManagedSub = Join-Path $extDirManagedSub 'WebView2Loader.dll'
            $extFileManagedLeaf = Join-Path $extDirManagedLeaf 'sentinel-leaf.txt'
            [IO.File]::WriteAllText($extFilePersonal, 'EXT-PERSONAL-UNTOUCHED', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText($extFileManagedSub, 'EXT-SUB-UNTOUCHED', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText($extFileManagedLeaf, 'EXT-LEAF-UNTOUCHED', [Text.UTF8Encoding]::new($false))

            $bakTestParent = Join-Path $lenLab 'bak-security'
            $bakTestRoot = Join-Path $bakTestParent $dedLeaf
            New-Item -ItemType Directory -Path $bakTestParent -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $bakTestParent 'outside-forged.txt'), 'OUTSIDE-FORGED-KEEP', [Text.UTF8Encoding]::new($false))

            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $bakTestRoot -PackageRoot $miniPkg
            # Simulate pre-Stage3 v1.0.17 root: remove manifest, customize Login.ps1 & legacy Setup.ps1, add deep personal folder + junction
            Remove-Item -LiteralPath (Join-Path $bakTestRoot 'install-manifest.json') -Force
            [IO.File]::WriteAllText((Join-Path $bakTestRoot 'Login.ps1'), '# pre-stage3-login-v1017', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $bakTestRoot 'Setup.ps1'), '# legacy-setup-keep', [Text.UTF8Encoding]::new($false))
            $deepPersonalLeafDir = Join-Path $bakTestRoot ('personal-vault\' + ('deeplevel\' * 14) + 'leaf')
            New-Item -ItemType Directory -Path $deepPersonalLeafDir -Force | Out-Null
            $deepPersonalFile = Join-Path $deepPersonalLeafDir 'diary.txt'
            [IO.File]::WriteAllText($deepPersonalFile, 'DEEP-PERSONAL-DIARY', [Text.UTF8Encoding]::new($false))
            $personalJunc = Join-Path $bakTestRoot 'personal-vault\ext-link'
            $null = & cmd.exe /c ('mklink /J "' + $personalJunc + '" "' + $extDirPersonal + '"') 2>&1
            $juncCleanupList.Add($personalJunc)

            # Hold exclusive FileShare.None lock on external sentinel through personal junction: ANY read/open would throw IOException!
            $lockExt1 = [IO.File]::Open($extFilePersonal, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                # Mid-upgrade fault rollback on pre-Stage3 root (no manifest beforehand)
                Set-CampusInstallTestHooks -AfterCopyFaultHook { param($r) throw 'PreStage3UpgradeFault' }
                $preS3Threw = $false
                try {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $bakTestRoot -PackageRoot $miniPkg
                } catch {
                    $preS3Threw = $true
                } finally {
                    Reset-CampusInstallTestHooks
                }
                Assert-Equal 'pre-Stage3 upgrade fault threw' $true $preS3Threw
                Assert-Equal 'pre-Stage3 rollback restored Login.ps1' '# pre-stage3-login-v1017' ([IO.File]::ReadAllText((Join-Path $bakTestRoot 'Login.ps1'), [Text.Encoding]::UTF8))
                Assert-Equal 'pre-Stage3 rollback kept legacy Setup.ps1' '# legacy-setup-keep' ([IO.File]::ReadAllText((Join-Path $bakTestRoot 'Setup.ps1'), [Text.Encoding]::UTF8))
                Assert-Equal 'pre-Stage3 rollback did not leave new install-manifest.json' $false ([IO.File]::Exists((Join-Path $bakTestRoot 'install-manifest.json')))
                Assert-Equal 'pre-Stage3 rollback kept deep personal diary' 'DEEP-PERSONAL-DIARY' ([IO.File]::ReadAllText($deepPersonalFile, [Text.Encoding]::UTF8))

                # Now succeed upgrade -> write valid manifest, then tamper manifest with recomputed valid hash & upgrade again!
                $upgPreS3 = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $bakTestRoot -PackageRoot $miniPkg
                Assert-Equal 'pre-Stage3 elevation upgrade succeeded while external sentinel FileShare.None locked' $true ([bool]$upgPreS3.Installed)
                Assert-Equal 'backup excluded personal-vault subdir' $false ([IO.Directory]::Exists((Join-Path $upgPreS3.BackupPath 'personal-vault')))
                Assert-Equal 'backup excluded external junction file' $false ([IO.File]::Exists((Join-Path $upgPreS3.BackupPath 'personal-vault\ext-link\sentinel-personal.txt')))
                Assert-Equal 'backup included confirmed legacy Setup.ps1' '# legacy-setup-keep' ([IO.File]::ReadAllText((Join-Path $upgPreS3.BackupPath 'Setup.ps1'), [Text.Encoding]::UTF8))

                # Forged manifest with recomputed canonical SHA-256 digest trying to inject ..\outside-forged.txt and personal-vault\...\diary.txt
                $cleanManObj = [IO.File]::ReadAllText((Join-Path $bakTestRoot 'install-manifest.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
                $cleanManObj.managedFiles = @($cleanManObj.managedFiles) + @(
                    [pscustomobject]@{ relativePath = '..\outside-forged.txt'; sha256 = ('1' * 64); category = 'payload' },
                    [pscustomobject]@{ relativePath = 'personal-vault\diary.txt'; sha256 = ('2' * 64); category = 'userData' }
                )
                $normMR = $cleanManObj.installRoot.TrimEnd('\', '/').ToLowerInvariant()
                $feStr = @($cleanManObj.managedFiles | ForEach-Object { (($_.relativePath -replace '/', '\').Trim().ToLowerInvariant() + '=' + $_.sha256.Trim().ToLowerInvariant() + ':' + $_.category.Trim().ToLowerInvariant()) } | Sort-Object) -join ';'
                $deStr = @($cleanManObj.managedDirectories | ForEach-Object { (($_ -replace '/', '\').Trim().ToLowerInvariant()) } | Sort-Object) -join ';'
                $seObj = $cleanManObj.systemEntries
                $canonStr = [string]::Join('|', [string[]]@(
                    ('v' + $cleanManObj.schemaVersion), $cleanManObj.appId, $cleanManObj.appVersion, $cleanManObj.ownerSid.ToLowerInvariant(), $normMR, $feStr, $deStr,
                    (([bool]$seObj.task.registered).ToString().ToLowerInvariant() + ':' + $seObj.task.taskPath + ':' + $seObj.task.taskName),
                    (([bool]$seObj.runRegistry.registered).ToString().ToLowerInvariant() + ':' + $seObj.runRegistry.valueName),
                    (([bool]$seObj.uninstallRegistry.registered).ToString().ToLowerInvariant() + ':' + $seObj.uninstallRegistry.keyName),
                    (([bool]$seObj.desktopShortcut.requested).ToString().ToLowerInvariant() + ':' + $seObj.desktopShortcut.fileName),
                    (([bool]$seObj.startMenuShortcut.requested).ToString().ToLowerInvariant() + ':' + $seObj.startMenuShortcut.fileName),
                    (([bool]$seObj.startMenuUninstallShortcut.requested).ToString().ToLowerInvariant() + ':' + $seObj.startMenuUninstallShortcut.fileName)
                ))
                $shaTmp = [Security.Cryptography.SHA256]::Create()
                try { $cleanManObj.integritySha256 = [BitConverter]::ToString($shaTmp.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonStr))).Replace('-', '').ToLowerInvariant() } finally { $shaTmp.Dispose() }
                [IO.File]::WriteAllText((Join-Path $bakTestRoot 'install-manifest.json'), ($cleanManObj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

                $upgOverForged = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $bakTestRoot -PackageRoot $miniPkg
                Assert-Equal 'upgrade over forged valid-hash manifest succeeded' $true ([bool]$upgOverForged.Installed)
                Assert-Equal 'forged manifest did not trick backup into copying outside-forged.txt' $false ([IO.File]::Exists((Join-Path $upgOverForged.BackupPath 'outside-forged.txt')))
                Assert-Equal 'outside-forged.txt intact' 'OUTSIDE-FORGED-KEEP' ([IO.File]::ReadAllText((Join-Path $bakTestParent 'outside-forged.txt'), [Text.Encoding]::UTF8))
                Assert-Equal 'new manifest after upgrade is valid' $true (Read-CampusInstallManifest -RootPath $bakTestRoot).Valid
            } finally {
                $lockExt1.Dispose()
            }
            Assert-Equal 'external sentinel via personal junction unchanged' 'EXT-PERSONAL-UNTOUCHED' ([IO.File]::ReadAllText($extFilePersonal, [Text.Encoding]::UTF8))

            # Managed subdirectory junction (bin\x64 -> extDirManagedSub) & leaf managed path junction (Login.ps1 -> extDirManagedLeaf)
            Remove-Item -LiteralPath (Join-Path $bakTestRoot 'bin\x64') -Recurse -Force
            $managedSubJunc = Join-Path $bakTestRoot 'bin\x64'
            $null = & cmd.exe /c ('mklink /J "' + $managedSubJunc + '" "' + $extDirManagedSub + '"') 2>&1
            $juncCleanupList.Add($managedSubJunc)

            $lockExt2 = [IO.File]::Open($extFileManagedSub, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                $subJuncCode = ''
                try {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $bakTestRoot -PackageRoot $miniPkg
                } catch {
                    $subJuncCode = Get-CampusInstallErrorCode $_
                }
                Assert-Equal 'managed subdir junction rejected pre-flight with ACCESS_DENIED_OR_ELEVATED (external file never opened)' 'ACCESS_DENIED_OR_ELEVATED' $subJuncCode
            } finally {
                $lockExt2.Dispose()
            }
            & cmd.exe /c ('rmdir "' + $managedSubJunc + '"') | Out-Null
            [void]$juncCleanupList.Remove($managedSubJunc)
            New-Item -ItemType Directory -Path (Join-Path $bakTestRoot 'bin\x64') -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $miniPkg 'payload\bin\x64\WebView2Loader.dll') -Destination (Join-Path $bakTestRoot 'bin\x64\WebView2Loader.dll') -Force

            # Replace leaf managed file Login.ps1 with a junction while live Worker.ps1 is running -> rejected pre-flight WITHOUT stopping Worker or opening locked sentinel!
            [IO.File]::WriteAllText((Join-Path $bakTestRoot 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}', [Text.UTF8Encoding]::new($false))
            Remove-Item -LiteralPath (Join-Path $bakTestRoot 'Login.ps1') -Force
            $managedLeafJunc = Join-Path $bakTestRoot 'Login.ps1'
            $null = & cmd.exe /c ('mklink /J "' + $managedLeafJunc + '" "' + $extDirManagedLeaf + '"') 2>&1
            $juncCleanupList.Add($managedLeafJunc)

            $wLeafPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $bakTestRoot 'Worker.ps1') + '"'))
            $wLeafPsi.UseShellExecute = $false; $wLeafPsi.CreateNoWindow = $true
            $wLeafProc = [Diagnostics.Process]::Start($wLeafPsi)
            $longProcCleanupList.Add($wLeafProc)
            $wLeafWait = [DateTime]::UtcNow.AddSeconds(10)
            while ([DateTime]::UtcNow -lt $wLeafWait -and (Get-CampusOwnedProcesses -RootPath $bakTestRoot).Worker.Count -lt 1) { Start-Sleep -Milliseconds 100 }

            $lockExt3 = [IO.File]::Open($extFileManagedLeaf, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                $leafJuncCode = ''
                try {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $bakTestRoot -PackageRoot $miniPkg
                } catch {
                    $leafJuncCode = Get-CampusInstallErrorCode $_
                }
                Assert-Equal 'managed leaf junction rejected pre-flight with ACCESS_DENIED_OR_ELEVATED (external file never opened)' 'ACCESS_DENIED_OR_ELEVATED' $leafJuncCode
                Assert-Equal 'managed leaf junction pre-flight reject did NOT stop running Worker' 1 (Get-CampusOwnedProcesses -RootPath $bakTestRoot).Worker.Count
            } finally {
                $lockExt3.Dispose()
            }
            Assert-Equal 'external sentinel via managed subdir junction unchanged' 'EXT-SUB-UNTOUCHED' ([IO.File]::ReadAllText($extFileManagedSub, [Text.Encoding]::UTF8))
            Assert-Equal 'external sentinel via managed leaf junction unchanged' 'EXT-LEAF-UNTOUCHED' ([IO.File]::ReadAllText($extFileManagedLeaf, [Text.Encoding]::UTF8))

            $null = Stop-CampusOwnedProcesses -RootPath $bakTestRoot
            & cmd.exe /c ('rmdir "' + $managedLeafJunc + '"') | Out-Null
            [void]$juncCleanupList.Remove($managedLeafJunc)

            # 3E-4: Direct Uninstall-CampusAutoLogin -NoUninstallEntry vs default ownership removal
            $optRoot = Join-Path $lenLab 'optout-direct\AHU-Campus-Helper-Windows'
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $optRoot -PackageRoot $miniPkg -RegisterUninstallEntry
            $uRegMockFile = Join-Path $s3MockDir 'uninstall-registry.json'
            Assert-Equal 'direct optout test registered Uninstall entry' $true ($null -ne (([IO.File]::ReadAllText($uRegMockFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))
            $uOptRes = Uninstall-CampusAutoLogin -RootPath $optRoot -NoShortcuts -NoUninstallEntry -RemoveLogs -PassThru
            Assert-Equal 'Uninstall-CampusAutoLogin -NoUninstallEntry status NotRequested' 'NotRequested' ([string]$uOptRes.UninstallRegistryStatus)
            Assert-Equal 'Uninstall-CampusAutoLogin -NoUninstallEntry retained owned registry entry' $true ($null -ne (([IO.File]::ReadAllText($uRegMockFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))

            # Re-install and run default Uninstall-CampusAutoLogin (no -NoUninstallEntry, mock state active) -> removes owned entry!
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $optRoot -PackageRoot $miniPkg -RegisterUninstallEntry
            $uDefRes = Uninstall-CampusAutoLogin -RootPath $optRoot -RemoveLogs -PassThru
            Assert-Equal 'default Uninstall-CampusAutoLogin removed owned Uninstall entry' 'Removed' ([string]$uDefRes.UninstallRegistryStatus)
            Assert-Equal 'default Uninstall-CampusAutoLogin cleaned registry store' $false ($null -ne (([IO.File]::ReadAllText($uRegMockFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))

            # =================================================================
            # Stage 4: Comprehensive Safe Uninstall, WPF Uninstall Wizard,
            #          5 Entrypoints, Retention vs Complete Purge, Pre-Delete
            #          Lock/Retry, WebView2 Child Matching & Adversarial Suite
            # =================================================================
            $s4Lab = Join-Path $lenLab 's4'
            $s4Mock = Join-Path $s4Lab 'mock'
            $s4Desk = Join-Path $s4Lab 'desk'
            $s4Start = Join-Path $s4Lab 'start'
            New-Item -ItemType Directory -Path $s4Lab, $s4Mock, $s4Desk, $s4Start -Force | Out-Null
            $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s4Mock

            # 4A: Unit check on WebView2 command-line parser & short atomic temp names at len=214
            $wvRootProbe = Join-Path $s4Lab 'wv-root\AHU-Campus-Helper-Windows'
            $wvCmdOwned = '"C:\Program Files (x86)\Microsoft\EdgeWebView\Application\131.0\msedgewebview2.exe" --type=renderer --user-data-dir="' + (Join-Path $wvRootProbe 'cache\w-a1b2c3d4e5f6') + '" --no-sandbox'
            $wvCmdOther = '"C:\Program Files (x86)\Microsoft\EdgeWebView\Application\131.0\msedgewebview2.exe" --user-data-dir="C:\OtherApp\User Data"'
            $wvDirParsed = & (Get-Module CampusInstall) { param($c) Get-CampusWebView2UserDataDirFromCommandLine -CommandLine $c } $wvCmdOwned
            $wvDirOther = & (Get-Module CampusInstall) { param($c) Get-CampusWebView2UserDataDirFromCommandLine -CommandLine $c } $wvCmdOther
            Assert-Equal 'WebView2 user-data-dir parsed accurately' (Join-Path $wvRootProbe 'cache\w-a1b2c3d4e5f6') $wvDirParsed
            Assert-Equal 'WebView2 user-data-dir distinguishes foreign app' 'C:\OtherApp\User Data' $wvDirOther

            # 4B: Seed rich owned installation for WPF Uninstall Wizard SelfTest & Automated Journeys
            $s4WizParent = Join-Path $s4Lab ([regex]::Unescape('wiz-\u5378\u8f7d \u6d4b\u8bd5!V4!'))
            $s4WizRoot = Join-Path $s4WizParent $dedLeaf
            New-Item -ItemType Directory -Path $s4WizParent -Force | Out-Null
            $s4ParentSibling = Join-Path $s4WizParent 'parent-sibling-keep.txt'
            [IO.File]::WriteAllText($s4ParentSibling, 'PARENT-SIBLING-SAFE', [Text.UTF8Encoding]::new($false))

            function Initialize-Stage4RichInstall {
                param([string]$TargetRoot, [switch]$IsolatedOnly)
                if ($IsolatedOnly) {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $TargetRoot -PackageRoot $miniPkg
                } else {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $TargetRoot -PackageRoot $miniPkg `
                        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                        -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                        -DesktopDirectory $s4Desk -StartMenuDirectory $s4Start
                }
                Assert-Equal 'installed root includes CampusSetup.exe convenience copy' $true ([IO.File]::Exists((Join-Path $TargetRoot 'CampusSetup.exe')))

                $p1 = ConvertTo-SecureString 'S4Pass#One11' -AsPlainText -Force
                $p2 = ConvertTo-SecureString 'S4Pass#Two22' -AsPlainText -Force
                $credP = Join-Path $TargetRoot 'credential.xml'
                $null = & (Join-Path $TargetRoot 'Set-CampusCredential.ps1') -Operation Save -UserName '2404001' -Password $p1 -CredentialPath $credP
                $null = & (Join-Path $TargetRoot 'Set-CampusCredential.ps1') -Operation Add -UserName '2404002' -Password $p2 -MakeDefault -CredentialPath $credP

                Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
                $wifiXmlBytes = [Text.Encoding]::UTF8.GetBytes('<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>i-AHU</name></WLANProfile>')
                $wifiCipher = [Security.Cryptography.ProtectedData]::Protect($wifiXmlBytes, [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1'), [Security.Cryptography.DataProtectionScope]::CurrentUser)
                [IO.File]::WriteAllBytes((Join-Path $TargetRoot 'wifi-target.bin'), $wifiCipher)

                [IO.File]::WriteAllText((Join-Path $TargetRoot 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false,"reconnectWifi":true},"app":{"closeToTray":true}}', [Text.UTF8Encoding]::new($false))
                Write-CampusLog -Path (Join-Path $TargetRoot 'campus.log') -Component Activity -Event 'Login' -Fields @{ status = 'Online'; result = 'Auto' }
                $wLogTmp = Join-Path $TargetRoot 'campus-worker.log'
                Write-CampusLog -Path (Join-Path $TargetRoot 'campus.log') -Component Worker -Event 'NetworkCheck' -Fields @{ status = 'Online' }
                Move-Item -LiteralPath $wLogTmp -Destination (Join-Path $TargetRoot 'campus-worker.log.20261227') -Force
                $nowS4Iso = [DateTime]::UtcNow.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
                $expS4Iso = [DateTime]::UtcNow.ToUniversalTime().AddSeconds(30).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
                $s4StatePayload = [ordered]@{
                    schemaVersion = 1; instanceId = 's4-rich-inst-01'; pid = 0; startedUtc = $nowS4Iso; heartbeatUtc = $nowS4Iso
                    heartbeatIntervalSeconds = 15; running = $false; paused = $false; automaticPaused = $false; networkStage = 'Online'
                } | ConvertTo-Json -Depth 4 -Compress
                $s4HbPayload = [ordered]@{
                    schemaVersion = 1; instanceId = 's4-rich-inst-01'; pid = 1234; heartbeatIntervalSeconds = 15; heartbeatUtc = $nowS4Iso
                } | ConvertTo-Json -Depth 4 -Compress
                $s4CmdPayload = [ordered]@{
                    schemaVersion = 1; commandId = ([Guid]::NewGuid().ToString('N')); action = 'Detect'; issuedUtc = $nowS4Iso; expiresUtc = $expS4Iso; targetInstanceId = 's4-rich-inst-01'
                } | ConvertTo-Json -Depth 4 -Compress
                $s4AuthPayload = [ordered]@{
                    schemaVersion = 1; attemptId = ''; pending = $false; lastAttemptUtc = ''; cooldownUntilUtc = ''; credentialVersion = ''
                    configVersion = 'default'; outcome = 'ConfirmedOnline'; consecutiveFailures = 0; paused = $false; pauseCredentialVersion = ''
                    lastReason = 'PendingAttemptConfirmedOnline'; clockRollbackCorrected = $false
                } | ConvertTo-Json -Depth 4 -Compress
                [IO.File]::WriteAllText((Join-Path $TargetRoot 'worker-state.json'), $s4StatePayload, [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $TargetRoot 'worker-state.json.heartbeat.json'), $s4HbPayload, [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $TargetRoot 'command.json'), $s4CmdPayload, [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $TargetRoot 'auth-record.json'), $s4AuthPayload, [Text.UTF8Encoding]::new($false))
                Copy-Item -LiteralPath $credP -Destination (Join-Path $TargetRoot '.account-a1b2c3d4e5f6.tmp') -Force
                [IO.File]::WriteAllBytes((Join-Path $TargetRoot 'wifi-target.bin.112233445566.tmp'), $wifiCipher)
                [IO.File]::WriteAllBytes((Join-Path $TargetRoot '.wp-1234567890.tmp'), [byte[]]@())

                $wvProfRoot = Join-Path $TargetRoot 'cache\w-123456789abc'
                $wvCacheLeaf = Join-Path $wvProfRoot 'EBWebView\Default'
                New-Item -ItemType Directory -Path $wvCacheLeaf -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $wvProfRoot '.campus-webview2-session.json'), '{"appId":"AHU-Campus-Helper-Windows","hostExe":"CampusPortal.exe","ownerPid":1234}', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $wvCacheLeaf 'Preferences'), '{"webview":1}', [Text.UTF8Encoding]::new($false))

                # Standard backup + Compact backup both holding historical credential.xml & wifi-target.bin copies
                $stdBak = Join-Path $TargetRoot 'campus-backup-20261227080000-01ab'
                New-Item -ItemType Directory -Path $stdBak -Force | Out-Null
                Copy-Item -LiteralPath $credP -Destination (Join-Path $stdBak 'credential.xml') -Force
                Copy-Item -LiteralPath (Join-Path $TargetRoot 'wifi-target.bin') -Destination (Join-Path $stdBak 'wifi-target.bin') -Force
                Copy-Item -LiteralPath (Join-Path $TargetRoot 'Login.ps1') -Destination (Join-Path $stdBak 'Login.ps1') -Force

                $cmpBak = Join-Path $TargetRoot 'campus-backup-89abcdef'
                New-Item -ItemType Directory -Path $cmpBak -Force | Out-Null
                Copy-Item -LiteralPath $credP -Destination (Join-Path $cmpBak 'f000.bak') -Force
                [IO.File]::WriteAllText((Join-Path $cmpBak 'index.json'), '[{"slot":"f000.bak","relativePath":"credential.xml"}]', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $cmpBak 'task.xml'), '<Task/>', [Text.UTF8Encoding]::new($false))
            }

            Initialize-Stage4RichInstall -TargetRoot $s4WizRoot

            # Test SelfTest BOTH from package CampusSetup.exe AND directly from installed <TargetRoot>\CampusSetup.exe!
            $uSelfRep1 = Join-Path $s4Lab 'uninst-selftest-pkg.json'
            $uSelfPsi1 = [Diagnostics.ProcessStartInfo]::new($wizExe, (
                '-Uninstall -InstallRoot "' + $s4WizRoot + '" -DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start +
                '" -MockStateDirectory "' + $s4Mock + '" -SelfTest -ReportPath "' + $uSelfRep1 + '"'
            ))
            $uSelfPsi1.UseShellExecute = $false
            $uSelfPsi1.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
            $uSelfP1 = [Diagnostics.Process]::Start($uSelfPsi1)
            $null = $uSelfP1.WaitForExit(30000)
            Assert-Equal 'CampusSetup.exe -Uninstall -SelfTest (package) exits 0' 0 $uSelfP1.ExitCode
            $uSelfObj1 = [IO.File]::ReadAllText($uSelfRep1, [Text.Encoding]::UTF8) | ConvertFrom-Json
            Assert-Equal 'WPF uninstall wizard hasIcon true' $true ([bool]$uSelfObj1.hasIcon)
            Assert-Equal 'WPF uninstall wizard defaults to Complete mode' $true ([bool]$uSelfObj1.defaultModeComplete)
            Assert-Equal 'WPF uninstall wizard requires explicit confirm checkbox' $true ((-not [bool]$uSelfObj1.confirmDefaultUnchecked) -eq $false -and (-not [bool]$uSelfObj1.startDefaultDisabled) -eq $false)
            Assert-Equal 'WPF uninstall wizard detected 2 DPAPI accounts' 2 ([int]$uSelfObj1.accountCount)
            Assert-Equal 'WPF uninstall wizard detected 2 backup dirs' 2 ([int]$uSelfObj1.backupCount)
            Assert-Equal 'WPF uninstall wizard detected 2 log files' 2 ([int]$uSelfObj1.logFileCount)
            Assert-Equal 'WPF uninstall wizard detected Wi-Fi target & cache' $true ([bool]$uSelfObj1.hasWifiTarget -and [bool]$uSelfObj1.hasCache)

            # Direct launch of installed <Root>\CampusSetup.exe without -Uninstall auto-detects installed root & self-clones to %TEMP%!
            $uSelfRep2 = Join-Path $s4Lab 'uninst-selftest-installed.json'
            $instSetupExe = Join-Path $s4WizRoot 'CampusSetup.exe'
            $uSelfPsi2 = [Diagnostics.ProcessStartInfo]::new($instSetupExe, (
                '-DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start +
                '" -MockStateDirectory "' + $s4Mock + '" -SelfTest -ReportPath "' + $uSelfRep2 + '"'
            ))
            $uSelfPsi2.UseShellExecute = $false
            $uSelfPsi2.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
            $uSelfP2 = [Diagnostics.Process]::Start($uSelfPsi2)
            $null = $uSelfP2.WaitForExit(30000)
            Assert-Equal 'installed <Root>\CampusSetup.exe auto-uninstall self-clone SelfTest exits 0' 0 $uSelfP2.ExitCode
            $uSelfObj2 = [IO.File]::ReadAllText($uSelfRep2, [Text.Encoding]::UTF8) | ConvertFrom-Json
            Assert-Equal 'installed <Root>\CampusSetup.exe auto-resolved own installRoot' $s4WizRoot ([string]$uSelfObj2.targetRoot)

            function Invoke-RealWpfUninstallJourney {
                param([hashtable]$Spec, [string]$Tag, [string]$ExePath = $wizExe, [string]$TargetRoot = $s4WizRoot)
                $specFile = Join-Path $s4Lab ('uwiz-spec-' + $Tag + '.json')
                $repFile = Join-Path $s4Lab ('uwiz-rep-' + $Tag + '.json')
                [IO.File]::WriteAllText($specFile, ($Spec | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
                $argStr = '-Uninstall -DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start +
                    '" -MockStateDirectory "' + $s4Mock + '" -AutomateScript "' + $specFile + '" -ReportPath "' + $repFile + '"'
                if (-not [string]::IsNullOrWhiteSpace($TargetRoot)) {
                    $argStr = '-InstallRoot "' + $TargetRoot + '" ' + $argStr
                }
                $psi = [Diagnostics.ProcessStartInfo]::new($ExePath, $argStr)
                $psi.UseShellExecute = $false
                $psi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
                $proc = [Diagnostics.Process]::Start($psi)
                $finished = $proc.WaitForExit(45000)
                if (-not $finished) {
                    try { $proc.Kill() } catch { }
                    throw ("WPF Uninstall Wizard journey timed out: " + $Tag)
                }
                $repObj = if ([IO.File]::Exists($repFile)) { [IO.File]::ReadAllText($repFile, [Text.Encoding]::UTF8) | ConvertFrom-Json } else { $null }
                return [pscustomobject]@{ ExitCode = $proc.ExitCode; Report = $repObj }
            }

            # S4-W1: Cancel on Config page -> exit 0, zero files deleted
            $uCancelCfg = Invoke-RealWpfUninstallJourney -Tag 'cancel-cfg' -Spec @{ action = 'CancelOnConfig' }
            Assert-Equal 'WPF uninstall CancelOnConfig exits 0' 0 $uCancelCfg.ExitCode
            Assert-Equal 'WPF uninstall CancelOnConfig kept credential.xml' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'credential.xml')))
            Assert-Equal 'WPF uninstall CancelOnConfig kept CampusSetup.exe' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'CampusSetup.exe')))
            Assert-Equal 'fresh installed root does not contain legacy Uninstall.cmd' $false ([IO.File]::Exists((Join-Path $s4WizRoot $fnUninstCmd)))

            # S4-W2: Unconfirmed checkbox gate -> Start disabled & exits 12
            $uUnconfirmed = Invoke-RealWpfUninstallJourney -Tag 'unconfirmed' -Spec @{ mode = 'Complete'; confirmUninstall = $false; action = 'Uninstall' }
            Assert-Equal 'WPF uninstall unconfirmed disables Start button' $false ([bool]$uUnconfirmed.Report.startButtonEnabled)
            Assert-Equal 'WPF uninstall unconfirmed exits 12' 12 $uUnconfirmed.ExitCode

            # S4-W3: Mid-progress Cancel before commit -> exits 0, cancelled=true, zero deletions
            $uCancelProg = Invoke-RealWpfUninstallJourney -Tag 'cancel-prog' -Spec @{ mode = 'Complete'; confirmUninstall = $true; action = 'CancelDuringProgress' }
            Assert-Equal 'WPF uninstall CancelDuringProgress exits 0' 0 $uCancelProg.ExitCode
            Assert-Equal 'WPF uninstall CancelDuringProgress flagged cancelled' $true ([bool]$uCancelProg.Report.cancelled)
            Assert-Equal 'WPF uninstall CancelDuringProgress kept Login.ps1 & entries' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'Login.ps1')) -and (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $s4WizRoot).Owned)

            # S4-W4: Exclusive file lock on DLL -> hits ErrorPage (ExitCode 13) with ZERO deletions & intact retry entrypoints -> release lock -> in-window Retry in Retain mode succeeds!
            $lockedDll = Join-Path $s4WizRoot 'bin\CampusNetwork.Core.dll'
            $errReadySig = Join-Path $s4Lab 'lock-error-ready.sig'
            $unlockDoneSig = Join-Path $s4Lab 'lock-released.sig'
            $dllLockStream = [IO.File]::Open($lockedDll, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $specLockRetry = Join-Path $s4Lab 'uwiz-spec-lock-retry.json'
            $repLockRetry = Join-Path $s4Lab 'uwiz-rep-lock-retry.json'
            [IO.File]::WriteAllText($specLockRetry, (@{
                mode = 'Retain'
                keepLogs = $true
                confirmUninstall = $true
                action = 'Uninstall'
                retryAfterError = $true
                errorReadySignalFile = $errReadySig
                unlockWaitSignalFile = $unlockDoneSig
            } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
            $psiLR = [Diagnostics.ProcessStartInfo]::new($wizExe, (
                '-Uninstall -InstallRoot "' + $s4WizRoot + '" -DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start +
                '" -MockStateDirectory "' + $s4Mock + '" -AutomateScript "' + $specLockRetry + '" -ReportPath "' + $repLockRetry + '"'
            ))
            $psiLR.UseShellExecute = $false
            $psiLR.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
            $procLR = [Diagnostics.Process]::Start($psiLR)
            try {
                $sigDeadline = [DateTime]::UtcNow.AddSeconds(25)
                while ([DateTime]::UtcNow -lt $sigDeadline -and -not [IO.File]::Exists($errReadySig)) { Start-Sleep -Milliseconds 60 }
                Assert-Equal 'WPF uninstall hit ErrorPage while DLL locked' $true ([IO.File]::Exists($errReadySig))
                # Verify ZERO partial deletions and intact retry entrypoints while on ErrorPage!
                Assert-Equal 'pre-delete lock check kept Login.ps1 untouched' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'Login.ps1')))
                Assert-Equal 'pre-delete lock check kept Uninstall-Release.ps1 retry entry' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'Uninstall-Release.ps1')))
                Assert-Equal 'pre-delete lock check kept CampusSetup.exe retry entry' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'CampusSetup.exe')))
                Assert-Equal 'pre-delete lock check kept StartMenu uninstall lnk' $true ([IO.File]::Exists((Join-Path $s4Start (Get-CampusUninstallShortcutName))))
                Assert-Equal 'pre-delete lock check kept mock Uninstall registry' $true ($null -ne (([IO.File]::ReadAllText((Join-Path $s4Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))
            } finally {
                $dllLockStream.Dispose()
                [IO.File]::WriteAllText($unlockDoneSig, 'unlocked', [Text.UTF8Encoding]::new($false))
            }
            $null = $procLR.WaitForExit(45000)
            $repLRJson = [IO.File]::ReadAllText($repLockRetry, [Text.Encoding]::UTF8) | ConvertFrom-Json
            Assert-Equal 'WPF uninstall lock -> ErrorPage -> BackAndRetry Retain exits 0' 0 $procLR.ExitCode
            Assert-Equal 'WPF uninstall Retain reached Finish page' 'Finish' ([string]$repLRJson.finalPage)
            Assert-Equal 'WPF uninstall Retain flagged keptAccountAndSettings' $true ([bool]$repLRJson.keptAccountAndSettings)
            Assert-Equal 'WPF uninstall Retain flagged keptLogs' $true ([bool]$repLRJson.keptLogs)
            Assert-Equal 'WPF uninstall Retain preserved credential.xml' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'credential.xml')))
            Assert-Equal 'WPF uninstall Retain preserved wifi-target.bin' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'wifi-target.bin')))
            Assert-Equal 'WPF uninstall Retain preserved config.json' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'config.json')))
            Assert-Equal 'WPF uninstall Retain preserved campus-activity.log' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'campus-activity.log')))
            Assert-Equal 'WPF uninstall Retain preserved rotated worker log' $true ([IO.File]::Exists((Join-Path $s4WizRoot 'campus-worker.log.20261227')))
            Assert-Equal 'WPF uninstall Retain STILL purged standard backup passwords' $false ([IO.Directory]::Exists((Join-Path $s4WizRoot 'campus-backup-20261227080000-01ab')))
            Assert-Equal 'WPF uninstall Retain STILL purged compact backup passwords' $false ([IO.Directory]::Exists((Join-Path $s4WizRoot 'campus-backup-89abcdef')))
            Assert-Equal 'WPF uninstall Retain purged sensitive .account-*.tmp' $false ([IO.File]::Exists((Join-Path $s4WizRoot '.account-a1b2c3d4e5f6.tmp')))
            Assert-Equal 'WPF uninstall Retain purged sensitive wifi-target.bin.*.tmp' $false ([IO.File]::Exists((Join-Path $s4WizRoot 'wifi-target.bin.112233445566.tmp')))
            Assert-Equal 'WPF uninstall Retain removed WebView2 cache' $false ([IO.Directory]::Exists((Join-Path $s4WizRoot 'cache')))
            Assert-Equal 'WPF uninstall Retain removed Tray\CampusTray.exe & CampusSetup.exe' $false ([IO.File]::Exists((Join-Path $s4WizRoot 'Tray\CampusTray.exe')) -or [IO.File]::Exists((Join-Path $s4WizRoot 'CampusSetup.exe')))
            Assert-Equal 'WPF uninstall Retain reported residual reasons' $true ([int]$repLRJson.residualCount -ge 4)

            # S4-W5: Re-install over retained data (verifying retained DPAPI accounts work!) + start live Worker + run Complete removal via installed <Root>\CampusSetup.exe self-clone!
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $s4WizRoot -PackageRoot $miniPkg `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                -DesktopDirectory $s4Desk -StartMenuDirectory $s4Start
            $reRead2404002 = & (Join-Path $s4WizRoot 'Set-CampusCredential.ps1') -Operation Read -SelectedUser '2404002' -CredentialPath (Join-Path $s4WizRoot 'credential.xml')
            Assert-Equal 'retained DPAPI account 2404002 survived reinstall cleanly' 'S4Pass#Two22' $reRead2404002.GetNetworkCredential().Password

            $s4LiveWorkerPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $s4WizRoot 'Worker.ps1') + '"'))
            $s4LiveWorkerPsi.UseShellExecute = $false; $s4LiveWorkerPsi.CreateNoWindow = $true
            $s4LiveWorker = [Diagnostics.Process]::Start($s4LiveWorkerPsi)
            $longProcCleanupList.Add($s4LiveWorker)
            $s4WDeadline = [DateTime]::UtcNow.AddSeconds(10)
            while ([DateTime]::UtcNow -lt $s4WDeadline -and (Get-CampusOwnedProcesses -RootPath $s4WizRoot).Worker.Count -lt 1) { Start-Sleep -Milliseconds 100 }
            Assert-Equal 'S4 live Worker running before Complete uninstall' 1 (Get-CampusOwnedProcesses -RootPath $s4WizRoot).Worker.Count

            $uComplete = Invoke-RealWpfUninstallJourney -Tag 'complete-selfclone' -ExePath (Join-Path $s4WizRoot 'CampusSetup.exe') -TargetRoot '' -Spec @{
                mode = 'Complete'; confirmUninstall = $true; action = 'Uninstall'
            }
            $scWait = [DateTime]::UtcNow.AddSeconds(5)
            while ([DateTime]::UtcNow -lt $scWait -and [IO.Directory]::Exists($s4WizRoot)) { Start-Sleep -Milliseconds 60 }
            Assert-Equal 'WPF Complete uninstall via installed CampusSetup.exe self-clone exits 0' 0 $uComplete.ExitCode
            Assert-Equal 'WPF Complete uninstall reached Finish' 'Finish' ([string]$uComplete.Report.finalPage)
            Assert-Equal 'WPF Complete uninstall stopped live Worker' 0 (Get-CampusOwnedProcesses -RootPath $s4WizRoot).TotalCount
            Assert-Equal 'WPF Complete uninstall removed empty dedicated root' $false ([IO.Directory]::Exists($s4WizRoot))
            Assert-Equal 'WPF Complete uninstall preserved parent directory & sibling file' 'PARENT-SIBLING-SAFE' ([IO.File]::ReadAllText($s4ParentSibling, [Text.Encoding]::UTF8))
            Assert-Equal 'WPF Complete uninstall removed task, Run, Uninstall reg & shortcuts' $false (
                (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $s4WizRoot).Exists -or
                [IO.File]::Exists((Join-Path $s4Desk $expectedShortcutName)) -or
                [IO.File]::Exists((Join-Path $s4Start $expectedShortcutName)) -or
                [IO.File]::Exists((Join-Path $s4Start (Get-CampusUninstallShortcutName)))
            )

            # S4-W6: Repeat idempotent execution on already-removed root (both WPF wizard & cmdlet)
            $uRepeatWiz = Invoke-RealWpfUninstallJourney -Tag 'repeat-idempotent' -TargetRoot $s4WizRoot -Spec @{
                mode = 'Complete'; confirmUninstall = $true; action = 'Uninstall'
            }
            Assert-Equal 'repeat WPF uninstall on already-removed root exits 0' 0 $uRepeatWiz.ExitCode
            Assert-Equal 'repeat WPF uninstall flagged alreadyRemoved' $true ([bool]$uRepeatWiz.Report.alreadyRemoved)
            $uRepeatCmd = Uninstall-CampusAutoLogin -RootPath $s4WizRoot -Complete -DesktopDirectory $s4Desk -StartMenuDirectory $s4Start -PassThru
            Assert-Equal 'repeat Uninstall-CampusAutoLogin on already-removed root is idempotent' $true ([bool]$uRepeatCmd.AlreadyRemoved)

            # 4C: CLI Mutual Exclusion, Installed Uninstall.cmd Cancel Safety, CLI 'K' Keep Option & Start Menu .lnk Execution
            $s4EntryRoot = Join-Path $s4Lab 'entrypoints\AHU-Campus-Helper-Windows'
            Initialize-Stage4RichInstall -TargetRoot $s4EntryRoot

            # Mutual exclusion exit code 12 checks
            foreach ($badArgs in @(
                '-Complete -KeepAccountAndSettings -Quiet',
                '-RemoveLogs -KeepLogs -Quiet',
                '-Wizard -Quiet'
            )) {
                $badPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $s4EntryRoot 'Uninstall-Release.ps1') + '" -InstallRoot "' + $s4EntryRoot + '" ' + $badArgs))
                $badPsi.UseShellExecute = $false; $badPsi.CreateNoWindow = $true
                $badPsi.RedirectStandardOutput = $true; $badPsi.RedirectStandardError = $true
                $badP = [Diagnostics.Process]::Start($badPsi)
                $null = $badP.StandardOutput.ReadToEnd(); $null = $badP.WaitForExit(20000)
                Assert-Equal ("CLI mutual exclusion rejected [$badArgs] with 12") 12 $badP.ExitCode
            }

            # User cancellation inside installed <Root>\CampusSetup.exe -Uninstall -NoWizard MUST NOT self-delete CampusSetup.exe!
            $cancelExePsi = [Diagnostics.ProcessStartInfo]::new((Join-Path $s4EntryRoot 'CampusSetup.exe'), ('-Uninstall -InstallRoot "' + $s4EntryRoot + '" -NoWizard -DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start + '"'))
            $cancelExePsi.UseShellExecute = $false; $cancelExePsi.CreateNoWindow = $true
            $cancelExePsi.RedirectStandardInput = $true; $cancelExePsi.RedirectStandardOutput = $true; $cancelExePsi.RedirectStandardError = $true
            $cancelExePsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
            $cancelExeP = [Diagnostics.Process]::Start($cancelExePsi)
            $cancelExeP.StandardInput.Write("N`r`n`r`n")
            $cancelExeP.StandardInput.Close()
            $null = $cancelExeP.StandardOutput.ReadToEnd(); $null = $cancelExeP.WaitForExit(25000)
            Assert-Equal 'installed CampusSetup.exe user cancel exits 0' 0 $cancelExeP.ExitCode
            Assert-Equal 'installed CampusSetup.exe user cancel preserved CampusSetup.exe!' $true ([IO.File]::Exists((Join-Path $s4EntryRoot 'CampusSetup.exe')))

            # Start Menu Uninstall .lnk points directly to GUI CampusSetup.exe AND still supports -NoWizard CLI K/N execution!
            $smUninstLnk = Join-Path $s4Start (Get-CampusUninstallShortcutName)
            $wshCheck = New-Object -ComObject WScript.Shell
            $smSc = $wshCheck.CreateShortcut($smUninstLnk)
            $smTargetExe = [string]$smSc.TargetPath
            $smTargetArgs = [string]$smSc.Arguments
            Assert-Equal 'Start Menu Uninstall .lnk targets CampusSetup.exe directly (zero console flash)' (Join-Path $s4EntryRoot 'CampusSetup.exe') $smTargetExe
            Assert-Equal 'Start Menu Uninstall .lnk arguments start with -Uninstall' $true ($smTargetArgs.StartsWith('-Uninstall ', [StringComparison]::OrdinalIgnoreCase))
            $smPsi = [Diagnostics.ProcessStartInfo]::new($smTargetExe, ($smTargetArgs + ' -NoWizard -DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start + '"'))
            $smPsi.UseShellExecute = $false; $smPsi.CreateNoWindow = $true
            $smPsi.RedirectStandardInput = $true; $smPsi.RedirectStandardOutput = $true; $smPsi.RedirectStandardError = $true
            $smPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
            $smP = [Diagnostics.Process]::Start($smPsi)
            $smP.StandardInput.Write("K`r`nN`r`n")
            $smP.StandardInput.Close()
            $null = $smP.StandardOutput.ReadToEnd(); $null = $smP.WaitForExit(30000)
            $wSmSelfDel = [DateTime]::UtcNow.AddSeconds(4)
            while ([DateTime]::UtcNow -lt $wSmSelfDel -and [IO.File]::Exists((Join-Path $s4EntryRoot 'CampusSetup.exe'))) { Start-Sleep -Milliseconds 100 }
            Assert-Equal 'Start Menu Uninstall .lnk interactive K/N exits 0' 0 $smP.ExitCode
            Assert-Equal 'Start Menu K/N self-deleted CampusSetup.exe while retaining data' $false ([IO.File]::Exists((Join-Path $s4EntryRoot 'CampusSetup.exe')))
            Assert-Equal 'Start Menu K/N kept credential.xml & logs' $true ([IO.File]::Exists((Join-Path $s4EntryRoot 'credential.xml')) -and [IO.File]::Exists((Join-Path $s4EntryRoot 'campus-activity.log')))
            Assert-Equal 'Start Menu K/N still purged backup passwords' 0 @(Get-ChildItem -LiteralPath $s4EntryRoot -Directory -Filter 'campus-backup-*').Count

            # Package Uninstall.cmd -Complete cleans remaining retained root completely
            $pkgUnCmdPath = Join-Path $miniPkg $fnUninstCmd
            $pkgCompletePsi = [Diagnostics.ProcessStartInfo]::new('cmd.exe', ('/c ""' + $pkgUnCmdPath + '" -InstallRoot "' + $s4EntryRoot + '" -DesktopDirectory "' + $s4Desk + '" -StartMenuDirectory "' + $s4Start + '" -Complete -Quiet"'))
            $pkgCompletePsi.UseShellExecute = $false; $pkgCompletePsi.CreateNoWindow = $true
            $pkgCompletePsi.RedirectStandardOutput = $true; $pkgCompletePsi.RedirectStandardError = $true
            $pkgCompletePsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4Mock
            $pkgCompleteP = [Diagnostics.Process]::Start($pkgCompletePsi)
            $null = $pkgCompleteP.StandardOutput.ReadToEnd(); $null = $pkgCompleteP.WaitForExit(30000)
            Assert-Equal 'package Uninstall.cmd -Complete over retained data-only root exits 0' 0 $pkgCompleteP.ExitCode
            Assert-Equal 'package Uninstall.cmd -Complete removed data-only confirmed root' $false ([IO.Directory]::Exists($s4EntryRoot))

            # 4D: Adversarial Zero-False-Deletion Suite
            #   - Unowned non-empty dir (12), Unowned empty non-dedicated dir preserved, Foreign OwnerSidMismatch (12)
            #   - Root junction (14), Managed subdir/leaf junctions (14 before stopping Worker)
            #   - Tampered valid-hash manifest, mixed backup, disguised backup/cache/log, personal subdirs, locked external sentinels
            #   - Multi-instance live Worker & system entry conflict preservation, Concurrency mutex (13), Long roots (214, 223, 224)
            $unownedNonEmpty = Join-Path $s4Lab 'foreign-project'
            New-Item -ItemType Directory -Path $unownedNonEmpty -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $unownedNonEmpty 'readme.md'), 'DO-NOT-DELETE', [Text.UTF8Encoding]::new($false))
            $unownedCode = ''
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $unownedNonEmpty -Complete
            } catch {
                $unownedCode = Get-CampusInstallErrorCode $_
            }
            Assert-Equal 'unowned non-empty directory rejected with OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $unownedCode
            Assert-Equal 'unowned non-empty directory file untouched' 'DO-NOT-DELETE' ([IO.File]::ReadAllText((Join-Path $unownedNonEmpty 'readme.md'), [Text.Encoding]::UTF8))

            $unownedEmpty = Join-Path $s4Lab 'empty-user-folder'
            New-Item -ItemType Directory -Path $unownedEmpty -Force | Out-Null
            $emptyRes = Uninstall-CampusAutoLogin -RootPath $unownedEmpty -Complete -NoShortcuts -NoUninstallEntry -PassThru
            Assert-Equal 'unowned empty directory NOT confirmed owned' $false ([bool]$emptyRes.RemovedEmptyRootDirectory)
            Assert-Equal 'unowned empty directory preserved on disk' $true ([IO.Directory]::Exists($unownedEmpty))

            $foreignSidRoot = Join-Path $s4Lab 'foreign-sid\AHU-Campus-Helper-Windows'
            New-Item -ItemType Directory -Path $foreignSidRoot -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $miniPkg 'payload\CampusInstall.psm1') -Destination (Join-Path $foreignSidRoot 'CampusInstall.psm1') -Force
            [IO.File]::WriteAllText((Join-Path $foreignSidRoot 'Login.ps1'), '# foreign-user', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $foreignSidRoot 'install-manifest.json'), '{"schemaVersion":1,"appId":"AHU-Campus-Helper-Windows","appVersion":"1.0.17","ownerSid":"S-1-5-21-999999999-888888888-777777777-1001","installRoot":"C:\\fake","managedFiles":[],"managedDirectories":[],"systemEntries":{},"integritySha256":"00"}', [Text.UTF8Encoding]::new($false))
            $foreignSidCode = ''
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $foreignSidRoot -Complete
            } catch {
                $foreignSidCode = Get-CampusInstallErrorCode $_
            }
            Assert-Equal 'foreign OwnerSidMismatch rejected with OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $foreignSidCode
            Assert-Equal 'foreign user Login.ps1 untouched' '# foreign-user' ([IO.File]::ReadAllText((Join-Path $foreignSidRoot 'Login.ps1'), [Text.Encoding]::UTF8))

            # Root junction & Managed leaf junction pre-flight defense during uninstall
            $s4ExtVault = Join-Path $s4Lab 'external-vault'
            New-Item -ItemType Directory -Path $s4ExtVault -Force | Out-Null
            $s4ExtSentinel = Join-Path $s4ExtVault 'vault-sentinel.txt'
            [IO.File]::WriteAllText($s4ExtSentinel, 'VAULT-NEVER-OPEN-OR-DELETE', [Text.UTF8Encoding]::new($false))

            $rootJuncPath = Join-Path $s4Lab 'root-junc-trap'
            $null = & cmd.exe /c ('mklink /J "' + $rootJuncPath + '" "' + $s4ExtVault + '"') 2>&1
            $juncCleanupList.Add($rootJuncPath)

            $advRoot = Join-Path $s4Lab 'adversarial\AHU-Campus-Helper-Windows'
            $advParentSentinel = Join-Path $s4Lab 'adversarial\outside-parent-sentinel.txt'
            New-Item -ItemType Directory -Path (Split-Path -Parent $advRoot) -Force | Out-Null
            [IO.File]::WriteAllText($advParentSentinel, 'OUTSIDE-PARENT-KEEP', [Text.UTF8Encoding]::new($false))
            Initialize-Stage4RichInstall -TargetRoot $advRoot -IsolatedOnly

            # Plant managed leaf junction (Login.ps1 -> external-vault) while live Worker runs -> rejected pre-flight WITHOUT stopping Worker!
            Remove-Item -LiteralPath (Join-Path $advRoot 'Login.ps1') -Force
            $advLeafJunc = Join-Path $advRoot 'Login.ps1'
            $null = & cmd.exe /c ('mklink /J "' + $advLeafJunc + '" "' + $s4ExtVault + '"') 2>&1
            $juncCleanupList.Add($advLeafJunc)

            $advWorkerPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $advRoot 'Worker.ps1') + '"'))
            $advWorkerPsi.UseShellExecute = $false; $advWorkerPsi.CreateNoWindow = $true
            $advWorkerP = [Diagnostics.Process]::Start($advWorkerPsi)
            $longProcCleanupList.Add($advWorkerP)
            $advWWait = [DateTime]::UtcNow.AddSeconds(10)
            while ([DateTime]::UtcNow -lt $advWWait -and (Get-CampusOwnedProcesses -RootPath $advRoot).Worker.Count -lt 1) { Start-Sleep -Milliseconds 100 }

            $vaultLock = [IO.File]::Open($s4ExtSentinel, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                $rjCode = ''
                try { $null = Uninstall-CampusAutoLogin -RootPath $rootJuncPath -Complete } catch { $rjCode = Get-CampusInstallErrorCode $_ }
                Assert-Equal 'uninstall root junction rejected with ACCESS_DENIED_OR_ELEVATED' 'ACCESS_DENIED_OR_ELEVATED' $rjCode

                $ljCode = ''
                try { $null = Uninstall-CampusAutoLogin -RootPath $advRoot -Complete } catch { $ljCode = Get-CampusInstallErrorCode $_ }
                Assert-Equal 'uninstall managed leaf junction rejected pre-flight with ACCESS_DENIED_OR_ELEVATED' 'ACCESS_DENIED_OR_ELEVATED' $ljCode
                Assert-Equal 'uninstall managed leaf junction reject did NOT stop running Worker' 1 (Get-CampusOwnedProcesses -RootPath $advRoot).Worker.Count

                # Concurrency mutex check while Worker still running
                & cmd.exe /c ('rmdir "' + $advLeafJunc + '"') | Out-Null
                [void]$juncCleanupList.Remove($advLeafJunc)
                Copy-Item -LiteralPath (Join-Path $miniPkg 'payload\Login.ps1') -Destination (Join-Path $advRoot 'Login.ps1') -Force

                $mtxName = & (Get-Module CampusInstall) { param($r) Get-CampusUserRootScopedKernelName -Component 'Install' -NormalizedRoot $r } ([IO.Path]::GetFullPath($advRoot).TrimEnd('\'))
                $createdNew = $false
                $heldMutex = [Threading.Mutex]::new($true, $mtxName, [ref]$createdNew)
                try {
                    $mtxPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $advRoot 'Uninstall-Release.ps1') + '" -InstallRoot "' + $advRoot + '" -Complete -Quiet'))
                    $mtxPsi.UseShellExecute = $false; $mtxPsi.CreateNoWindow = $true
                    $mtxPsi.RedirectStandardOutput = $true; $mtxPsi.RedirectStandardError = $true
                    $mtxP = [Diagnostics.Process]::Start($mtxPsi)
                    $null = $mtxP.StandardOutput.ReadToEnd(); $null = $mtxP.WaitForExit(20000)
                    Assert-Equal 'concurrent uninstall while mutex held exits 13 without stopping Worker' 13 $mtxP.ExitCode
                    Assert-Equal 'concurrent uninstall reject kept Worker alive' 1 (Get-CampusOwnedProcesses -RootPath $advRoot).Worker.Count
                } finally {
                    try { $heldMutex.ReleaseMutex() } catch { }
                    $heldMutex.Dispose()
                }

                # Now plant ALL adversarial artifacts inside $advRoot:
                # 1) Forged valid-hash manifest injecting ..\outside-parent-sentinel.txt & personal-docs\thesis.docx
                $advMan = [IO.File]::ReadAllText((Join-Path $advRoot 'install-manifest.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
                $advMan.managedFiles = @($advMan.managedFiles) + @(
                    [pscustomobject]@{ relativePath = '..\outside-parent-sentinel.txt'; sha256 = ('a' * 64); category = 'payload' },
                    [pscustomobject]@{ relativePath = 'personal-docs\thesis.docx'; sha256 = ('b' * 64); category = 'userData' }
                )
                $normAMR = $advMan.installRoot.TrimEnd('\', '/').ToLowerInvariant()
                $feA = @($advMan.managedFiles | ForEach-Object { (($_.relativePath -replace '/', '\').Trim().ToLowerInvariant() + '=' + $_.sha256.Trim().ToLowerInvariant() + ':' + $_.category.Trim().ToLowerInvariant()) } | Sort-Object) -join ';'
                $deA = @($advMan.managedDirectories | ForEach-Object { (($_ -replace '/', '\').Trim().ToLowerInvariant()) } | Sort-Object) -join ';'
                $seA = $advMan.systemEntries
                $canonA = [string]::Join('|', [string[]]@(
                    ('v' + $advMan.schemaVersion), $advMan.appId, $advMan.appVersion, $advMan.ownerSid.ToLowerInvariant(), $normAMR, $feA, $deA,
                    (([bool]$seA.task.registered).ToString().ToLowerInvariant() + ':' + $seA.task.taskPath + ':' + $seA.task.taskName),
                    (([bool]$seA.runRegistry.registered).ToString().ToLowerInvariant() + ':' + $seA.runRegistry.valueName),
                    (([bool]$seA.uninstallRegistry.registered).ToString().ToLowerInvariant() + ':' + $seA.uninstallRegistry.keyName),
                    (([bool]$seA.desktopShortcut.requested).ToString().ToLowerInvariant() + ':' + $seA.desktopShortcut.fileName),
                    (([bool]$seA.startMenuShortcut.requested).ToString().ToLowerInvariant() + ':' + $seA.startMenuShortcut.fileName),
                    (([bool]$seA.startMenuUninstallShortcut.requested).ToString().ToLowerInvariant() + ':' + $seA.startMenuUninstallShortcut.fileName)
                ))
                $shaA = [Security.Cryptography.SHA256]::Create()
                try { $advMan.integritySha256 = [BitConverter]::ToString($shaA.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonA))).Replace('-', '').ToLowerInvariant() } finally { $shaA.Dispose() }
                [IO.File]::WriteAllText((Join-Path $advRoot 'install-manifest.json'), ($advMan | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

                # 2) Personal files & deep subdir + personal junction to locked external sentinel
                New-Item -ItemType Directory -Path (Join-Path $advRoot 'personal-docs\2026') -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $advRoot 'my-notes.txt'), 'USER-ROOT-NOTE', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $advRoot 'personal-docs\thesis.docx'), 'USER-THESIS-DOC', [Text.UTF8Encoding]::new($false))
                $advPersJunc = Join-Path $advRoot 'personal-docs\vault-junc'
                $null = & cmd.exe /c ('mklink /J "' + $advPersJunc + '" "' + $s4ExtVault + '"') 2>&1
                $juncCleanupList.Add($advPersJunc)

                # 3) Disguised backups (campus-backup-personal & campus-backup-deadbeef with non-Campus file)
                New-Item -ItemType Directory -Path (Join-Path $advRoot 'campus-backup-personal'), (Join-Path $advRoot 'campus-backup-deadbeef') -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $advRoot 'campus-backup-personal\photo.jpg'), 'DISGUISED-BACKUP-PHOTO', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $advRoot 'campus-backup-deadbeef\secret.txt'), 'DISGUISED-HEX-BACKUP', [Text.UTF8Encoding]::new($false))

                # 4) MIXED valid backup (campus-backup-20261227080000-01ab has credential.xml + wifi-target.bin + user-dropped keep-in-backup.txt + nested junction!)
                $mixedBakDir = Join-Path $advRoot 'campus-backup-20261227080000-01ab'
                [IO.File]::WriteAllText((Join-Path $mixedBakDir 'keep-in-backup.txt'), 'USER-FILE-IN-MIXED-BACKUP', [Text.UTF8Encoding]::new($false))
                New-Item -ItemType Directory -Path (Join-Path $mixedBakDir 'lvl1') -Force | Out-Null
                $mixedBakJunc = Join-Path $mixedBakDir 'lvl1\ext-link'
                $null = & cmd.exe /c ('mklink /J "' + $mixedBakJunc + '" "' + $s4ExtVault + '"') 2>&1
                $juncCleanupList.Add($mixedBakJunc)

                # 5) MIXED / disguised cache (cache\w-123456789abc + nested junction cache\lvl1\ext-cache-link + user file cache\user-cache.dat)
                [IO.File]::WriteAllText((Join-Path $advRoot 'cache\user-cache.dat'), 'USER-CACHE-KEEP', [Text.UTF8Encoding]::new($false))
                New-Item -ItemType Directory -Path (Join-Path $advRoot 'cache\lvl1') -Force | Out-Null
                $mixedCacheJunc = Join-Path $advRoot 'cache\lvl1\ext-cache-link'
                $null = & cmd.exe /c ('mklink /J "' + $mixedCacheJunc + '" "' + $s4ExtVault + '"') 2>&1
                $juncCleanupList.Add($mixedCacheJunc)

                # 6) Disguised logs (personal.log, campus-notes.log, and NUL-byte binary disguised as campus-tray.log)
                [IO.File]::WriteAllText((Join-Path $advRoot 'personal.log'), 'USER-PERSONAL-LOG', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $advRoot 'campus-notes.log'), 'USER-CAMPUS-NOTES-LOG', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllBytes((Join-Path $advRoot 'campus-tray.log'), [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A, 0x1A))

                # 7) Spin up Instance B owning system entries & its own live Worker to verify zero cross-instance interference!
                $otherInstRoot = Join-Path $s4Lab 'instance-other\AHU-Campus-Helper-Windows'
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $otherInstRoot -PackageRoot $miniPkg `
                    -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                    -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -RegisterUninstallEntry `
                    -DesktopDirectory $s4Desk -StartMenuDirectory $s4Start
                [IO.File]::WriteAllText((Join-Path $otherInstRoot 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}', [Text.UTF8Encoding]::new($false))
                $otherWPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $otherInstRoot 'Worker.ps1') + '"'))
                $otherWPsi.UseShellExecute = $false; $otherWPsi.CreateNoWindow = $true
                $otherWP = [Diagnostics.Process]::Start($otherWPsi)
                $longProcCleanupList.Add($otherWP)
                $oWait = [DateTime]::UtcNow.AddSeconds(10)
                while ([DateTime]::UtcNow -lt $oWait -and (Get-CampusOwnedProcesses -RootPath $otherInstRoot).Worker.Count -lt 1) { Start-Sleep -Milliseconds 100 }

                # Execute Complete uninstall on $advRoot while external sentinel is FileShare.None locked AND $otherInstRoot is live!
                $advRes = Uninstall-CampusAutoLogin -RootPath $advRoot -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                    -RegisterTask -RemoveUninstallEntry -PreserveUnownedSystemEntries -DesktopDirectory $s4Desk -StartMenuDirectory $s4Start `
                    -Complete -PassThru
                [void]$juncCleanupList.Remove($mixedBakJunc)
                [void]$juncCleanupList.Remove($mixedCacheJunc)

                Assert-Equal 'adversarial uninstall detected tampered manifest without trusting it' $true ($advRes.ManifestStatus.StartsWith('Anomalous:'))
                Assert-Equal 'adversarial uninstall stopped advRoot Worker' 0 (Get-CampusOwnedProcesses -RootPath $advRoot).TotalCount
                Assert-Equal 'adversarial uninstall did NOT stop other instance Worker' 1 (Get-CampusOwnedProcesses -RootPath $otherInstRoot).Worker.Count
                Assert-Equal 'adversarial uninstall preserved other instance Task/Registry/Shortcuts' $true (
                    (Test-CampusTaskOwned -TaskName 'AHUCampusHelper' -ExpectedRoot $otherInstRoot).Owned -and
                    (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $s4Desk $expectedShortcutName) -RootPath $otherInstRoot).Owned
                )
                Assert-Equal 'adversarial uninstall removed advRoot credential.xml, wifi-target.bin, config.json & valid logs' $false (
                    [IO.File]::Exists((Join-Path $advRoot 'credential.xml')) -or
                    [IO.File]::Exists((Join-Path $advRoot 'wifi-target.bin')) -or
                    [IO.File]::Exists((Join-Path $advRoot 'config.json')) -or
                    [IO.File]::Exists((Join-Path $advRoot 'campus-activity.log')) -or
                    [IO.File]::Exists((Join-Path $advRoot 'Tray\CampusTray.exe'))
                )
                Assert-Equal 'adversarial mixed backup purged credential.xml & wifi-target.bin' $false (
                    [IO.File]::Exists((Join-Path $mixedBakDir 'credential.xml')) -or
                    [IO.File]::Exists((Join-Path $mixedBakDir 'wifi-target.bin')) -or
                    [IO.File]::Exists((Join-Path $mixedBakDir 'Login.ps1'))
                )
                Assert-Equal 'adversarial mixed backup PRESERVED user file keep-in-backup.txt' 'USER-FILE-IN-MIXED-BACKUP' ([IO.File]::ReadAllText((Join-Path $mixedBakDir 'keep-in-backup.txt'), [Text.Encoding]::UTF8))
                Assert-Equal 'adversarial disguised backups PRESERVED' $true (
                    ([IO.File]::ReadAllText((Join-Path $advRoot 'campus-backup-personal\photo.jpg'), [Text.Encoding]::UTF8) -eq 'DISGUISED-BACKUP-PHOTO') -and
                    ([IO.File]::ReadAllText((Join-Path $advRoot 'campus-backup-deadbeef\secret.txt'), [Text.Encoding]::UTF8) -eq 'DISGUISED-HEX-BACKUP')
                )
                Assert-Equal 'adversarial mixed cache removed w-* WebView2 dir but PRESERVED user-cache.dat' $true (
                    (-not [IO.Directory]::Exists((Join-Path $advRoot 'cache\w-123456789abc'))) -and
                    ([IO.File]::ReadAllText((Join-Path $advRoot 'cache\user-cache.dat'), [Text.Encoding]::UTF8) -eq 'USER-CACHE-KEEP')
                )
                Assert-Equal 'adversarial disguised logs & binary .log PRESERVED' $true (
                    [IO.File]::Exists((Join-Path $advRoot 'personal.log')) -and
                    [IO.File]::Exists((Join-Path $advRoot 'campus-notes.log')) -and
                    [IO.File]::Exists((Join-Path $advRoot 'campus-tray.log'))
                )
                Assert-Equal 'adversarial personal files & forged outside parent sentinel PRESERVED' $true (
                    ([IO.File]::ReadAllText((Join-Path $advRoot 'my-notes.txt'), [Text.Encoding]::UTF8) -eq 'USER-ROOT-NOTE') -and
                    ([IO.File]::ReadAllText((Join-Path $advRoot 'personal-docs\thesis.docx'), [Text.Encoding]::UTF8) -eq 'USER-THESIS-DOC') -and
                    ([IO.File]::ReadAllText($advParentSentinel, [Text.Encoding]::UTF8) -eq 'OUTSIDE-PARENT-KEEP')
                )
                Assert-Equal 'adversarial non-empty root kept and reported residual reasons' $true ([IO.Directory]::Exists($advRoot) -and @($advRes.ResidualItems).Count -ge 6)

                Uninstall-CampusAutoLogin -RootPath $otherInstRoot -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RemoveUninstallEntry -DesktopDirectory $s4Desk -StartMenuDirectory $s4Start -Complete
            } finally {
                $vaultLock.Dispose()
            }
            Assert-Equal 'external vault sentinel untouched across all junction tests' 'VAULT-NEVER-OPEN-OR-DELETE' ([IO.File]::ReadAllText($s4ExtSentinel, [Text.Encoding]::UTF8))

            # 4E: Long-root atomic credential/wifi temp names at len=214 & Complete uninstall at len=214 and len=223 (vs len=224 pre-flight block)
            foreach ($uLen in @(214, 223)) {
                $uPad = $uLen - $lenLab.Length - 1 - 1 - $dedLeaf.Length
                $uPar = Join-Path $lenLab (($uLen.ToString()[2]) + ('q' * ($uPad - 1)))
                $uRt = Join-Path $uPar $dedLeaf
                Assert-Equal ("long uninstall root exact length $uLen") $uLen $uRt.Length
                New-Item -ItemType Directory -Path (Join-Path $uRt 'Tray'), (Join-Path $uRt 'bin') -Force | Out-Null
                foreach ($fRel in @('Runtime.ps1', 'CampusStorage.psm1', 'CampusInstall.psm1', 'Set-CampusCredential.ps1', 'Login.ps1', 'Worker.ps1', 'Tray\CampusTray.exe', 'Tray\CampusNetwork.Core.dll')) {
                    Copy-Item -LiteralPath (Join-Path $miniPkg ('payload\' + $fRel)) -Destination (Join-Path $uRt $fRel) -Force
                }
                if ($uLen -eq 214) {
                    $secL = ConvertTo-SecureString 'Long214#Pass' -AsPlainText -Force
                    $null = & (Join-Path $uRt 'Set-CampusCredential.ps1') -Operation Save -UserName '21401' -Password $secL -CredentialPath (Join-Path $uRt 'credential.xml')
                    Assert-Equal 'Set-CampusCredential atomic save works cleanly at len=214' $true ([IO.File]::Exists((Join-Path $uRt 'credential.xml')))
                } else {
                    [IO.File]::WriteAllText((Join-Path $uRt 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}', [Text.UTF8Encoding]::new($false))
                }
                $uLongRes = Uninstall-CampusAutoLogin -RootPath $uRt -Complete -NoShortcuts -NoUninstallEntry -PassThru
                Assert-Equal ("Complete uninstall at len=$uLen removed empty root") $true ([bool]$uLongRes.RemovedEmptyRootDirectory -and -not [IO.Directory]::Exists($uRt))
            }
            $pad224 = 224 - $lenLab.Length - 1 - 1 - $dedLeaf.Length
            $root224 = Join-Path (Join-Path $lenLab ('Z' + ('w' * ($pad224 - 1)))) $dedLeaf
            New-Item -ItemType Directory -Path $root224 -Force | Out-Null
            Assert-Equal 'over-limit uninstall root exact length 224' 224 $root224.Length
            $code224 = ''
            try { $null = Uninstall-CampusAutoLogin -RootPath $root224 -Complete -NoShortcuts -NoUninstallEntry } catch { $code224 = Get-CampusInstallErrorCode $_ }
            Assert-Equal 'over-limit len=224 uninstall blocked pre-flight cleanly' 'INVALID_PARAMETER_OR_CONFLICT' $code224

            # =================================================================
            # Stage 4F: Targeted Regressions for Stage 4 Independent Acceptance
            #   1) All 5 same-name different-content misdelete classes (unowned
            #      roots + replaced files inside manifest & non-manifest roots)
            #   2) Real production WMI Win32_Process msedgewebview2.exe query &
            #      strict cache\w-<12hex> vs cache\my-personal-webview boundary
            #   3) Post-precheck TOCTOU locked cache & deferred CampusSetup.exe
            #      + end-to-end retry from the SAME registered entrypoint
            #   4) Keep-logs-only reinstall (QuietUninstallString, -Quiet,
            #      -NoWizard, WPF Wizard keep-logs-only, and custom root)
            #   5) Trailing backslash argument forwarding
            # =================================================================
            $s4fBase = Join-Path $s4Lab 's4f'
            $s4fMock = Join-Path $s4fBase 'mock'
            $s4fDesk = Join-Path $s4fBase 'desk'
            $s4fStart = Join-Path $s4fBase 'start'
            New-Item -ItemType Directory -Path $s4fBase, $s4fMock, $s4fDesk, $s4fStart -Force | Out-Null
            $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s4fMock
            $fnReadmeTxt = [regex]::Unescape('\u4f7f\u7528\u8bf4\u660e.txt')

            # 4F-1: Unrelated / ambiguous roots with same-name files MUST fail pre-flight (OWNERSHIP_CONFLICT) with zero deletions
            $f1Proj = Join-Path $s4fBase 'MyCourseProject'
            New-Item -ItemType Directory -Path $f1Proj -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $f1Proj 'Login.ps1'), "Write-Host 'course login'", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $f1Proj 'Setup.ps1'), "Write-Host 'course setup'", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $f1Proj 'config.json'), '{"course":"CS101"}', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $f1Proj $fnReadmeTxt), 'course notes', [Text.UTF8Encoding]::new($false))
            $c4f1 = ''
            try { $null = Uninstall-CampusAutoLogin -RootPath $f1Proj -Complete -NoShortcuts -NoUninstallEntry } catch { $c4f1 = Get-CampusInstallErrorCode $_ }
            Assert-Equal '4F-1 unrelated Login.ps1+Setup.ps1 rejected OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $c4f1
            Assert-Equal '4F-1 unrelated Login.ps1+config+readme preserved' $true (
                [IO.File]::Exists((Join-Path $f1Proj 'Login.ps1')) -and
                [IO.File]::Exists((Join-Path $f1Proj 'config.json')) -and
                [IO.File]::Exists((Join-Path $f1Proj $fnReadmeTxt))
            )

            $f2Diary = Join-Path $s4fBase 'MyCampusDiary'
            New-Item -ItemType Directory -Path $f2Diary -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $f2Diary 'campus.log'), "2026-12-27 Today I studied at library.`r`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $f2Diary 'config.json'), '{"diary":true}', [Text.UTF8Encoding]::new($false))
            $c4f2 = ''
            try { $null = Uninstall-CampusAutoLogin -RootPath $f2Diary -Complete -NoShortcuts -NoUninstallEntry } catch { $c4f2 = Get-CampusInstallErrorCode $_ }
            Assert-Equal '4F-2 unrelated prose campus.log folder rejected OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $c4f2
            Assert-Equal '4F-2 prose campus.log & config.json preserved' $true ([IO.File]::Exists((Join-Path $f2Diary 'campus.log')) -and [IO.File]::Exists((Join-Path $f2Diary 'config.json')))

            $f3Cache = Join-Path $s4fBase 'MyCacheNotes'
            New-Item -ItemType Directory -Path (Join-Path $f3Cache 'cache\w-0123456789ab') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $f3Cache 'cache\w-0123456789ab\my-thesis.txt'), 'THESIS-SAFE', [Text.UTF8Encoding]::new($false))
            $c4f3 = ''
            try { $null = Uninstall-CampusAutoLogin -RootPath $f3Cache -Complete -NoShortcuts -NoUninstallEntry } catch { $c4f3 = Get-CampusInstallErrorCode $_ }
            Assert-Equal '4F-3 unrelated cache\w-<12hex>\my-thesis.txt rejected OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $c4f3
            Assert-Equal '4F-3 my-thesis.txt preserved' 'THESIS-SAFE' ([IO.File]::ReadAllText((Join-Path $f3Cache 'cache\w-0123456789ab\my-thesis.txt')))

            $f4FakeTray = Join-Path $s4fBase 'MyFakeExeDir'
            New-Item -ItemType Directory -Path (Join-Path $f4FakeTray 'Tray') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $f4FakeTray 'Tray\CampusTray.exe'), 'NOT-A-PE-BINARY', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $f4FakeTray 'config.json'), '{"fake":1}', [Text.UTF8Encoding]::new($false))
            $c4f4 = ''
            try { $null = Uninstall-CampusAutoLogin -RootPath $f4FakeTray -Complete -NoShortcuts -NoUninstallEntry } catch { $c4f4 = Get-CampusInstallErrorCode $_ }
            Assert-Equal '4F-4 unrelated text CampusTray.exe rejected OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $c4f4
            Assert-Equal '4F-4 fake CampusTray.exe & config.json preserved' $true ([IO.File]::Exists((Join-Path $f4FakeTray 'Tray\CampusTray.exe')) -and [IO.File]::Exists((Join-Path $f4FakeTray 'config.json')))

            # Same-name replaced files INSIDE genuine root (tested BOTH with valid manifest AND without manifest!)
            foreach ($withMan in @($true, $false)) {
                $mTag = if ($withMan) { 'with-manifest' } else { 'no-manifest' }
                $snRoot = Join-Path $s4fBase ('sn-' + $mTag + '\' + $dedLeaf)
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $snRoot -PackageRoot $miniPkg
                if (-not $withMan) { Remove-Item -LiteralPath (Join-Path $snRoot 'install-manifest.json') -Force }
                [IO.File]::WriteAllText((Join-Path $snRoot 'wifi-target.bin'), 'NOT-DPAPI-WIFI', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $snRoot 'config.json'), '{"unrelatedApp":42}', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $snRoot 'credential.xml'), '<books><b/></books>', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $snRoot 'Login.ps1'), "Write-Host 'user replaced login'", [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $snRoot $fnReadmeTxt), 'user personal readme notes', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $snRoot 'campus-activity.log'), "2026-12-27 Personal diary sentence.`r`n", [Text.UTF8Encoding]::new($false))
                New-Item -ItemType Directory -Path (Join-Path $snRoot 'cache\w-0123456789ab') -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $snRoot 'cache\w-0123456789ab\my-thesis.txt'), 'CACHE-THESIS-KEEP', [Text.UTF8Encoding]::new($false))

                $snRes = Uninstall-CampusAutoLogin -RootPath $snRoot -Complete -NoShortcuts -NoUninstallEntry -PassThru
                Assert-Equal ("4F-1 same-name replaced files preserved [$mTag]") $true (
                    [IO.File]::Exists((Join-Path $snRoot 'wifi-target.bin')) -and
                    [IO.File]::Exists((Join-Path $snRoot 'config.json')) -and
                    [IO.File]::Exists((Join-Path $snRoot 'credential.xml')) -and
                    [IO.File]::Exists((Join-Path $snRoot 'Login.ps1')) -and
                    [IO.File]::Exists((Join-Path $snRoot $fnReadmeTxt)) -and
                    [IO.File]::Exists((Join-Path $snRoot 'campus-activity.log')) -and
                    [IO.File]::Exists((Join-Path $snRoot 'cache\w-0123456789ab\my-thesis.txt'))
                )
                Assert-Equal ("4F-1 genuine CampusTray.exe removed [$mTag]") $false ([IO.File]::Exists((Join-Path $snRoot 'Tray\CampusTray.exe')))
                Assert-Equal ("4F-1 ResidualItems reported preserved same-name items [$mTag]") $true (@($snRes.ResidualItems).Count -ge 6)
            }

            # 4F-2: Offline REAL production WMI Win32_Process query & drain for msedgewebview2.exe (NO ProcessInspector mock!)
            $fakeWvBinDir = Join-Path $s4fBase 'fake-wv2-bin'
            New-Item -ItemType Directory -Path $fakeWvBinDir -Force | Out-Null
            $fakeWvExe = Join-Path $fakeWvBinDir 'msedgewebview2.exe'
            $csc51 = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
            if (-not [IO.File]::Exists($csc51)) { $csc51 = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
            $fakeWvCs = Join-Path $fakeWvBinDir 'DummyWv2.cs'
            [IO.File]::WriteAllText($fakeWvCs, 'using System.Threading; class P { static void Main(string[] a) { Thread.Sleep(30000); } }', [Text.UTF8Encoding]::new($false))
            $null = & $csc51 /nologo /target:exe /out:$fakeWvExe $fakeWvCs
            Assert-Equal '4F-2 compiled offline dummy msedgewebview2.exe' $true ([IO.File]::Exists($fakeWvExe))

            $realWvRoot = Join-Path $s4fBase ('wv-real\' + $dedLeaf)
            New-Item -ItemType Directory -Path (Join-Path $realWvRoot 'cache\w-0123456789ab\EBWebView'), (Join-Path $realWvRoot 'cache\w-fedcba987654\EBWebView'), (Join-Path $realWvRoot 'cache\my-personal-webview') -Force | Out-Null
            $pWvOwnedPsi = [Diagnostics.ProcessStartInfo]::new($fakeWvExe, ('--type=renderer --webview-exe-name=CampusPortal.exe --user-data-dir="' + (Join-Path $realWvRoot 'cache\w-0123456789ab\EBWebView') + '"'))
            $pWvOwnedPsi.UseShellExecute = $false; $pWvOwnedPsi.CreateNoWindow = $true
            $pWvUnknownPsi = [Diagnostics.ProcessStartInfo]::new($fakeWvExe, ('--type=renderer --user-data-dir="' + (Join-Path $realWvRoot 'cache\w-fedcba987654\EBWebView') + '"'))
            $pWvUnknownPsi.UseShellExecute = $false; $pWvUnknownPsi.CreateNoWindow = $true
            $pWvForeignPsi = [Diagnostics.ProcessStartInfo]::new($fakeWvExe, ('--type=renderer --user-data-dir="' + (Join-Path $realWvRoot 'cache\my-personal-webview') + '"'))
            $pWvForeignPsi.UseShellExecute = $false; $pWvForeignPsi.CreateNoWindow = $true
            $pWvOwned = [Diagnostics.Process]::Start($pWvOwnedPsi)
            $pWvUnknown = [Diagnostics.Process]::Start($pWvUnknownPsi)
            $pWvForeign = [Diagnostics.Process]::Start($pWvForeignPsi)
            $longProcCleanupList.Add($pWvOwned); $longProcCleanupList.Add($pWvUnknown); $longProcCleanupList.Add($pWvForeign)
            try {
                Reset-CampusInstallTestHooks
                $realScan = Get-CampusOwnedProcesses -RootPath $realWvRoot
                $realMatchedPids = @($realScan.WebView2 | ForEach-Object { [int]$_.ProcessId })
                Assert-Equal '4F-2 real WMI query matched owned CampusPortal cache\w-<12hex> msedgewebview2.exe' $true ($realMatchedPids -contains $pWvOwned.Id)
                Assert-Equal '4F-2 real WMI query excluded hostless/markerless cache\w-<12hex> msedgewebview2.exe' $false ($realMatchedPids -contains $pWvUnknown.Id)
                Assert-Equal '4F-2 real WMI query excluded cache\my-personal-webview msedgewebview2.exe' $false ($realMatchedPids -contains $pWvForeign.Id)
                $null = Stop-CampusOwnedProcesses -RootPath $realWvRoot
                Assert-Equal '4F-2 Stop-CampusOwnedProcesses terminated owned WebView2 process' $true $pWvOwned.WaitForExit(5000)
                Assert-Equal '4F-2 Stop-CampusOwnedProcesses left hostless/markerless WebView2 alive' $false $pWvUnknown.HasExited
                Assert-Equal '4F-2 Stop-CampusOwnedProcesses left non-WebView2-profile process alive' $false $pWvForeign.HasExited
            } finally {
                try { if (-not $pWvOwned.HasExited) { $pWvOwned.Kill() } } catch { }
                try { if (-not $pWvUnknown.HasExited) { $pWvUnknown.Kill() } } catch { }
                try { if (-not $pWvForeign.HasExited) { $pWvForeign.Kill() } } catch { }
            }

            # 4F-3: Post-precheck TOCTOU (new locked cache file & locked deferred CampusSetup.exe) + REAL retry from SAME registered entrypoint!
            $toc1Root = Join-Path $s4fBase ('toc-cache\' + $dedLeaf)
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $toc1Root -PackageRoot $miniPkg `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RegisterUninstallEntry `
                -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart
            $toc1ProfDir = Join-Path $toc1Root 'cache\w-0123456789ab'
            New-Item -ItemType Directory -Path $toc1ProfDir -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $toc1ProfDir '.campus-webview2-session.json'), '{"appId":"AHU-Campus-Helper-Windows","hostExe":"CampusPortal.exe","ownerPid":1234}', [Text.UTF8Encoding]::new($false))
            $newTocCacheFile = Join-Path $toc1ProfDir 'LOCK'
            $tocH1 = @{ fs = $null }
            $cbToc1 = {
                param([int]$pct, [string]$m, [bool]$c)
                if ($pct -eq 65 -and $null -eq $tocH1.fs) {
                    $tocH1.fs = [IO.File]::Open($newTocCacheFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                }
                return $true
            }.GetNewClosure()
            $toc1Code = ''
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $toc1Root -TaskName 'AHUCampusHelper' -RegisterTask -Complete `
                    -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart -ProgressCallback $cbToc1 -PassThru
            } catch {
                $toc1Code = Get-CampusInstallErrorCode $_
            } finally {
                if ($null -ne $tocH1.fs) { $tocH1.fs.Dispose() }
            }
            Assert-Equal '4F-3 TOCTOU new locked cache file throws PROCESS_OR_FILE_IN_USE' 'PROCESS_OR_FILE_IN_USE' $toc1Code
            Assert-Equal '4F-3 TOCTOU new locked cache kept Uninstall-Release.ps1 & UninstallReg' $true (
                [IO.File]::Exists((Join-Path $toc1Root 'Uninstall-Release.ps1')) -and
                ($null -ne (([IO.File]::ReadAllText((Join-Path $s4fMock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties['AHUCampusHelper']))
            )
            # Execute ACTUAL retry via registered QuietUninstallString!
            $qReg1 = ([IO.File]::ReadAllText((Join-Path $s4fMock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper
            $qTok1 = Split-CampusWindowsCommandLine ([string]$qReg1.QuietUninstallString)
            $qPsi1 = [Diagnostics.ProcessStartInfo]::new($qTok1[0], (([string]$qReg1.QuietUninstallString).Substring($qTok1[0].Length + 2).Trim() + ' -RemoveLogs -DesktopDirectory "' + $s4fDesk + '" -StartMenuDirectory "' + $s4fStart + '"'))
            $qPsi1.UseShellExecute = $false; $qPsi1.CreateNoWindow = $true; $qPsi1.WorkingDirectory = (Join-Path $env:WINDIR 'System32')
            $qPsi1.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4fMock
            $qP1 = [Diagnostics.Process]::Start($qPsi1); $null = $qP1.WaitForExit(30000)
            Assert-Equal '4F-3 REAL retry via QuietUninstallString after TOCTOU cache unlock exits 0 & removes root' $true ($qP1.ExitCode -eq 0 -and -not [IO.Directory]::Exists($toc1Root))

            # TOCTOU on deferred CampusSetup.exe -> preserves CampusInstall.psm1 & Uninstall-Release.ps1 -> REAL retry via UninstallString succeeds!
            $toc2Root = Join-Path $s4fBase ('toc-def\' + $dedLeaf)
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $toc2Root -PackageRoot $miniPkg `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -RegisterUninstallEntry `
                -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart
            $tocH2 = @{ fs = $null }
            $cbToc2 = {
                param([int]$pct, [string]$m, [bool]$c)
                if ($pct -eq 65 -and $null -eq $tocH2.fs) {
                    $tocH2.fs = [IO.File]::Open((Join-Path $toc2Root 'CampusSetup.exe'), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                }
                return $true
            }.GetNewClosure()
            $toc2Code = ''
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $toc2Root -TaskName 'AHUCampusHelper' -RegisterTask -Complete `
                    -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart -ProgressCallback $cbToc2 -FileLockTimeoutMs 300 -PassThru
            } catch {
                $toc2Code = Get-CampusInstallErrorCode $_
            } finally {
                if ($null -ne $tocH2.fs) { $tocH2.fs.Dispose() }
            }
            Assert-Equal '4F-3 TOCTOU locked CampusSetup.exe throws PROCESS_OR_FILE_IN_USE' 'PROCESS_OR_FILE_IN_USE' $toc2Code
            Assert-Equal '4F-3 TOCTOU locked CampusSetup.exe kept CampusInstall.psm1 & Uninstall-Release.ps1' $true (
                [IO.File]::Exists((Join-Path $toc2Root 'CampusInstall.psm1')) -and
                [IO.File]::Exists((Join-Path $toc2Root 'Uninstall-Release.ps1'))
            )
            $uReg2 = ([IO.File]::ReadAllText((Join-Path $s4fMock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper
            $uTok2 = Split-CampusWindowsCommandLine ([string]$uReg2.UninstallString)
            $uPsi2 = [Diagnostics.ProcessStartInfo]::new($uTok2[0], (([string]$uReg2.UninstallString).Substring($uTok2[0].Length + 2).Trim() + ' -NoWizard -DesktopDirectory "' + $s4fDesk + '" -StartMenuDirectory "' + $s4fStart + '"'))
            $uPsi2.UseShellExecute = $false; $uPsi2.CreateNoWindow = $true; $uPsi2.WorkingDirectory = (Join-Path $env:WINDIR 'System32')
            $uPsi2.RedirectStandardInput = $true; $uPsi2.RedirectStandardOutput = $true; $uPsi2.RedirectStandardError = $true
            $uPsi2.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4fMock
            $uP2 = [Diagnostics.Process]::Start($uPsi2)
            $uP2.StandardInput.Write("Y`r`nY`r`n"); $uP2.StandardInput.Close()
            $null = $uP2.StandardOutput.ReadToEnd(); $null = $uP2.WaitForExit(30000)
            $wToc2SelfDel = [DateTime]::UtcNow.AddSeconds(4)
            while ([DateTime]::UtcNow -lt $wToc2SelfDel -and [IO.Directory]::Exists($toc2Root)) { Start-Sleep -Milliseconds 100 }
            Assert-Equal '4F-3 REAL retry via UninstallString after TOCTOU deferred unlock exits 0 & removes root' $true ($uP2.ExitCode -eq 0 -and -not [IO.Directory]::Exists($toc2Root))

            # 4F-4: Keep-logs-only uninstall -> same-directory reinstall across QuietUninstallString, -NoWizard, WPF Wizard keep-logs-only, and custom non-dedicated root!
            foreach ($reCase in @('DedicatedQuiet', 'DedicatedNoWizard', 'DedicatedWpfLogsOnly', 'CustomRootQuiet')) {
                $reRoot = if ($reCase -eq 'CustomRootQuiet') {
                    Join-Path $s4fBase 'my-custom-non-dedicated-root'
                } else {
                    Join-Path $s4fBase ($reCase + '\' + $dedLeaf)
                }
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $reRoot -PackageRoot $miniPkg `
                    -TaskName 'AHUCampusHelper' -RegisterTask -RegisterUninstallEntry -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart
                Write-CampusLog -Path (Join-Path $reRoot 'campus.log') -Component Activity -Event 'Login' -Fields @{ status = 'Online'; result = 'Auto' }

                if ($reCase -in @('DedicatedQuiet', 'CustomRootQuiet')) {
                    $qr = ([IO.File]::ReadAllText((Join-Path $s4fMock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper
                    $qt = Split-CampusWindowsCommandLine ([string]$qr.QuietUninstallString)
                    $qp = [Diagnostics.ProcessStartInfo]::new($qt[0], (([string]$qr.QuietUninstallString).Substring($qt[0].Length + 2).Trim() + ' -DesktopDirectory "' + $s4fDesk + '" -StartMenuDirectory "' + $s4fStart + '"'))
                    $qp.UseShellExecute = $false; $qp.CreateNoWindow = $true; $qp.WorkingDirectory = (Join-Path $env:WINDIR 'System32')
                    $qp.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4fMock
                    $qpr = [Diagnostics.Process]::Start($qp); $null = $qpr.WaitForExit(30000)
                    Assert-Equal ("4F-4 keep-logs uninstall exits 0 [$reCase]") 0 $qpr.ExitCode
                } elseif ($reCase -eq 'DedicatedNoWizard') {
                    $nwPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $reRoot 'Uninstall-Release.ps1') + '" -InstallRoot "' + $reRoot + '" -NoWizard -DesktopDirectory "' + $s4fDesk + '" -StartMenuDirectory "' + $s4fStart + '"'))
                    $nwPsi.UseShellExecute = $false; $nwPsi.CreateNoWindow = $true; $nwPsi.RedirectStandardInput = $true; $nwPsi.RedirectStandardOutput = $true
                    $nwPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4fMock
                    $nwP = [Diagnostics.Process]::Start($nwPsi); $nwP.StandardInput.Write("`r`n`r`n"); $nwP.StandardInput.Close()
                    $null = $nwP.StandardOutput.ReadToEnd(); $null = $nwP.WaitForExit(30000)
                    Assert-Equal ("4F-4 -NoWizard default Enter keep-logs exits 0 [$reCase]") 0 $nwP.ExitCode
                } else {
                    $spLO = Join-Path $s4fBase 'spec-logsonly.json'; $rpLO = Join-Path $s4fBase 'rep-logsonly.json'
                    [IO.File]::WriteAllText($spLO, (@{ mode = 'Retain'; keepAccountAndSettings = $false; keepLogs = $true; confirmUninstall = $true; action = 'Uninstall' } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
                    # Pass trailing backslash paths ('...\desk\' via '\\"') into installed CampusSetup.exe self-clone to exercise QuoteWin32Arg forwarding!
                    $loPsi = [Diagnostics.ProcessStartInfo]::new((Join-Path $reRoot 'CampusSetup.exe'), ('-Uninstall -InstallRoot "' + $reRoot + '\\" -DesktopDirectory "' + $s4fDesk + '\\" -StartMenuDirectory "' + $s4fStart + '\\" -MockStateDirectory "' + $s4fMock + '" -AutomateScript "' + $spLO + '" -ReportPath "' + $rpLO + '"'))
                    $loPsi.UseShellExecute = $false; $loPsi.WorkingDirectory = (Join-Path $env:WINDIR 'System32')
                    $loPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s4fMock
                    $loP = [Diagnostics.Process]::Start($loPsi); $null = $loP.WaitForExit(45000)
                    $wSelfDel = [DateTime]::UtcNow.AddSeconds(5)
                    while ([DateTime]::UtcNow -lt $wSelfDel -and [IO.File]::Exists((Join-Path $reRoot 'CampusSetup.exe'))) { Start-Sleep -Milliseconds 60 }
                    Assert-Equal ("4F-4 WPF keep-logs-only + trailing slash self-clone forwarding exits 0 [$reCase]") 0 $loP.ExitCode
                }

                Assert-Equal ("4F-4 retained campus-activity.log exists after uninstall [$reCase]") $true ([IO.File]::Exists((Join-Path $reRoot 'campus-activity.log')))
                $reinstRes = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -RootPath $reRoot -PackageRoot $miniPkg `
                    -TaskName 'AHUCampusHelper' -RegisterTask -RegisterUninstallEntry -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart
                Assert-Equal ("4F-4 same-dir reinstall after keep-logs-only succeeds [$reCase]") $true ([bool]$reinstRes.Installed -and [IO.File]::Exists((Join-Path $reRoot 'campus-activity.log')))
                Uninstall-CampusAutoLogin -RootPath $reRoot -TaskName 'AHUCampusHelper' -RegisterTask -Complete -DesktopDirectory $s4fDesk -StartMenuDirectory $s4fStart
            }

            # =====================================================================
            # Stage 4G: Sustainable Regressions for All 7 Codex Blockers + Storage Mutex Gate
            #   1) junction & swap (handle-bound directory & file identity verification)
            #   2) mixed cache, fake/real backups & .cfg-*.json content verification
            #   3) diary, ordinary, externalcred & realLog retention provenance
            #   4) WMI WebView2 host-exe & exact profile subdir boundary
            #   5) live Scheduled Task re-verification before unregister
            #   6) cache & EBWebView Deny ListDirectory ACL -> ACCESS_DENIED_OR_ELEVATED + real retry
            #   7) post-precheck locked Desktop shortcut -> preserves retry files + real retry
            #   8) CampusStorage path mutex wait timeout never performs unlocked overwrite
            # =====================================================================
            $s4gBase = Join-Path $s4Lab 's4g'
            New-Item -ItemType Directory -Path $s4gBase -Force | Out-Null

            function New-S4GLabEnv {
                param([string]$CaseTag, [switch]$SkipInstall)
                $cLab = Join-Path $s4gBase $CaseTag
                $cMock = Join-Path $cLab 'm'
                $cDesk = Join-Path $cMock 'Desktop'
                $cMenu = Join-Path $cMock 'StartMenu'
                $cRoot = Join-Path $cLab $dedLeaf
                New-Item -ItemType Directory -Path $cLab, $cMock, $cDesk, $cMenu -Force | Out-Null
                $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $cMock
                if (-not $SkipInstall) {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $cRoot `
                        -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                        -RegisterUninstallEntry -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut `
                        -DesktopDirectory $cDesk -StartMenuDirectory $cMenu
                }
                return [pscustomobject]@{ Lab = $cLab; Mock = $cMock; Desk = $cDesk; Menu = $cMenu; Root = $cRoot }
            }

            function Invoke-S4GRegisteredQuietRetry {
                param($EnvObj)
                $qStr = ([IO.File]::ReadAllText((Join-Path $EnvObj.Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper.QuietUninstallString
                $qToks = Split-CampusWindowsCommandLine ([string]$qStr)
                $qExePath = $qToks[0]
                $qArgs = ([string]$qStr).Substring($qExePath.Length + 2).Trim() + ' -Complete -DesktopDirectory "' + $EnvObj.Desk + '" -StartMenuDirectory "' + $EnvObj.Menu + '"'
                $qPsi = [Diagnostics.ProcessStartInfo]::new($qExePath, $qArgs)
                $qPsi.UseShellExecute = $false; $qPsi.CreateNoWindow = $true; $qPsi.WorkingDirectory = $EnvObj.Lab
                $qPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $EnvObj.Mock
                $qPr = [Diagnostics.Process]::Start($qPsi)
                if (-not $qPr.WaitForExit(30000)) { try { $qPr.Kill() } catch { }; throw 'S4G retry timeout' }
                return $qPr.ExitCode
            }

            # 4G-1a: junction swap at 65%
            $eJunc = New-S4GLabEnv -CaseTag 'junction'
            $extJuncDir = Join-Path $eJunc.Lab 'other'
            New-Item -ItemType Directory -Path $extJuncDir -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $extJuncDir 'CampusTray.exe'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            $juncTray = Join-Path $eJunc.Root 'Tray'
            $juncCode = ''
            try {
                $jHook = {
                    param($pct, $msg, $can)
                    if ($pct -eq 65) {
                        [IO.Directory]::Move($juncTray, (Join-Path $eJunc.Lab 'moved'))
                        $null = New-Item -ItemType Junction -Path $juncTray -Target $extJuncDir
                    }
                    return $true
                }.GetNewClosure()
                try {
                    $null = Uninstall-CampusAutoLogin -RootPath $eJunc.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                        -RegisterTask -DesktopDirectory $eJunc.Desk -StartMenuDirectory $eJunc.Menu -ProgressCallback $jHook -PassThru
                } catch {
                    $juncCode = Get-CampusInstallErrorCode $_
                }
                Assert-Equal '4G-1a post-precheck junction swap aborts ACCESS_DENIED_OR_ELEVATED' 'ACCESS_DENIED_OR_ELEVATED' $juncCode
                Assert-Equal '4G-1a external junction target CampusTray.exe preserved' 'thesis-draft' ([IO.File]::ReadAllText((Join-Path $extJuncDir 'CampusTray.exe')))
                Assert-Equal '4G-1a retry entrypoints preserved after junction abort' $true (
                    [IO.File]::Exists((Join-Path $eJunc.Root 'Uninstall-Release.ps1')) -and
                    [IO.File]::Exists((Join-Path $eJunc.Root 'CampusInstall.psm1'))
                )
            } finally {
                if ([IO.Directory]::Exists($juncTray) -and (([IO.File]::GetAttributes($juncTray) -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    [IO.Directory]::Delete($juncTray, $false)
                }
            }

            # 4G-1b: leaf file content swap at 65%
            $eSwap = New-S4GLabEnv -CaseTag 'swap'
            $sHook = {
                param($pct, $msg, $can)
                if ($pct -eq 65) {
                    [IO.File]::WriteAllText((Join-Path $eSwap.Root 'Login.ps1'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
                }
                return $true
            }.GetNewClosure()
            $resSwap = Uninstall-CampusAutoLogin -RootPath $eSwap.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $eSwap.Desk -StartMenuDirectory $eSwap.Menu -ProgressCallback $sHook -PassThru
            Assert-Equal '4G-1b post-precheck replaced Login.ps1 preserved' 'thesis-draft' ([IO.File]::ReadAllText((Join-Path $eSwap.Root 'Login.ps1')))
            Assert-Equal '4G-1b replaced Login.ps1 reported in ResidualItems' $true (@($resSwap.ResidualItems | Where-Object { $_.Name -eq 'Login.ps1' }).Count -eq 1)

            # 4G-2: mixed WebView2 cache + fake/real backups + personal .cfg-12345678.json
            $eMix = New-S4GLabEnv -CaseTag 'mixed'
            $mw1 = Join-Path $eMix.Root 'cache\w-0123456789ab'
            $mw2 = Join-Path $eMix.Root 'cache\w-1123456789ab'
            $mw3 = Join-Path $eMix.Root 'cache\w-2123456789ab'
            New-Item -ItemType Directory -Path (Join-Path $mw1 'EBWebView\Default'), $mw2, $mw3 -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $mw1 '.campus-webview2-session.json'), '{"appId":"AHU-Campus-Helper-Windows","hostExe":"CampusPortal.exe","ownerPid":1234}', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $mw1 'EBWebView\Default\Cookies'), 'cache-cookie', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $mw1 'my-thesis.txt'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $mw1 'EBWebView\personal.docx'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $mw2 'my-thesis.txt'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $mw3 'measurements.dat'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            $fakeStdBak = Join-Path $eMix.Root 'campus-backup-20261227120000-abcd'
            $fakeCmpBak = Join-Path $eMix.Root 'campus-backup-12345678'
            New-Item -ItemType Directory -Path $fakeStdBak, $fakeCmpBak -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $fakeStdBak 'Login.ps1'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $fakeStdBak 'credential.xml'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $fakeCmpBak 'index.json'), '[{"slot":"f000.bak","relativePath":"config.json"}]', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $fakeCmpBak 'f000.bak'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $eMix.Root '.cfg-12345678.json'), '{"notes":"manuscript"}', [Text.UTF8Encoding]::new($false))
            $null = Uninstall-CampusAutoLogin -RootPath $eMix.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $eMix.Desk -StartMenuDirectory $eMix.Menu -PassThru
            Assert-Equal '4G-2a genuine EBWebView Cookies removed' $false ([IO.File]::Exists((Join-Path $mw1 'EBWebView\Default\Cookies')))
            Assert-Equal '4G-2b mixed cache personal files & measurements.dat preserved' $true (
                ([IO.File]::ReadAllText((Join-Path $mw1 'my-thesis.txt')) -ceq 'thesis-draft') -and
                ([IO.File]::ReadAllText((Join-Path $mw1 'EBWebView\personal.docx')) -ceq 'thesis-draft') -and
                ([IO.File]::ReadAllText((Join-Path $mw2 'my-thesis.txt')) -ceq 'thesis-draft') -and
                ([IO.File]::ReadAllText((Join-Path $mw3 'measurements.dat')) -ceq 'thesis-draft')
            )
            Assert-Equal '4G-2c fake std & compact backup personal files preserved' $true (
                ([IO.File]::ReadAllText((Join-Path $fakeStdBak 'Login.ps1')) -ceq 'thesis-draft') -and
                ([IO.File]::ReadAllText((Join-Path $fakeStdBak 'credential.xml')) -ceq 'thesis-draft') -and
                ([IO.File]::ReadAllText((Join-Path $fakeCmpBak 'f000.bak')) -ceq 'thesis-draft')
            )
            Assert-Equal '4G-2d personal .cfg-12345678.json preserved' '{"notes":"manuscript"}' ([IO.File]::ReadAllText((Join-Path $eMix.Root '.cfg-12345678.json')))

            # 4G-2e: real upgrade backup credential purged while post-backup replaced Login.ps1 preserved
            $eBak = New-S4GLabEnv -CaseTag 'realbak'
            $null = & (Join-Path $eBak.Root 'Set-CampusCredential.ps1') -Operation Save -UserName '20248881' -Password (ConvertTo-SecureString 'Bak#8881' -AsPlainText -Force) -CredentialPath (Join-Path $eBak.Root 'credential.xml')
            $upgBak = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $eBak.Root `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                -RegisterUninstallEntry -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut `
                -DesktopDirectory $eBak.Desk -StartMenuDirectory $eBak.Menu
            [IO.File]::WriteAllText((Join-Path $upgBak.BackupPath 'Login.ps1'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $upgBak.BackupPath 'notes.txt'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            $null = Uninstall-CampusAutoLogin -RootPath $eBak.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $eBak.Desk -StartMenuDirectory $eBak.Menu -PassThru
            Assert-Equal '4G-2e real backup credential.xml purged' $false ([IO.File]::Exists((Join-Path $upgBak.BackupPath 'credential.xml')))
            Assert-Equal '4G-2e real backup replaced Login.ps1 & notes.txt preserved' $true (
                ([IO.File]::ReadAllText((Join-Path $upgBak.BackupPath 'Login.ps1')) -ceq 'thesis-draft') -and
                ([IO.File]::ReadAllText((Join-Path $upgBak.BackupPath 'notes.txt')) -ceq 'thesis-draft')
            )

            # 4G-3: diary, ordinary, externalcred & realLog
            $eDiary = New-S4GLabEnv -CaseTag 'diary' -SkipInstall
            New-Item -ItemType Directory -Path $eDiary.Root -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $eDiary.Root 'campus-activity.log'), '2026-12-27 Activity Research planning', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $eDiary.Root 'Login.ps1'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $eDiary.Root 'thesis.txt'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            $diarySddlPre = (Get-Acl -LiteralPath $eDiary.Root).Sddl
            Assert-Equal '4G-3a diary root not adoptable' $false (Test-CampusExistingRootOwned -RootPath $eDiary.Root).Adoptable
            $diaryInstallCode = ''
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $eDiary.Root -TaskName 'AHUCampusHelper' -RegisterTask
            } catch { $diaryInstallCode = Get-CampusInstallErrorCode $_ }
            Assert-Equal '4G-3a diary install rejected OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $diaryInstallCode
            Assert-Equal '4G-3a diary Login.ps1, DACL & zero task intact' $true (
                ([IO.File]::ReadAllText((Join-Path $eDiary.Root 'Login.ps1')) -ceq 'thesis-draft') -and
                ((Get-Acl -LiteralPath $eDiary.Root).Sddl -eq $diarySddlPre) -and
                (-not [IO.File]::Exists((Join-Path $eDiary.Mock 'scheduled-tasks.json')))
            )

            $eOrd = New-S4GLabEnv -CaseTag 'ordinary' -SkipInstall
            $ordDir = Join-Path $eOrd.Lab 'render-project'
            New-Item -ItemType Directory -Path $ordDir -Force | Out-Null
            $ordCfg = '{"schemaVersion":1,"worker":{"enabled":true},"renderer":"personal"}'
            [IO.File]::WriteAllText((Join-Path $ordDir 'config.json'), $ordCfg, [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $ordDir 'project.txt'), 'thesis-draft', [Text.UTF8Encoding]::new($false))
            $ordSddlPre = (Get-Acl -LiteralPath $ordDir).Sddl
            Assert-Equal '4G-3b ordinary config not adoptable' $false (Test-CampusExistingRootOwned -RootPath $ordDir).Adoptable
            $ordUninstCode = ''
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $ordDir -Complete -NoShortcuts -NoUninstallEntry
            } catch { $ordUninstCode = Get-CampusInstallErrorCode $_ }
            Assert-Equal '4G-3b ordinary uninstall rejected OWNERSHIP_CONFLICT' 'OWNERSHIP_CONFLICT' $ordUninstCode
            Assert-Equal '4G-3b ordinary config.json & DACL intact' $true (
                ([IO.File]::ReadAllText((Join-Path $ordDir 'config.json')) -ceq $ordCfg) -and
                ((Get-Acl -LiteralPath $ordDir).Sddl -eq $ordSddlPre)
            )

            $eExtCred = New-S4GLabEnv -CaseTag 'extcred'
            $extPsCred = [Management.Automation.PSCredential]::new('build-service@example.invalid', (ConvertTo-SecureString 'ExternalIgnore#1' -AsPlainText -Force))
            $extPsCred | Export-Clixml -LiteralPath (Join-Path $eExtCred.Root 'credential.xml')
            $extCredHash = (Get-FileHash -LiteralPath (Join-Path $eExtCred.Root 'credential.xml')).Hash
            $null = Uninstall-CampusAutoLogin -RootPath $eExtCred.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $eExtCred.Desk -StartMenuDirectory $eExtCred.Menu -PassThru
            Assert-Equal '4G-3c standalone external PSCredential preserved untouched' $true (
                [IO.File]::Exists((Join-Path $eExtCred.Root 'credential.xml')) -and
                ((Get-FileHash -LiteralPath (Join-Path $eExtCred.Root 'credential.xml')).Hash -eq $extCredHash)
            )

            # 4G-4: WMI WebView2 host-exe & exact profile subdir boundary
            $eWmi = New-S4GLabEnv -CaseTag 'wmi' -SkipInstall
            $wmiProcs = [Collections.Generic.List[Diagnostics.Process]]::new()
            $csc4g = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
            $wmiCs = Join-Path $eWmi.Lab 'WvSleep.cs'
            $wmiExe = Join-Path $eWmi.Lab 'msedgewebview2.exe'
            $edgeExe = Join-Path $eWmi.Lab 'msedge.exe'
            [IO.File]::WriteAllText($wmiCs, 'class P { static void Main() { System.Threading.Thread.Sleep(45000); } }', [Text.UTF8Encoding]::new($false))
            $null = & $csc4g /nologo /target:exe ("/out:" + $wmiExe) $wmiCs 2>&1
            Copy-Item -LiteralPath $wmiExe -Destination $edgeExe -Force
            $wmiProf = Join-Path $eWmi.Root 'cache\w-0123456789ab'
            $wmiOutProf = Join-Path $eWmi.Lab 'other\cache\w-0123456789ab\EBWebView'
            try {
                foreach ($spSpec in @(
                    @{ Exe = $wmiExe; Host = 'CampusPortal.exe'; Dir = (Join-Path $wmiProf 'EBWebView') },
                    @{ Exe = $wmiExe; Host = 'PersonalNotes.exe'; Dir = (Join-Path $wmiProf 'other-note-app') },
                    @{ Exe = $wmiExe; Host = 'PersonalNotes.exe'; Dir = (Join-Path $eWmi.Root 'cache\personal') },
                    @{ Exe = $wmiExe; Host = 'PersonalNotes.exe'; Dir = $wmiOutProf },
                    @{ Exe = $edgeExe; Host = 'PersonalNotes.exe'; Dir = (Join-Path $wmiProf 'EBWebView') }
                )) {
                    New-Item -ItemType Directory -Path $spSpec.Dir -Force | Out-Null
                    $p4gPsi = [Diagnostics.ProcessStartInfo]::new($spSpec.Exe, ('--webview-exe-name=' + $spSpec.Host + ' --user-data-dir="' + $spSpec.Dir + '"'))
                    $p4gPsi.UseShellExecute = $false; $p4gPsi.CreateNoWindow = $true
                    $p4g = [Diagnostics.Process]::Start($p4gPsi)
                    $wmiProcs.Add($p4g)
                    $longProcCleanupList.Add($p4g)
                }
                Start-Sleep -Milliseconds 350
                $wmiSelected = @((Get-CampusOwnedProcesses -RootPath $eWmi.Root).WebView2 | ForEach-Object { [int]$_.ProcessId })
                Assert-Equal '4G-4 WMI selected ONLY CampusPortal EBWebView process' ([string]$wmiProcs[0].Id) ($wmiSelected -join ',')
                $null = Stop-CampusOwnedProcesses -RootPath $eWmi.Root
                Assert-Equal '4G-4 genuine CampusPortal WebView2 stopped' $true ($wmiProcs[0].WaitForExit(3000))
                Assert-Equal '4G-4 all 4 foreign WebView2/Edge processes remained alive' $true (
                    (-not $wmiProcs[1].HasExited) -and (-not $wmiProcs[2].HasExited) -and
                    (-not $wmiProcs[3].HasExited) -and (-not $wmiProcs[4].HasExited)
                )
            } finally {
                foreach ($wp4g in $wmiProcs) { try { if (-not $wp4g.HasExited) { $wp4g.Kill() } } catch { } }
            }

            # 4G-5: live Scheduled Task re-verification at 84%
            $eTask = New-S4GLabEnv -CaseTag 'task'
            $tStoreFile = Join-Path $eTask.Mock 'scheduled-tasks.json'
            $tHook = {
                param($pct, $msg, $can)
                if ($pct -eq 84) {
                    $rawT = [IO.File]::ReadAllText($tStoreFile, [Text.Encoding]::UTF8)
                    [IO.File]::WriteAllText($tStoreFile, $rawT.Replace('Login.ps1', 'external-project.ps1'), [Text.UTF8Encoding]::new($false))
                }
                return $true
            }.GetNewClosure()
            $resTask = Uninstall-CampusAutoLogin -RootPath $eTask.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $eTask.Desk -StartMenuDirectory $eTask.Menu -ProgressCallback $tHook -PassThru
            Assert-Equal '4G-5 externally modified task preserved at 84%' $true (
                ($resTask.TaskStatus -eq 'PreservedUnowned') -and
                [IO.File]::ReadAllText($tStoreFile, [Text.Encoding]::UTF8).Contains('external-project.ps1')
            )

            # 4G-6: cache & EBWebView Deny ListDirectory ACL -> ACCESS_DENIED_OR_ELEVATED + registered QuietUninstallString retry
            foreach ($aclMode in @('cacheRoot', 'ebSubdir')) {
                $eAcl = New-S4GLabEnv -CaseTag ('acl-' + $aclMode)
                $ebDir4g = Join-Path $eAcl.Root 'cache\w-0123456789ab\EBWebView'
                $cookie4g = Join-Path $ebDir4g 'Default\Cookies'
                New-Item -ItemType Directory -Path (Split-Path -Parent $cookie4g) -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $eAcl.Root 'cache\w-0123456789ab\.campus-webview2-session.json'), '{"appId":"AHU-Campus-Helper-Windows","hostExe":"CampusPortal.exe","ownerPid":1234}', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText($cookie4g, 'sensitive-cookie', [Text.UTF8Encoding]::new($false))
                $denyTarget = if ($aclMode -eq 'cacheRoot') { Join-Path $eAcl.Root 'cache' } else { $ebDir4g }
                $origAcl4g = Get-Acl -LiteralPath $denyTarget
                $denyAcl4g = Get-Acl -LiteralPath $denyTarget
                $denyRule4g = [Security.AccessControl.FileSystemAccessRule]::new(
                    [Security.Principal.WindowsIdentity]::GetCurrent().User,
                    [Security.AccessControl.FileSystemRights]::ListDirectory,
                    [Security.AccessControl.AccessControlType]::Deny
                )
                $denyAcl4g.AddAccessRule($denyRule4g)
                $aclErrCode = ''
                try {
                    Set-Acl -LiteralPath $denyTarget -AclObject $denyAcl4g
                    try {
                        $null = Uninstall-CampusAutoLogin -RootPath $eAcl.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                            -RegisterTask -DesktopDirectory $eAcl.Desk -StartMenuDirectory $eAcl.Menu -PassThru
                    } catch {
                        $aclErrCode = Get-CampusInstallErrorCode $_
                    }
                    Assert-Equal ("4G-6 Deny ListDirectory aborts ACCESS_DENIED_OR_ELEVATED [$aclMode]") 'ACCESS_DENIED_OR_ELEVATED' $aclErrCode
                    Assert-Equal ("4G-6 retry script & module intact after ACL denial [$aclMode]") $true (
                        [IO.File]::Exists((Join-Path $eAcl.Root 'Uninstall-Release.ps1')) -and
                        [IO.File]::Exists((Join-Path $eAcl.Root 'CampusInstall.psm1'))
                    )
                } finally {
                    if (Test-Path -LiteralPath $denyTarget) {
                        Set-Acl -LiteralPath $denyTarget -AclObject $origAcl4g
                    }
                }
                $aclRetryRc = Invoke-S4GRegisteredQuietRetry -EnvObj $eAcl
                Assert-Equal ("4G-6 registered QuietUninstallString retry removes root [$aclMode]") $true ($aclRetryRc -eq 0 -and (-not [IO.Directory]::Exists($eAcl.Root)))
            }

            # 4G-7: post-precheck locked Desktop shortcut at 65% preserves retry entrypoints & succeeds on retry
            $eSc = New-S4GLabEnv -CaseTag 'shortcut'
            $deskLnk4g = Join-Path $eSc.Desk (Get-CampusAppShortcutName)
            $scHolder = @{ fs = $null }
            $scHook = {
                param($pct, $msg, $can)
                if ($pct -eq 65 -and $null -eq $scHolder.fs) {
                    $scHolder.fs = [IO.File]::Open($deskLnk4g, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                }
                return $true
            }.GetNewClosure()
            $scErrCode = ''
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $eSc.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                    -RegisterTask -DesktopDirectory $eSc.Desk -StartMenuDirectory $eSc.Menu -ProgressCallback $scHook -PassThru
            } catch {
                $scErrCode = Get-CampusInstallErrorCode $_
            } finally {
                if ($null -ne $scHolder.fs) { $scHolder.fs.Dispose() }
            }
            Assert-Equal '4G-7 locked shortcut at 65% aborts PROCESS_OR_FILE_IN_USE' 'PROCESS_OR_FILE_IN_USE' $scErrCode
            Assert-Equal '4G-7 retry files & Uninstall registry preserved on shortcut lock' $true (
                [IO.File]::Exists((Join-Path $eSc.Root 'Uninstall-Release.ps1')) -and
                [IO.File]::Exists((Join-Path $eSc.Root 'CampusInstall.psm1')) -and
                [IO.File]::Exists((Join-Path $eSc.Mock 'uninstall-registry.json'))
            )
            $scRetryRc = Invoke-S4GRegisteredQuietRetry -EnvObj $eSc
            Assert-Equal '4G-7 registered QuietUninstallString retry removes root after shortcut unlock' $true ($scRetryRc -eq 0 -and (-not [IO.Directory]::Exists($eSc.Root)))

            # 4G-8: CampusStorage path mutex wait timeout never performs unlocked overwrite
            Import-Module (Join-Path $repoRoot 'src\CampusStorage.psm1') -Force
            $stMutexTarget = Join-Path $s4gBase 'mutex-gate.json'
            [IO.File]::WriteAllText($stMutexTarget, '{"guarded":true}', [Text.UTF8Encoding]::new($false))
            $stMutexName = Get-CampusStoragePathMutexName -Path $stMutexTarget
            $stHoldCmd = '$m = [Threading.Mutex]::new($false, "' + $stMutexName + '"); if ($m.WaitOne(2000)) { [Console]::Out.WriteLine("HELD"); [Console]::Out.Flush(); Start-Sleep -Seconds 4; $m.ReleaseMutex() }; $m.Dispose()'
            $stHoldPsi = [Diagnostics.ProcessStartInfo]::new($ps51Exe, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "' + ($stHoldCmd -replace '"', '\"') + '"'))
            $stHoldPsi.UseShellExecute = $false; $stHoldPsi.CreateNoWindow = $true; $stHoldPsi.RedirectStandardOutput = $true
            $stHoldProc = [Diagnostics.Process]::Start($stHoldPsi)
            $longProcCleanupList.Add($stHoldProc)
            try {
                $heldLine = $stHoldProc.StandardOutput.ReadLine()
                Assert-Equal '4G-8 background holder acquired CampusStorage mutex' 'HELD' $heldLine
                $stTimedOut = $false
                try {
                    Write-CampusAtomicJson -Path $stMutexTarget -Value @{ guarded = $false } -MutexWaitMs 35 -MaxAttempts 2
                } catch {
                    $stTimedOut = $true
                }
                Assert-Equal '4G-8 Write-CampusAtomicJson throws on mutex timeout (no unlocked write)' $true $stTimedOut
                Assert-Equal '4G-8 guarded JSON file remained untouched while mutex held' '{"guarded":true}' ([IO.File]::ReadAllText($stMutexTarget))
            } finally {
                try { if (-not $stHoldProc.HasExited) { $stHoldProc.Kill() } } catch { }
            }

            # =====================================================================
            # Stage 4H: Sustainable Regressions for Round 2 Provenance Drift,
            #   Generic-Config/External-Export Rejection, Mixed EBWebView/Temp/Log/
            #   Config/Missing-Slot-Index Protection, Product-Generated vs Plain
            #   Backup Boundary, Mock-Object WebView2 Provenance, and CampusPortal
            #   Non-Recursive Profile Cleanup
            # =====================================================================
            $s4hBase = Join-Path $s4Lab 's4h'
            New-Item -ItemType Directory -Path $s4hBase -Force | Out-Null
            $s4hSec = ConvertTo-SecureString 'SyntheticOnly#4H' -AsPlainText -Force
            $s4hExtCred = [Management.Automation.PSCredential]::new('external@example.invalid', $s4hSec)
            $s4hWifiXml = [Text.Encoding]::UTF8.GetBytes('<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>Offline-4H</name></WLANProfile>')
            $s4hWifiEnt = [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1')
            $s4hWifiBlob = [Security.Cryptography.ProtectedData]::Protect($s4hWifiXml, $s4hWifiEnt, [Security.Cryptography.DataProtectionScope]::CurrentUser)

            # 4H-1a: Retain -> Complete MUST NOT mint ownership for an external untagged PSCredential
            $e4hKeep = New-S4GLabEnv -CaseTag 'h1-keep'
            $s4hExtCred | Export-Clixml -LiteralPath (Join-Path $e4hKeep.Root 'credential.xml')
            $h1KeepSha = (Get-FileHash -LiteralPath (Join-Path $e4hKeep.Root 'credential.xml')).Hash
            $null = Uninstall-CampusAutoLogin -RootPath $e4hKeep.Root -KeepAccountAndSettings -NoShortcuts -NoUninstallEntry -PassThru
            Assert-Equal '4H-1a retained root still adoptable via owned config provenance' $true (Test-CampusExistingRootOwned -RootPath $e4hKeep.Root).Adoptable
            $res4hKeepClean = Uninstall-CampusAutoLogin -RootPath $e4hKeep.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4hKeep.Desk -StartMenuDirectory $e4hKeep.Menu -PassThru
            Assert-Equal '4H-1a Retain -> Complete removed owned config.json' $false ([IO.File]::Exists((Join-Path $e4hKeep.Root 'config.json')))
            Assert-Equal '4H-1a Retain -> Complete preserved external credential.xml untouched' $true (
                [IO.File]::Exists((Join-Path $e4hKeep.Root 'credential.xml')) -and
                ((Get-FileHash -LiteralPath (Join-Path $e4hKeep.Root 'credential.xml')).Hash -eq $h1KeepSha) -and
                (@($res4hKeepClean.ResidualItems | Where-Object { $_.Name -eq 'credential.xml' }).Count -eq 1)
            )

            # 4H-1b: In-place Upgrade -> Complete MUST NOT record external PSCredential in manifest or backup
            $e4hUpg = New-S4GLabEnv -CaseTag 'h1-upg'
            $s4hExtCred | Export-Clixml -LiteralPath (Join-Path $e4hUpg.Root 'credential.xml')
            $h1UpgSha = (Get-FileHash -LiteralPath (Join-Path $e4hUpg.Root 'credential.xml')).Hash
            $upg4hRes = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $e4hUpg.Root `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                -RegisterUninstallEntry -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut `
                -DesktopDirectory $e4hUpg.Desk -StartMenuDirectory $e4hUpg.Menu
            $manAfter4hUpg = Read-CampusInstallManifest -RootPath $e4hUpg.Root
            Assert-Equal '4H-1b upgrade manifest excluded unverified external credential.xml' $false ([bool]($manAfter4hUpg.Manifest.managedFiles | Where-Object { $_.relativePath -eq 'credential.xml' }))
            Assert-Equal '4H-1b upgrade backup excluded unverified external credential.xml' $false ([IO.File]::Exists((Join-Path $upg4hRes.BackupPath 'credential.xml')))
            $null = Uninstall-CampusAutoLogin -RootPath $e4hUpg.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4hUpg.Desk -StartMenuDirectory $e4hUpg.Menu -PassThru
            Assert-Equal '4H-1b Upgrade -> Complete preserved external credential.xml untouched' $true (
                [IO.File]::Exists((Join-Path $e4hUpg.Root 'credential.xml')) -and
                ((Get-FileHash -LiteralPath (Join-Path $e4hUpg.Root 'credential.xml')).Hash -eq $h1UpgSha)
            )

            # 4H-1c: Migration MUST NOT migrate or delete unverified external PSCredential or prose log from old root
            $e4hMigSrc = New-S4GLabEnv -CaseTag 'h1-migsrc'
            $s4hExtCred | Export-Clixml -LiteralPath (Join-Path $e4hMigSrc.Root 'credential.xml')
            $h1MigCredSha = (Get-FileHash -LiteralPath (Join-Path $e4hMigSrc.Root 'credential.xml')).Hash
            [IO.File]::WriteAllText((Join-Path $e4hMigSrc.Root 'campus-activity.log'), '2026-12-27 Activity Research planning', [Text.UTF8Encoding]::new($false))
            $migDst4h = Join-Path $s4hBase ('h1-migdst\' + $dedLeaf)
            $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $migDst4h `
                -MigrateFrom $e4hMigSrc.Root -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask `
                -DesktopDirectory $e4hMigSrc.Desk -StartMenuDirectory $e4hMigSrc.Menu
            Assert-Equal '4H-1c migration did NOT copy unverified credential.xml or prose log to new root' $false (
                [IO.File]::Exists((Join-Path $migDst4h 'credential.xml')) -or
                [IO.File]::Exists((Join-Path $migDst4h 'campus-activity.log'))
            )
            Assert-Equal '4H-1c migration preserved unverified credential.xml & prose log in old root' $true (
                ((Get-FileHash -LiteralPath (Join-Path $e4hMigSrc.Root 'credential.xml')).Hash -eq $h1MigCredSha) -and
                ([IO.File]::ReadAllText((Join-Path $e4hMigSrc.Root 'campus-activity.log')) -ceq '2026-12-27 Activity Research planning')
            )
            Uninstall-CampusAutoLogin -RootPath $migDst4h -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -DesktopDirectory $e4hMigSrc.Desk -StartMenuDirectory $e4hMigSrc.Menu

            # 4H-2a: Research / generic config + untagged external PSCredential + project.txt MUST be rejected without ACL change
            foreach ($gDirName in @('Research', $dedLeaf)) {
                $gDir = Join-Path $s4hBase ('gen-' + $gDirName + '\' + $gDirName)
                New-Item -ItemType Directory -Path $gDir -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $gDir 'project.txt'), 'sample project', [Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $gDir 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false}}', [Text.UTF8Encoding]::new($false))
                $s4hExtCred | Export-Clixml -LiteralPath (Join-Path $gDir 'credential.xml')
                $gPreSddl = (Get-Acl -LiteralPath $gDir).Sddl
                $gPreSha = (Get-FileHash -LiteralPath (Join-Path $gDir 'credential.xml')).Hash
                Assert-Equal ("4H-2a generic config + external PSCredential not adoptable [$gDirName]") $false (Test-CampusExistingRootOwned -RootPath $gDir).Adoptable
                $gInstCode = ''
                try {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $gDir
                } catch { $gInstCode = Get-CampusInstallErrorCode $_ }
                Assert-Equal ("4H-2a Install-CampusAutoLogin rejected generic project OWNERSHIP_CONFLICT [$gDirName]") 'OWNERSHIP_CONFLICT' $gInstCode
                Assert-Equal ("4H-2a rejected generic project ACL & files untouched [$gDirName]") $true (
                    ((Get-Acl -LiteralPath $gDir).Sddl -eq $gPreSddl) -and
                    ((Get-FileHash -LiteralPath (Join-Path $gDir 'credential.xml')).Hash -eq $gPreSha) -and
                    (-not [IO.File]::Exists((Join-Path $gDir 'install-manifest.json')))
                )
            }

            # 4H-2b: Legitimate pre-Stage-3 legacy single-account upgrade (standard & 192-char compact backup roots) + Complete purge
            $bgt4h = Get-CampusInstallPathLengthBudget
            foreach ($isLongLeg in @($false, $true)) {
                $legTag = if ($isLongLeg) { 'long-legacy' } else { 'std-legacy' }
                $legBase = Join-Path $s4hBase $legTag
                $legRoot = Join-Path $legBase $dedLeaf
                if ($isLongLeg) {
                    $padCnt = ($bgt4h.MaxInstallRootLength - $legRoot.Length + 3)
                    $legRoot = Join-Path (Join-Path $legBase ('x' * $padCnt)) $dedLeaf
                }
                New-Item -ItemType Directory -Path $legRoot -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $legRoot 'config.json'), '{"schemaVersion":1,"worker":{"enabled":false,"reconnectWifi":true},"app":{"closeToTray":true}}', [Text.UTF8Encoding]::new($false))
                [Management.Automation.PSCredential]::new('20260001', $s4hSec) | Export-Clixml -LiteralPath (Join-Path $legRoot 'credential.xml')
                [IO.File]::WriteAllBytes((Join-Path $legRoot 'wifi-target.bin'), $s4hWifiBlob)
                $legInst = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $legRoot
                $legBakChk = Test-CampusBackupDirectoryOwned -DirectoryPath $legInst.BackupPath
                $expectedBakKind = if ($isLongLeg) { 'Compact' } else { 'Standard' }
                Assert-Equal ("4H-2b legacy upgrade sealed backup created [$legTag]") $true ([bool]$legBakChk.Owned -and [bool]$legBakChk.IndexInfo.Sealed -and ($legBakChk.Kind -eq $expectedBakKind))
                $legUninst = Uninstall-CampusAutoLogin -RootPath $legRoot -Complete -NoShortcuts -NoUninstallEntry -PassThru
                Assert-Equal ("4H-2b Complete uninstall purged legacy backup & active root [$legTag]") $true ([bool]$legUninst.Uninstalled -and (-not [IO.Directory]::Exists($legRoot)))
            }

            # 4H-3: Mixed personal files in EBWebView\LabNotes, simulated temp files, prose log, invalid-type config, missing-slot unsealed index, and plain-text backup boundary
            $e4hMix = New-S4GLabEnv -CaseTag 'h3-mix'
            $mixSamples = [ordered]@{
                'cache\w-123456abcdef\EBWebView\LabNotes\measurements.dat' = 'synthetic personal notes'
                'cache\w-123456abcdef\EBWebView\LabNotes\notes.db'         = 'synthetic personal notes'
                'cache\w-123456abcdef\EBWebView\LabNotes\draft.bin'        = 'synthetic personal notes'
                'cache\w-123456abcdef\EBWebView\LabNotes\README'           = 'synthetic personal notes'
                'cache\w-123456abcdef\EBWebView\LabNotes\private.txt'      = 'synthetic personal notes'
                'cache\w-123456abcdef\measurements.dat'                    = 'synthetic personal notes'
                '.cfg-123456abcdef.json'                                   = 'Synthetic personal notes'
                '.cfg-0123456789ab.json'                                   = '{"notes":"synthetic"}'
                '.cfg-abcdef123456.json'                                   = '{"notes":"draft"'
                '.account-0123456789ab.tmp'                                = 'synthetic personal notes'
                'campus-activity.log'                                      = '2026-12-27 Activity Research planning'
                'config.json'                                              = '{"schemaVersion":1,"worker":{"enabled":"personal research notes"}}'
                'campus-backup-ffeeddcc\index.json'                        = '[{"slot":"f000.bak","relativePath":"credential.xml"}]'
                'campus-backup-ffeeddcc\notes.txt'                         = 'Private sample'
                'campus-backup-20260101120000-ab12\credential.xml'         = 'OLD-CRED-PURGE'
                'campus-backup-11223344\f000.bak'                          = 'OLD-SLOT-PURGE'
                'campus-backup-11223344\index.json'                        = '[{"slot":"f000.bak","relativePath":"credential.xml"}]'
            }
            foreach ($mk in $mixSamples.Keys) {
                $mFull = Join-Path $e4hMix.Root $mk
                New-Item -ItemType Directory -Path (Split-Path -Parent $mFull) -Force | Out-Null
                [IO.File]::WriteAllText($mFull, $mixSamples[$mk], [Text.UTF8Encoding]::new($false))
            }
            # Also create a genuine sealed backup & genuine EBWebView\Default\Cookies in the SAME root to prove positive cleanup works side-by-side!
            $realCookie4h = Join-Path $e4hMix.Root 'cache\w-123456abcdef\EBWebView\Default\Cookies'
            New-Item -ItemType Directory -Path (Split-Path -Parent $realCookie4h) -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $e4hMix.Root 'cache\w-123456abcdef\.campus-webview2-session.json'), '{"appId":"AHU-Campus-Helper-Windows","hostExe":"CampusPortal.exe","ownerPid":1234}', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText($realCookie4h, 'real-webview-cookie', [Text.UTF8Encoding]::new($false))
            $realHistBak4h = Join-Path $e4hMix.Root 'campus-backup-20261227123000-0abc'
            New-Item -ItemType Directory -Path $realHistBak4h -Force | Out-Null
            $null = & (Join-Path $e4hMix.Root 'Set-CampusCredential.ps1') -Operation Save -UserName '20268888' -Password $s4hSec -CredentialPath (Join-Path $realHistBak4h 'credential.xml')

            $null = Uninstall-CampusAutoLogin -RootPath $e4hMix.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4hMix.Desk -StartMenuDirectory $e4hMix.Menu -PassThru
            Assert-Equal '4H-3 positive WebView2 Default\Cookies & real backup credential purged' $false (
                [IO.File]::Exists($realCookie4h) -or [IO.File]::Exists((Join-Path $realHistBak4h 'credential.xml'))
            )
            foreach ($mk in $mixSamples.Keys) {
                $mFull = Join-Path $e4hMix.Root $mk
                Assert-Equal ("4H-3 preserved unverified/personal sample [$mk]") $true (
                    [IO.File]::Exists($mFull) -and ([IO.File]::ReadAllText($mFull, [Text.Encoding]::UTF8) -ceq $mixSamples[$mk])
                )
            }

            # 4H-4: Pure mock-object WebView2 provenance matrix (zero live WMI or process kills)
            $m4hRoot = Join-Path $s4hBase ('mock-wv\' + $dedLeaf)
            $m4hProf = Join-Path $m4hRoot 'cache\w-123456abcdef'
            New-Item -ItemType Directory -Path (Join-Path $m4hProf 'EBWebView'), (Join-Path $m4hProf 'other') -Force | Out-Null
            $curSid4h = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $curSess4h = [Diagnostics.Process]::GetCurrentProcess().SessionId
            $nowUtc4h = [DateTime]::UtcNow
            $mockWvCases = @(
                @{ Name = 'own';           Host = '--webview-exe-name=CampusPortal.exe';  Dir = (Join-Path $m4hProf 'EBWebView'); Sess = $curSess4h; Marker = $null; Expected = 1 },
                @{ Name = 'validMarker';   Host = '';                                     Dir = (Join-Path $m4hProf 'EBWebView'); Sess = $curSess4h; Marker = '{"appId":"AHU-Campus-Helper-Windows","hostExe":"CampusPortal.exe"}'; Expected = 1 },
                @{ Name = 'foreign';       Host = '--webview-exe-name=PersonalNotes.exe'; Dir = (Join-Path $m4hProf 'EBWebView'); Sess = $curSess4h; Marker = $null; Expected = 0 },
                @{ Name = 'child';         Host = '--webview-exe-name=CampusPortal.exe';  Dir = (Join-Path $m4hProf 'other');     Sess = $curSess4h; Marker = $null; Expected = 0 },
                @{ Name = 'otherSession';  Host = '--webview-exe-name=CampusPortal.exe';  Dir = (Join-Path $m4hProf 'EBWebView'); Sess = ($curSess4h + 1); Marker = $null; Expected = 0 },
                @{ Name = 'unknown';       Host = '';                                     Dir = (Join-Path $m4hProf 'EBWebView'); Sess = $curSess4h; Marker = $null; Expected = 0 },
                @{ Name = 'invalidMarker'; Host = '';                                     Dir = (Join-Path $m4hProf 'EBWebView'); Sess = $curSess4h; Marker = 'not a marker'; Expected = 0 },
                @{ Name = 'foreignMarker'; Host = '';                                     Dir = (Join-Path $m4hProf 'EBWebView'); Sess = $curSess4h; Marker = '{"appId":"OtherApp"}'; Expected = 0 }
            )
            try {
                foreach ($mc in $mockWvCases) {
                    $mkFile = Join-Path $m4hProf '.campus-webview2-session.json'
                    if ([IO.File]::Exists($mkFile)) { Remove-Item -LiteralPath $mkFile -Force }
                    if ($null -ne $mc.Marker) { [IO.File]::WriteAllText($mkFile, [string]$mc.Marker, [Text.UTF8Encoding]::new($false)) }
                    $mockCand = [pscustomobject]@{
                        ProcessId = 990401
                        ParentProcessId = 0
                        Name = 'msedgewebview2.exe'
                        ExecutablePath = 'C:\Program Files (x86)\Microsoft\EdgeWebView\Application\131.0\msedgewebview2.exe'
                        CommandLine = ('msedgewebview2.exe ' + $mc.Host + ' --user-data-dir="' + $mc.Dir + '"')
                        OwnerSid = $curSid4h
                        OwnerResolved = $true
                        AccessDenied = $false
                        MockAlive = $true
                        StartUtc = $nowUtc4h
                        SessionId = [int]$mc.Sess
                        CurrentSessionId = [int]$curSess4h
                    }
                    Set-CampusInstallTestHooks -ProcessInspector ({ @($mockCand) }.GetNewClosure())
                    $mcCnt = (Get-CampusOwnedProcesses -RootPath $m4hRoot).WebView2Count
                    Assert-Equal ("4H-4 mock WebView2 provenance [" + $mc.Name + "]") $mc.Expected $mcCnt
                }
            } finally {
                Reset-CampusInstallTestHooks
            }

            # 4H-5: CampusPortal.exe -SelfTest non-recursive profile cleanup preserves co-located user file inside cache\
            $e4hPortal = New-S4GLabEnv -CaseTag 'h5-portal'
            New-Item -ItemType Directory -Path (Join-Path $e4hPortal.Root 'cache') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $e4hPortal.Root 'cache\keep-user-note.txt'), 'PORTAL-EXIT-SAFE', [Text.UTF8Encoding]::new($false))
            $p4hOut = & (Join-Path $e4hPortal.Root 'bin\CampusPortal.exe') '-SelfTest'
            Assert-Equal '4H-5 CampusPortal -SelfTest exit 0' 0 $LASTEXITCODE
            Assert-Equal '4H-5 CampusPortal -SelfTest output' 'Submitted,Accepted' ($p4hOut -join ',')
            Assert-Equal '4H-5 CampusPortal cleaned own w-* profile & preserved cache\keep-user-note.txt' $true (
                (@(Get-ChildItem -LiteralPath (Join-Path $e4hPortal.Root 'cache') -Directory -Filter 'w-*').Count -eq 0) -and
                ([IO.File]::ReadAllText((Join-Path $e4hPortal.Root 'cache\keep-user-note.txt')) -ceq 'PORTAL-EXIT-SAFE')
            )
            Uninstall-CampusAutoLogin -RootPath $e4hPortal.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4hPortal.Desk -StartMenuDirectory $e4hPortal.Menu

            # =====================================================================
            # Stage 4I: Sustainable Regressions for Round 3 Blockers A / B / C
            #   4I-1 (A): Config provenance vs format compatibility (reject generic
            #     app/worker/logging configs with or without untagged export; keep
            #     config-only retained reinstall & legacy component-proven upgrade)
            #   4I-2 (B): Unified positive item-by-item WebView2 cleanup across
            #     CampusPortal exit and Uninstall-CampusAutoLogin (root, Default,
            #     and arbitrary nested Chromium dirs protect personal siblings)
            #   4I-3 (C): Exact runtime/command/auth-record/atomic-temp schemas
            #     with variants, real product-generated positive controls & retry
            # =====================================================================
            $s4iBase = Join-Path $s4Lab 's4i'
            New-Item -ItemType Directory -Path $s4iBase -Force | Out-Null
            $s4iSec = ConvertTo-SecureString 'SyntheticOnly#4I' -AsPlainText -Force
            $s4iExtCred = [Management.Automation.PSCredential]::new('ext-4i@example.invalid', $s4iSec)

            # 4I-1a: Unowned directories with app.closeToTray or full format-valid settings (with/without external export, custom or dedicated name) MUST NOT be adopted or have DACL modified
            $s4iRejectCases = @(
                @{ Tag = 'app-only-noexp'; DirLeaf = 'DesktopUtility'; Cfg = '{"schemaVersion":1,"app":{"closeToTray":true}}'; WithExport = $false },
                @{ Tag = 'app-only-exp';   DirLeaf = 'DesktopUtility'; Cfg = '{"schemaVersion":1,"app":{"closeToTray":true}}'; WithExport = $true },
                @{ Tag = 'full-cfg-exp';   DirLeaf = 'ServiceProject'; Cfg = '{"schemaVersion":1,"worker":{"enabled":true,"checkIntervalSeconds":60},"app":{"closeToTray":true,"startWithWindows":false,"showNotifications":true},"logging":{"retentionDays":7,"maxFileSizeMb":5}}'; WithExport = $true },
                @{ Tag = 'ded-leaf-cfg';   DirLeaf = $dedLeaf;         Cfg = '{"schemaVersion":1,"worker":{"enabled":true},"app":{"closeToTray":true}}'; WithExport = $false }
            )
            foreach ($rc in $s4iRejectCases) {
                $rcDir = Join-Path $s4iBase ($rc.Tag + '\' + $rc.DirLeaf)
                New-Item -ItemType Directory -Path $rcDir -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $rcDir 'config.json'), $rc.Cfg, [Text.UTF8Encoding]::new($false))
                $rcExpHash = ''
                if ($rc.WithExport) {
                    $s4iExtCred | Export-Clixml -LiteralPath (Join-Path $rcDir 'credential.xml')
                    $rcExpHash = (Get-FileHash -LiteralPath (Join-Path $rcDir 'credential.xml')).Hash
                }
                $rcPreSddl = (Get-Acl -LiteralPath $rcDir).Sddl
                Assert-Equal ("4I-1a unowned config dir not adoptable [" + $rc.Tag + "]") $false (Test-CampusExistingRootOwned -RootPath $rcDir).Adoptable
                $rcCode = ''
                try {
                    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $rcDir
                } catch { $rcCode = Get-CampusInstallErrorCode $_ }
                Assert-Equal ("4I-1a Install rejected with OWNERSHIP_CONFLICT [" + $rc.Tag + "]") 'OWNERSHIP_CONFLICT' $rcCode
                Assert-Equal ("4I-1a DACL & original files untouched [" + $rc.Tag + "]") $true (
                    ((Get-Acl -LiteralPath $rcDir).Sddl -eq $rcPreSddl) -and
                    ([IO.File]::ReadAllText((Join-Path $rcDir 'config.json')) -ceq $rc.Cfg) -and
                    ((-not $rc.WithExport) -or ((Get-FileHash -LiteralPath (Join-Path $rcDir 'credential.xml')).Hash -eq $rcExpHash))
                )
            }

            # 4I-1b: Positive controls: (1) config-only retained reinstall via :ahu-campus-retained, and (2) pre-manifest component-proven legacy single-account upgrade
            $e4iCfgRet = New-S4GLabEnv -CaseTag 'i1-cfgret'
            $customCfg4i = '{"schemaVersion":1,"worker":{"enabled":false,"checkIntervalSeconds":45},"app":{"closeToTray":false,"showNotifications":false},"logging":{"retentionDays":30,"maxFileSizeMb":10}}'
            [IO.File]::WriteAllText((Join-Path $e4iCfgRet.Root 'config.json'), $customCfg4i, [Text.UTF8Encoding]::new($false))
            $null = Uninstall-CampusAutoLogin -RootPath $e4iCfgRet.Root -KeepAccountAndSettings -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -RemoveUninstallEntry -DesktopDirectory $e4iCfgRet.Desk -StartMenuDirectory $e4iCfgRet.Menu -PassThru
            Assert-Equal '4I-1b config-only retained root leaves 1 file (config.json)' 'config.json' ((Get-ChildItem -LiteralPath $e4iCfgRet.Root -Force | Select-Object -ExpandProperty Name) -join ',')
            $s4iExtCred | Export-Clixml -LiteralPath (Join-Path $e4iCfgRet.Root 'credential.xml')
            $extAfterRetHash = (Get-FileHash -LiteralPath (Join-Path $e4iCfgRet.Root 'credential.xml')).Hash
            [IO.File]::WriteAllText((Join-Path $e4iCfgRet.Root 'memo.txt'), 'keep-memo', [Text.UTF8Encoding]::new($false))
            $reinst4i = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $e4iCfgRet.Root `
                -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -DesktopDirectory $e4iCfgRet.Desk -StartMenuDirectory $e4iCfgRet.Menu
            Assert-Equal '4I-1b config-only retained reinstall succeeded & preserved custom config.json' $true (
                [bool]$reinst4i.Installed -and ([IO.File]::ReadAllText((Join-Path $e4iCfgRet.Root 'config.json')) -ceq $customCfg4i) -and
                (-not [bool]((Read-CampusInstallManifest -RootPath $e4iCfgRet.Root).Manifest.managedFiles | Where-Object { $_.relativePath -eq 'credential.xml' }))
            )
            $null = Uninstall-CampusAutoLogin -RootPath $e4iCfgRet.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4iCfgRet.Desk -StartMenuDirectory $e4iCfgRet.Menu -PassThru
            Assert-Equal '4I-1b final Complete removed owned config.json & preserved external export + memo.txt' $true (
                (-not [IO.File]::Exists((Join-Path $e4iCfgRet.Root 'config.json'))) -and
                ((Get-FileHash -LiteralPath (Join-Path $e4iCfgRet.Root 'credential.xml')).Hash -eq $extAfterRetHash) -and
                ([IO.File]::ReadAllText((Join-Path $e4iCfgRet.Root 'memo.txt')) -ceq 'keep-memo')
            )

            $legCompRoot = Join-Path $s4iBase ('i1-legcomp\' + $dedLeaf)
            New-Item -ItemType Directory -Path $legCompRoot -Force | Out-Null
            foreach ($lf in @('CampusInstall.psm1', 'Login.ps1', 'Worker.ps1')) {
                Copy-Item -LiteralPath (Join-Path $miniPkg ('payload\' + $lf)) -Destination (Join-Path $legCompRoot $lf) -Force
            }
            [IO.File]::WriteAllText((Join-Path $legCompRoot 'config.json'), '{"schemaVersion":1,"worker":{"enabled":true}}', [Text.UTF8Encoding]::new($false))
            [Management.Automation.PSCredential]::new('20250099', $s4iSec) | Export-Clixml -LiteralPath (Join-Path $legCompRoot 'credential.xml')
            $legCompInst = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $legCompRoot
            Assert-Equal '4I-1b component-proven legacy root adopted & backed up legacy credential.xml' $true (
                [bool]$legCompInst.Installed -and [IO.File]::Exists((Join-Path $legCompInst.BackupPath 'credential.xml'))
            )
            $legCompClean = Uninstall-CampusAutoLogin -RootPath $legCompRoot -Complete -NoShortcuts -NoUninstallEntry -PassThru
            Assert-Equal '4I-1b component-proven legacy root Complete uninstall removed entire root' $true (
                [bool]$legCompClean.Uninstalled -and (-not [IO.Directory]::Exists($legCompRoot))
            )

            # 4I-2: Unified positive item-by-item WebView2 cleanup parity between CampusPortal exit (TryCleanOwnedPortalProfile) and Uninstall-CampusAutoLogin
            $e4iProf = New-S4GLabEnv -CaseTag 'i2-prof'
            $profHelperCs = @"
using System;
using System.IO;
using System.Reflection;
public class S4IProfileBridge {
    public static int Main(string[] a) {
        string here = AppDomain.CurrentDomain.BaseDirectory;
        Type t = Assembly.LoadFrom(Path.Combine(here, "CampusPortal.exe")).GetType("AHU.CampusNetwork.CampusPortal", true);
        BindingFlags bf = BindingFlags.NonPublic | BindingFlags.Static;
        if (a.Length == 0) {
            Console.WriteLine((string)t.GetMethod("ResolveCacheFolder", bf).Invoke(null, null));
            return 0;
        }
        string root = Directory.GetParent(here.TrimEnd('\\')).FullName;
        string target = Path.Combine(Path.Combine(root, "cache"), a[0]);
        Console.WriteLine(t.GetMethod("TryCleanOwnedPortalProfile", bf).Invoke(null, new object[] { target }));
        return 0;
    }
}
"@
            $profHelperCsPath = Join-Path $s4iBase 'S4IProfileBridge.cs'
            $profHelperExeInBin = Join-Path $e4iProf.Root 'bin\S4IProfileBridge.exe'
            [IO.File]::WriteAllText($profHelperCsPath, $profHelperCs, [Text.UTF8Encoding]::new($false))
            & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /out:$profHelperExeInBin $profHelperCsPath | Out-Null

            $ownedRel4i = @(
                'EBWebView\Local State',
                'EBWebView\CrashpadMetrics-active.pma',
                'EBWebView\Default\Preferences',
                'EBWebView\Default\README',
                'EBWebView\Default\Network\Cookies',
                'EBWebView\Default\Code Cache\js\index-dir\the-real-index',
                'EBWebView\GPUPersistentCache\DawnGraphiteCache\7DOPEMUMWBYHAI3HOQTERJBDKTN62HJF\cache.db'
            )
            $personalRel4i = @(
                'my-note.dat',
                'EBWebView\empty-note.dat',
                'EBWebView\report.json',
                'EBWebView\measurements.dat',
                'EBWebView\Default\research.db',
                'EBWebView\Default\notes.json',
                'EBWebView\Default\LabNotes\report.json',
                'EBWebView\Default\Network\field-data.json',
                'EBWebView\Default\Network\custom.db',
                'EBWebView\Default\Cache\Cache_Data\experiment.json',
                'EBWebView\Crashpad\experiment.dat',
                'EBWebView\LabNotes\measurements.dat',
                'EBWebView\LabNotes\notes.db',
                'EBWebView\LabNotes\summary.json',
                'EBWebView\LabNotes\sample.bin',
                'EBWebView\LabNotes\private.txt',
                'EBWebView\LabNotes\README'
            )
            $profFolders4i = @{}
            foreach ($mth in @('exit', 'uninstall')) {
                foreach ($mx in @('clean', 'mixed')) {
                    $pf = (& $profHelperExeInBin | Select-Object -Last 1).Trim()
                    $profFolders4i["$mth-$mx"] = $pf
                    foreach ($or in $ownedRel4i) {
                        $fp = Join-Path $pf $or
                        New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                        [IO.File]::WriteAllText($fp, 'owned-cache-entry', [Text.UTF8Encoding]::new($false))
                    }
                    if ($mx -eq 'mixed') {
                        foreach ($pr in $personalRel4i) {
                            $fp = Join-Path $pf $pr
                            New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                            $body4i = if ($pr -eq 'EBWebView\empty-note.dat') { '' } else { ('keep-' + $pr) }
                            [IO.File]::WriteAllText($fp, $body4i, [Text.UTF8Encoding]::new($false))
                        }
                    }
                    if ($mth -eq 'exit') {
                        $retTxt = (& $profHelperExeInBin ([IO.Path]::GetFileName($pf)) | Select-Object -Last 1).Trim()
                        Assert-Equal ("4I-2 Portal exit cleanup returned True [$mx]") 'True' $retTxt
                    }
                }
            }
            Remove-Item -LiteralPath $profHelperExeInBin -Force
            $uninst4iProf = Uninstall-CampusAutoLogin -RootPath $e4iProf.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4iProf.Desk -StartMenuDirectory $e4iProf.Menu -PassThru
            Assert-Equal '4I-2 Uninstall succeeded with cache residual reported' $true ([bool]$uninst4iProf.Uninstalled)
            foreach ($mth in @('exit', 'uninstall')) {
                Assert-Equal ("4I-2 clean profile folder completely removed [$mth]") $false ([IO.Directory]::Exists($profFolders4i["$mth-clean"]))
                $mixPf = $profFolders4i["$mth-mixed"]
                Assert-Equal ("4I-2 mixed profile session marker removed [$mth]") $false ([IO.File]::Exists((Join-Path $mixPf '.campus-webview2-session.json')))
                $anyOwnedLeft = $false
                foreach ($or in $ownedRel4i) {
                    if ([IO.File]::Exists((Join-Path $mixPf $or))) { $anyOwnedLeft = $true }
                }
                Assert-Equal ("4I-2 mixed profile all 7 owned cache files removed [$mth]") $false $anyOwnedLeft
                $allPersonalIntact = $true
                foreach ($pr in $personalRel4i) {
                    $fp = Join-Path $mixPf $pr
                    $expBody = if ($pr -eq 'EBWebView\empty-note.dat') { '' } else { ('keep-' + $pr) }
                    if ((-not [IO.File]::Exists($fp)) -or ([IO.File]::ReadAllText($fp, [Text.Encoding]::UTF8) -cne $expBody)) {
                        $allPersonalIntact = $false
                    }
                }
                Assert-Equal ("4I-2 mixed profile all 17 personal files preserved byte-for-byte [$mth]") $true $allPersonalIntact
            }

            # 4I-3a: Runtime/command/auth-record/atomic-temp negative variants (varied keys & values, never sample-word hardcoded)
            $e4iRtNeg = New-S4GLabEnv -CaseTag 'i3-rtneg'
            $rtNegMap = [ordered]@{
                'worker-state.json'                         = '{"status":"Online","summary":"unrelated monitor"}'
                'worker-state.json.heartbeat.json'          = '{"heartbeatUtc":"2026-12-29T00:00:00Z","service":"other"}'
                'auth-record.json'                          = '{"schemaVersion":1,"outcome":"Accepted","memo":"external audit"}'
                'command.json'                              = '{"schemaVersion":1,"action":"Detect"}'
                '.campus-fedcba9876543210fedcba9876543210.tmp' = '{"running":true,"project":"alpha"}'
                '.stp-0123456789.tmp'                       = '{"action":"Stop","reason":"manual"}'
                '.account-fedcba987654.tmp'                 = 'unrelated local note'
                'campus-worker.log'                         = 'plain text note'
            }
            foreach ($rk in $rtNegMap.Keys) {
                [IO.File]::WriteAllText((Join-Path $e4iRtNeg.Root $rk), $rtNegMap[$rk], [Text.UTF8Encoding]::new($false))
            }
            $null = Uninstall-CampusAutoLogin -RootPath $e4iRtNeg.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4iRtNeg.Desk -StartMenuDirectory $e4iRtNeg.Menu -PassThru
            foreach ($rk in $rtNegMap.Keys) {
                $rfp = Join-Path $e4iRtNeg.Root $rk
                Assert-Equal ("4I-3a preserved non-Campus runtime/temp file [$rk]") $true (
                    [IO.File]::Exists($rfp) -and ([IO.File]::ReadAllText($rfp, [Text.Encoding]::UTF8) -ceq $rtNegMap[$rk])
                )
            }

            # 4I-3b: Real product-generated runtime files + replayed real atomic temp files + MidUninstall fault & registered retry -> full clean!
            $e4iRtPos = New-S4GLabEnv -CaseTag 'i3-rtpos'
            $cfgMod4i = Import-Module (Join-Path $e4iRtPos.Root 'CampusConfig.psm1') -Force -PassThru
            $cmdMod4i = Import-Module (Join-Path $e4iRtPos.Root 'CampusCommands.psm1') -Force -PassThru
            $authMod4i = Import-Module (Join-Path $e4iRtPos.Root 'CampusAuthentication.psm1') -Force -PassThru
            $wkMod4i = Import-Module (Join-Path $e4iRtPos.Root 'CampusWorker.psm1') -Force -PassThru
            $stMod4i = Import-Module (Join-Path $e4iRtPos.Root 'CampusStorage.psm1') -Force -PassThru

            $null = & (Join-Path $e4iRtPos.Root 'Set-CampusCredential.ps1') -Operation Save -UserName '20264499' -Password $s4iSec -CredentialPath (Join-Path $e4iRtPos.Root 'credential.xml')
            $realCfgObj = & $cfgMod4i { param($p) Get-CampusConfig $p } (Join-Path $e4iRtPos.Root 'config.json')
            & $cfgMod4i { param($p, $c) Write-CampusConfig -Path $p -Config $c } (Join-Path $e4iRtPos.Root 'config.json') $realCfgObj
            $realAuthRec = & $authMod4i { New-AuthRecord }
            & $authMod4i { param($p, $r) Write-AuthRecord $p $r } (Join-Path $e4iRtPos.Root 'auth-record.json') $realAuthRec
            & $wkMod4i { param($hp) Write-CampusHeartbeatFile -HeartbeatPath $hp -InstanceId 'real-4i-worker' -HeartbeatIntervalSeconds 15 -NowUtc ([DateTime]::UtcNow) } (Join-Path $e4iRtPos.Root 'worker-state.json.heartbeat.json')
            $null = & $cmdMod4i { param($cp, $sp) Send-CampusWorkerCommand -CommandPath $cp -StatePath $sp -Action 'Detect' -TargetInstanceId 'real-4i-worker' } (Join-Path $e4iRtPos.Root 'command.json') (Join-Path $e4iRtPos.Root 'worker-state.json')
            $nowIso4i = [DateTime]::UtcNow.ToString('o')
            $realWkState4i = [ordered]@{
                schemaVersion = 1
                instanceId = 'real-4i-worker'
                pid = 0
                startedUtc = $nowIso4i
                heartbeatUtc = $nowIso4i
                heartbeatIntervalSeconds = 15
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
                lastWlanRetryResult = $null
                lastCommandId = ''
                lastCommandAction = ''
                lastCommandOutcome = ''
                lastCommandAtUtc = ''
                lastDetectResult = $null
                lastLoginReply = $null
                lastAuthFromClick = $false
                networkStage = 'Online'
                lastDetectionKind = ''
                lastAuthOutcome = ''
                lastReason = ''
                configState = 'Valid'
                configReliable = $true
                usingLastValidConfig = $false
                paused = $false
                totalSubmissions = 0
                stateWriteFailed = $false
                running = $false
            }
            & $wkMod4i { param($sp, $st) Write-WorkerState $sp $st } (Join-Path $e4iRtPos.Root 'worker-state.json') $realWkState4i
            Write-CampusLog -Path (Join-Path $e4iRtPos.Root 'campus.log') -Component Activity -Event 'Online' -Fields @{ status = 'Online' }

            # Replay genuine product bytes as interrupted atomic temp files (.account, .man, .campus, .stp, .cfg, .wp)
            Copy-Item -LiteralPath (Join-Path $e4iRtPos.Root 'credential.xml') -Destination (Join-Path $e4iRtPos.Root '.account-0123456789ab.tmp') -Force
            Copy-Item -LiteralPath (Join-Path $e4iRtPos.Root 'install-manifest.json') -Destination (Join-Path $e4iRtPos.Root '.man-0123456789ab.tmp') -Force
            Copy-Item -LiteralPath (Join-Path $e4iRtPos.Root 'worker-state.json') -Destination (Join-Path $e4iRtPos.Root '.campus-0123456789abcdef0123456789abcdef.tmp') -Force
            Copy-Item -LiteralPath (Join-Path $e4iRtPos.Root 'command.json') -Destination (Join-Path $e4iRtPos.Root '.stp-0123456789.tmp') -Force
            Copy-Item -LiteralPath (Join-Path $e4iRtPos.Root 'config.json') -Destination (Join-Path $e4iRtPos.Root '.cfg-0123456789ab.json') -Force
            [IO.File]::WriteAllBytes((Join-Path $e4iRtPos.Root '.wp-0123456789.tmp'), [byte[]]@())

            $env:CAMPUS_UNINSTALL_MOCK_FAULT_STAGE = 'MidUninstall'
            $mid4iFaulted = $false
            try {
                $null = Uninstall-CampusAutoLogin -RootPath $e4iRtPos.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                    -RegisterTask -RemoveUninstallEntry -DesktopDirectory $e4iRtPos.Desk -StartMenuDirectory $e4iRtPos.Menu -PassThru
            } catch {
                $mid4iFaulted = $true
            } finally {
                $env:CAMPUS_UNINSTALL_MOCK_FAULT_STAGE = $null
            }
            Assert-Equal '4I-3b MidUninstall fault threw & preserved Uninstall-Release.ps1 + CampusInstall.psm1 + StartMenu shortcut' $true (
                $mid4iFaulted -and
                [IO.File]::Exists((Join-Path $e4iRtPos.Root 'Uninstall-Release.ps1')) -and
                [IO.File]::Exists((Join-Path $e4iRtPos.Root 'CampusInstall.psm1')) -and
                [IO.File]::Exists((Join-Path $e4iRtPos.Menu (Get-CampusUninstallShortcutName)))
            )
            $retry4iRes = Uninstall-CampusAutoLogin -RootPath $e4iRtPos.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -RemoveUninstallEntry -DesktopDirectory $e4iRtPos.Desk -StartMenuDirectory $e4iRtPos.Menu -PassThru
            Assert-Equal '4I-3b retry Complete uninstall purged all genuine runtime & atomic temp files and removed root' $true (
                [bool]$retry4iRes.Uninstalled -and (-not [IO.Directory]::Exists($e4iRtPos.Root))
            )

            # =========================================================================
            # Stage 4J: Round 6 Positive Binary/Provenance Parity & 3-Key Worker Guards
            # =========================================================================

            # 4J-1: Unmarked or foreign-marked w-* directories (including MDMP bytes, 0-byte .dat/.tmp, single Cookies) preserved 100%
            $e4jUnm = New-S4GLabEnv -CaseTag 'j1-unmarked'
            $mdmpBytes4j = [byte[]]::new(64)
            $mdmpBytes4j[0] = 0x4D; $mdmpBytes4j[1] = 0x44; $mdmpBytes4j[2] = 0x4D; $mdmpBytes4j[3] = 0x50; $mdmpBytes4j[4] = 0x93; $mdmpBytes4j[5] = 0xA7
            $unmarkedFiles4j = [ordered]@{
                'cache\w-111111111111\EBWebView\Crashpad\reports\semester.dmp'                             = [Text.Encoding]::UTF8.GetBytes('plain report note')
                'cache\w-111111111111\EBWebView\Crashpad\reports\22222222-3333-4444-5555-666666666666.dmp' = $mdmpBytes4j
                'cache\w-222222222222\notes.dat'                                                           = [byte[]]@()
                'cache\w-222222222222\project.tmp'                                                         = [byte[]]@()
                'cache\w-333333333333\EBWebView\Default\Cookies'                                           = [Text.Encoding]::UTF8.GetBytes('unmarked cookie')
                'cache\w-444444444444\.campus-webview2-session.json'                                       = [Text.Encoding]::UTF8.GetBytes('{"appId":"OtherViewer","hostExe":"CampusPortal.exe"}')
                'cache\w-444444444444\EBWebView\Local State'                                               = [Text.Encoding]::UTF8.GetBytes('{}')
            }
            foreach ($uk in $unmarkedFiles4j.Keys) {
                $ufp = Join-Path $e4jUnm.Root $uk
                New-Item -ItemType Directory -Path (Split-Path -Parent $ufp) -Force | Out-Null
                [IO.File]::WriteAllBytes($ufp, $unmarkedFiles4j[$uk])
            }
            $null = Uninstall-CampusAutoLogin -RootPath $e4jUnm.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4jUnm.Desk -StartMenuDirectory $e4jUnm.Menu -PassThru
            foreach ($uk in $unmarkedFiles4j.Keys) {
                $ufp = Join-Path $e4jUnm.Root $uk
                $expectedLen = $unmarkedFiles4j[$uk].Length
                Assert-Equal ("4J-1 unmarked/foreign cache file preserved [$uk]") $true (
                    [IO.File]::Exists($ufp) -and (([IO.File]::ReadAllBytes($ufp)).Length -eq $expectedLen)
                )
            }

            # 4J-2: Marked w-* ReleaseProfile() & Uninstall-CampusAutoLogin parity (binary MDMP/PMA headers, 0-byte .dat/.tmp, empty personal dir)
            $e4jShapes = New-S4GLabEnv -CaseTag 'j2-shapes'
            $relFixCs4j = Join-Path $s4gBase 'ReleaseFixture4J.cs'
            $relFixExe4j = Join-Path $e4jShapes.Root 'bin\ReleaseFixture4J.exe'
            $relFixSrc4j = @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.Serialization;
public static class ReleaseFixture4J {
    public static int Main(string[] args) {
        string here = AppDomain.CurrentDomain.BaseDirectory;
        Type t = Assembly.LoadFrom(Path.Combine(here, "CampusPortal.exe")).GetType("AHU.CampusNetwork.CampusPortal", true);
        BindingFlags st = BindingFlags.NonPublic | BindingFlags.Static;
        if (args.Length == 0) {
            string folder = (string)t.GetMethod("ResolveCacheFolder", st).Invoke(null, null);
            Console.WriteLine(folder);
            return 0;
        }
        string root = Directory.GetParent(here.TrimEnd('\\')).FullName;
        string target = Path.Combine(Path.Combine(root, "cache"), args[0]);
        BindingFlags inst = BindingFlags.NonPublic | BindingFlags.Instance;
        object obj = FormatterServices.GetUninitializedObject(t);
        GC.SuppressFinalize(obj);
        t.GetField("folder", inst).SetValue(obj, target);
        t.GetMethod("ReleaseProfile", inst).Invoke(obj, null);
        Console.WriteLine("released");
        return 0;
    }
}
'@
            [IO.File]::WriteAllText($relFixCs4j, $relFixSrc4j, [Text.UTF8Encoding]::new($false))
            & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /out:$relFixExe4j $relFixCs4j | Out-Null

            $pmaBytes4j = [byte[]]::new(4096)
            $pmaBytes4j[0] = 0xDC; $pmaBytes4j[1] = 0x05; $pmaBytes4j[2] = 0x83; $pmaBytes4j[3] = 0x40
            $ownedText4j = @(
                'EBWebView\Local State',
                'EBWebView\Default\README',
                'EBWebView\Default\Preferences',
                'EBWebView\Default\Network\Cookies',
                'EBWebView\Default\Cache\Cache_Data\index',
                'EBWebView\Default\Cache\Cache_Data\f_001abb',
                'EBWebView\Default\Local Storage\leveldb\000001.log',
                'EBWebView\Crashpad\settings.dat',
                'EBWebView\Default\Sessions\Session_123456',
                'EBWebView\GPUPersistentCache\cache.db',
                'EBWebView\Default\Network\Cookies-wal',
                'EBWebView\CrashpadMetrics-active.pma',
                'EBWebView\Default\Code Cache\js\index-dir\the-real-index',
                'EBWebView\GPUPersistentCache\DawnGraphiteCache\7DOPEMUMWBYHAI3HOQTERJBDKTN62HJF\cache.db'
            )
            $ownedBin4j = [ordered]@{
                'LOCK'                                                                       = [byte[]]@()
                'EBWebView\Crashpad\reports\a1b2c3d4-e5f6-4789-8012-3456789abcde.dmp'        = $mdmpBytes4j
                'EBWebView\BrowserMetrics\BrowserMetrics-6B3302CA-3888.pma'                  = $pmaBytes4j
                'EBWebView\BrowserMetrics\BrowserMetrics-6B332B5B-5DC.pma'                   = $pmaBytes4j
            }
            $personal4j = [ordered]@{
                'project.tmp'                                                                = [byte[]]@()
                'experiment.dat'                                                             = [byte[]]@()
                'EBWebView\Local State.bak'                                                  = [Text.Encoding]::UTF8.GetBytes('{"userBackup":1}')
                'EBWebView\Local State.json'                                                 = [Text.Encoding]::UTF8.GetBytes('{"userNote":1}')
                'EBWebView\CustomMetrics.pma'                                                = $pmaBytes4j
                'EBWebView\Crashpad\reports\experiment-summary.dmp'                          = [Text.Encoding]::UTF8.GetBytes('plain report summary')
                'EBWebView\Crashpad\reports\11111111-2222-3333-4444-555555555555.dmp'        = [Text.Encoding]::UTF8.GetBytes('plain text uuid dmp')
                'EBWebView\Crashpad\reports\summary.txt'                                     = [Text.Encoding]::UTF8.GetBytes('crash notes')
                'EBWebView\BrowserMetrics\BrowserMetrics-12345678-ABCD.pma'                  = [Text.Encoding]::UTF8.GetBytes('plain text pma')
                'EBWebView\Default\Preferences.json'                                         = [Text.Encoding]::UTF8.GetBytes('{"note":1}')
                'EBWebView\Default\README.md'                                                = [Text.Encoding]::UTF8.GetBytes('# personal readme')
                'EBWebView\Default\Network\Cookies.csv'                                      = [Text.Encoding]::UTF8.GetBytes('k,v')
                'EBWebView\Default\Cache\Cache_Data\notes_01'                                = [Text.Encoding]::UTF8.GetBytes('cache note')
                'EBWebView\Default\Local Storage\leveldb\notes.log'                          = [Text.Encoding]::UTF8.GetBytes('leveldb note')
                'EBWebView\Default\Sessions\Session_notes'                                   = [Text.Encoding]::UTF8.GetBytes('session note')
                'EBWebView\GPUPersistentCache\research.db'                                   = [Text.Encoding]::UTF8.GetBytes('research sqlite')
            }

            # First verify ReleaseProfile() on an isolated clean profile removes BOTH w-* and parent cache directory!
            $cleanExitPf = (& $relFixExe4j | Select-Object -Last 1).Trim()
            foreach ($ot in $ownedText4j) {
                $fp = Join-Path $cleanExitPf $ot
                New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                [IO.File]::WriteAllText($fp, 'synthetic browser cache', [Text.UTF8Encoding]::new($false))
            }
            foreach ($obk in $ownedBin4j.Keys) {
                $fp = Join-Path $cleanExitPf $obk
                New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                [IO.File]::WriteAllBytes($fp, $ownedBin4j[$obk])
            }
            $null = & $relFixExe4j ([IO.Path]::GetFileName($cleanExitPf))
            Assert-Equal '4J-2a ReleaseProfile clean folder and parent cache dir removed' $false (
                [IO.Directory]::Exists($cleanExitPf) -or [IO.Directory]::Exists((Join-Path $e4jShapes.Root 'cache'))
            )

            # Next verify mixed profiles + clean uninstall profile side-by-side
            $shapesFolders4j = @{}
            foreach ($slot4j in @('exit-mixed', 'uninstall-clean', 'uninstall-mixed')) {
                $pf = (& $relFixExe4j | Select-Object -Last 1).Trim()
                $shapesFolders4j[$slot4j] = $pf
                foreach ($ot in $ownedText4j) {
                    $fp = Join-Path $pf $ot
                    New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                    [IO.File]::WriteAllText($fp, 'synthetic browser cache', [Text.UTF8Encoding]::new($false))
                }
                foreach ($obk in $ownedBin4j.Keys) {
                    $fp = Join-Path $pf $obk
                    New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                    [IO.File]::WriteAllBytes($fp, $ownedBin4j[$obk])
                }
                if ($slot4j.EndsWith('mixed')) {
                    foreach ($pk in $personal4j.Keys) {
                        $fp = Join-Path $pf $pk
                        New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                        [IO.File]::WriteAllBytes($fp, $personal4j[$pk])
                    }
                    New-Item -ItemType Directory -Path (Join-Path $pf 'EBWebView\Notebooks') -Force | Out-Null
                }
            }
            $null = & $relFixExe4j ([IO.Path]::GetFileName($shapesFolders4j['exit-mixed']))
            Remove-Item -LiteralPath $relFixExe4j -Force
            $res4jShapes = Uninstall-CampusAutoLogin -RootPath $e4jShapes.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4jShapes.Desk -StartMenuDirectory $e4jShapes.Menu -PassThru
            Assert-Equal '4J-2b Uninstall-CampusAutoLogin clean profile removed' $false ([IO.Directory]::Exists($shapesFolders4j['uninstall-clean']))
            foreach ($mixSlot in @('exit-mixed', 'uninstall-mixed')) {
                $mpf = $shapesFolders4j[$mixSlot]
                Assert-Equal ("4J-2c session marker cleaned [$mixSlot]") $false ([IO.File]::Exists((Join-Path $mpf '.campus-webview2-session.json')))
                $ownedRemain4j = $false
                foreach ($ot in $ownedText4j) { if ([IO.File]::Exists((Join-Path $mpf $ot))) { $ownedRemain4j = $true } }
                foreach ($obk in $ownedBin4j.Keys) { if ([IO.File]::Exists((Join-Path $mpf $obk))) { $ownedRemain4j = $true } }
                Assert-Equal ("4J-2d all 18 owned cache/MDMP/PMA/LOCK files removed [$mixSlot]") $false $ownedRemain4j
                $persOk4j = [IO.Directory]::Exists((Join-Path $mpf 'EBWebView\Notebooks'))
                foreach ($pk in $personal4j.Keys) {
                    $fp = Join-Path $mpf $pk
                    if ((-not [IO.File]::Exists($fp)) -or (([IO.File]::ReadAllBytes($fp)).Length -ne $personal4j[$pk].Length)) {
                        $persOk4j = $false
                    }
                }
                Assert-Equal ("4J-2e all 16 personal lookalikes (incl Local State.bak) & empty Notebooks dir preserved [$mixSlot]") $true $persOk4j
            }

            # 4J-3: 3-key {instanceId, status, updatedUtc} worker-state & .campus-*.tmp preserved vs real module PSBreakpoint temp capture cleaned
            $e4jCompact = New-S4GLabEnv -CaseTag 'j3-compact-neg'
            $compactNeg4j = [ordered]@{
                'worker-state.json'                                      = '{"instanceId":"svc-alpha","status":"Idle","updatedUtc":"2026-10-08T09:00:00Z"}'
                '.campus-0123456789abcdef0123456789abcdef.tmp'           = '{"instanceId":"svc-beta","status":"Paused","updatedUtc":"2026-10-08T09:05:00Z"}'
                '.campus-fedcba9876543210fedcba9876543210.tmp'           = '{"instanceId":"svc-gamma","status":"Online","updatedUtc":"2026-10-08T09:10:00Z"}'
                '.campus-11112222333344445555666677778888.tmp'           = '{"schemaVersion":1,"instanceId":"svc-extra","pid":0,"startedUtc":"2026-10-08T09:00:00Z","heartbeatUtc":"2026-10-08T09:00:00Z","running":false,"networkStage":"Online","wlanStatus":"Idle","customExtra":"foreign"}'
            }
            foreach ($ck in $compactNeg4j.Keys) {
                [IO.File]::WriteAllText((Join-Path $e4jCompact.Root $ck), $compactNeg4j[$ck], [Text.UTF8Encoding]::new($false))
            }
            $null = Uninstall-CampusAutoLogin -RootPath $e4jCompact.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4jCompact.Desk -StartMenuDirectory $e4jCompact.Menu -PassThru
            foreach ($ck in $compactNeg4j.Keys) {
                $cfp = Join-Path $e4jCompact.Root $ck
                Assert-Equal ("4J-3a preserved compact/foreign worker JSON [$ck]") $true (
                    [IO.File]::Exists($cfp) -and ([IO.File]::ReadAllText($cfp, [Text.Encoding]::UTF8) -ceq $compactNeg4j[$ck])
                )
            }

            $e4jRealBp = New-S4GLabEnv -CaseTag 'j3-real-bp' -SkipInstall
            $captured4j = @{}
            $rootRef4j = $e4jRealBp.Root
            $observe4j = {
                try {
                    if ([IO.Directory]::Exists($rootRef4j)) {
                        foreach ($tf in [IO.Directory]::GetFiles($rootRef4j, '*.tmp')) {
                            $tn = [IO.Path]::GetFileName($tf)
                            if ($tn -match '^\.(account|campus|man)-[0-9a-f]+\.tmp$') {
                                try {
                                    $bytes = [IO.File]::ReadAllBytes($tf)
                                    if ($bytes.Length -gt 0) { $captured4j[$tf] = $bytes }
                                } catch { }
                            }
                        }
                    }
                } catch { }
            }.GetNewClosure()
            $bp4j = @(Set-PSBreakpoint -Variable 'tmpPath', 'temporary' -Mode Read -Action $observe4j)
            try {
                $null = Install-CampusAutoLogin -SourceRoot (Join-Path $miniPkg 'payload') -PackageRoot $miniPkg -RootPath $e4jRealBp.Root `
                    -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' -RegisterTask -StartWithWindows `
                    -RegisterUninstallEntry -CreateDesktopShortcut -CreateStartMenuShortcut -CreateStartMenuUninstallShortcut `
                    -DesktopDirectory $e4jRealBp.Desk -StartMenuDirectory $e4jRealBp.Menu
                $wkMod4j = Import-Module (Join-Path $e4jRealBp.Root 'CampusWorker.psm1') -Force -PassThru
                $null = & (Join-Path $e4jRealBp.Root 'Set-CampusCredential.ps1') -Operation Save -UserName '20265511' -Password $s4iSec -CredentialPath (Join-Path $e4jRealBp.Root 'credential.xml')
                & $wkMod4j { param($sp, $st) Write-WorkerState $sp $st } (Join-Path $e4jRealBp.Root 'worker-state.json') $realWkState4i
            } finally {
                $bp4j | Remove-PSBreakpoint -ErrorAction SilentlyContinue
            }
            foreach ($capPath in $captured4j.Keys) {
                [IO.File]::WriteAllBytes($capPath, $captured4j[$capPath])
            }
            # Also write legacy v1.0.16 4-key heartbeat (without heartbeatIntervalSeconds) + personal .account-0123456789ab.tmp
            [IO.File]::WriteAllText((Join-Path $e4jRealBp.Root 'worker-state.json.heartbeat.json'), '{"schemaVersion":1,"instanceId":"real-4i-worker","pid":1234,"heartbeatUtc":"2026-10-08T09:00:00Z"}', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $e4jRealBp.Root '.account-0123456789ab.tmp'), 'personal account note', [Text.UTF8Encoding]::new($false))
            Assert-Equal '4J-3b PSBreakpoint captured 3 genuine atomic .tmp files (.man, .account, .campus)' 3 $captured4j.Count
            $null = Uninstall-CampusAutoLogin -RootPath $e4jRealBp.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4jRealBp.Desk -StartMenuDirectory $e4jRealBp.Menu -PassThru
            Assert-Equal '4J-3c all genuine PSBreakpoint .tmp & legacy 4-key heartbeat cleaned' $false (
                (@(Get-ChildItem -LiteralPath $e4jRealBp.Root -Filter '*.tmp' -Force | Where-Object { $_.Name -cne '.account-0123456789ab.tmp' }).Count -gt 0) -or
                [IO.File]::Exists((Join-Path $e4jRealBp.Root 'worker-state.json.heartbeat.json'))
            )
            Assert-Equal '4J-3d personal .account-0123456789ab.tmp preserved byte-for-byte' 'personal account note' (
                [IO.File]::ReadAllText((Join-Path $e4jRealBp.Root '.account-0123456789ab.tmp'), [Text.Encoding]::UTF8)
            )

            # =========================================================================
            # Stage 4K: Round 7 Backup-Suffixed / User-Copy Protection, Same-Named
            #           External Negative Controls & Real WebView2 Positive Controls
            # =========================================================================

            # 4K-1: Standalone only-bak & backup/copy variants without browser launch across native/missing/foreign markers
            $e4kBak = New-S4GLabEnv -CaseTag 'k1'
            $mkFixCs4k = Join-Path $s4gBase 'MarkerFixture4K.cs'
            $mkFixExe4k = Join-Path $e4kBak.Root 'bin\MarkerFixture4K.exe'
            $mkFixSrc4k = @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.Serialization;
public static class MarkerFixture4K {
    public static int Main(string[] args) {
        string here = AppDomain.CurrentDomain.BaseDirectory;
        Type t = Assembly.LoadFrom(Path.Combine(here, "CampusPortal.exe")).GetType("AHU.CampusNetwork.CampusPortal", true);
        BindingFlags st = BindingFlags.NonPublic | BindingFlags.Static;
        if (args.Length == 0) {
            string folder = (string)t.GetMethod("ResolveCacheFolder", st).Invoke(null, null);
            Console.WriteLine(folder);
            return 0;
        }
        if (args.Length == 2 && args[0] == "--create-batch") {
            int count = Int32.Parse(args[1]);
            for (int i = 0; i < count; i++) {
                Console.WriteLine((string)t.GetMethod("ResolveCacheFolder", st).Invoke(null, null));
            }
            return 0;
        }
        string root = Directory.GetParent(here.TrimEnd('\\')).FullName;
        BindingFlags inst = BindingFlags.NonPublic | BindingFlags.Instance;
        if (args.Length >= 2 && args[0] == "--release-batch") {
            for (int i = 1; i < args.Length; i++) {
                string target = Path.Combine(Path.Combine(root, "cache"), args[i]);
                object obj = FormatterServices.GetUninitializedObject(t);
                GC.SuppressFinalize(obj);
                t.GetField("folder", inst).SetValue(obj, target);
                t.GetMethod("ReleaseProfile", inst).Invoke(obj, null);
            }
            Console.WriteLine("release");
            return 0;
        }
        string singleTarget = Path.Combine(Path.Combine(root, "cache"), args[0]);
        object singleObj = FormatterServices.GetUninitializedObject(t);
        GC.SuppressFinalize(singleObj);
        t.GetField("folder", inst).SetValue(singleObj, singleTarget);
        t.GetMethod("ReleaseProfile", inst).Invoke(singleObj, null);
        Console.WriteLine("release");
        return 0;
    }
}
'@
            [IO.File]::WriteAllText($mkFixCs4k, $mkFixSrc4k, [Text.UTF8Encoding]::new($false))
            & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /out:$mkFixExe4k $mkFixCs4k | Out-Null

            $standaloneBakCases4k = @(
                @{ Rel = 'EBWebView\Local State.bak';               Body = '{"userNote":1}' },
                @{ Rel = 'EBWebView\Local State.old';               Body = '{"userOld":2}' },
                @{ Rel = 'EBWebView\Local State - Copy';            Body = '{"userCopy":3}' },
                @{ Rel = 'EBWebView\LOG.old';                       Body = 'external log backup' },
                @{ Rel = 'EBWebView\Default\Preferences.bak';       Body = '{"prefBak":4}' },
                @{ Rel = 'EBWebView\Default\Secure Preferences.bak';Body = '{"secPrefBak":6}' },
                @{ Rel = 'EBWebView\Default\Bookmarks.bak';         Body = '{"bmBak":5}' },
                @{ Rel = 'EBWebView\Default\Network\Cookies.bak';   Body = 'cookies-backup' }
            )
            $batchFolders4k1 = @(& $mkFixExe4k '--create-batch' '48' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
            $bfIdx4k1 = 0
            $exitLeaves4k1 = @()
            $tracked4k1 = @()
            foreach ($ph4k in @('exit', 'uninstall')) {
                foreach ($mkKind in @('native', 'missing', 'foreign')) {
                    foreach ($sbc in $standaloneBakCases4k) {
                        $sf = $batchFolders4k1[$bfIdx4k1]
                        $bfIdx4k1++
                        $mkP = Join-Path $sf '.campus-webview2-session.json'
                        if ($mkKind -eq 'missing') { [IO.File]::Delete($mkP) }
                        if ($mkKind -eq 'foreign') { [IO.File]::WriteAllText($mkP, '{"appId":"ExternalReader","hostExe":"ExternalReader.exe","ownerPid":88}', [Text.UTF8Encoding]::new($false)) }
                        $fp = Join-Path $sf $sbc.Rel
                        New-Item -ItemType Directory -Path (Split-Path -Parent $fp) -Force | Out-Null
                        [IO.File]::WriteAllText($fp, $sbc.Body, [Text.UTF8Encoding]::new($false))
                        $tracked4k1 += [pscustomobject]@{
                            Phase = $ph4k; Kind = $mkKind; Rel = $sbc.Rel; Path = $fp
                            Hash = (Get-FileHash -LiteralPath $fp -Algorithm SHA256).Hash
                        }
                        if ($ph4k -eq 'exit') {
                            $exitLeaves4k1 += ([IO.Path]::GetFileName($sf))
                        }
                    }
                }
            }
            $null = & $mkFixExe4k (@('--release-batch') + $exitLeaves4k1)
            Remove-Item -LiteralPath $mkFixExe4k -Force
            $null = Uninstall-CampusAutoLogin -RootPath $e4kBak.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4kBak.Desk -StartMenuDirectory $e4kBak.Menu -PassThru
            $all4k1Kept = $true
            foreach ($tr in $tracked4k1) {
                if ((-not [IO.File]::Exists($tr.Path)) -or ((Get-FileHash -LiteralPath $tr.Path -Algorithm SHA256).Hash -cne $tr.Hash)) {
                    $all4k1Kept = $false
                }
            }
            Assert-Equal '4K-1 all 48 standalone backup/copy files (incl only Local State.bak) kept across exit & uninstall' $true $all4k1Kept

            # 4K-2: Same-named external files negative control (unmarked/foreign w-*, non-w-* cache dir, user subdirs, wrong-case, non-magic binary)
            $e4kSame = New-S4GLabEnv -CaseTag 'k2'
            $mkFixExe4k2 = Join-Path $e4kSame.Root 'bin\MarkerFixture4K.exe'
            & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /out:$mkFixExe4k2 $mkFixCs4k | Out-Null
            $sameNamedSet = [ordered]@{
                'LOCK'                                      = 'ext-lock-note'
                'EBWebView\Local State'                     = '{"externalAppState":true}'
                'EBWebView\CrashpadMetrics-active.pma'      = 'external-metrics-note'
                'EBWebView\Default\Preferences'             = '{"externalPrefs":true}'
                'EBWebView\Default\README'                  = 'external readme'
                'EBWebView\Default\Network\Cookies'         = 'external cookies'
            }
            $tracked4k2 = @()
            foreach ($phSame in @('exit', 'uninstall')) {
                foreach ($mKind2 in @('missing', 'foreign')) {
                    $sf2 = (& $mkFixExe4k2 | Select-Object -Last 1).Trim()
                    $mkP2 = Join-Path $sf2 '.campus-webview2-session.json'
                    if ($mKind2 -eq 'missing') { [IO.File]::Delete($mkP2) }
                    if ($mKind2 -eq 'foreign') { [IO.File]::WriteAllText($mkP2, '{"appId":"OtherHost","hostExe":"OtherHost.exe","ownerPid":99}', [Text.UTF8Encoding]::new($false)) }
                    foreach ($snk in $sameNamedSet.Keys) {
                        $fp2 = Join-Path $sf2 $snk
                        New-Item -ItemType Directory -Path (Split-Path -Parent $fp2) -Force | Out-Null
                        [IO.File]::WriteAllText($fp2, $sameNamedSet[$snk], [Text.UTF8Encoding]::new($false))
                        $tracked4k2 += [pscustomobject]@{ Path = $fp2; Hash = (Get-FileHash -LiteralPath $fp2 -Algorithm SHA256).Hash }
                    }
                    if ($phSame -eq 'exit') { $null = & $mkFixExe4k2 ([IO.Path]::GetFileName($sf2)) }
                }
                # Native session with same-named external files inside user subdirs, wrong casing, or non-magic binary format
                $sfNat = (& $mkFixExe4k2 | Select-Object -Last 1).Trim()
                $natExternalSame = [ordered]@{
                    'EBWebView\Project\Local State'                                              = '{"projectState":1}'
                    'EBWebView\Default\UserBackup\Preferences'                                   = '{"userSubPref":1}'
                    'EBWebView\Default\Tools\README'                                             = 'tool readme'
                    'EBWebView\local state'                                                      = '{"lowercaseUserFile":1}'
                    'EBWebView\Default\preferences'                                              = '{"lowercasePref":1}'
                    'EBWebView\Default\Network\cookies'                                          = 'lowercase cookies'
                    'EBWebView\Crashpad\reports\99999999-8888-4777-8666-555555555555.dmp'        = 'not a minidump'
                    'EBWebView\BrowserMetrics\BrowserMetrics-AABBCCDD-1234.pma'                  = 'not a chromium pma'
                }
                foreach ($nek in $natExternalSame.Keys) {
                    $fpN = Join-Path $sfNat $nek
                    New-Item -ItemType Directory -Path (Split-Path -Parent $fpN) -Force | Out-Null
                    [IO.File]::WriteAllText($fpN, $natExternalSame[$nek], [Text.UTF8Encoding]::new($false))
                    $tracked4k2 += [pscustomobject]@{ Path = $fpN; Hash = (Get-FileHash -LiteralPath $fpN -Algorithm SHA256).Hash }
                }
                if ($phSame -eq 'exit') { $null = & $mkFixExe4k2 ([IO.Path]::GetFileName($sfNat)) }
            }
            # Also non-w-* directory under cache\ holding exact same-named files
            $nonSessionDir = Join-Path $e4kSame.Root 'cache\external-webview'
            foreach ($snk in $sameNamedSet.Keys) {
                $fpNs = Join-Path $nonSessionDir $snk
                New-Item -ItemType Directory -Path (Split-Path -Parent $fpNs) -Force | Out-Null
                [IO.File]::WriteAllText($fpNs, $sameNamedSet[$snk], [Text.UTF8Encoding]::new($false))
                $tracked4k2 += [pscustomobject]@{ Path = $fpNs; Hash = (Get-FileHash -LiteralPath $fpNs -Algorithm SHA256).Hash }
            }
            Remove-Item -LiteralPath $mkFixExe4k2 -Force
            $null = Uninstall-CampusAutoLogin -RootPath $e4kSame.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                -RegisterTask -DesktopDirectory $e4kSame.Desk -StartMenuDirectory $e4kSame.Menu -PassThru
            $all4k2Kept = $true
            foreach ($tr2 in $tracked4k2) {
                if ((-not [IO.File]::Exists($tr2.Path)) -or ((Get-FileHash -LiteralPath $tr2.Path -Algorithm SHA256).Hash -cne $tr2.Hash)) {
                    $all4k2Kept = $false
                }
            }
            Assert-Equal '4K-2 all 46 same-named external files preserved byte-for-byte across exit & uninstall' $true $all4k2Kept

            # 4K-3: Real WebView2 browser-generated positive control + mixed external .bak/copy preservation
            $e4kReal = New-S4GLabEnv -CaseTag 'k3'
            $portalExe4k = Join-Path $e4kReal.Root 'bin\CampusPortal.exe'
            $stPsi4k = [Diagnostics.ProcessStartInfo]::new($portalExe4k, '-SelfTest')
            $stPsi4k.WorkingDirectory = (Join-Path $e4kReal.Root 'bin')
            $stPsi4k.UseShellExecute = $false; $stPsi4k.CreateNoWindow = $true
            $stPsi4k.RedirectStandardOutput = $true; $stPsi4k.RedirectStandardError = $true
            $stProc4k = [Diagnostics.Process]::Start($stPsi4k)
            $stOut4k = $stProc4k.StandardOutput.ReadToEnd()
            $null = $stProc4k.WaitForExit(45000)
            $stLines4k = @($stOut4k.Trim() -split "\r?\n")
            if ($stLines4k -contains 'PortalUnavailable') {
                Assert-Equal '4K-3a WebView2 runtime unavailable fallback clear' $true ($stLines4k.Count -eq 1)
            } else {
                Assert-Equal '4K-3a real CampusPortal.exe -SelfTest succeeded and cleaned cache root' $true (
                    ($stProc4k.ExitCode -eq 0) -and ($stLines4k -contains 'Accepted') -and
                    (-not [IO.Directory]::Exists((Join-Path $e4kReal.Root 'cache')))
                )

                $wvSeedCs4k = Join-Path $s4gBase 'RealWv2Seeder4K.cs'
                $wvSeedExe4k = Join-Path $e4kReal.Root 'bin\RealWv2Seeder4K.exe'
                $wvSeedSrc4k = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.Serialization;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;

public sealed class RealWv2Seeder4K : Form {
    readonly string targetFolder;
    CoreWebView2Environment env;
    CoreWebView2Controller ctl;
    Process browserProc;

    RealWv2Seeder4K(string folder) {
        targetFolder = folder;
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.None;
        Opacity = 0;
        Width = 360;
        Height = 260;
        Shown += OnShown;
    }
    protected override bool ShowWithoutActivation { get { return true; } }

    async void OnShown(object sender, EventArgs e) {
        try {
            var opt = new CoreWebView2EnvironmentOptions("--no-proxy-server --disable-background-networking --disable-sync");
            env = await CoreWebView2Environment.CreateAsync(null, targetFolder, opt);
            var copt = env.CreateCoreWebView2ControllerOptions();
            copt.IsInPrivateModeEnabled = true;
            ctl = await env.CreateCoreWebView2ControllerAsync(Handle, copt);
            var web = ctl.CoreWebView2;
            browserProc = Process.GetProcessById((int)web.BrowserProcessId);
            web.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
            web.WebResourceRequested += (s, a) => {
                byte[] body = Encoding.UTF8.GetBytes("<html><body><script>localStorage.setItem('ahu','1');</script>ok</body></html>");
                a.Response = env.CreateWebResourceResponse(new MemoryStream(body), 200, "OK", "Content-Type: text/html\r\nSet-Cookie: s=1\r\nCache-Control: max-age=60");
            };
            var tcs = new TaskCompletionSource<bool>();
            web.NavigationCompleted += (s, a) => tcs.TrySetResult(true);
            web.Navigate("http://172.16.253.3/");
            await Task.WhenAny(tcs.Task, Task.Delay(8000));
            await Task.Delay(300);
            ctl.Close();
            if (browserProc != null) {
                try { browserProc.WaitForExit(8000); } catch { }
                browserProc.Dispose();
            }
        } finally {
            Close();
        }
    }

    static void WaitHandlesReleased(string dir) {
        for (int attempt = 0; attempt < 40; attempt++) {
            bool busy = false;
            if (Directory.Exists(dir)) {
                foreach (string f in Directory.GetFiles(dir, "*", SearchOption.AllDirectories)) {
                    try {
                        using (File.Open(f, FileMode.Open, FileAccess.Read, FileShare.None)) { }
                    } catch (IOException) {
                        busy = true;
                        break;
                    } catch { }
                }
            }
            if (!busy) return;
            Thread.Sleep(150);
        }
    }

    [STAThread]
    public static int Main(string[] args) {
        string here = AppDomain.CurrentDomain.BaseDirectory;
        Type t = Assembly.LoadFrom(Path.Combine(here, "CampusPortal.exe")).GetType("AHU.CampusNetwork.CampusPortal", true);
        BindingFlags st = BindingFlags.NonPublic | BindingFlags.Static;
        if (args.Length == 1 && args[0] == "seed") {
            string arch = !Environment.Is64BitProcess ? "x86" :
                Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") == "ARM64" ? "arm64" : "x64";
            CoreWebView2Environment.SetLoaderDllFolderPath(Path.Combine(here, arch));
            string folder = (string)t.GetMethod("ResolveCacheFolder", st).Invoke(null, null);
            using (var f = new RealWv2Seeder4K(folder)) {
                Application.Run(f);
            }
            WaitHandlesReleased(folder);
            Console.WriteLine(folder);
            return 0;
        }
        if (args.Length == 2 && args[0] == "release") {
            string root = Directory.GetParent(here.TrimEnd('\\')).FullName;
            string target = Path.Combine(Path.Combine(root, "cache"), args[1]);
            BindingFlags inst = BindingFlags.NonPublic | BindingFlags.Instance;
            object obj = FormatterServices.GetUninitializedObject(t);
            GC.SuppressFinalize(obj);
            t.GetField("folder", inst).SetValue(obj, target);
            t.GetMethod("ReleaseProfile", inst).Invoke(obj, null);
            Console.WriteLine("released");
            return 0;
        }
        return 2;
    }
}
'@
                [IO.File]::WriteAllText($wvSeedCs4k, $wvSeedSrc4k, [Text.UTF8Encoding]::new($false))
                $wvCoreDll4k = Join-Path $e4kReal.Root 'bin\Microsoft.Web.WebView2.Core.dll'
                & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe "/out:$wvSeedExe4k" "/r:$wvCoreDll4k" /r:System.Windows.Forms.dll /r:System.Drawing.dll $wvSeedCs4k | Out-Null

                $realProfiles4k = @{}
                $realExtKeep4k = [ordered]@{
                    'EBWebView\Local State.bak'            = '{"userLocalStateBak":1}'
                    'EBWebView\Local State - Copy'         = '{"userLocalStateCopy":1}'
                    'EBWebView\LOG.old'                    = 'user-log-old'
                    'EBWebView\Default\Preferences.bak'    = '{"userPreferencesBak":1}'
                    'EBWebView\Default\Bookmarks.bak'      = '{"userBookmarksBak":1}'
                    'EBWebView\Project\Local State'        = '{"userProjectLocalState":1}'
                }
                $realExtHashes4k = @{}
                foreach ($rSlot in @('exit-clean', 'exit-mixed', 'uninstall-clean', 'uninstall-mixed')) {
                    $rPf = (& $wvSeedExe4k 'seed' | Select-Object -Last 1).Trim()
                    $realProfiles4k[$rSlot] = $rPf
                    $realCountBefore = @(Get-ChildItem -LiteralPath (Join-Path $rPf 'EBWebView') -Recurse -File -Force).Count
                    Assert-Equal ("4K-3b real WebView2 generated >25 browser files & Local State [$rSlot]") $true (
                        ($realCountBefore -gt 25) -and [IO.File]::Exists((Join-Path $rPf 'EBWebView\Local State'))
                    )
                    if ($rSlot.EndsWith('mixed')) {
                        foreach ($rek in $realExtKeep4k.Keys) {
                            $efp = Join-Path $rPf $rek
                            New-Item -ItemType Directory -Path (Split-Path -Parent $efp) -Force | Out-Null
                            [IO.File]::WriteAllText($efp, $realExtKeep4k[$rek], [Text.UTF8Encoding]::new($false))
                            $realExtHashes4k["$rSlot|$rek"] = (Get-FileHash -LiteralPath $efp -Algorithm SHA256).Hash
                        }
                    }
                }
                $null = & $wvSeedExe4k 'release' ([IO.Path]::GetFileName($realProfiles4k['exit-clean']))
                $null = & $wvSeedExe4k 'release' ([IO.Path]::GetFileName($realProfiles4k['exit-mixed']))
                Remove-Item -LiteralPath $wvSeedExe4k -Force

                $res4kReal = Uninstall-CampusAutoLogin -RootPath $e4kReal.Root -Complete -TaskName 'AHUCampusHelper' -RunValueName 'AHUCampusHelperTray' `
                    -RegisterTask -DesktopDirectory $e4kReal.Desk -StartMenuDirectory $e4kReal.Menu -PassThru
                Assert-Equal '4K-3c real WebView2 exit-clean & uninstall-clean profiles completely removed' $false (
                    [IO.Directory]::Exists($realProfiles4k['exit-clean']) -or [IO.Directory]::Exists($realProfiles4k['uninstall-clean'])
                )
                foreach ($mSlot4k in @('exit-mixed', 'uninstall-mixed')) {
                    $mPf4k = $realProfiles4k[$mSlot4k]
                    $remFiles4k = @(Get-ChildItem -LiteralPath $mPf4k -Recurse -File -Force)
                    Assert-Equal ("4K-3d real WebView2 mixed profile purged all real browser files leaving only 6 external files [$mSlot4k]") 6 $remFiles4k.Count
                    $extIntact4k = $true
                    foreach ($rek in $realExtKeep4k.Keys) {
                        $efp = Join-Path $mPf4k $rek
                        if ((-not [IO.File]::Exists($efp)) -or ((Get-FileHash -LiteralPath $efp -Algorithm SHA256).Hash -cne $realExtHashes4k["$mSlot4k|$rek"])) {
                            $extIntact4k = $false
                        }
                    }
                    Assert-Equal ("4K-3e real WebView2 mixed profile preserved all 6 external .bak/copy/same-named files byte-for-byte [$mSlot4k]") $true $extIntact4k
                }
            }

            $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s3MockDir
        } finally {
            foreach ($lp in $longProcCleanupList) {
                try { if ($null -ne $lp -and -not $lp.HasExited) { $lp.Kill() } } catch { }
            }
            foreach ($jp in $juncCleanupList) {
                try { if ([IO.Directory]::Exists($jp)) { & cmd.exe /c ('rmdir "' + $jp + '"') | Out-Null } } catch { }
            }
            try {
                Get-ChildItem -LiteralPath $lenLab -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object {
                    ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
                } | ForEach-Object { & cmd.exe /c ('rmdir "' + $_.FullName + '"') | Out-Null }
            } catch { }
            Remove-Item -LiteralPath $lenLab -Recurse -Force -ErrorAction SilentlyContinue
        }
    } finally {
        $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $prevMockEnv
        $env:LOCALAPPDATA = $prevLadEnv
        $env:CAMPUS_INSTALL_MOCK_FAULT_STAGE = $null
        Reset-CampusInstallTestHooks
    }

    # Verify CampusInstall Test-CampusConfigContentOwned accepts checkIntervalSeconds 15..3600 and rejects 14/3601
    $cfgBoundsDir = Join-Path $testRoot 'cfg-bounds'
    New-Item -ItemType Directory -Path $cfgBoundsDir -Force | Out-Null
    $cfgBoundsFile = Join-Path $cfgBoundsDir 'config.json'
    foreach ($validSec in @(15, 600, 3600)) {
        [IO.File]::WriteAllText($cfgBoundsFile, ('{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","checkIntervalSeconds":' + $validSec + '}}'), [Text.UTF8Encoding]::new($false))
        Assert-Equal ('CampusInstall config validation accepts checkIntervalSeconds ' + $validSec) $true (Test-CampusConfigContentOwned -FilePath $cfgBoundsFile)
    }
    foreach ($invalidSec in @(14, 3601)) {
        [IO.File]::WriteAllText($cfgBoundsFile, ('{"schemaVersion":1,"worker":{"enabled":true,"intervalPreset":"custom","checkIntervalSeconds":' + $invalidSec + '}}'), [Text.UTF8Encoding]::new($false))
        Assert-Equal ('CampusInstall config validation rejects checkIntervalSeconds ' + $invalidSec) $false (Test-CampusConfigContentOwned -FilePath $cfgBoundsFile)
    }
    [IO.File]::WriteAllText($cfgBoundsFile, '{"schemaVersion":1,"worker":{"enabled":true,"wiredBroadbandCheckSeconds":601}}', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'CampusInstall config validation still rejects wiredBroadbandCheckSeconds 601' $false (Test-CampusConfigContentOwned -FilePath $cfgBoundsFile)

    # Verify CampusInstall tightened v1.0.18 ownership & zero-misdeletion rules for checkForUpdates and release-check.json
    foreach ($uFlag in @('true', 'false')) {
        [IO.File]::WriteAllText($cfgBoundsFile, ('{"schemaVersion":1,"worker":{"enabled":true},"app":{"checkForUpdates":' + $uFlag + '}}'), [Text.UTF8Encoding]::new($false))
        Assert-Equal ('CampusInstall config validation accepts checkForUpdates=' + $uFlag) $true (Test-CampusConfigContentOwned -FilePath $cfgBoundsFile)
    }
    [IO.File]::WriteAllText($cfgBoundsFile, '{"schemaVersion":1,"worker":{"enabled":true},"app":{"checkForUpdates":"true"}}', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'CampusInstall config validation rejects non-bool checkForUpdates' $false (Test-CampusConfigContentOwned -FilePath $cfgBoundsFile)
    Assert-Equal 'release-check.json is in allowed managed files' $true (@(Get-CampusAllowedManagedRelativeFiles) -contains 'release-check.json')
    Assert-Equal 'release-check.json is excluded from upgrade backups' $false (@(& (Get-Module CampusInstall) { Get-CampusBackupEligibleRelativeFiles }) -contains 'release-check.json')

    $relOwnDir = Join-Path $testRoot 'rel-cache-own'
    New-Item -ItemType Directory -Path $relOwnDir -Force | Out-Null
    $relOwnFile = Join-Path $relOwnDir 'release-check.json'
    [IO.File]::WriteAllText($relOwnFile, '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":639000000000000000,"LastFailure":0,"Notified":"1.0.19","Skipped":null}', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'release-check.json valid schema owned' $true (Test-CampusManagedRelativeFileOwned -NormalizedRoot $relOwnDir -RelativePath 'release-check.json')
    [IO.File]::WriteAllText($relOwnFile, '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":123,"extra":"user"}', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'release-check.json extra property rejected' $false (Test-CampusManagedRelativeFileOwned -NormalizedRoot $relOwnDir -RelativePath 'release-check.json')
    [IO.File]::WriteAllText($relOwnFile, '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":123,"Notified":"bad-ver"}', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'release-check.json invalid version rejected' $false (Test-CampusManagedRelativeFileOwned -NormalizedRoot $relOwnDir -RelativePath 'release-check.json')
    [IO.File]::WriteAllText($relOwnFile, '{"personal":true}', [Text.UTF8Encoding]::new($false))
    Assert-Equal 'release-check.json personal file rejected' $false (Test-CampusManagedRelativeFileOwned -NormalizedRoot $relOwnDir -RelativePath 'release-check.json')

    # Verify uninstall removes owned release-check.json and orphaned .campus-*.tmp cache while preserving unowned personal release-check.json
    $relUninstOwned = Join-Path $testRoot 'rel-uninst-owned'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $relUninstOwned
    $relOwnedCache = Join-Path $relUninstOwned 'release-check.json'
    $relOwnedTmp = Join-Path $relUninstOwned '.campus-0123456789abcdef0123456789abcdef.tmp'
    [IO.File]::WriteAllText($relOwnedCache, '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":639000000000000000,"LastFailure":0,"Notified":"1.0.19","Skipped":"1.0.18"}', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($relOwnedTmp, '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":100,"LastFailure":0,"Notified":null,"Skipped":null}', [Text.UTF8Encoding]::new($false))
    $relUninstRes1 = Uninstall-CampusAutoLogin -RootPath $relUninstOwned -Complete -NoShortcuts -NoUninstallEntry -PassThru
    Assert-Equal 'uninstall removes owned release-check.json and temp cache cleanly' $false ([IO.Directory]::Exists($relUninstOwned))
    Assert-Equal 'uninstall empty root removed when only owned release-check existed' $true $relUninstRes1.RemovedEmptyRootDirectory

    $relUninstPersonal = Join-Path $testRoot 'rel-uninst-personal'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $relUninstPersonal
    $relPersonalCache = Join-Path $relUninstPersonal 'release-check.json'
    [IO.File]::WriteAllText($relPersonalCache, '{"personal":"keep-my-notes"}', [Text.UTF8Encoding]::new($false))
    $relUninstRes2 = Uninstall-CampusAutoLogin -RootPath $relUninstPersonal -Complete -NoShortcuts -NoUninstallEntry -PassThru
    Assert-Equal 'uninstall preserves unowned personal release-check.json' '{"personal":"keep-my-notes"}' ([IO.File]::ReadAllText($relPersonalCache))
    Assert-Equal 'uninstall retains root when personal release-check.json exists' $false $relUninstRes2.RemovedEmptyRootDirectory

    # Verify dot1x-credential.xml ownership, backup/migration, retain-uninstall & complete-uninstall,
    # and worker-state.json accessMedium/campusWifiKind enum validation
    $d1xLab = Join-Path $testRoot 'dot1x-lifecycle'
    $d1xRootA = Join-Path $d1xLab 'instA\AHU-Campus-Helper-Windows'
    $d1xRootB = Join-Path $d1xLab 'instB\AHU-Campus-Helper-Windows'
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $d1xRootA
    $d1xPass = ConvertTo-SecureString 'Dot1xSecret#99' -AsPlainText -Force
    $pPass = ConvertTo-SecureString 'PortalSecret#11' -AsPlainText -Force
    $null = & (Join-Path $d1xRootA 'Set-CampusCredential.ps1') -Operation Save -UserName 'portalUser' -Password $pPass -CredentialPath (Join-Path $d1xRootA 'credential.xml')
    $null = & (Join-Path $d1xRootA 'Set-CampusCredential.ps1') -Operation Save -UserName 'dot1xUser' -Password $d1xPass -CredentialPath (Join-Path $d1xRootA 'dot1x-credential.xml')
    Assert-Equal 'dot1x-credential.xml owned by CampusInstall' $true (Test-CampusManagedRelativeFileOwned -NormalizedRoot $d1xRootA -RelativePath 'dot1x-credential.xml')

    $nowD1xIso = [DateTime]::UtcNow.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    $wsValid = [ordered]@{
        schemaVersion = 1; instanceId = 'd1x-state-01'; pid = 1234; startedUtc = $nowD1xIso; heartbeatUtc = $nowD1xIso
        heartbeatIntervalSeconds = 15; running = $true; paused = $false; automaticPaused = $false; networkStage = 'ExternalAvailable'
        accessMedium = 'Wifi'; campusWifiKind = 'AhuDot1x'
    } | ConvertTo-Json -Depth 4 -Compress
    [IO.File]::WriteAllText((Join-Path $d1xRootA 'worker-state.json'), $wsValid, [Text.UTF8Encoding]::new($false))
    Assert-Equal 'worker-state.json with valid accessMedium/campusWifiKind owned' $true (Test-CampusManagedRelativeFileOwned -NormalizedRoot $d1xRootA -RelativePath 'worker-state.json')
    $wsInvalid = $wsValid.Replace('"AhuDot1x"', '"MyPrivateHomeWifi"')
    [IO.File]::WriteAllText((Join-Path $d1xRootA 'worker-state.json'), $wsInvalid, [Text.UTF8Encoding]::new($false))
    Assert-Equal 'worker-state.json with arbitrary private SSID rejected' $false (Test-CampusManagedRelativeFileOwned -NormalizedRoot $d1xRootA -RelativePath 'worker-state.json')
    [IO.File]::WriteAllText((Join-Path $d1xRootA 'worker-state.json'), $wsValid, [Text.UTF8Encoding]::new($false))

    # Migrate from instA -> instB: both credential.xml and dot1x-credential.xml migrate intact and decrypt independently
    $null = Install-CampusAutoLogin -SourceRoot (Join-Path $repoRoot 'src') -RootPath $d1xRootB -MigrateFrom $d1xRootA
    $migPortalCred = & (Join-Path $d1xRootB 'Set-CampusCredential.ps1') -Operation Read -SelectedUser 'portalUser' -CredentialPath (Join-Path $d1xRootB 'credential.xml')
    $migDot1xCred = & (Join-Path $d1xRootB 'Set-CampusCredential.ps1') -Operation Read -SelectedUser 'dot1xUser' -CredentialPath (Join-Path $d1xRootB 'dot1x-credential.xml')
    Assert-Equal 'migrated portal credential independent' 'PortalSecret#11' $migPortalCred.GetNetworkCredential().Password
    Assert-Equal 'migrated dot1x credential independent' 'Dot1xSecret#99' $migDot1xCred.GetNetworkCredential().Password

    # Retain uninstall keeps both credential.xml and dot1x-credential.xml; Complete uninstall removes both and empty root
    $null = Uninstall-CampusAutoLogin -RootPath $d1xRootB -KeepAccountAndSettings -NoShortcuts -NoUninstallEntry -PassThru
    Assert-Equal 'retain uninstall keeps dot1x-credential.xml' $true ([IO.File]::Exists((Join-Path $d1xRootB 'dot1x-credential.xml')))
    Assert-Equal 'retain uninstall keeps credential.xml' $true ([IO.File]::Exists((Join-Path $d1xRootB 'credential.xml')))
    $d1xComplete = Uninstall-CampusAutoLogin -RootPath $d1xRootB -Complete -NoShortcuts -NoUninstallEntry -PassThru
    Assert-Equal 'complete uninstall removes dot1x-credential.xml and empty root' $true ($d1xComplete.RemovedEmptyRootDirectory -and -not [IO.Directory]::Exists($d1xRootB))

    # =========================================================================
    # Stage 5: Single-File Setup.exe Installer, asInvoker Manifest, Legacy Upgrade & Integrated Uninstall
    # =========================================================================
    $s5Lab = Join-Path $testRoot 'stage5-single-exe'
    $s5OutDir = Join-Path $s5Lab 'dist'
    $s5Mock = Join-Path $s5Lab 'mock'
    $s5Lad = Join-Path $s5Lab 'lad'
    $s5Desk = Join-Path $s5Lab 'desk'
    $s5Start = Join-Path $s5Lab 'start'
    $s5InstallParent = Join-Path $s5Lab 'Custom 中文 Apps'
    New-Item -ItemType Directory -Path $s5OutDir, $s5Mock, $s5Lad, $s5Desk, $s5Start, $s5InstallParent -Force | Out-Null

    $prevS5Mock = $env:CAMPUS_INSTALL_MOCK_STATE_DIR
    $prevS5Lad = $env:LOCALAPPDATA
    try {
        $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $s5Mock
        $env:LOCALAPPDATA = $s5Lad

        # 5A: Package-Release.ps1 (in isolated repo copy so locked DLLs in live test process never block compilation) outputs BOTH ZIP (in-app upgrade compat) AND standalone single-file Setup.exe with asInvoker manifest
        $s5RepoCopy = Join-Path $s5Lab 'repo-copy'
        New-Item -ItemType Directory -Path $s5RepoCopy -Force | Out-Null
        $s5CopyFiles = @('Build-All.ps1', 'Package-Release.ps1', 'dist\wv-build\wv.nupkg')
        foreach ($s5Sub in 'src', 'release') {
            $s5CopyFiles += @(Get-ChildItem -LiteralPath (Join-Path $repoRoot $s5Sub) -Recurse -File |
                Where-Object { $_.Extension -in '.cs', '.ps1', '.psm1', '.cmd', '.ico', '.txt', '.manifest' -and $_.FullName -notlike '*\src\bin\*' } |
                ForEach-Object { $_.FullName.Substring($repoRoot.Length + 1) })
        }
        foreach ($s5Rel in $s5CopyFiles) {
            $s5Dst = Join-Path $s5RepoCopy $s5Rel
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($s5Dst))
            Copy-Item -LiteralPath (Join-Path $repoRoot $s5Rel) -Destination $s5Dst -Force
        }
        $pkgOut5 = & (Join-Path $s5RepoCopy 'Package-Release.ps1') -Version '1.0.23' -OutputDirectory $s5OutDir | Select-Object -Last 1
        Assert-Equal 'S5A ZIP asset exists' $true ([IO.File]::Exists($pkgOut5.ZipPath))
        Assert-Equal 'S5A ZIP sha256 file exists' $true ([IO.File]::Exists($pkgOut5.Sha256Path))
        Assert-Equal 'S5A single-file Setup.exe exists' $true ([IO.File]::Exists($pkgOut5.SetupExePath))
        Assert-Equal 'S5A single-file Setup.exe filename matches convention' 'AHU-Campus-Helper-Windows-v1.0.23-Setup.exe' ([string]$pkgOut5.SetupExeFileName)
        Assert-Equal 'S5A single-file Setup.exe sha256 file exists' $true ([IO.File]::Exists($pkgOut5.SetupExeSha256Path))
        $setupShaExpected = (Get-FileHash -LiteralPath $pkgOut5.SetupExePath -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $pkgOut5.SetupExeFileName
        Assert-Equal 'S5A single-file Setup.exe sha256 file matches actual hash' $setupShaExpected ([IO.File]::ReadAllText($pkgOut5.SetupExeSha256Path).Trim())

        # Verify embedded Win32 asInvoker manifest prevents UAC elevation heuristic on Setup.exe & CampusSetup.exe
        $setupExeAscii = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($pkgOut5.SetupExePath))
        Assert-Equal 'S5A single-file Setup.exe embeds asInvoker manifest' $true ($setupExeAscii.IndexOf('requestedExecutionLevel level="asInvoker"', [StringComparison]::Ordinal) -ge 0)
        $wizExeAscii = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes((Join-Path $repoRoot 'src\bin\CampusSetup.exe')))
        Assert-Equal 'S5A CampusSetup.exe embeds asInvoker manifest' $true ($wizExeAscii.IndexOf('requestedExecutionLevel level="asInvoker"', [StringComparison]::Ordinal) -ge 0)

        # Run single-file Setup.exe -BootstrapSelfTest (verifies embedded ZIP SHA-256, extracts, runs inner WPF SelfTest, cleans temp)
        $s5SelfRep = Join-Path $s5Lab 'bootstrap-selftest.json'
        $s5SelfPsi = [Diagnostics.ProcessStartInfo]::new($pkgOut5.SetupExePath, (
            '-BootstrapSelfTest -ReportPath "' + $s5SelfRep + '" -MockStateDirectory "' + $s5Mock +
            '" -DesktopDirectory "' + $s5Desk + '" -StartMenuDirectory "' + $s5Start + '"'
        ))
        $s5SelfPsi.UseShellExecute = $false
        $s5SelfPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s5Mock
        $s5SelfPsi.EnvironmentVariables['LOCALAPPDATA'] = $s5Lad
        $s5SelfP = [Diagnostics.Process]::Start($s5SelfPsi)
        $null = $s5SelfP.WaitForExit(30000)
        Assert-Equal 'S5A Setup.exe -BootstrapSelfTest exits 0' 0 $s5SelfP.ExitCode
        $s5SelfObj = [IO.File]::ReadAllText($s5SelfRep, [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal 'S5A bootstrap releaseVersion is 1.0.23' '1.0.23' ([string]$s5SelfObj.releaseVersion)
        Assert-Equal 'S5A bootstrap embeddedSha256 matches ZIP hash' ([string]$pkgOut5.Sha256) ([string]$s5SelfObj.embeddedSha256)
        Assert-Equal 'S5A bootstrap inner WPF SelfTest passed' 0 ([int]$s5SelfObj.innerExitCode)
        Assert-Equal 'S5A bootstrap inner WPF has uninstall switch button' $true ([bool]$s5SelfObj.innerReport.hasUninstallSwitchButton)
        Assert-Equal 'S5A bootstrap cleaned up temp stage directory' $false ([IO.Directory]::Exists([string]$s5SelfObj.stageDir))

        # 5B: End-to-end fresh install directly via single-file Setup.exe (no ZIP extraction, no .cmd)
        $s5SpecInst = Join-Path $s5Lab 's5-install-spec.json'
        $s5RepInst = Join-Path $s5Lab 's5-install-rep.json'
        [IO.File]::WriteAllText($s5SpecInst, (@{
            mode = 'Fresh'
            parentPath = $s5InstallParent
            desktopShortcut = $true
            startMenuShortcut = $true
            registerTask = $true
            startWithWindows = $false
            launchAfterFinish = $false
            action = 'Install'
        } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        $s5InstPsi = [Diagnostics.ProcessStartInfo]::new($pkgOut5.SetupExePath, (
            '-DesktopDirectory "' + $s5Desk + '" -StartMenuDirectory "' + $s5Start +
            '" -MockStateDirectory "' + $s5Mock + '" -NoLaunch -AutomateScript "' + $s5SpecInst +
            '" -ReportPath "' + $s5RepInst + '"'
        ))
        $s5InstPsi.UseShellExecute = $false
        $s5InstPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s5Mock
        $s5InstPsi.EnvironmentVariables['LOCALAPPDATA'] = $s5Lad
        $s5InstP = [Diagnostics.Process]::Start($s5InstPsi)
        $null = $s5InstP.WaitForExit(45000)
        Assert-Equal 'S5B single-file Setup.exe fresh install exits 0' 0 $s5InstP.ExitCode
        $s5InstRepObj = [IO.File]::ReadAllText($s5RepInst, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $s5InstalledRoot = [string]$s5InstRepObj.installedRoot
        Assert-Equal 'S5B single-file Setup.exe install succeeded' $true ([bool]$s5InstRepObj.succeeded)
        Assert-Equal 'S5B installed root matches chosen custom folder' (Join-Path $s5InstallParent 'AHU-Campus-Helper-Windows') $s5InstalledRoot
        Assert-Equal 'S5B installed root omits 卸载.cmd' $false ([IO.File]::Exists((Join-Path $s5InstalledRoot ([regex]::Unescape('\u5378\u8f7d.cmd')))))
        Assert-Equal 'S5B installed root includes CampusSetup.exe graphical uninstaller' $true ([IO.File]::Exists((Join-Path $s5InstalledRoot 'CampusSetup.exe')))

        $s5UninstReg = ([IO.File]::ReadAllText((Join-Path $s5Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper
        Assert-Equal 'S5B ARP UninstallString points directly to GUI CampusSetup.exe' ('"' + (Join-Path $s5InstalledRoot 'CampusSetup.exe') + '" -Uninstall -InstallRoot "' + $s5InstalledRoot + '"') ([string]$s5UninstReg.UninstallString)
        $s5SmShell = New-Object -ComObject WScript.Shell
        try {
            $s5SmSc = $s5SmShell.CreateShortcut((Join-Path $s5Start (Get-CampusUninstallShortcutName)))
            Assert-Equal 'S5B StartMenu uninstall lnk targets GUI CampusSetup.exe directly' (Join-Path $s5InstalledRoot 'CampusSetup.exe') ([string]$s5SmSc.TargetPath)
        } finally {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($s5SmShell)
        }

        # Verify legacy v1.0.21 PowerShell UninstallString, StartMenu lnk & owned 卸载.cmd are recognized as owned and retired/upgraded cleanly
        $s5LegacyCmd = Join-Path $s5InstalledRoot ([regex]::Unescape('\u5378\u8f7d.cmd'))
        Copy-Item -LiteralPath (Join-Path $repoRoot 'release\卸载.cmd') -Destination $s5LegacyCmd -Force
        $s5Ps51 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $s5LegacyUninstPs = Join-Path $s5InstalledRoot 'Uninstall-Release.ps1'
        $s5LegacyRegObj = [ordered]@{
            AHUCampusHelper = [ordered]@{
                DisplayName = 'AHU 校园网助手'
                DisplayVersion = '1.0.21'
                DisplayIcon = ((Join-Path $s5InstalledRoot 'Tray\CampusTray.exe') + ',0')
                InstallLocation = $s5InstalledRoot
                UninstallString = ('"' + $s5Ps51 + '" -NoProfile -ExecutionPolicy Bypass -File "' + $s5LegacyUninstPs + '" -InstallRoot "' + $s5InstalledRoot + '"')
                QuietUninstallString = [string]$s5UninstReg.QuietUninstallString
            }
        }
        [IO.File]::WriteAllText((Join-Path $s5Mock 'uninstall-registry.json'), ($s5LegacyRegObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        Assert-Equal 'S5B legacy v1.0.21 PowerShell UninstallString still recognized as owned' $true (Test-CampusUninstallRegistryOwned -Entry $s5LegacyRegObj.AHUCampusHelper -RootPath $s5InstalledRoot)

        # In-place upgrade via single-file Setup.exe upgrades ARP to GUI CampusSetup.exe and retires owned legacy 卸载.cmd
        $s5SpecUpg = Join-Path $s5Lab 's5-upgrade-spec.json'
        $s5RepUpg = Join-Path $s5Lab 's5-upgrade-rep.json'
        [IO.File]::WriteAllText($s5SpecUpg, (@{
            mode = 'InPlace'
            launchAfterFinish = $false
            action = 'Install'
        } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        $s5UpgPsi = [Diagnostics.ProcessStartInfo]::new($pkgOut5.SetupExePath, (
            '-DesktopDirectory "' + $s5Desk + '" -StartMenuDirectory "' + $s5Start +
            '" -MockStateDirectory "' + $s5Mock + '" -NoLaunch -AutomateScript "' + $s5SpecUpg +
            '" -ReportPath "' + $s5RepUpg + '"'
        ))
        $s5UpgPsi.UseShellExecute = $false
        $s5UpgPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s5Mock
        $s5UpgPsi.EnvironmentVariables['LOCALAPPDATA'] = $s5Lad
        $s5UpgP = [Diagnostics.Process]::Start($s5UpgPsi)
        $null = $s5UpgP.WaitForExit(45000)
        Assert-Equal 'S5B single-file Setup.exe in-place upgrade from legacy exits 0' 0 $s5UpgP.ExitCode
        Assert-Equal 'S5B in-place upgrade retired owned legacy 卸载.cmd' $false ([IO.File]::Exists($s5LegacyCmd))
        $s5UpgradedReg = ([IO.File]::ReadAllText((Join-Path $s5Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).AHUCampusHelper
        Assert-Equal 'S5B in-place upgrade upgraded ARP UninstallString to GUI CampusSetup.exe' ('"' + (Join-Path $s5InstalledRoot 'CampusSetup.exe') + '" -Uninstall -InstallRoot "' + $s5InstalledRoot + '"') ([string]$s5UpgradedReg.UninstallString)

        # 5C: Re-running single-file Setup.exe -> click 卸载已安装版本 (SwitchToUninstall) -> complete Fluent uninstall!
        $s5SpecUninst = Join-Path $s5Lab 's5-switch-uninst-spec.json'
        $s5RepUninst = Join-Path $s5Lab 's5-switch-uninst-rep.json'
        [IO.File]::WriteAllText($s5SpecUninst, (@{
            action = 'SwitchToUninstall'
            uninstallSpec = @{
                mode = 'Complete'
                confirmUninstall = $true
                action = 'Uninstall'
            }
        } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        $s5UnPsi = [Diagnostics.ProcessStartInfo]::new($pkgOut5.SetupExePath, (
            '-DesktopDirectory "' + $s5Desk + '" -StartMenuDirectory "' + $s5Start +
            '" -MockStateDirectory "' + $s5Mock + '" -AutomateScript "' + $s5SpecUninst +
            '" -ReportPath "' + $s5RepUninst + '"'
        ))
        $s5UnPsi.UseShellExecute = $false
        $s5UnPsi.EnvironmentVariables['CAMPUS_INSTALL_MOCK_STATE_DIR'] = $s5Mock
        $s5UnPsi.EnvironmentVariables['LOCALAPPDATA'] = $s5Lad
        $s5UnP = [Diagnostics.Process]::Start($s5UnPsi)
        $null = $s5UnP.WaitForExit(45000)
        Assert-Equal 'S5C Setup.exe SwitchToUninstall exits 0' 0 $s5UnP.ExitCode
        $s5UnObj = [IO.File]::ReadAllText($s5RepUninst, [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal 'S5C Setup.exe showed uninstall switch button for existing install' $true ([bool]$s5UnObj.uninstallSwitchVisible)
        Assert-Equal 'S5C Setup.exe SwitchToUninstall succeeded' $true ([bool]$s5UnObj.uninstallSucceeded)
        Assert-Equal 'S5C Setup.exe SwitchToUninstall removed installed root completely' $false ([IO.Directory]::Exists($s5InstalledRoot))
        Assert-Equal 'S5C Setup.exe SwitchToUninstall removed Desktop shortcut' $false ([IO.File]::Exists((Join-Path $s5Desk (Get-CampusAppShortcutName))))
        Assert-Equal 'S5C Setup.exe SwitchToUninstall removed StartMenu uninstall shortcut' $false ([IO.File]::Exists((Join-Path $s5Start (Get-CampusUninstallShortcutName))))
        $s5RegAfter = [IO.File]::ReadAllText((Join-Path $s5Mock 'uninstall-registry.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal 'S5C Setup.exe SwitchToUninstall removed ARP uninstall entry' $false ($null -ne $s5RegAfter -and $null -ne $s5RegAfter.PSObject.Properties['AHUCampusHelper'])
    } finally {
        $env:CAMPUS_INSTALL_MOCK_STATE_DIR = $prevS5Mock
        $env:LOCALAPPDATA = $prevS5Lad
    }

    Assert-Equal 'tray build artifact exists' $true ([IO.File]::Exists((Join-Path $repoRoot 'src\Tray\CampusTray.exe')))
    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
}
