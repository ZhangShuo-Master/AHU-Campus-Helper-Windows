<#
.SYNOPSIS
    AHU 校园网助手 (Windows) 官方离线发布包安装、自选路径向导、原地升级与安全迁移入口。
.DESCRIPTION
    本脚本仅随已构建好的正式离线发布包（AHU-Campus-Helper-Windows-v<版本>.zip）运行。
    双击顶层“安装.cmd”（或无参直接运行本脚本）默认启动中文 WPF 安装向导（scripts\CampusSetup.exe）；
    同时完整保留静默命令行参数、自选父目录（-ParentDirectory）、安全迁移（-MigrateFrom）与交互终端模式。
    AI Agent 协助下载与验证规范（见 README.md 首屏及 Agent 章节）：
      1. 仅从官方仓库 ZhangShuo-Master/AHU-Campus-Helper-Windows 获取最新非预发布正式版
         （draft=false, prerelease=false, tag_name=v<X.Y.Z>）：
         https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest
         禁止使用 Code -> Download ZIP、分支归档或 Source code (zip/tar.gz)。
      2. 精确匹配同版本附件 AHU-Campus-Helper-Windows-v<X.Y.Z>.zip 与同名 .sha256 文件，
         计算本地 SHA-256 并核验完全一致、完整解压且校验目录完整后方可准备安装。
      3. 严禁盲目执行远程脚本或未经用户确认替用户静默改动系统；升级或迁移已有安装时严禁事先删除原目录、
         credential.xml、config.json 或 wifi-target.bin，保留用户已保存多账号与设置。
    稳定退出码（Exit Codes）：
      0  = 安装/升级/迁移成功（或交互/向导模式下用户主动取消）
      10 = SOURCE_TREE_DETECTED（误在 GitHub 源码包或源码仓库目录直接运行）
      11 = INCOMPLETE_RELEASE_PACKAGE（压缩包未完整解压或缺失必需 payload/scripts 文件）
      12 = OWNERSHIP_CONFLICT / INVALID_PARAMETER_OR_CONFLICT（路径不安全、目录归属冲突或同名任务/自启项冲突）
      13 = PROCESS_OR_FILE_IN_USE / INSTALL_CONCURRENT_BUSY（进程退出超时、目标文件被占用或并发安装中）
      14 = ACCESS_DENIED_OR_ELEVATED（高权限/管理员进程拒绝访问、重解析点拦截或目录/文件无写入权限）
      15 = PREREQUISITE_OR_CREDENTIAL_ERROR（系统环境不满足、磁盘空间不足或已有 DPAPI 凭据无法由当前用户解密）
      1  = INSTALL_FAILED（其他未预期错误）
