[CmdletBinding()]
param(
    [string]$InstallRoot = '',
    [string]$TaskName = '',
    [string]$RunValueName = '',
    [switch]$RemoveTask,
    [switch]$RemoveLogs,
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Determine whether invoked from inside an installed directory or from the extracted release folder.
$runningFromInstalled = [IO.File]::Exists((Join-Path $PSScriptRoot 'CampusInstall.psm1'))
if ($runningFromInstalled) {
    $moduleRoot = $PSScriptRoot
    if (-not $InstallRoot) { $InstallRoot = $PSScriptRoot }
} else {
    $packageRoot = Split-Path -Parent $PSScriptRoot
    $moduleRoot = Join-Path $packageRoot 'payload'
    if (-not $InstallRoot) { $InstallRoot = Join-Path $env:LOCALAPPDATA 'AHUCampusHelper' }
}

$runtimeScript = Join-Path $moduleRoot 'Runtime.ps1'
if ([IO.File]::Exists($runtimeScript)) { . $runtimeScript }
Import-Module (Join-Path $moduleRoot 'CampusInstall.psm1') -Force

$leaf = Split-Path -Leaf ([IO.Path]::GetFullPath($InstallRoot).TrimEnd('\'))
if (-not $TaskName) {
    $TaskName = if ($leaf -ieq 'CampusAutoLogin') { 'CampusAutoLogin' } else { 'AHUCampusHelper' }
}
if (-not $RunValueName) {
    $RunValueName = if ($leaf -ieq 'CampusAutoLogin') { 'CampusAutoLoginTray' } else { 'AHUCampusHelperTray' }
}

$interactive = (-not $Quiet) -and (-not $PSBoundParameters.ContainsKey('RemoveTask'))
if ($interactive) {
    Write-Output '===================================================='
    Write-Output '  AHU 校园网助手 (Windows) 安全卸载程序'
    Write-Output '===================================================='
    Write-Output ('目标目录: ' + $InstallRoot)
    $confirm = Read-Host '确认停止本工具进程并卸载？[Y/n，默认 Y]'
    if ($confirm -match '^[Nn]$') {
        Write-Output '已取消卸载。'
        exit 0
    }
    $RemoveTask = $true
    $logAns = Read-Host '是否同时删除运行日志？[y/N，默认 N 保留日志]'
    if ($logAns -match '^[Yy]$') { $RemoveLogs = $true }
}

$uninstallParams = @{
    RootPath = $InstallRoot
    TaskName = $TaskName
    RunValueName = $RunValueName
}
if ($RemoveTask) { $uninstallParams['RegisterTask'] = $true }
if ($RemoveLogs) { $uninstallParams['RemoveLogs'] = $true }
if ($runningFromInstalled) { $uninstallParams['SkipUninstallCmd'] = $true }

Uninstall-CampusAutoLogin @uninstallParams
Write-Output '卸载完成：已停止归属进程并移除经核验的任务/自启项/程序文件与凭据，无关文件与系统 WLAN 配置已保留。'
exit 0
