Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-CampusDirectoryAccessControl {
    param([Parameter(Mandatory)][string]$Path)
    $dirInfo = [IO.DirectoryInfo]::new($Path)
    $aclExt = 'System.IO.FileSystemAclExtensions' -as [Type]
    if ($null -ne $aclExt) {
        return [System.IO.FileSystemAclExtensions]::GetAccessControl($dirInfo, [Security.AccessControl.AccessControlSections]::Access)
    }
    return [IO.Directory]::GetAccessControl($Path, [Security.AccessControl.AccessControlSections]::Access)
}

function Test-CampusDirectoryAclCompliant {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not [IO.Directory]::Exists($Path)) { return $false }
    try {
        $acl = Get-CampusDirectoryAccessControl -Path $Path
        if (-not $acl.AreAccessRulesProtected) { return $false }
        $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
        $requiredInherit = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
        $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
        if ($rules.Count -eq 0) { return $false }
        $seenUser = $false
        $seenSystem = $false
        foreach ($rule in $rules) {
            if ($rule.IsInherited) { return $false }
            if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { return $false }
            $sid = [Security.Principal.SecurityIdentifier]$rule.IdentityReference
            $hasFull = (($rule.FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -eq [Security.AccessControl.FileSystemRights]::FullControl)
            $hasInherit = (($rule.InheritanceFlags -band $requiredInherit) -eq $requiredInherit)
            if ($sid.Equals($userSid)) {
                if ($hasFull -and $hasInherit) { $seenUser = $true } else { return $false }
            } elseif ($sid.Equals($systemSid)) {
                if ($hasFull -and $hasInherit) { $seenSystem = $true } else { return $false }
            } else {
                return $false
            }
        }
        return ($seenUser -and $seenSystem)
    } catch {
        return $false
    }
}

function Set-CampusDirectoryAcl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not [IO.Directory]::Exists($Path)) { throw ('Directory does not exist: ' + $Path) }
    if (Test-CampusDirectoryAclCompliant -Path $Path) { return }

    # Construct a DACL-only DirectorySecurity object and apply via SetAccessControl.
    # Unlike Set-Acl on a full descriptor, DACL-only SetAccessControl never touches Owner/SACL
    # and therefore does not require SeSecurityPrivilege for standard non-admin users.
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $inherit = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
    foreach ($sid in @($user, $system)) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid,
            [Security.AccessControl.FileSystemRights]::FullControl,
            $inherit,
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }

    $dirInfo = [IO.DirectoryInfo]::new($Path)
    $aclExt = 'System.IO.FileSystemAclExtensions' -as [Type]
    if ($null -ne $aclExt) {
        [System.IO.FileSystemAclExtensions]::SetAccessControl($dirInfo, $acl)
    } else {
        [IO.Directory]::SetAccessControl($Path, $acl)
    }

    if (-not (Test-CampusDirectoryAclCompliant -Path $Path)) {
        throw ('Directory ACL verification failed after DACL update: ' + $Path)
    }
}

function Test-CampusTaskDefinition {
    param($Task, [string]$ExpectedRoot)
    if ($null -eq $Task -or [string]::IsNullOrWhiteSpace($ExpectedRoot)) { return $false }
    $login = [IO.Path]::GetFullPath((Join-Path $ExpectedRoot 'Login.ps1'))
    $current = [Security.Principal.WindowsIdentity]::GetCurrent()
    $actions = @($Task.Actions)
    foreach ($action in $actions) {
        if ([string]$action.Execute -eq 'powershell.exe' -or [string]$action.Execute -like '*\powershell.exe') {
            if ([string]$action.Arguments -like ('*' + $login + '*')) {
                if ([string]$Task.Principal.UserId -eq $current.Name -or [string]$Task.Principal.UserId -eq $current.User.Value) { return $true }
            }
        }
    }
    return $false
}

function Test-CampusTaskOwned {
    param([string]$TaskName = 'CampusAutoLogin', [string]$ExpectedRoot = '')
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $task) { return [pscustomobject]@{ Exists = $false; Owned = $false; Task = $null } }
    $owned = Test-CampusTaskDefinition $task $ExpectedRoot
    return [pscustomobject]@{ Exists = $true; Owned = [bool]$owned; Task = $task }
}