#>
[CmdletBinding()]
param(
    [string]$InstallRoot = '',
    [string]$ParentDirectory = '',
    [string]$MigrateFrom = '',
    [string]$TaskName = '',
    [string]$RunValueName = '',
    [string]$DesktopDirectory = '',
    [string]$StartMenuDirectory = '',
    [switch]$CreateDesktopShortcut,
    [switch]$NoDesktopShortcut,
    [switch]$CreateStartMenuShortcut,
    [switch]$NoStartMenuShortcut,
    [switch]$RegisterUninstallEntry,
    [switch]$NoUninstallEntry,
    [switch]$MigrateLegacy,
    [switch]$RegisterTask,
    [switch]$StartWithWindows,
    [switch]$NoLaunch,
    [switch]$Wizard,
    [switch]$NoWizard,
    [switch]$Quiet,
    [switch]$OneClickUpgrade,
    [string]$UpgradeTarget = '',
    [string]$ExpectedVersion = '',
    [int]$WaitPid = 0,
    [long]$WaitProcessStartTicks = 0,
    [string]$RestoreWorkerRunning = '',
    [switch]$PreserveExistingSystemEntries,
    [string]$CleanupStageDir = '',
    [switch]$ShowWindowAfterUpgrade
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$officialReleaseUrl = 'https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest'

if ($null -ne $InstallRoot) { $InstallRoot = $InstallRoot.Trim() }
if ($null -ne $ParentDirectory) { $ParentDirectory = $ParentDirectory.Trim() }
if ($null -ne $MigrateFrom) { $MigrateFrom = $MigrateFrom.Trim() }
if ($null -ne $TaskName) { $TaskName = $TaskName.Trim() }
if ($null -ne $RunValueName) { $RunValueName = $RunValueName.Trim() }
if ($null -ne $DesktopDirectory) { $DesktopDirectory = $DesktopDirectory.Trim() }
if ($null -ne $StartMenuDirectory) { $StartMenuDirectory = $StartMenuDirectory.Trim() }
if ($null -ne $UpgradeTarget) { $UpgradeTarget = $UpgradeTarget.Trim() }
if ($null -ne $ExpectedVersion) { $ExpectedVersion = $ExpectedVersion.Trim() }
if ($null -ne $RestoreWorkerRunning) { $RestoreWorkerRunning = $RestoreWorkerRunning.Trim() }
if ($null -ne $CleanupStageDir) { $CleanupStageDir = $CleanupStageDir.Trim() }

# --- Pre-import & zero-side-effect package integrity / source-tree detection ---
$packageRoot = Split-Path -Parent $PSScriptRoot
$payloadRoot = Join-Path $packageRoot 'payload'

$requiredPackageRelatives = @(
    '卸载.cmd',
    '使用说明.txt',
    'scripts\Uninstall-Release.ps1',
    'scripts\启动托盘.cmd',
    'scripts\CampusSetup.exe'
)
$requiredPayloadRelatives = @(
    'Tray\CampusTray.exe',
    'Tray\CampusNetwork.Core.dll',
    'CampusNetwork.psm1',
    'CampusStorage.psm1',
    'CampusConfig.psm1',
    'CampusDetection.psm1',
    'CampusAuthentication.psm1',
    'CampusCommands.psm1',
    'CampusWorker.psm1',
    'CampusDiagnostics.psm1',
    'CampusInstall.psm1',
    'Login.ps1',
    'Worker.ps1',
    'Invoke-CampusAuthentication.ps1',
    'Runtime.ps1',
    'Set-CampusCredential.ps1',
    'bin\CampusPortal.exe',
    'bin\Microsoft.Web.WebView2.Core.dll',
    'bin\WebView2-LICENSE.txt',
    'bin\x86\WebView2Loader.dll',
    'bin\x64\WebView2Loader.dll',
    'bin\arm64\WebView2Loader.dll',
    'bin\CampusNetwork.Core.dll'
)

$missingItems = [System.Collections.Generic.List[string]]::new()
foreach ($pkgRel in $requiredPackageRelatives) {
    if (-not [IO.File]::Exists((Join-Path $packageRoot $pkgRel))) {
        $missingItems.Add($pkgRel)
    }
}
foreach ($payRel in $requiredPayloadRelatives) {
    if (-not [IO.File]::Exists((Join-Path $payloadRoot $payRel))) {
        $missingItems.Add(('payload\' + $payRel))
    }
}

if ($missingItems.Count -gt 0) {
    $pkgLeaf = Split-Path -Leaf $packageRoot
    $parentOfPkg = Split-Path -Parent $packageRoot
    $parentHasSourceMarkers = (-not [string]::IsNullOrWhiteSpace($parentOfPkg)) -and (
        [IO.File]::Exists((Join-Path $parentOfPkg 'Package-Release.ps1')) -or
        [IO.File]::Exists((Join-Path $parentOfPkg 'Build-All.ps1')) -or
        [IO.Directory]::Exists((Join-Path $parentOfPkg 'src\Tray')) -or
        [IO.Directory]::Exists((Join-Path $parentOfPkg '.git'))
    )
    $selfHasSourceMarkers = (
        [IO.File]::Exists((Join-Path $packageRoot 'Package-Release.ps1')) -or
        [IO.File]::Exists((Join-Path $packageRoot 'Build-All.ps1')) -or
        [IO.Directory]::Exists((Join-Path $packageRoot 'src\Tray')) -or
        [IO.Directory]::Exists((Join-Path $packageRoot '.git'))
    )
    $isSourceTree = (-not [IO.Directory]::Exists($payloadRoot)) -and (
        (($pkgLeaf -ieq 'release') -and $parentHasSourceMarkers) -or $selfHasSourceMarkers
    )

    if ($isSourceTree) {
        Write-Output '[ERROR_CODE: SOURCE_TREE_DETECTED] (ExitCode=10)'
        Write-Output '===================================================='
        Write-Output '  检测到当前为源码目录，不能直接作为正式安装包运行'
        Write-Output '===================================================='
        Write-Output '您当前打开的是 GitHub 源码仓库或源码压缩包（如点击了绿色的 Code -> Download ZIP，'
        Write-Output '或下载了 Release 底部的 Source code），其中不含已编译好的 Windows 程序文件（payload\）。'
        Write-Output ''
        Write-Output '普通用户请按以下步骤获取正式 Windows 离线安装包：'
        Write-Output ('  1. 访问官方最新发布页：' + $officialReleaseUrl)
        Write-Output '  2. 在页面“Assets”下点击下载形如 AHU-Campus-Helper-Windows-v版本号.zip 的正式安装包'
        Write-Output '     （请勿下载 Code -> Download ZIP，也请勿下载 Source code (zip / tar.gz)）。'
        Write-Output '  3. 将下载好的 ZIP 完整解压到本地普通文件夹后，双击其中的“安装.cmd”即可启动图形安装向导（保留已有账号与设置）。'
        Write-Output ''
        Write-Output 'AI Agent / 自动化提示：请阅读仓库 README.md 中的「AI Agent 协助安装规范」，查询官方仓库最新非预发布正式版'
        Write-Output '（draft=false, prerelease=false），下载精确匹配的 AHU-Campus-Helper-Windows-v<版本>.zip 与同名 .sha256，'
        Write-Output '校验 SHA-256 完全一致并完整解压后，交由用户确认安装，禁止盲目运行未校验下载物或静默删除用户原有账号配置。'
        exit 10
    }

    $sampleMissing = ($missingItems | Select-Object -First 5) -join ', '
    Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'
    Write-Output '===================================================='
    Write-Output '  安装包未完整解压或程序文件缺失，已停止安装'
    Write-Output '===================================================='
    Write-Output ('缺失必需文件（示例）：' + $sampleMissing)
    Write-Output ''
    Write-Output '可能原因与处理方法：'
    Write-Output '  1. 您可能直接在压缩包预览窗口中双击了“安装.cmd”而未解压。'
    Write-Output '     请先将整个 ZIP 压缩包【完整解压】到本地普通文件夹，再进入解压后的文件夹运行“安装.cmd”。'
    Write-Output '  2. 若杀毒软件误隔离了 payload\ 目录下的 EXE/DLL 文件，请核对官方同版本 .sha256 校验值后恢复并重新解压。'
    Write-Output ('  3. 官方正式 Windows 安装包获取地址：' + $officialReleaseUrl)
    Write-Output '     （请下载 Assets 中的 AHU-Campus-Helper-Windows-v*.zip，切勿下载 Code -> Download ZIP 或 Source code）。'
    exit 11
}

# Launch Chinese WPF Wizard when explicitly requested (-Wizard) or when invoked interactively with zero CLI args and unredirected stdin
$isStdinRedirected = $false
try { $isStdinRedirected = [Console]::IsInputRedirected } catch { $isStdinRedirected = $true }
$shouldLaunchWizard = $Wizard -or (
    (-not $Quiet) -and
    (-not $NoWizard) -and
    ($env:CAMPUS_SETUP_FORCE_CLI -ne '1') -and
    ($PSBoundParameters.Count -eq 0) -and
    ([Environment]::UserInteractive) -and
    (-not $isStdinRedirected)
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

if ($OneClickUpgrade -and (-not $Quiet) -and (-not $NoWizard) -and ($env:CAMPUS_SETUP_FORCE_CLI -ne '1')) {
    $targetForWiz = if (-not [string]::IsNullOrWhiteSpace($UpgradeTarget)) { $UpgradeTarget } else { $InstallRoot }
    if ([string]::IsNullOrWhiteSpace($targetForWiz)) {
        Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
        Write-Output '一键升级需要指定有效的 -UpgradeTarget 安装目录。'
        exit 12
    }
    $wizardExe = Join-Path $packageRoot 'scripts\CampusSetup.exe'
    $wizArgs = [System.Collections.Generic.List[string]]::new()
    $wizArgs.Add('-OneClickUpgrade')
    $wizArgs.Add('-PackageRoot')
    $wizArgs.Add((Normalize-CampusForwardDirArg $packageRoot))
    $wizArgs.Add('-UpgradeTarget')
    $wizArgs.Add((Normalize-CampusForwardDirArg $targetForWiz))
    if (-not [string]::IsNullOrWhiteSpace($ExpectedVersion)) {
        $wizArgs.Add('-ExpectedVersion')
        $wizArgs.Add($ExpectedVersion)
    }
    if ($WaitPid -gt 0) {
        $wizArgs.Add('-WaitPid')
        $wizArgs.Add([string]$WaitPid)
    }
    if ($WaitProcessStartTicks -gt 0) {
        $wizArgs.Add('-WaitProcessStartTicks')
        $wizArgs.Add([string]$WaitProcessStartTicks)
    }
    if (-not [string]::IsNullOrWhiteSpace($RestoreWorkerRunning)) {
        $wizArgs.Add('-RestoreWorkerRunning')
        $wizArgs.Add($RestoreWorkerRunning)
    }
    if ($PreserveExistingSystemEntries) {
        $wizArgs.Add('-PreserveExistingSystemEntries')
    }
    if (-not [string]::IsNullOrWhiteSpace($CleanupStageDir)) {
        $wizArgs.Add('-CleanupStageDir')
        $wizArgs.Add((Normalize-CampusForwardDirArg $CleanupStageDir))
    }
    if ($ShowWindowAfterUpgrade) {
        $wizArgs.Add('-ShowWindowAfterUpgrade')
    }
    if (-not [string]::IsNullOrWhiteSpace($TaskName)) {
        $wizArgs.Add('-TaskName')
        $wizArgs.Add($TaskName)
    }
    if (-not [string]::IsNullOrWhiteSpace($RunValueName)) {
        $wizArgs.Add('-RunValueName')
        $wizArgs.Add($RunValueName)
    }
    if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) {
        $wizArgs.Add('-DesktopDirectory')
        $wizArgs.Add((Normalize-CampusForwardDirArg $DesktopDirectory))
    }
    if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) {
        $wizArgs.Add('-StartMenuDirectory')
        $wizArgs.Add((Normalize-CampusForwardDirArg $StartMenuDirectory))
    }
    if ($NoLaunch) {
        $wizArgs.Add('-NoLaunch')
    }
    $quotedWizArgs = ($wizArgs | ForEach-Object { Format-CampusWin32ProcessArg $_ }) -join ' '
    $wPsi = [Diagnostics.ProcessStartInfo]::new($wizardExe, $quotedWizArgs)
    $wPsi.UseShellExecute = $false
    $wPsi.WorkingDirectory = [Environment]::SystemDirectory
    $wProc = [Diagnostics.Process]::Start($wPsi)
    $wProc.WaitForExit()
    exit $wProc.ExitCode
}

if ($shouldLaunchWizard) {
    $wizardExe = Join-Path $packageRoot 'scripts\CampusSetup.exe'
    $wizArgs = [System.Collections.Generic.List[string]]::new()
    $wizArgs.Add('-PackageRoot')
    $wizArgs.Add((Normalize-CampusForwardDirArg $packageRoot))
    if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) {
        $wizArgs.Add('-DesktopDirectory')
        $wizArgs.Add((Normalize-CampusForwardDirArg $DesktopDirectory))
    }
    if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) {
        $wizArgs.Add('-StartMenuDirectory')
        $wizArgs.Add((Normalize-CampusForwardDirArg $StartMenuDirectory))
    }
    if ($NoLaunch) {
        $wizArgs.Add('-NoLaunch')
    }
    $quotedWizArgs = ($wizArgs | ForEach-Object { Format-CampusWin32ProcessArg $_ }) -join ' '
    $wPsi = [Diagnostics.ProcessStartInfo]::new($wizardExe, $quotedWizArgs)
    $wPsi.UseShellExecute = $false
    $wPsi.WorkingDirectory = $packageRoot
    $wProc = [Diagnostics.Process]::Start($wPsi)
    $wProc.WaitForExit()
    exit $wProc.ExitCode
}

