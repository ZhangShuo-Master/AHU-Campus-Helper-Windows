[CmdletBinding()]
param(
    [string]$InstallRoot = '',
    [string]$TaskName = '',
    [string]$RunValueName = '',
    [string]$UninstallKeyName = 'AHUCampusHelper',
    [string]$DesktopDirectory = '',
    [string]$StartMenuDirectory = '',
    [switch]$NoShortcuts,
    [switch]$RemoveTask,
    [switch]$RemoveLogs,
    [switch]$KeepLogs,
    [switch]$KeepAccountAndSettings,
    [switch]$Complete,
    [switch]$RemoveUninstallEntry,
    [switch]$NoUninstallEntry,
    [switch]$PreserveUnownedSystemEntries,
    [switch]$Wizard,
    [switch]$NoWizard,
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($null -ne $InstallRoot) { $InstallRoot = $InstallRoot.Trim() }
if ($null -ne $TaskName) { $TaskName = $TaskName.Trim() }
if ($null -ne $RunValueName) { $RunValueName = $RunValueName.Trim() }
if ($null -ne $UninstallKeyName) { $UninstallKeyName = $UninstallKeyName.Trim() }
if ($null -ne $DesktopDirectory) { $DesktopDirectory = $DesktopDirectory.Trim() }
if ($null -ne $StartMenuDirectory) { $StartMenuDirectory = $StartMenuDirectory.Trim() }

if ($Wizard -and ($Quiet -or $NoWizard)) {
    Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
    Write-Output '卸载未完成：-Wizard 不能与 -Quiet 或 -NoWizard 同时指定。'
    exit 12
}
if ($RemoveUninstallEntry -and $NoUninstallEntry) {
    Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
    Write-Output '卸载未完成：不能同时指定 -RemoveUninstallEntry 与 -NoUninstallEntry。'
    exit 12
}
if ($Complete -and ($KeepAccountAndSettings -or $KeepLogs)) {
    Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
    Write-Output '卸载未完成：-Complete（完整彻底卸载）不能与 -KeepAccountAndSettings 或 -KeepLogs 同时指定。'
    exit 12
}
if ($RemoveLogs -and $KeepLogs) {
    Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
    Write-Output '卸载未完成：不能同时指定 -RemoveLogs 与 -KeepLogs。'
    exit 12
}

# Determine whether invoked from inside an installed directory or from the extracted release folder.
$runningFromInstalled = [IO.File]::Exists((Join-Path $PSScriptRoot 'CampusInstall.psm1'))
$packageRoot = ''
$setupExeCandidate = ''
if ($runningFromInstalled) {
    $moduleRoot = $PSScriptRoot
    if (-not $InstallRoot) { $InstallRoot = $PSScriptRoot }
    $candInstalledSetup = Join-Path $PSScriptRoot 'CampusSetup.exe'
    if ([IO.File]::Exists($candInstalledSetup)) { $setupExeCandidate = $candInstalledSetup }
} else {
    $packageRoot = Split-Path -Parent $PSScriptRoot
    $moduleRoot = Join-Path $packageRoot 'payload'
    if (-not [IO.File]::Exists((Join-Path $moduleRoot 'CampusInstall.psm1'))) {
        Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'
        Write-Output '未找到卸载所需的 payload\CampusInstall.psm1。若在已安装目录中卸载，请直接运行安装目录下的“卸载.cmd”或通过 Windows“已安装的应用”卸载；若从发布包卸载，请使用完整解压后的正式发布包。'
        exit 11
    }
    $candPkgSetup = Join-Path $packageRoot 'scripts\CampusSetup.exe'
    if ([IO.File]::Exists($candPkgSetup)) { $setupExeCandidate = $candPkgSetup }
}

# Step out of $InstallRoot / $PSScriptRoot working directory BEFORE loading modules or launching wizard
try {
    $safeWorkDir = [IO.Path]::GetTempPath()
    if ([IO.Directory]::Exists($safeWorkDir)) {
        Set-Location -LiteralPath $safeWorkDir
    }
} catch { }

# Launch Chinese WPF Graphical Uninstall Wizard when -Wizard is requested OR when launched interactively
# (from Windows Installed Apps, Start Menu .lnk, or double-click) with unredirected stdin
$isStdinRedirected = $false
try { $isStdinRedirected = [Console]::IsInputRedirected } catch { $isStdinRedirected = $true }
$onlyDefaultInteractiveParams = ($PSBoundParameters.Count -eq 0) -or ($PSBoundParameters.Count -eq 1 -and $PSBoundParameters.ContainsKey('InstallRoot'))
$shouldLaunchWizard = $Wizard -or (
    (-not $Quiet) -and
    (-not $NoWizard) -and
    ($env:CAMPUS_UNINSTALL_FORCE_CLI -ne '1') -and
    $onlyDefaultInteractiveParams -and
    ([Environment]::UserInteractive) -and
    (-not $isStdinRedirected) -and
    (-not [string]::IsNullOrWhiteSpace($setupExeCandidate))
)

function Format-CampusWin32ProcessArg {
    param([AllowEmptyString()][string]$Value)
    $s = if ($null -eq $Value) { '' } else { [string]$Value }
    $escaped = [regex]::Replace($s, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return ('"' + $escaped + '"')
}

function Normalize-CampusForwardDirArg {
    param([string]$DirPath)
    if ([string]::IsNullOrWhiteSpace($DirPath)) { return '' }
    $trimmed = $DirPath.Trim()
    try {
        $rootPart = [IO.Path]::GetPathRoot($trimmed)
        if (-not [string]::IsNullOrWhiteSpace($rootPart) -and [string]::Equals($trimmed, $rootPart, [StringComparison]::OrdinalIgnoreCase)) {
            return $trimmed
        }
    } catch { }
    return $trimmed.TrimEnd('\', '/')
}

if ($shouldLaunchWizard) {
    if ([string]::IsNullOrWhiteSpace($setupExeCandidate) -or (-not [IO.File]::Exists($setupExeCandidate))) {
        Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'
        Write-Output '未找到图形化卸载向导 CampusSetup.exe，可添加 -NoWizard 参数使用终端交互模式卸载。'
        exit 11
    }
    $tempCloneDir = Join-Path ([IO.Path]::GetTempPath()) ('ahu-uninst-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $tempCloneDir -Force | Out-Null
    try {
        $clonedExe = Join-Path $tempCloneDir 'CampusSetup.exe'
        Copy-Item -LiteralPath $setupExeCandidate -Destination $clonedExe -Force
        Copy-Item -LiteralPath (Join-Path $moduleRoot 'CampusInstall.psm1') -Destination (Join-Path $tempCloneDir 'CampusInstall.psm1') -Force
        $rtSrc = Join-Path $moduleRoot 'Runtime.ps1'
        if ([IO.File]::Exists($rtSrc)) {
            Copy-Item -LiteralPath $rtSrc -Destination (Join-Path $tempCloneDir 'Runtime.ps1') -Force
        }

        $wizArgs = [Collections.Generic.List[string]]::new()
        $wizArgs.Add('-Uninstall')
        $wizArgs.Add('-ModuleRoot')
        $wizArgs.Add((Normalize-CampusForwardDirArg $tempCloneDir))
        if (-not [string]::IsNullOrWhiteSpace($InstallRoot)) {
            $wizArgs.Add('-InstallRoot')
            $wizArgs.Add((Normalize-CampusForwardDirArg $InstallRoot))
        }
        if (-not [string]::IsNullOrWhiteSpace($TaskName)) { $wizArgs.Add('-TaskName'); $wizArgs.Add($TaskName) }
        if (-not [string]::IsNullOrWhiteSpace($RunValueName)) { $wizArgs.Add('-RunValueName'); $wizArgs.Add($RunValueName) }
        if (-not [string]::IsNullOrWhiteSpace($UninstallKeyName)) { $wizArgs.Add('-UninstallKeyName'); $wizArgs.Add($UninstallKeyName) }
        if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { $wizArgs.Add('-DesktopDirectory'); $wizArgs.Add((Normalize-CampusForwardDirArg $DesktopDirectory)) }
        if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { $wizArgs.Add('-StartMenuDirectory'); $wizArgs.Add((Normalize-CampusForwardDirArg $StartMenuDirectory)) }
        if ($NoShortcuts) { $wizArgs.Add('-NoShortcuts') }
        if ($NoUninstallEntry) { $wizArgs.Add('-NoUninstallEntry') }
        if ($RemoveUninstallEntry) { $wizArgs.Add('-RemoveUninstallEntry') }

        $quotedWizArgs = ($wizArgs | ForEach-Object { Format-CampusWin32ProcessArg $_ }) -join ' '
        $wPsi = [Diagnostics.ProcessStartInfo]::new($clonedExe, $quotedWizArgs)
        $wPsi.UseShellExecute = $false
        $wPsi.WorkingDirectory = Join-Path $env:WINDIR 'System32'
        $wProc = [Diagnostics.Process]::Start($wPsi)
        $wProc.WaitForExit()
        exit $wProc.ExitCode
    } finally {
        foreach ($cf in @('CampusSetup.exe', 'CampusInstall.psm1', 'Runtime.ps1')) {
            $cfPath = Join-Path $tempCloneDir $cf
            if ([IO.File]::Exists($cfPath)) { try { [IO.File]::Delete($cfPath) } catch { } }
        }
        if ([IO.Directory]::Exists($tempCloneDir) -and @(Get-ChildItem -LiteralPath $tempCloneDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            try { [IO.Directory]::Delete($tempCloneDir, $false) } catch { }
        }
    }
}

$runtimeScript = Join-Path $moduleRoot 'Runtime.ps1'
if ([IO.File]::Exists($runtimeScript)) { . $runtimeScript }
Import-Module (Join-Path $moduleRoot 'CampusInstall.psm1') -Force

if (-not $InstallRoot) {
    $discParams = @{}
    if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { $discParams['DesktopDirectory'] = $DesktopDirectory }
    if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { $discParams['StartMenuDirectory'] = $StartMenuDirectory }
    $discovered = @(Find-CampusExistingInstallations @discParams | Where-Object { -not $_.IsLegacyCampusAutoLogin })
    if ($discovered.Count -ge 1) {
        $InstallRoot = [string]$discovered[0].RootPath
    } else {
        $InstallRoot = Join-Path $env:LOCALAPPDATA 'AHUCampusHelper'
    }
}

$syntaxRoot = Resolve-CampusInstallTargetPath -SelectedPath $InstallRoot -ExistingOwnedRoot $InstallRoot -IsInPlaceUpgrade
if ([string]::IsNullOrWhiteSpace($syntaxRoot)) {
    Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
    Write-Output ('卸载未完成：目标卸载目录路径格式不合法（' + $InstallRoot + '）。')
    exit 12
}
$fullInstallRoot = $syntaxRoot
$leaf = Split-Path -Leaf $fullInstallRoot
if (-not $TaskName) {
    $TaskName = if ($leaf -ieq 'CampusAutoLogin') { 'CampusAutoLogin' } else { 'AHUCampusHelper' }
}
if (-not $RunValueName) {
    $RunValueName = if ($leaf -ieq 'CampusAutoLogin') { 'CampusAutoLoginTray' } else { 'AHUCampusHelperTray' }
}

$interactive = (-not $Quiet) -and (-not $PSBoundParameters.ContainsKey('RemoveTask')) -and (-not $Complete)
if ($interactive) {
    Write-Output '===================================================='
    Write-Output '  AHU 校园网助手 (Windows) 安全卸载程序'
    Write-Output '===================================================='
    Write-Output ('实际卸载目录: ' + $fullInstallRoot)
    Write-Output '清理范围说明: 停止本实例进程，清理经归属核验的程序组件、私有依赖、WebView2 同根缓存、临时文件、升级备份（含旧凭据副本）及当前用户计划任务/自启项/应用注册/快捷方式；系统保存的 Wi-Fi、其他安装实例、非归属系统入口及目录内个人无关文件均严格保留。'
    $confirm = ([string](Read-Host '确认停止本安装进程并卸载？[Y/n，默认 Y；输入 K 保留当前账号与设置；输入 N/Q 取消]')).Trim()
    if ($confirm -match '^([Nn](o|O)?|[Qq])$') {
        Write-Output '已取消卸载。'
        exit 0
    }
    if ($confirm -match '^[Kk]$') {
        $KeepAccountAndSettings = $true
    }
    $RemoveTask = $true
    $PreserveUnownedSystemEntries = $true
    $logAns = ([string](Read-Host '是否同时删除运行与连接日志？[y/N，默认 N 保留日志]')).Trim()
    if ($logAns -match '^[Qq]$') {
        Write-Output '已取消卸载。'
        exit 0
    }
    if ($logAns -match '^[Yy](es|ES|Es|eS)?$') { $RemoveLogs = $true }
}

if ($Complete) {
    $RemoveTask = $true
    $RemoveLogs = $true
    if (-not $PSBoundParameters.ContainsKey('PreserveUnownedSystemEntries')) {
        $PreserveUnownedSystemEntries = $true
    }
}

$shouldCheckUninstallReg = $false
if (-not $NoUninstallEntry) {
    if ($RemoveUninstallEntry -or $Complete) {
        $shouldCheckUninstallReg = $true
    } elseif ((-not [string]::IsNullOrWhiteSpace($env:CAMPUS_INSTALL_MOCK_STATE_DIR)) -or
              (-not $PSBoundParameters.ContainsKey('DesktopDirectory') -and -not $PSBoundParameters.ContainsKey('StartMenuDirectory'))) {
        $shouldCheckUninstallReg = $true
    }
}

$fromCmdWrapper = ($env:CAMPUS_UNINSTALL_FROM_CMD -eq '1')
$cmdRootMatchesTarget = $false
if ($fromCmdWrapper) {
    $rawCmdRoot = if (-not [string]::IsNullOrWhiteSpace($env:CAMPUS_UNINSTALL_CMD_ROOT)) { $env:CAMPUS_UNINSTALL_CMD_ROOT } else { $PSScriptRoot }
    try {
        $normCmdRoot = [IO.Path]::GetFullPath($rawCmdRoot).TrimEnd('\', '/')
        $normTargetForCmd = [IO.Path]::GetFullPath($fullInstallRoot).TrimEnd('\', '/')
        $cmdRootMatchesTarget = [string]::Equals($normCmdRoot, $normTargetForCmd, [StringComparison]::OrdinalIgnoreCase)
    } catch {
        $cmdRootMatchesTarget = $runningFromInstalled
    }
}

$fromSetupExe = ($env:CAMPUS_UNINSTALL_FROM_SETUP_EXE -eq '1')
$setupExeRootMatchesTarget = $false
if ($fromSetupExe -and (-not [string]::IsNullOrWhiteSpace($env:CAMPUS_UNINSTALL_SETUP_ROOT))) {
    try {
        $normSetupRoot = [IO.Path]::GetFullPath($env:CAMPUS_UNINSTALL_SETUP_ROOT).TrimEnd('\', '/')
        $normTargetForSetup = [IO.Path]::GetFullPath($fullInstallRoot).TrimEnd('\', '/')
        $setupExeRootMatchesTarget = [string]::Equals($normSetupRoot, $normTargetForSetup, [StringComparison]::OrdinalIgnoreCase)
    } catch { }
}

$uninstallParams = @{
    RootPath = $fullInstallRoot
    TaskName = $TaskName
    RunValueName = $RunValueName
    UninstallKeyName = $UninstallKeyName
    PassThru = $true
}
if ($Complete) { $uninstallParams['Complete'] = $true }
if ($RemoveTask) { $uninstallParams['RegisterTask'] = $true }
if ($RemoveLogs) { $uninstallParams['RemoveLogs'] = $true }
if ($KeepLogs) { $uninstallParams['KeepLogs'] = $true }
if ($KeepAccountAndSettings) { $uninstallParams['KeepAccountAndSettings'] = $true }
if ($NoShortcuts) { $uninstallParams['NoShortcuts'] = $true }
if ($NoUninstallEntry) { $uninstallParams['NoUninstallEntry'] = $true }
if ($shouldCheckUninstallReg) { $uninstallParams['RemoveUninstallEntry'] = $true }
if ($PreserveUnownedSystemEntries) { $uninstallParams['PreserveUnownedSystemEntries'] = $true }
if ($PSBoundParameters.ContainsKey('DesktopDirectory')) { $uninstallParams['DesktopDirectory'] = $DesktopDirectory }
if ($PSBoundParameters.ContainsKey('StartMenuDirectory')) { $uninstallParams['StartMenuDirectory'] = $StartMenuDirectory }
if ($runningFromInstalled -and $fromCmdWrapper -and $cmdRootMatchesTarget) { $uninstallParams['SkipUninstallCmd'] = $true }
if ($setupExeRootMatchesTarget) { $uninstallParams['SkipCampusSetupExe'] = $true }

try {
    $uninstResult = Uninstall-CampusAutoLogin @uninstallParams
} catch {
    $code = Get-CampusInstallErrorCode $_
    if ([string]::IsNullOrWhiteSpace($code)) { $code = 'UNINSTALL_FAILED' }
    $exitCode = switch ($code) {
        'USER_CANCELLED' { 0 }
        'INVALID_PARAMETER_OR_CONFLICT' { 12 }
        'OWNERSHIP_CONFLICT' { 12 }
        'PROCESS_OR_FILE_IN_USE' { 13 }
        'INSTALL_CONCURRENT_BUSY' { 13 }
        'ACCESS_DENIED_OR_ELEVATED' { 14 }
        default { 1 }
    }
    Write-Output ('[ERROR_CODE: ' + $code + '] (ExitCode=' + $exitCode + ')')
    Write-Output ('卸载未完成：' + $_.Exception.Message)
    exit $exitCode
}

$acctSummary = if ($null -ne $uninstResult -and $uninstResult.KeptAccountAndSettings) { '当前账号与设置已按选择保留（备份内旧凭据副本已清除）' } else { '程序文件、缓存、备份及本机凭据已清理' }
Write-Output ('卸载完成（' + $fullInstallRoot + '）：已停止归属进程并移除经核验的系统入口，' + $acctSummary + '，无关文件与系统 WLAN 配置已保留。')
if ($null -ne $uninstResult -and $null -ne $uninstResult.PreservedEntries -and @($uninstResult.PreservedEntries).Count -gt 0) {
    foreach ($msg in @($uninstResult.PreservedEntries)) {
        Write-Output ('  归属保护保留项: ' + $msg)
    }
}
if ($null -ne $uninstResult -and $null -ne $uninstResult.ResidualItems -and @($uninstResult.ResidualItems).Count -gt 0) {
    foreach ($ri in @($uninstResult.ResidualItems)) {
        Write-Output ('  目录保留项说明: ' + $ri.Name + ' -> ' + $ri.Reason)
    }
}
exit 0