function Stop-CampusOwnedProcesses {
    param([string]$RootPath)
    $rootPrefix = [IO.Path]::GetFullPath($RootPath).TrimEnd('\') + '\'
    $selfPid = $PID
    Get-CimInstance Win32_Process | Where-Object {
        [int]$_.ProcessId -ne $selfPid -and
        $_.CommandLine -and $_.CommandLine.IndexOf($rootPrefix, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        ($_.Name -in @('powershell.exe', 'pwsh.exe', 'CampusTray.exe'))
    } | ForEach-Object {
        $processId = [int]$_.ProcessId
        $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
        if ($null -ne $process) { Stop-Process -Id $processId -Force -Confirm:$false -ErrorAction SilentlyContinue }
    }
    Start-Sleep -Milliseconds 250
}

function Set-CampusLoginTask {
    param([string]$RootPath, [string]$TaskName = 'CampusAutoLogin')
    $ownership = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $RootPath
    if ($ownership.Exists -and -not $ownership.Owned) { throw 'Refusing to replace a task with unknown ownership.' }
    $scriptPath = Join-Path $RootPath 'Login.ps1'
    $powerShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $powerShell -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptPath + '"')
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
    $trigger.Delay = 'PT5S'
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
}

function Test-CampusPrerequisites {
    param([string]$RootPath)
    $powerShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not [IO.File]::Exists($powerShell)) { throw 'Windows PowerShell 5.1 is required.' }
    $release = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -Name Release -ErrorAction SilentlyContinue
    if ($null -eq $release -or [int]$release.Release -lt 528040) { throw '.NET Framework 4.8 or later is required.' }
    $credential = Join-Path $RootPath 'credential.xml'
    if ([IO.File]::Exists($credential)) {
        try {
            $saved = Import-Clixml -LiteralPath $credential
            if ($saved -isnot [Management.Automation.PSCredential]) { throw 'Invalid credential.' }
            $null = $saved.GetNetworkCredential().Password
        } catch { throw 'Existing DPAPI credential cannot be decrypted by this Windows user.' }
    }
}