$runtimeScript = Join-Path $payloadRoot 'Runtime.ps1'
if ([IO.File]::Exists($runtimeScript)) { . $runtimeScript }
Import-Module (Join-Path $payloadRoot 'CampusInstall.psm1') -Force

function Format-CampusShortcutStatus {
    param([string]$Status, [string]$Path)
    switch ($Status) {
        'Created' { return ('已创建 (' + $Path + ')') }
        'Updated' { return ('已更新 (' + $Path + ')') }
        'SkippedUnowned' { return ('检测到同名非本安装或已被外部修改的快捷方式，已保留原文件未覆盖 (' + $Path + ')') }
        default { return '未创建' }
    }
}

function Resolve-CampusInstallExitCode {
    param([string]$ErrorCode)
    switch ($ErrorCode) {
        'USER_CANCELLED' { return 0 }
        'SOURCE_TREE_DETECTED' { return 10 }
        'INCOMPLETE_RELEASE_PACKAGE' { return 11 }
        'INVALID_PARAMETER_OR_CONFLICT' { return 12 }
        'OWNERSHIP_CONFLICT' { return 12 }
        'PROCESS_OR_FILE_IN_USE' { return 13 }
        'INSTALL_CONCURRENT_BUSY' { return 13 }
        'ACCESS_DENIED_OR_ELEVATED' { return 14 }
        'PREREQUISITE_OR_CREDENTIAL_ERROR' { return 15 }
        default { return 1 }
    }
}

