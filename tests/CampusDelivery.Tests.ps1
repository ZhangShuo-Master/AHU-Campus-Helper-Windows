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
    [Management.Automation.PSCredential]::new('synthetic-install', $secure) | Export-Clixml -LiteralPath (Join-Path $root 'credential.xml')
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
    Assert-Equal 'status OnlineExternalFailure clearly states external failure' $true $ui.statusOnlineExternalFailureClear
    Assert-Equal 'status Rejected guides account change' $true $ui.statusRejectedGuidesAccountChange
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
    Assert-Equal 'single left click reopens a closed status window' $true $ui.closeReopen
    Assert-Equal 'single left click restores the same minimized window' $true $ui.trayLeftClickRestores
    Assert-Equal 'right click leaves the status window closed' $true $ui.trayRightClickKeepsStatusClosed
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
    $goodTask = [pscustomobject]@{ Principal = [pscustomobject]@{ UserId = $currentUser }; Actions = @([pscustomobject]@{ Execute = 'powershell.exe'; Arguments = ('-File "' + (Join-Path $root 'Login.ps1') + '"') }) }
    $badTask = [pscustomobject]@{ Principal = [pscustomobject]@{ UserId = $currentUser }; Actions = @([pscustomobject]@{ Execute = 'powershell.exe'; Arguments = '-File "C:\ unrelated\Login.ps1"' }) }
    Assert-Equal 'task definition accepts owned path' $true (Test-CampusTaskDefinition $goodTask $root)
    Assert-Equal 'task definition rejects unrelated path' $false (Test-CampusTaskDefinition $badTask $root)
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
    $null = $trayPollutedProc.WaitForExit(30000)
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
    foreach ($worker in $workers) { $null = Wait-Process -Id $worker.Id -ErrorAction SilentlyContinue }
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
            @{ Mode = 'OnlineExternalFailure'; ExpectedKind = 'OnlineExternalFailure'; Phrase = '\u6821\u56ed\u7f51\u5df2\u767b\u5f55\uff0c\u4f46\u5f53\u524d\u65e0\u6cd5\u8bbf\u95ee\u5916\u90e8\u7f51\u7edc' },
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
        [IO.File]::WriteAllText((Join-Path $root $oldScript), 'synthetic old script')
    }
    [IO.File]::WriteAllText((Join-Path $root 'wifi-target.bin'), 'synthetic')
    [IO.File]::WriteAllText((Join-Path $root 'release-check.json'), '{"Format":"AHU.CampusHelper.ReleaseCheck.1","LastSuccess":123}')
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

    Assert-Equal 'tray build artifact exists' $true ([IO.File]::Exists((Join-Path $repoRoot 'src\Tray\CampusTray.exe')))
    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
}