function Test-CampusShortcutOwned {
    param($Shortcut, [string]$RootPath)
    if ($null -eq $Shortcut) { return $false }
    $login = [IO.Path]::GetFullPath((Join-Path $RootPath 'Login.ps1'))
    $target = [string]$Shortcut.TargetPath
    $arguments = [string]$Shortcut.Arguments
    return ($target -eq 'powershell.exe' -or $target -like '*\powershell.exe') -and $arguments.IndexOf($login, [StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Test-CampusRunValueOwned {
    param($Value, [string]$RootPath)
    if ($null -eq $Value) { return $false }
    $expected = [IO.Path]::GetFullPath((Join-Path $RootPath 'Tray\CampusTray.exe'))
    return [string]::Equals(([string]$Value).Trim('"'), $expected, [StringComparison]::OrdinalIgnoreCase)
}

function Install-CampusAutoLogin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceRoot,
        [string]$RootPath = (Join-Path $env:LOCALAPPDATA 'CampusAutoLogin'),
        [string]$TaskName = 'CampusAutoLogin',
        [string]$RunValueName = 'CampusAutoLoginTray',
        [switch]$RegisterTask,
        [switch]$StartWithWindows
    )

    $files = @('CampusNetwork.psm1', 'CampusStorage.psm1', 'CampusConfig.psm1', 'CampusDetection.psm1',
        'CampusAuthentication.psm1', 'CampusCommands.psm1', 'CampusWorker.psm1', 'CampusDiagnostics.psm1',
        'CampusInstall.psm1', 'Login.ps1', 'Worker.ps1', 'Invoke-CampusAuthentication.ps1', 'Runtime.ps1',
        'bin\CampusPortal.exe', 'bin\Microsoft.Web.WebView2.Core.dll', 'bin\WebView2-LICENSE.txt',
        'bin\x86\WebView2Loader.dll', 'bin\x64\WebView2Loader.dll', 'bin\arm64\WebView2Loader.dll',
        'Set-CampusCredential.ps1', 'Tray\CampusTray.exe', 'Tray\CampusNetwork.Core.dll', 'bin\CampusNetwork.Core.dll')
    $hadRoot = [IO.Directory]::Exists($RootPath)
    Test-CampusPrerequisites $RootPath
    $ownership = if ($RegisterTask) { Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $RootPath } else { $null }
    $taskExisted = $null -ne $ownership -and $ownership.Exists
    if ($null -ne $ownership -and $ownership.Exists -and -not $ownership.Owned) { throw 'Refusing to replace a task with unknown ownership or path.' }
    if (-not $hadRoot) { New-Item -ItemType Directory -Path $RootPath -Force | Out-Null }
    Set-CampusDirectoryAcl -Path $RootPath
    $backup = $null
    $taskWasEnabled = $false
    $runValue = $null
    $runExisted = $false
    $oldShortcut = $null
    $oldShortcutBackup = $null
    if ($hadRoot) {
        $backup = Join-Path $RootPath ('campus-backup-' + [DateTime]::UtcNow.ToString('yyyyMMddHHmmss') + '-' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $backup | Out-Null
        Set-CampusDirectoryAcl -Path $backup
        Get-ChildItem -LiteralPath $RootPath -Force | Where-Object { $_.Name -notlike 'campus-backup-*' } | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $backup -Recurse
        }
        if ($null -ne $ownership -and $ownership.Exists) {
            $taskWasEnabled = [string]$ownership.Task.Settings.Enabled -ne 'False'
            Export-ScheduledTask -TaskName $TaskName | Set-Content -LiteralPath (Join-Path $backup 'task.xml') -Encoding UTF8
            Disable-ScheduledTask -TaskName $TaskName | Out-Null
        }
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        if (Test-Path $runKey) {
            $runProp = Get-ItemProperty -Path $runKey -Name $RunValueName -ErrorAction SilentlyContinue
            if ($null -ne $runProp) {
                $runValue = $runProp.$RunValueName
                $runExisted = $true
            }
        }
        $oldShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'CampusAutoLogin.lnk'
        if ([IO.File]::Exists($oldShortcut)) {
            $shell = New-Object -ComObject WScript.Shell
            try {
                $shortcut = $shell.CreateShortcut($oldShortcut)
                if (Test-CampusShortcutOwned $shortcut $RootPath) {
                    $oldShortcutBackup = Join-Path $backup 'startup.lnk'
                    Copy-Item -LiteralPath $oldShortcut -Destination $oldShortcutBackup
                    Remove-Item -LiteralPath $oldShortcut -Force -Confirm:$false
                }
            } finally {
                [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
            }
        }
    }
    Stop-CampusOwnedProcesses $RootPath
    try {
        foreach ($relative in $files) {
            $source = Join-Path $SourceRoot $relative
            if (-not [IO.File]::Exists($source)) { throw ('Missing installation file: ' + $relative) }
            $destination = Join-Path $RootPath $relative
            $parent = Split-Path -Parent $destination
            if (-not [IO.Directory]::Exists($parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }
            Copy-Item -LiteralPath $source -Destination $destination -Force
        }
        $configPath = Join-Path $RootPath 'config.json'
        if (-not [IO.File]::Exists($configPath)) {
            [IO.File]::WriteAllText($configPath, @'
{
  "schemaVersion": 1,
  "worker": {
    "enabled": true,
    "intervalPreset": "balanced",
    "wifiRadioCheckSeconds": 10,
    "wifiConnectCheckSeconds": 15,
    "wiredBroadbandCheckSeconds": 30,
    "checkIntervalSeconds": 30,
    "internetCheckSeconds": 180,
    "networkChangeDebounceSeconds": 2.5,
    "autoEnableWifiDelaySeconds": 0,
    "wifiRetryBaseSeconds": 60,
    "retryBaseSeconds": 60,
    "wifiEnablePollSeconds": 2,
    "wifiEnableTimeoutSeconds": 15,
    "wifiRetryMaxSeconds": 240,
    "retryMaxSeconds": 900,
    "requestTimeoutSeconds": 10,
    "networkReadyTimeoutSeconds": 120,
    "heartbeatIntervalSeconds": 15,
    "checkAfterResume": true,
    "reconnectWifi": false,
    "autoEnableWifiWhenNoBroadband": false,
    "targetWifiProfile": ""
  },
  "app": {
    "startWithWindows": false,
    "loginScriptEnabled": true,
    "startWorkerOnLaunch": true,
    "closeToTray": true,
    "showNotifications": true,
    "checkForUpdates": true,
    "uiRefreshIntervalSeconds": 5
  },
  "logging": { "retentionDays": 14, "maxFileSizeMb": 5 }
}
'@, [Text.UTF8Encoding]::new($false))
        }
        if ($RegisterTask) { Set-CampusLoginTask -RootPath $RootPath -TaskName $TaskName }
        if ($StartWithWindows) {
            $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
            if (-not (Test-Path $runKey)) { New-Item -Path $runKey -Force | Out-Null }
            $existingRun = Get-ItemProperty -Path $runKey -Name $RunValueName -ErrorAction SilentlyContinue
            if ($null -ne $existingRun -and -not (Test-CampusRunValueOwned $existingRun.$RunValueName $RootPath)) {
                throw ('Refusing to overwrite Run entry owned by another path: ' + $RunValueName)
            }
            Set-ItemProperty -Path $runKey -Name $RunValueName -Value ('"' + (Join-Path $RootPath 'Tray\CampusTray.exe') + '"')
        }
        return [pscustomobject]@{ Installed = $true; RootPath = $RootPath; BackupPath = $backup; RolledBack = $false; TaskName = $TaskName; RunValueName = $RunValueName }
    } catch {
        if ($RegisterTask -and -not $taskExisted) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue }
        if ($backup) {
            Get-ChildItem -LiteralPath $RootPath -Force | Where-Object { $_.Name -notlike 'campus-backup-*' } | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false }
            Get-ChildItem -LiteralPath $backup -Force | Where-Object { $_.Name -notin @('task.xml', 'startup.lnk') } | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $RootPath -Recurse -Force }
            if ($RegisterTask -and [IO.File]::Exists((Join-Path $backup 'task.xml'))) {
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
                Register-ScheduledTask -TaskName $TaskName -Xml (Get-Content -LiteralPath (Join-Path $backup 'task.xml') -Raw) -Force | Out-Null
                if ($taskWasEnabled) { Enable-ScheduledTask -TaskName $TaskName | Out-Null }
            }
            $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
            if ($runExisted) { Set-ItemProperty -Path $runKey -Name $RunValueName -Value $runValue }
            elseif ($StartWithWindows) {
                $curRun = Get-ItemProperty -Path $runKey -Name $RunValueName -ErrorAction SilentlyContinue
                if ($null -ne $curRun -and (Test-CampusRunValueOwned $curRun.$RunValueName $RootPath)) {
                    Remove-ItemProperty -Path $runKey -Name $RunValueName -ErrorAction SilentlyContinue
                }
            }
            if ($oldShortcutBackup -and [IO.File]::Exists($oldShortcutBackup)) { Copy-Item -LiteralPath $oldShortcutBackup -Destination $oldShortcut -Force }
        } else {
            foreach ($relative in $files) {
                $partial = Join-Path $RootPath $relative
                if ([IO.File]::Exists($partial)) { Remove-Item -LiteralPath $partial -Force -Confirm:$false }
            }
            $partialConfig = Join-Path $RootPath 'config.json'
            if ([IO.File]::Exists($partialConfig)) { Remove-Item -LiteralPath $partialConfig -Force -Confirm:$false }
        }
        throw
    }
}

function Uninstall-CampusAutoLogin {
    [CmdletBinding()]
    param(
        [string]$RootPath = (Join-Path $env:LOCALAPPDATA 'CampusAutoLogin'),
        [string]$TaskName = 'CampusAutoLogin',
        [string]$RunValueName = 'CampusAutoLoginTray',
        [switch]$RemoveLogs,
        [Alias('RemoveTask')][switch]$RegisterTask,
        [switch]$SkipUninstallCmd
    )
    Stop-CampusOwnedProcesses $RootPath
    if ($RegisterTask) {
        $ownership = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $RootPath
        if ($ownership.Exists -and -not $ownership.Owned) { throw 'Refusing to remove a task with unknown ownership.' }
        if ($ownership.Exists) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path $runKey) {
        $runValue = Get-ItemProperty -Path $runKey -Name $RunValueName -ErrorAction SilentlyContinue
        if ($null -ne $runValue -and (Test-CampusRunValueOwned $runValue.$RunValueName $RootPath)) {
            Remove-ItemProperty -Path $runKey -Name $RunValueName -ErrorAction SilentlyContinue
        }
    }
    $oldShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'CampusAutoLogin.lnk'
    if ([IO.File]::Exists($oldShortcut)) {
        $shell = New-Object -ComObject WScript.Shell
        try {
            $shortcut = $shell.CreateShortcut($oldShortcut)
            if (Test-CampusShortcutOwned $shortcut $RootPath) { Remove-Item -LiteralPath $oldShortcut -Force -Confirm:$false }
        } finally {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }
    $known = @('CampusNetwork.psm1', 'CampusStorage.psm1', 'CampusConfig.psm1', 'CampusDetection.psm1',
        'CampusAuthentication.psm1', 'CampusCommands.psm1', 'CampusWorker.psm1', 'CampusDiagnostics.psm1',
        'CampusInstall.psm1', 'Login.ps1', 'Worker.ps1', 'Invoke-CampusAuthentication.ps1', 'Runtime.ps1',
        'Set-CampusCredential.ps1', 'Setup.ps1', 'Setup.cmd', 'Install.ps1', 'ConfigureStartup.ps1',
        'Uninstall.ps1', 'Uninstall.cmd', 'Uninstall-Release.ps1', '启动托盘.cmd', '卸载.cmd', '使用说明.txt',
        'credential.xml', 'wifi-target.bin', 'config.json', 'auth-record.json',
        'worker-state.json', 'worker-state.json.heartbeat.json', 'command.json',
        'bin\CampusPortal.exe', 'bin\Microsoft.Web.WebView2.Core.dll', 'bin\WebView2-LICENSE.txt',
        'bin\x86\WebView2Loader.dll', 'bin\x64\WebView2Loader.dll', 'bin\arm64\WebView2Loader.dll',
        'Tray\CampusTray.exe', 'Tray\CampusNetwork.Core.dll', 'bin\CampusNetwork.Core.dll')
    # Only remove the tray's own update cache. Leave unrelated files at the same path intact.
    $updateCache = Join-Path $RootPath 'release-check.json'
    if ([IO.File]::Exists($updateCache)) {
        try {
            $item = Get-Item -LiteralPath $updateCache -Force
            if ($item.Length -le 4096 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $cache = [IO.File]::ReadAllText($updateCache) | ConvertFrom-Json -ErrorAction Stop
                if ($cache.Format -ceq 'AHU.CampusHelper.ReleaseCheck.1') { $known += 'release-check.json' }
            }
        } catch { }
    }
    foreach ($relative in $known) {
        if ($SkipUninstallCmd -and $relative -eq '卸载.cmd') { continue }
        $path = Join-Path $RootPath $relative
        if ([IO.File]::Exists($path)) { Remove-Item -LiteralPath $path -Force -Confirm:$false }
    }
    foreach ($subdir in @('Tray', 'bin\x86', 'bin\x64', 'bin\arm64', 'bin')) {
        $subPath = Join-Path $RootPath $subdir
        if ([IO.Directory]::Exists($subPath) -and @(Get-ChildItem -LiteralPath $subPath -Force).Count -eq 0) {
            Remove-Item -LiteralPath $subPath -Force -Confirm:$false -ErrorAction SilentlyContinue
        }
    }
    if ($RemoveLogs) {
        Get-ChildItem -LiteralPath $RootPath -Filter '*.log*' -File -ErrorAction SilentlyContinue | Remove-Item -Force -Confirm:$false
    }
    Get-ChildItem -LiteralPath $RootPath -Directory -Filter 'campus-backup-*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -Confirm:$false
}

Export-ModuleMember -Function Install-CampusAutoLogin,Uninstall-CampusAutoLogin,Set-CampusLoginTask,Test-CampusTaskOwned,Test-CampusTaskDefinition,Test-CampusRunValueOwned,Test-CampusShortcutOwned,Test-CampusPrerequisites,Stop-CampusOwnedProcesses,Set-CampusDirectoryAcl,Test-CampusDirectoryAclCompliant