function Try-ParseCampusSemVer {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim()
    if ($t -cnotmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z') { return $null }
    try { return [Version]::Parse($t) } catch { return $null }
}

function Invoke-CampusSafeStageCleanup {
    param([string]$StageDir, [string]$UpgradeTargetPath)
    if ([string]::IsNullOrWhiteSpace($StageDir)) { return }
    try {
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
        $normStage = [IO.Path]::GetFullPath($StageDir).TrimEnd('\', '/')
        if ($normStage.Length -le ($tempRoot.Length + 1)) { return }
        $parentDir = [IO.Path]::GetDirectoryName($normStage)
        if ([string]::IsNullOrEmpty($parentDir) -or -not [string]::Equals($parentDir.TrimEnd('\', '/'), $tempRoot, [StringComparison]::OrdinalIgnoreCase)) { return }
        $leaf = [IO.Path]::GetFileName($normStage)
        if ($leaf -cnotmatch '\AAHU-UpdateStage-[0-9a-f]{32}\z') { return }
        if ([IO.File]::Exists($normStage) -or -not [IO.Directory]::Exists($normStage)) { return }
        if ((Test-CampusPathHasReparsePoint -TargetPath $normStage).HasReparsePoint) { return }
        if (-not [string]::IsNullOrWhiteSpace($UpgradeTargetPath)) {
            $normTarget = [IO.Path]::GetFullPath($UpgradeTargetPath).TrimEnd('\', '/')
            if ($normStage.Equals($normTarget, [StringComparison]::OrdinalIgnoreCase) -or
                $normStage.StartsWith(($normTarget + '\'), [StringComparison]::OrdinalIgnoreCase) -or
                $normTarget.StartsWith(($normStage + '\'), [StringComparison]::OrdinalIgnoreCase)) { return }
        }
        $clearTree = $null
        $clearTree = {
            param([string]$Dir)
            if (-not [IO.Directory]::Exists($Dir)) { return }
            if ((Test-CampusPathHasReparsePoint -TargetPath $Dir).HasReparsePoint) { return }
            foreach ($f in [IO.Directory]::GetFiles($Dir)) {
                $attr = [IO.File]::GetAttributes($f)
                if (($attr -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                    if (($attr -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                        [IO.File]::SetAttributes($f, ($attr -band (-bnot [IO.FileAttributes]::ReadOnly)))
                    }
                    try { [IO.File]::Delete($f) } catch { }
                }
            }
            foreach ($c in [IO.Directory]::GetDirectories($Dir)) { & $clearTree $c }
            if ((-not (Test-CampusPathHasReparsePoint -TargetPath $Dir).HasReparsePoint) -and [IO.Directory]::GetFileSystemEntries($Dir).Length -eq 0) {
                try { [IO.Directory]::Delete($Dir, $false) } catch { }
            }
        }
        & $clearTree $normStage
    } catch { }
}

$oneClickNewVersionText = ''
$cliRestoreWorkerFlag = $null
if (-not [string]::IsNullOrWhiteSpace($RestoreWorkerRunning)) {
    if ($RestoreWorkerRunning -imatch '^(true|1)$') { $cliRestoreWorkerFlag = $true }
    elseif ($RestoreWorkerRunning -imatch '^(false|0)$') { $cliRestoreWorkerFlag = $false }
}

if ($OneClickUpgrade -or $PreserveExistingSystemEntries) {
    if (-not [string]::IsNullOrWhiteSpace($UpgradeTarget) -and [string]::IsNullOrWhiteSpace($InstallRoot)) {
        $InstallRoot = $UpgradeTarget
    }
    if ([string]::IsNullOrWhiteSpace($InstallRoot)) {
        Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
        Write-Output '保留原系统入口升级模式需要指定 -UpgradeTarget 或 -InstallRoot。'
        Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $InstallRoot
        exit 12
    }
    $planParams = @{ RootPath = $InstallRoot }
    if (-not [string]::IsNullOrWhiteSpace($TaskName)) { $planParams['TaskName'] = $TaskName }
    if (-not [string]::IsNullOrWhiteSpace($RunValueName)) { $planParams['RunValueName'] = $RunValueName }
    if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { $planParams['DesktopDirectory'] = $DesktopDirectory }
    if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { $planParams['StartMenuDirectory'] = $StartMenuDirectory }
    $upgradePlan = Get-CampusUpgradeTargetPlan @planParams
    if (-not $upgradePlan.CanUpgrade) {
        $ec = Resolve-CampusInstallExitCode $upgradePlan.Code
        Write-Output ('[ERROR_CODE: ' + $upgradePlan.Code + '] (ExitCode=' + $ec + ')')
        Write-Output ('升级未完成：' + $upgradePlan.Reason)
        Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $InstallRoot
        exit $ec
    }
    if ($OneClickUpgrade -or (-not [string]::IsNullOrWhiteSpace($ExpectedVersion))) {
        $newTrayExe = Join-Path $payloadRoot 'Tray\CampusTray.exe'
        $newPv = ''
        if ([IO.File]::Exists($newTrayExe) -and (([IO.File]::GetAttributes($newTrayExe) -band [IO.FileAttributes]::ReparsePoint) -eq 0)) {
            try { $newPv = ([string][Diagnostics.FileVersionInfo]::GetVersionInfo($newTrayExe).ProductVersion).Trim() } catch { $newPv = '' }
        }
        $newVerObj = Try-ParseCampusSemVer $newPv
        if ($null -eq $newVerObj) {
            Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'
            Write-Output '升级未完成：新安装包中的 payload\Tray\CampusTray.exe 缺少有效正式版本号。'
            Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $upgradePlan.NormalizedRoot
            exit 11
        }
        $oneClickNewVersionText = $newVerObj.ToString()
        if (-not [string]::IsNullOrWhiteSpace($ExpectedVersion)) {
            $expVerObj = Try-ParseCampusSemVer $ExpectedVersion
            if ($null -eq $expVerObj -or $expVerObj -ne $newVerObj) {
                Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'
                Write-Output ('升级未完成：新安装包版本（v' + $newVerObj + '）与预期升级版本（v' + $ExpectedVersion + '）不一致。')
                Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $upgradePlan.NormalizedRoot
                exit 11
            }
        }
        if ($OneClickUpgrade) {
            $existingVerObj = Try-ParseCampusSemVer $upgradePlan.BinaryVersion
            if ($null -eq $existingVerObj) { $existingVerObj = Try-ParseCampusSemVer $upgradePlan.ManifestVersion }
            if ($null -eq $existingVerObj) {
                Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
                Write-Output '升级未完成：目标安装目录未检测到有效正式版本号（可能为开发构建），已禁用一键升级。'
                Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $upgradePlan.NormalizedRoot
                exit 12
            }
            if ($newVerObj -le $existingVerObj) {
                Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
                Write-Output ('升级未完成：目标升级版本（v' + $newVerObj + '）不高于当前已安装版本（v' + $existingVerObj + '），已拦截降级或重复升级。')
                Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $upgradePlan.NormalizedRoot
                exit 12
            }
        }
    }
    if ($WaitPid -gt 0) {
        $waitDeadline = [DateTime]::UtcNow.AddSeconds(12)
        while ([DateTime]::UtcNow -lt $waitDeadline) {
            $wp = Get-Process -Id $WaitPid -ErrorAction SilentlyContinue
            if ($null -eq $wp) { break }
            if ($WaitProcessStartTicks -gt 0) {
                try {
                    $actualTicks = $wp.StartTime.ToUniversalTime().Ticks
                    if ([Math]::Abs($actualTicks - $WaitProcessStartTicks) -gt ([TimeSpan]::TicksPerSecond * 2)) {
                        break
                    }
                } catch { break }
            }
            Start-Sleep -Milliseconds 100
        }
    }
    $InstallRoot = $upgradePlan.NormalizedRoot
    $TaskName = $upgradePlan.TaskName
    $RunValueName = $upgradePlan.RunValueName
    $CreateDesktopShortcut = [bool]$upgradePlan.HasDesktopShortcut
    $CreateStartMenuShortcut = [bool]$upgradePlan.HasStartMenuShortcut
    $RegisterTask = [bool]$upgradePlan.HasLoginTask
    $StartWithWindows = [bool]$upgradePlan.HasRunStartup
    $RegisterUninstallEntry = [bool]$upgradePlan.HasUninstallRegistry
    if (-not $upgradePlan.HasUninstallRegistry) { $NoUninstallEntry = $true }
    $Quiet = $true
}

if (-not [string]::IsNullOrWhiteSpace($ParentDirectory) -and [string]::IsNullOrWhiteSpace($InstallRoot)) {
    $resolvedFromParent = Resolve-CampusInstallTargetPath -SelectedPath $ParentDirectory
    if ([string]::IsNullOrWhiteSpace($resolvedFromParent)) {
        Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
        Write-Output ('安装未完成：所选父目录路径格式不合法或不允许安装（' + $ParentDirectory + '）。')
        exit 12
    }
    $InstallRoot = $resolvedFromParent
}

$interactive = (-not $Quiet) -and
    (-not $PSBoundParameters.ContainsKey('InstallRoot')) -and
    (-not $PSBoundParameters.ContainsKey('ParentDirectory')) -and
    (-not $MigrateLegacy)

if ($interactive) {
    Write-Output '===================================================='
    Write-Output '  AHU 校园网助手 (Windows) 离线安装程序'
    Write-Output ('  官方发布页: ' + $officialReleaseUrl)
    Write-Output '===================================================='
    Write-Output '[1] 默认全新隔离安装或覆盖升级 %LOCALAPPDATA%\AHUCampusHelper（推荐，保留已有账号设置，不影响旧版）'
    Write-Output '[2] 显式原地迁移旧版 %LOCALAPPDATA%\CampusAutoLogin（先核验归属并受限备份，可回滚）'
    Write-Output '[3] 自选本地父目录安装（自动创建专属子目录 AHU-Campus-Helper-Windows）'
    $choice = ([string](Read-Host '请选择安装方式 [1/2/3，默认 1，输入 Q 取消]')).Trim()
    if ($choice -match '^[Qq]$') {
        Write-Output '已取消安装。'
        exit 0
    }
    if ($choice -eq '2') {
        $confirm = ([string](Read-Host '确认原地迁移旧版 CampusAutoLogin？请输入 YES 继续')).Trim()
        if ($confirm -cne 'YES') {
            Write-Output '已取消安装。'
            exit 0
        }
        $MigrateLegacy = $true
    } elseif ($choice -eq '3') {
        $parentInput = ([string](Read-Host '请输入本地安装父目录（例如 D:\Apps，输入 Q 取消）')).Trim()
        if ($parentInput -match '^[Qq]$' -or [string]::IsNullOrWhiteSpace($parentInput)) {
            Write-Output '已取消安装。'
            exit 0
        }
        $resolvedCustom = Resolve-CampusInstallTargetPath -SelectedPath $parentInput
        if ([string]::IsNullOrWhiteSpace($resolvedCustom)) {
            Write-Output '[ERROR_CODE: INVALID_PARAMETER_OR_CONFLICT] (ExitCode=12)'
            Write-Output ('安装未完成：所选父目录路径无效（' + $parentInput + '）。')
            exit 12
        }
        Write-Output ('实际安装路径预览: ' + $resolvedCustom)
        $InstallRoot = $resolvedCustom
    } elseif ($choice -ne '' -and $choice -ne '1') {
        Write-Output ('未识别的安装方式选项“' + $choice + '”，已取消安装（未做任何更改）。')
        exit 0
    }
}

if ($MigrateLegacy) {
    if (-not $InstallRoot) { $InstallRoot = Join-Path $env:LOCALAPPDATA 'CampusAutoLogin' }
    if (-not $TaskName) { $TaskName = 'CampusAutoLogin' }
    if (-not $RunValueName) { $RunValueName = 'CampusAutoLoginTray' }
} else {
    if (-not $InstallRoot) { $InstallRoot = Join-Path $env:LOCALAPPDATA 'AHUCampusHelper' }
    if (-not $TaskName) { $TaskName = 'AHUCampusHelper' }
    if (-not $RunValueName) { $RunValueName = 'AHUCampusHelperTray' }
}

if ($interactive) {
    if (-not $NoDesktopShortcut -and -not $PSBoundParameters.ContainsKey('CreateDesktopShortcut')) {
        $deskAns = ([string](Read-Host '是否创建桌面快捷方式？[Y/n，默认 Y]')).Trim()
        if ($deskAns -match '^[Qq]$') {
            Write-Output '已取消安装。'
            exit 0
        }
        if ($deskAns -notmatch '^[Nn](o|O)?$') { $CreateDesktopShortcut = $true }
    }
    if (-not $NoStartMenuShortcut -and -not $PSBoundParameters.ContainsKey('CreateStartMenuShortcut')) {
        $CreateStartMenuShortcut = $true
    }
    $regAns = ([string](Read-Host '是否注册系统登录时运行一次校园网登录的计划任务？[Y/n，默认 Y]')).Trim()
    if ($regAns -match '^[Qq]$') {
        Write-Output '已取消安装。'
        exit 0
    }
    if ($regAns -notmatch '^[Nn](o|O)?$') { $RegisterTask = $true }

    $startAns = ([string](Read-Host '是否设置登录 Windows 时自动启动托盘界面？[y/N，默认 N]')).Trim()
    if ($startAns -match '^[Qq]$') {
        Write-Output '已取消安装。'
        exit 0
    }
    if ($startAns -match '^[Yy](es|ES|Es|eS)?$') { $StartWithWindows = $true }

    $launchAns = ([string](Read-Host '安装完成后立即启动校园网助手？[Y/n，默认 Y]')).Trim()
    if ($launchAns -match '^[Qq]$') {
        Write-Output '已取消安装。'
        exit 0
    }
    if ($launchAns -match '^[Nn](o|O)?$') { $NoLaunch = $true }
}

if ($NoDesktopShortcut) { $CreateDesktopShortcut = $false }
if ($NoStartMenuShortcut) { $CreateStartMenuShortcut = $false }

$enableUninstallEntry = $false
if (-not $NoUninstallEntry) {
    if ($RegisterUninstallEntry) {
        $enableUninstallEntry = $true
    } elseif ($interactive -and (
        (-not [string]::IsNullOrWhiteSpace($env:CAMPUS_INSTALL_MOCK_STATE_DIR)) -or
        (-not $PSBoundParameters.ContainsKey('DesktopDirectory') -and -not $PSBoundParameters.ContainsKey('StartMenuDirectory'))
    )) {
        $enableUninstallEntry = $true
    }
}

Write-Output ('安装目录: ' + $InstallRoot)
if (-not [string]::IsNullOrWhiteSpace($MigrateFrom)) {
    Write-Output ('迁移源目录: ' + $MigrateFrom)
}
$installParams = @{
    SourceRoot = $payloadRoot
    RootPath = $InstallRoot
    TaskName = $TaskName
    RunValueName = $RunValueName
    PackageRoot = $packageRoot
}
if (-not [string]::IsNullOrWhiteSpace($MigrateFrom)) { $installParams['MigrateFrom'] = $MigrateFrom }
if ($RegisterTask) { $installParams['RegisterTask'] = $true }
if ($StartWithWindows) { $installParams['StartWithWindows'] = $true }
if ($CreateDesktopShortcut) { $installParams['CreateDesktopShortcut'] = $true }
if ($CreateStartMenuShortcut) {
    $installParams['CreateStartMenuShortcut'] = $true
}
if ($OneClickUpgrade -or $PreserveExistingSystemEntries) {
    $installParams['CreateStartMenuUninstallShortcut'] = [bool]$upgradePlan.HasStartMenuUninstallShortcut
} elseif ($CreateStartMenuShortcut) {
    $installParams['CreateStartMenuUninstallShortcut'] = $true
}
if (($OneClickUpgrade -or $PreserveExistingSystemEntries) -and -not [string]::IsNullOrWhiteSpace($upgradePlan.UninstallKeyName)) {
    $installParams['UninstallKeyName'] = $upgradePlan.UninstallKeyName
}
if (-not [string]::IsNullOrWhiteSpace($oneClickNewVersionText)) {
    $installParams['AppVersion'] = $oneClickNewVersionText
}
if ($enableUninstallEntry) { $installParams['RegisterUninstallEntry'] = $true }
if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { $installParams['DesktopDirectory'] = $DesktopDirectory }
if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { $installParams['StartMenuDirectory'] = $StartMenuDirectory }

try {
    $result = Install-CampusAutoLogin @installParams
} catch {
    $code = Get-CampusInstallErrorCode $_
    if ([string]::IsNullOrWhiteSpace($code)) { $code = 'INSTALL_FAILED' }
    $exitCode = Resolve-CampusInstallExitCode $code
    Write-Output ('[ERROR_CODE: ' + $code + '] (ExitCode=' + $exitCode + ')')
    Write-Output ('安装或升级未完成：' + $_.Exception.Message)
    Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $InstallRoot
    exit $exitCode
}

Write-Output '安装完成。'
Write-Output ('  程序目录: ' + $result.RootPath)
if ($result.IsMigration -and -not [string]::IsNullOrWhiteSpace($result.MigratedFrom)) {
    Write-Output ('  迁移来源: ' + $result.MigratedFrom + ' (' + $result.OldRootCleanupStatus + ')')
}
Write-Output ('  桌面快捷方式: ' + (Format-CampusShortcutStatus $result.DesktopShortcutStatus $result.DesktopShortcutPath))
Write-Output ('  开始菜单入口: ' + (Format-CampusShortcutStatus $result.StartMenuShortcutStatus $result.StartMenuShortcutPath))
Write-Output ('  开始菜单卸载入口: ' + (Format-CampusShortcutStatus $result.StartMenuUninstallShortcutStatus $result.StartMenuUninstallShortcutPath))
Write-Output ('  登录任务: ' + $(if ($RegisterTask) { $TaskName + ' (已注册)' } else { '未注册' }))
Write-Output ('  托盘自启: ' + $(if ($StartWithWindows) { $RunValueName + ' (已启用)' } else { '未启用' }))
if ($result.BackupPath) {
    Write-Output ('  升级备份: ' + $result.BackupPath)
}
if ($null -ne $result.PreservedNotices -and @($result.PreservedNotices).Count -gt 0) {
    foreach ($notice in @($result.PreservedNotices)) {
        Write-Output ('  归属保护提示: ' + $notice)
    }
}

if (-not $NoLaunch) {
    $trayExe = Join-Path $result.RootPath 'Tray\CampusTray.exe'
    if ([IO.File]::Exists($trayExe)) {
        if ($OneClickUpgrade) {
            $effRestore = ([bool]$result.HadWorkerRunning) -or ($cliRestoreWorkerFlag -eq $true)
            $trayArgs = [System.Collections.Generic.List[string]]::new()
            if ($ShowWindowAfterUpgrade) { $trayArgs.Add('-ShowWindow') }
            $trayArgs.Add($(if ($effRestore) { '-StartWorker' } else { '-NoAutoStartWorker' }))
            Start-Process -FilePath $trayExe -ArgumentList ($trayArgs -join ' ') -WorkingDirectory $result.RootPath | Out-Null
            Write-Output ('已启动新版校园网助手（' + $(if ($effRestore) { '并恢复后台自动连接' } else { '保持后台自动连接已停止状态' }) + '）。')
        } elseif ($interactive) {
            Start-Process -FilePath $trayExe -ArgumentList '-ShowWindow' -WorkingDirectory $result.RootPath | Out-Null
            Write-Output '已启动校园网助手主窗口，请在“账号管理”中保存校园网账号密码。'
        } else {
            Start-Process -FilePath $trayExe -WorkingDirectory $result.RootPath | Out-Null
            Write-Output '已启动校园网助手，请在任务栏右下角右键图标选择“账号管理”保存校园网账号密码。'
        }
    }
}
Invoke-CampusSafeStageCleanup -StageDir $CleanupStageDir -UpgradeTargetPath $result.RootPath
exit 0
