[CmdletBinding()]
param(
    [string]$InstallRoot = '',
    [string]$TaskName = '',
    [string]$RunValueName = '',
    [switch]$MigrateLegacy,
    [switch]$RegisterTask,
    [switch]$StartWithWindows,
    [switch]$NoLaunch,
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$packageRoot = Split-Path -Parent $PSScriptRoot
$payloadRoot = Join-Path $packageRoot 'payload'
$runtimeScript = Join-Path $payloadRoot 'Runtime.ps1'
if ([IO.File]::Exists($runtimeScript)) { . $runtimeScript }
Import-Module (Join-Path $payloadRoot 'CampusInstall.psm1') -Force

$interactive = (-not $Quiet) -and (-not $PSBoundParameters.ContainsKey('InstallRoot')) -and (-not $MigrateLegacy)

if ($interactive) {
    Write-Output '===================================================='
    Write-Output '  AHU 校园网助手 (Windows) 离线安装程序'
    Write-Output '===================================================='
    Write-Output '[1] 默认全新隔离安装到 %LOCALAPPDATA%\AHUCampusHelper（推荐，不影响旧版）'
    Write-Output '[2] 显式原地迁移旧版 %LOCALAPPDATA%\CampusAutoLogin（先核验归属并受限备份，可回滚）'
    $choice = Read-Host '请选择安装方式 [1/2，默认 1]'
    if ($choice -eq '2') {
        $confirm = Read-Host '确认原地迁移旧版 CampusAutoLogin？请输入 YES 继续'
        if ($confirm -cne 'YES') {
            Write-Output '已取消安装。'
            exit 0
        }
        $MigrateLegacy = $true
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
    $regAns = Read-Host '是否注册系统登录时运行一次校园网登录的计划任务？[Y/n，默认 Y]'
    if ($regAns -notmatch '^[Nn]$') { $RegisterTask = $true }
    $startAns = Read-Host '是否设置登录 Windows 时自动启动托盘界面？[y/N，默认 N]'
    if ($startAns -match '^[Yy]$') { $StartWithWindows = $true }
    $launchAns = Read-Host '安装完成后立即启动校园网助手？[Y/n，默认 Y]'
    if ($launchAns -match '^[Nn]$') { $NoLaunch = $true }
}

Write-Output ('安装目录: ' + $InstallRoot)
$installParams = @{
    SourceRoot = $payloadRoot
    RootPath = $InstallRoot
    TaskName = $TaskName
    RunValueName = $RunValueName
}
if ($RegisterTask) { $installParams['RegisterTask'] = $true }
if ($StartWithWindows) { $installParams['StartWithWindows'] = $true }

$result = Install-CampusAutoLogin @installParams

# Copy user-facing convenience entrypoints into installed root so user can reopen or uninstall anytime.
foreach ($entry in @(
    @{ Src = (Join-Path $packageRoot '卸载.cmd'); Dst = (Join-Path $InstallRoot '卸载.cmd') },
    @{ Src = (Join-Path $packageRoot 'scripts\Uninstall-Release.ps1'); Dst = (Join-Path $InstallRoot 'Uninstall-Release.ps1') },
    @{ Src = (Join-Path $packageRoot 'scripts\启动托盘.cmd'); Dst = (Join-Path $InstallRoot '启动托盘.cmd') },
    @{ Src = (Join-Path $packageRoot '使用说明.txt'); Dst = (Join-Path $InstallRoot '使用说明.txt') }
)) {
    if ([IO.File]::Exists($entry.Src)) {
        Copy-Item -LiteralPath $entry.Src -Destination $entry.Dst -Force
    }
}

Write-Output '安装完成。'
Write-Output ('  程序目录: ' + $result.RootPath)
Write-Output ('  登录任务: ' + $(if ($RegisterTask) { $TaskName + ' (已注册)' } else { '未注册' }))
Write-Output ('  托盘自启: ' + $(if ($StartWithWindows) { $RunValueName + ' (已启用)' } else { '未启用' }))
if ($result.BackupPath) {
    Write-Output ('  升级备份: ' + $result.BackupPath)
}

if (-not $NoLaunch) {
    $trayExe = Join-Path $InstallRoot 'Tray\CampusTray.exe'
    if ([IO.File]::Exists($trayExe)) {
        Start-Process -FilePath $trayExe -WorkingDirectory $InstallRoot | Out-Null
        Write-Output '已启动校园网助手，请在任务栏右下角右键图标选择“账号管理”保存校园网账号密码。'
    }
}
exit 0
