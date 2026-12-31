Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:CampusBackupCounter = 0

$script:CampusTestHooks = @{
    TaskProvider = $null
    RunRegistryProvider = $null
    UninstallRegistryProvider = $null
    StartupDirectory = ''
    ProcessInspector = $null
    AfterCopyFaultHook = $null
    CopyFaultHook = $null
    UninstallFaultHook = $null
    FreeSpaceBytesOverride = $null
    AppVersionOverride = ''
    WindowsDirectory = ''
}

function Set-CampusInstallTestHooks {
    [CmdletBinding()]
    param(
        $TaskProvider = $null,
        $RunRegistryProvider = $null,
        $UninstallRegistryProvider = $null,
        [string]$StartupDirectory = '',
        [scriptblock]$ProcessInspector = $null,
        [scriptblock]$AfterCopyFaultHook = $null,
        [scriptblock]$CopyFaultHook = $null,
        [scriptblock]$UninstallFaultHook = $null,
        $FreeSpaceBytesOverride = $null,
        [string]$AppVersionOverride = '',
        [string]$WindowsDirectory = ''
    )
    if ($PSBoundParameters.ContainsKey('TaskProvider')) { $script:CampusTestHooks['TaskProvider'] = $TaskProvider }
    if ($PSBoundParameters.ContainsKey('RunRegistryProvider')) { $script:CampusTestHooks['RunRegistryProvider'] = $RunRegistryProvider }
    if ($PSBoundParameters.ContainsKey('UninstallRegistryProvider')) { $script:CampusTestHooks['UninstallRegistryProvider'] = $UninstallRegistryProvider }
    if ($PSBoundParameters.ContainsKey('StartupDirectory')) { $script:CampusTestHooks['StartupDirectory'] = $StartupDirectory }
    if ($PSBoundParameters.ContainsKey('ProcessInspector')) { $script:CampusTestHooks['ProcessInspector'] = $ProcessInspector }
    if ($PSBoundParameters.ContainsKey('AfterCopyFaultHook')) { $script:CampusTestHooks['AfterCopyFaultHook'] = $AfterCopyFaultHook }
    if ($PSBoundParameters.ContainsKey('CopyFaultHook')) { $script:CampusTestHooks['CopyFaultHook'] = $CopyFaultHook }
    if ($PSBoundParameters.ContainsKey('UninstallFaultHook')) { $script:CampusTestHooks['UninstallFaultHook'] = $UninstallFaultHook }
    if ($PSBoundParameters.ContainsKey('FreeSpaceBytesOverride')) { $script:CampusTestHooks['FreeSpaceBytesOverride'] = $FreeSpaceBytesOverride }
    if ($PSBoundParameters.ContainsKey('AppVersionOverride')) { $script:CampusTestHooks['AppVersionOverride'] = $AppVersionOverride }
    if ($PSBoundParameters.ContainsKey('WindowsDirectory')) { $script:CampusTestHooks['WindowsDirectory'] = $WindowsDirectory }
}

function Reset-CampusInstallTestHooks {
    [CmdletBinding()]
    param()
    $script:CampusTestHooks['TaskProvider'] = $null
    $script:CampusTestHooks['RunRegistryProvider'] = $null
    $script:CampusTestHooks['UninstallRegistryProvider'] = $null
    $script:CampusTestHooks['StartupDirectory'] = ''
    $script:CampusTestHooks['ProcessInspector'] = $null
    $script:CampusTestHooks['AfterCopyFaultHook'] = $null
    $script:CampusTestHooks['CopyFaultHook'] = $null
    $script:CampusTestHooks['UninstallFaultHook'] = $null
    $script:CampusTestHooks['FreeSpaceBytesOverride'] = $null
    $script:CampusTestHooks['AppVersionOverride'] = ''
    $script:CampusTestHooks['WindowsDirectory'] = ''
}

function Get-CampusAppVersion {
    param([string]$RootPath = '')
    if (-not [string]::IsNullOrWhiteSpace([string]$script:CampusTestHooks['AppVersionOverride'])) {
        return ([string]$script:CampusTestHooks['AppVersionOverride']).Trim()
    }
    $probeRoot = if (-not [string]::IsNullOrWhiteSpace($RootPath)) { $RootPath } else { $PSScriptRoot }
    if (-not [string]::IsNullOrWhiteSpace($probeRoot)) {
        try {
            $trayExe = Join-Path $probeRoot 'Tray\CampusTray.exe'
            if ([IO.File]::Exists($trayExe) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $trayExe))) {
                $pv = ([string][Diagnostics.FileVersionInfo]::GetVersionInfo($trayExe).ProductVersion).Trim()
                if ($pv -cmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z') {
                    return $pv
                }
            }
        } catch { }
    }
    return '1.0.24'
}

function Get-CampusDedicatedFolderName {
    return 'AHU-Campus-Helper-Windows'
}

function Get-CampusMockStateDir {
    $raw = [Environment]::GetEnvironmentVariable('CAMPUS_INSTALL_MOCK_STATE_DIR')
    if ([string]::IsNullOrWhiteSpace($raw)) { return '' }
    try {
        $full = [IO.Path]::GetFullPath($raw.Trim().Trim('"'))
        if (-not [IO.Directory]::Exists($full)) {
            New-Item -ItemType Directory -Path $full -Force | Out-Null
        }
        return $full.TrimEnd('\', '/')
    } catch {
        return ''
    }
}

function Read-CampusMockStore {
    param([Parameter(Mandatory)][string]$StoreFileName)
    $mockDir = Get-CampusMockStateDir
    if ([string]::IsNullOrWhiteSpace($mockDir)) { return @{} }
    $file = Join-Path $mockDir $StoreFileName
    if (-not [IO.File]::Exists($file)) { return @{} }
    try {
        $raw = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        $table = @{}
        if ($null -ne $parsed) {
            foreach ($prop in $parsed.PSObject.Properties) {
                $table[$prop.Name] = $prop.Value
            }
        }
        return $table
    } catch {
        return @{}
    }
}

function Write-CampusMockStore {
    param([Parameter(Mandatory)][string]$StoreFileName, [Parameter(Mandatory)][hashtable]$Table)
    $mockDir = Get-CampusMockStateDir
    if ([string]::IsNullOrWhiteSpace($mockDir)) { return }
    $file = Join-Path $mockDir $StoreFileName
    $json = '{}'
    if ($Table.Count -gt 0) {
        $ordered = [ordered]@{}
        foreach ($k in ($Table.Keys | Sort-Object)) {
            $ordered[[string]$k] = $Table[$k]
        }
        $json = $ordered | ConvertTo-Json -Depth 8
    }
    $tmp = $file + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
    [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
    try {
        if ([IO.File]::Exists($file)) {
            [IO.File]::Replace($tmp, $file, [NullString]::Value)
        } else {
            [IO.File]::Move($tmp, $file)
        }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function New-CampusInstallException {
    param(
        [Parameter(Mandatory)][string]$Code,
        [Parameter(Mandatory)][string]$Message,
        [Exception]$InnerException = $null
    )
    $ex = if ($null -ne $InnerException) {
        [InvalidOperationException]::new($Message, $InnerException)
    } else {
        [InvalidOperationException]::new($Message)
    }
    $ex.Data['CampusErrorCode'] = $Code
    return $ex
}

function Get-CampusInstallErrorCode {
    param($ErrorOrException)
    $ex = if ($ErrorOrException -is [Management.Automation.ErrorRecord]) {
        $ErrorOrException.Exception
    } elseif ($ErrorOrException -is [Exception]) {
        $ErrorOrException
    } else { $null }
    while ($null -ne $ex) {
        if ($null -ne $ex.Data -and $ex.Data.Contains('CampusErrorCode') -and -not [string]::IsNullOrWhiteSpace([string]$ex.Data['CampusErrorCode'])) {
            return [string]$ex.Data['CampusErrorCode']
        }
        $ex = $ex.InnerException
    }
    return ''
}

function Get-CampusPayloadRelativeFiles {
    return @(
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
}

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

    if (-not [IO.Directory]::Exists($Path)) { throw (New-CampusInstallException -Code 'INVALID_PATH' -Message ('目录不存在：' + $Path)) }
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

    try {
        $dirInfo = [IO.DirectoryInfo]::new($Path)
        $aclExt = 'System.IO.FileSystemAclExtensions' -as [Type]
        if ($null -ne $aclExt) {
            [System.IO.FileSystemAclExtensions]::SetAccessControl($dirInfo, $acl)
        } else {
            [IO.Directory]::SetAccessControl($Path, $acl)
        }
    } catch [UnauthorizedAccessException] {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法设置安装目录访问权限（拒绝访问）：' + $Path + '。请确认当前登录的 Windows 用户拥有该目录的完全控制权限，且该目录未由管理员或其他账户独占创建后重试。') -InnerException $_.Exception)
    }

    if (-not (Test-CampusDirectoryAclCompliant -Path $Path)) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('安装目录权限校验未通过：' + $Path + '。请检查当前用户目录权限后重试。'))
    }
}

function Resolve-CampusNormalizedPath {
    param([string]$PathValue)
    if ([string]::IsNullOrWhiteSpace($PathValue)) { return $null }
    try {
        $trimmed = $PathValue.Trim().Trim('"').Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { return $null }
        $expanded = [Environment]::ExpandEnvironmentVariables($trimmed)
        if ([string]::IsNullOrWhiteSpace($expanded)) { return $null }
        if ($expanded.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) { return $null }
        if (-not [IO.Path]::IsPathRooted($expanded)) { return $null }
        if ($expanded -notmatch '^([A-Za-z]:[\\/]|\\\\[^\\/]+[\\/][^\\/]+)') { return $null }
        $full = [IO.Path]::GetFullPath($expanded)
        $rootPart = [IO.Path]::GetPathRoot($full)
        if (-not [string]::IsNullOrEmpty($rootPart) -and [string]::Equals($full, $rootPart, [StringComparison]::OrdinalIgnoreCase)) {
            return $full
        }
        return $full.TrimEnd('\', '/')
    } catch {
        return $null
    }
}

function Resolve-CampusStrictRootedPath {
    param(
        [string]$PathValue,
        [string[]]$AllowedEnvVars = @()
    )
    if ([string]::IsNullOrWhiteSpace($PathValue)) { return $null }
    $trimmed = $PathValue.Trim()
    if ($trimmed.StartsWith('"') -or $trimmed.EndsWith('"')) {
        if ($trimmed.Length -lt 2 -or -not $trimmed.StartsWith('"') -or -not $trimmed.EndsWith('"')) { return $null }
        $trimmed = $trimmed.Substring(1, $trimmed.Length - 2).Trim()
        if ($trimmed.Contains('"')) { return $null }
    }
    if ([string]::IsNullOrWhiteSpace($trimmed)) { return $null }
    if ($trimmed -match '[\x00-\x1f]') { return $null }
    if ($trimmed -match '(^|[\\/])\.\.([\\/]|$)') { return $null }

    $expanded = $trimmed
    if ($trimmed.Contains('%')) {
        if ($trimmed -match '^%([^%]+)%([\\/].*)$') {
            $varName = $Matches[1]
            $rest = $Matches[2]
            $allowed = $false
            foreach ($a in $AllowedEnvVars) {
                if ([string]::Equals($a, $varName, [StringComparison]::OrdinalIgnoreCase)) { $allowed = $true; break }
            }
            if (-not $allowed) { return $null }
            $varVal = [Environment]::GetEnvironmentVariable($varName)
            if ([string]::IsNullOrWhiteSpace($varVal)) { return $null }
            $expanded = $varVal.TrimEnd('\', '/') + $rest
        } else {
            return $null
        }
    }
    if ($expanded.Contains('%')) { return $null }
    if ($expanded -match '(^|[\\/])\.\.([\\/]|$)') { return $null }
    if ($expanded.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) { return $null }
    if ($expanded -notmatch '^([A-Za-z]:[\\/]|\\\\[^\\/]+[\\/][^\\/]+)') { return $null }
    try {
        $full = [IO.Path]::GetFullPath($expanded)
        $rootPart = [IO.Path]::GetPathRoot($full)
        if (-not [string]::IsNullOrEmpty($rootPart) -and [string]::Equals($full, $rootPart, [StringComparison]::OrdinalIgnoreCase)) {
            return $full
        }
        return $full.TrimEnd('\', '/')
    } catch {
        return $null
    }
}

function Split-CampusWindowsCommandLine {
    param([string]$CommandLine)
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $null }
    if ($CommandLine -match '[\x00\r\n]') { return $null }

    $tokens = [Collections.Generic.List[string]]::new()
    $sb = [Text.StringBuilder]::new()
    $inQuotes = $false
    $hasToken = $false
    $len = $CommandLine.Length
    $i = 0

    while ($i -lt $len) {
        $ch = $CommandLine[$i]
        if ($ch -eq '\') {
            $bsCount = 0
            while ($i -lt $len -and $CommandLine[$i] -eq '\') {
                $bsCount++
                $i++
            }
            if ($i -lt $len -and $CommandLine[$i] -eq '"') {
                $hasToken = $true
                $pairs = [int][Math]::Floor($bsCount / 2)
                if ($pairs -gt 0) { [void]$sb.Append('\', $pairs) }
                if (($bsCount % 2) -eq 0) {
                    $inQuotes = -not $inQuotes
                } else {
                    [void]$sb.Append('"')
                }
                $i++
            } else {
                $hasToken = $true
                [void]$sb.Append('\', $bsCount)
            }
            continue
        }
        if ($ch -eq '"') {
            $hasToken = $true
            $inQuotes = -not $inQuotes
            $i++
            continue
        }
        if (-not $inQuotes -and ($ch -eq ' ' -or $ch -eq "`t")) {
            if ($hasToken) {
                $tokens.Add($sb.ToString())
                [void]$sb.Clear()
                $hasToken = $false
            }
            $i++
            continue
        }
        $hasToken = $true
        [void]$sb.Append($ch)
        $i++
    }

    if ($inQuotes) { return $null }
    if ($hasToken) { $tokens.Add($sb.ToString()) }
    if ($tokens.Count -eq 0) { return $null }
    return ,$tokens.ToArray()
}

function Resolve-CampusAccountSidDefault {
    param([string]$AccountOrSid)
    if ([string]::IsNullOrWhiteSpace($AccountOrSid)) {
        return [pscustomobject]@{ Status = 'NotFound'; Sid = '' }
    }
    $trimmed = $AccountOrSid.Trim()
    if ($trimmed -match '^S-1-\d+(-\d+)+$') {
        try {
            $sidObj = [Security.Principal.SecurityIdentifier]::new($trimmed)
            if ([string]::Equals($sidObj.Value, $trimmed, [StringComparison]::OrdinalIgnoreCase)) {
                return [pscustomobject]@{ Status = 'Resolved'; Sid = $sidObj.Value }
            }
            return [pscustomobject]@{ Status = 'NotFound'; Sid = '' }
        } catch {
            return [pscustomobject]@{ Status = 'NotFound'; Sid = '' }
        }
    }
    try {
        $nt = if ($trimmed -match '^([^\\]+)\\([^\\]+)$') {
            [Security.Principal.NTAccount]::new($Matches[1], $Matches[2])
        } else {
            [Security.Principal.NTAccount]::new($trimmed)
        }
        $translated = $nt.Translate([Security.Principal.SecurityIdentifier])
        return [pscustomobject]@{ Status = 'Resolved'; Sid = $translated.Value }
    } catch {
        $ex = $_.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
            $ex = $ex.InnerException
        }
        if ($ex -is [Security.Principal.IdentityNotMappedException]) {
            return [pscustomobject]@{ Status = 'NotFound'; Sid = '' }
        }
        return [pscustomobject]@{ Status = 'Error'; Sid = '' }
    }
}

function Get-CampusCurrentIdentityContext {
    $current = [Security.Principal.WindowsIdentity]::GetCurrent()
    $currentSid = [string]$current.User.Value
    $currentName = [string]$current.Name
    $machineName = [string][Environment]::MachineName
    if ([string]::IsNullOrWhiteSpace($machineName) -and -not [string]::IsNullOrWhiteSpace($env:COMPUTERNAME)) {
        $machineName = [string]$env:COMPUTERNAME
    }
    $currentAuthority = ''
    if ($currentName -match '^([^\\]+)\\[^\\]+$') {
        $currentAuthority = $Matches[1]
    }
    $ipDomain = ''
    try {
        $ipDomain = [string]([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().DomainName)
    } catch { $ipDomain = '' }

    $authSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $authList = [Collections.Generic.List[string]]::new()
    foreach ($candidate in @($machineName, $currentAuthority, [string]$env:USERDOMAIN, [string]$env:USERDNSDOMAIN, $ipDomain)) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            $clean = $candidate.Trim().Trim('.')
            if (-not [string]::IsNullOrWhiteSpace($clean) -and $authSet.Add($clean)) {
                $authList.Add($clean)
            }
        }
    }
    return [pscustomobject]@{
        CurrentSid = $currentSid
        CurrentName = $currentName
        CurrentAuthority = $currentAuthority
        MachineName = $machineName
        CandidateAuthorities = $authList.ToArray()
    }
}

function Test-CampusTaskNameValid {
    param([string]$TaskName)
    if ([string]::IsNullOrWhiteSpace($TaskName)) { return $false }
    if ($TaskName.Trim() -cne $TaskName) { return $false }
    if ($TaskName -match '[\x00-\x1f\\/:*?"<>|\[\]]') { return $false }
    return $true
}

function Test-CampusTaskPathValid {
    param([string]$TaskPath)
    if ([string]::IsNullOrEmpty($TaskPath)) { return $false }
    if ($TaskPath -ceq '\') { return $true }
    if (-not $TaskPath.StartsWith('\') -or -not $TaskPath.EndsWith('\')) { return $false }
    if ($TaskPath -match '[\x00-\x1f/:*?"<>|\[\]]' -or $TaskPath.Contains('\\')) { return $false }
    return $true
}

function Get-CampusAllowedPowerShell51Paths {
    param([string]$WindowsDirectory = '')
    $winDir = if (-not [string]::IsNullOrWhiteSpace($WindowsDirectory)) {
        $WindowsDirectory
    } elseif (-not [string]::IsNullOrWhiteSpace([string]$script:CampusTestHooks['WindowsDirectory'])) {
        [string]$script:CampusTestHooks['WindowsDirectory']
    } elseif (-not [string]::IsNullOrWhiteSpace($env:WINDIR)) {
        $env:WINDIR
    } else {
        [Environment]::GetFolderPath('Windows')
    }
    $normWin = Resolve-CampusNormalizedPath $winDir
    if ([string]::IsNullOrWhiteSpace($normWin)) { return @() }
    return @(
        [IO.Path]::GetFullPath((Join-Path $normWin 'System32\WindowsPowerShell\v1.0\powershell.exe')),
        [IO.Path]::GetFullPath((Join-Path $normWin 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'))
    )
}

function Test-CampusTaskPrincipalOwned {
    [CmdletBinding()]
    param(
        $Principal,
        $IdentityContext = $null,
        [scriptblock]$SidResolver = $null
    )
    if ($null -eq $Principal) { return $false }
    if ($null -ne $Principal.PSObject.Properties['GroupId'] -and -not [string]::IsNullOrWhiteSpace([string]$Principal.GroupId)) {
        return $false
    }
    if ($null -ne $Principal.PSObject.Properties['LogonType']) {
        $lt = [string]$Principal.LogonType
        if ($lt -in @('Group', 'ServiceAccount')) { return $false }
    }
    if ($null -ne $Principal.PSObject.Properties['RunLevel']) {
        $rl = [string]$Principal.RunLevel
        if ([string]::Equals($rl, 'Highest', [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    if ($null -eq $Principal.PSObject.Properties['UserId']) { return $false }
    $rawUserId = ([string]$Principal.UserId).Trim()
    if ([string]::IsNullOrWhiteSpace($rawUserId) -or $rawUserId -match '[\x00-\x1f]') { return $false }

    $ctx = if ($null -ne $IdentityContext) { $IdentityContext } else { Get-CampusCurrentIdentityContext }
    if ([string]::IsNullOrWhiteSpace([string]$ctx.CurrentSid)) { return $false }
    $resolver = if ($null -ne $SidResolver) { $SidResolver } else { { param($acct) Resolve-CampusAccountSidDefault $acct } }

    # 1. Explicit SID string
    if ($rawUserId -match '^S-1-\d+(-\d+)+$') {
        $sidRes = & $resolver $rawUserId
        return ($sidRes.Status -eq 'Resolved' -and [string]::Equals([string]$sidRes.Sid, [string]$ctx.CurrentSid, [StringComparison]::OrdinalIgnoreCase))
    }

    # 2. Machine-qualified or domain-qualified account (AUTHORITY\Account)
    if ($rawUserId.Contains('\')) {
        if ($rawUserId.Contains('@')) { return $false }
        $parts = $rawUserId -split '\\'
        if ($parts.Count -ne 2) { return $false }
        $authority = $parts[0].Trim()
        $account = $parts[1].Trim()
        if ([string]::IsNullOrWhiteSpace($authority) -or [string]::IsNullOrWhiteSpace($account)) { return $false }
        if ($authority -eq '.') {
            if ([string]::IsNullOrWhiteSpace([string]$ctx.MachineName)) { return $false }
            $authority = [string]$ctx.MachineName
        }
        $qRes = & $resolver ($authority + '\' + $account)
        return ($qRes.Status -eq 'Resolved' -and [string]::Equals([string]$qRes.Sid, [string]$ctx.CurrentSid, [StringComparison]::OrdinalIgnoreCase))
    }

    # 3. UPN account (user@domain)
    if ($rawUserId.Contains('@')) {
        $parts = $rawUserId -split '@'
        if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) {
            return $false
        }
        $uRes = & $resolver $rawUserId
        return ($uRes.Status -eq 'Resolved' -and [string]::Equals([string]$uRes.Sid, [string]$ctx.CurrentSid, [StringComparison]::OrdinalIgnoreCase))
    }

    # 4. Unqualified short username (e.g. "Gary" or "zs"):
    # Never compare trailing account name substrings. Resolve actual SIDs across unqualified
    # and all known authorities, failing closed on lookup errors or cross-domain SID collisions.
    $unqRes = & $resolver $rawUserId
    if ($unqRes.Status -ne 'Resolved' -or -not [string]::Equals([string]$unqRes.Sid, [string]$ctx.CurrentSid, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $distinctSids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    [void]$distinctSids.Add([string]$unqRes.Sid)
    $explicitAuthorityMatched = $false

    $authorities = @()
    if ($null -ne $ctx.PSObject.Properties['CandidateAuthorities'] -and $null -ne $ctx.CandidateAuthorities) {
        $authorities = @($ctx.CandidateAuthorities)
    } else {
        foreach ($cand in @([string]$ctx.MachineName, [string]$ctx.CurrentAuthority)) {
            if (-not [string]::IsNullOrWhiteSpace($cand)) { $authorities += $cand }
        }
    }

    foreach ($auth in $authorities) {
        if ([string]::IsNullOrWhiteSpace([string]$auth)) { continue }
        $authRes = & $resolver (([string]$auth).Trim() + '\' + $rawUserId)
        if ($authRes.Status -eq 'Error') {
            return $false
        }
        if ($authRes.Status -eq 'Resolved') {
            [void]$distinctSids.Add([string]$authRes.Sid)
            if ([string]::Equals([string]$authRes.Sid, [string]$ctx.CurrentSid, [StringComparison]::OrdinalIgnoreCase)) {
                $explicitAuthorityMatched = $true
            }
        }
    }

    if (-not $explicitAuthorityMatched) { return $false }
    if ($distinctSids.Count -ne 1) { return $false }
    return $true
}

function Test-CampusTaskActionOwned {
    [CmdletBinding()]
    param(
        $Action,
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [string]$WindowsDirectory = ''
    )
    if ($null -eq $Action -or [string]::IsNullOrWhiteSpace($NormalizedRoot)) { return $false }
    if ($null -ne $Action.PSObject.Properties['CimClass'] -and $null -ne $Action.CimClass) {
        $className = [string]$Action.CimClass.CimClassName
        if (-not [string]::IsNullOrWhiteSpace($className) -and $className -cne 'MSFT_TaskExecAction') {
            return $false
        }
    }

    if ($null -ne $Action.PSObject.Properties['WorkingDirectory'] -and -not [string]::IsNullOrWhiteSpace([string]$Action.WorkingDirectory)) {
        $normWd = Resolve-CampusStrictRootedPath ([string]$Action.WorkingDirectory) -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
        if ([string]::IsNullOrWhiteSpace($normWd) -or -not [string]::Equals($normWd, $NormalizedRoot, [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    if ($null -eq $Action.PSObject.Properties['Execute']) { return $false }
    $normExec = Resolve-CampusStrictRootedPath ([string]$Action.Execute) -AllowedEnvVars @('SystemRoot', 'WINDIR')
    if ([string]::IsNullOrWhiteSpace($normExec)) { return $false }
    $allowedInterpreters = @(Get-CampusAllowedPowerShell51Paths -WindowsDirectory $WindowsDirectory)
    $interpreterMatched = $false
    foreach ($allowedExe in $allowedInterpreters) {
        if ([string]::Equals($normExec, $allowedExe, [StringComparison]::OrdinalIgnoreCase)) {
            $interpreterMatched = $true
            break
        }
    }
    if (-not $interpreterMatched) { return $false }

    if ($null -eq $Action.PSObject.Properties['Arguments']) { return $false }
    $tokens = Split-CampusWindowsCommandLine ([string]$Action.Arguments)
    if ($null -eq $tokens -or $tokens.Count -lt 2) { return $false }

    if (-not [string]::Equals($tokens[$tokens.Count - 2], '-File', [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    $normScript = Resolve-CampusStrictRootedPath $tokens[$tokens.Count - 1] -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
    $expectedLogin = Join-Path $NormalizedRoot 'Login.ps1'
    if ([string]::IsNullOrWhiteSpace($normScript) -or -not [string]::Equals($normScript, $expectedLogin, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $seenSwitches = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $idx = 0
    $preEnd = $tokens.Count - 2
    while ($idx -lt $preEnd) {
        $sw = $tokens[$idx]
        if ([string]::Equals($sw, '-NoProfile', [StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($sw, '-NonInteractive', [StringComparison]::OrdinalIgnoreCase)) {
            if (-not $seenSwitches.Add($sw.ToLowerInvariant())) { return $false }
            $idx++
        } elseif ([string]::Equals($sw, '-ExecutionPolicy', [StringComparison]::OrdinalIgnoreCase)) {
            if (-not $seenSwitches.Add('-executionpolicy') -or ($idx + 1) -ge $preEnd) { return $false }
            if (-not [string]::Equals($tokens[$idx + 1], 'Bypass', [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $idx += 2
        } elseif ([string]::Equals($sw, '-WindowStyle', [StringComparison]::OrdinalIgnoreCase)) {
            if (-not $seenSwitches.Add('-windowstyle') -or ($idx + 1) -ge $preEnd) { return $false }
            if (-not [string]::Equals($tokens[$idx + 1], 'Hidden', [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $idx += 2
        } else {
            return $false
        }
    }

    return $true
}

function Test-CampusTaskDefinition {
    [CmdletBinding()]
    param(
        $Task,
        [string]$ExpectedRoot,
        [string]$ExpectedTaskPath = '\',
        [string]$ExpectedTaskName = '',
        $IdentityContext = $null,
        [scriptblock]$SidResolver = $null,
        [string]$WindowsDirectory = ''
    )
    if ($null -eq $Task -or [string]::IsNullOrWhiteSpace($ExpectedRoot)) { return $false }
    if (-not (Test-CampusTaskPathValid $ExpectedTaskPath)) { return $false }
    $normRoot = Resolve-CampusStrictRootedPath $ExpectedRoot -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
    if ([string]::IsNullOrWhiteSpace($normRoot)) { return $false }

    if ($null -eq $Task.PSObject.Properties['TaskPath']) { return $false }
    $actualTaskPath = [string]$Task.TaskPath
    if (-not [string]::Equals($actualTaskPath, $ExpectedTaskPath, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedTaskName)) {
        if (-not (Test-CampusTaskNameValid $ExpectedTaskName)) { return $false }
        if ($null -eq $Task.PSObject.Properties['TaskName']) { return $false }
        if (-not [string]::Equals([string]$Task.TaskName, $ExpectedTaskName, [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    if ($null -eq $Task.PSObject.Properties['Principal'] -or $null -eq $Task.Principal) { return $false }
    if (-not (Test-CampusTaskPrincipalOwned -Principal $Task.Principal -IdentityContext $IdentityContext -SidResolver $SidResolver)) {
        return $false
    }

    if ($null -eq $Task.PSObject.Properties['Actions'] -or $null -eq $Task.Actions) { return $false }
    $actions = @($Task.Actions)
    if ($actions.Count -ne 1 -or $null -eq $actions[0]) { return $false }

    return (Test-CampusTaskActionOwned -Action $actions[0] -NormalizedRoot $normRoot -WindowsDirectory $WindowsDirectory)
}

function Invoke-CampusTaskQuery {
    param([string]$TaskName, [string]$TaskPath = '\')
    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        return (& $provider.GetTask $TaskName $TaskPath)
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        if ($store.ContainsKey($key) -and $null -ne $store[$key]) {
            return [pscustomobject]@{ QueryFailed = $false; ErrorMessage = ''; Tasks = @($store[$key]) }
        }
        return [pscustomobject]@{ QueryFailed = $false; ErrorMessage = ''; Tasks = @() }
    }
    $taskErr = @()
    $raw = @(Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue -ErrorVariable taskErr)
    foreach ($err in $taskErr) {
        $cat = if ($null -ne $err.CategoryInfo) { $err.CategoryInfo.Category } else { [Management.Automation.ErrorCategory]::NotSpecified }
        $msg = [string]$err.Exception.Message
        $isNotFound = ($cat -eq [Management.Automation.ErrorCategory]::ObjectNotFound) -or
            ($msg -match '0x80070002|No MSFT_ScheduledTask|找不到|cannot find')
        if (-not $isNotFound) {
            return [pscustomobject]@{ QueryFailed = $true; ErrorMessage = $msg; Tasks = @() }
        }
    }
    return [pscustomobject]@{ QueryFailed = $false; ErrorMessage = ''; Tasks = @($raw | Where-Object { $null -ne $_ }) }
}

function Invoke-CampusTaskExportXml {
    param([string]$TaskName, [string]$TaskPath = '\')
    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        return [string](& $provider.ExportTask $TaskName $TaskPath)
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        if (-not $store.ContainsKey($key)) { return '' }
        return ('CAMPUS_MOCK_TASK_JSON:' + ($store[$key] | ConvertTo-Json -Depth 6 -Compress))
    }
    return ([string]((Export-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName) -join [Environment]::NewLine))
}

function Invoke-CampusTaskDisable {
    param([string]$TaskName, [string]$TaskPath = '\')
    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        & $provider.DisableTask $TaskName $TaskPath | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        if ($store.ContainsKey($key) -and $null -ne $store[$key]) {
            if ($null -eq $store[$key].PSObject.Properties['Settings'] -or $null -eq $store[$key].Settings) {
                $store[$key] | Add-Member -NotePropertyName 'Settings' -NotePropertyValue ([pscustomobject]@{ Enabled = 'False' }) -Force
            } else {
                $store[$key].Settings.Enabled = 'False'
            }
            Write-CampusMockStore 'scheduled-tasks.json' $store
        }
        return
    }
    Disable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName | Out-Null
}

function Invoke-CampusTaskEnable {
    param([string]$TaskName, [string]$TaskPath = '\')
    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        & $provider.EnableTask $TaskName $TaskPath | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        if ($store.ContainsKey($key) -and $null -ne $store[$key]) {
            if ($null -eq $store[$key].PSObject.Properties['Settings'] -or $null -eq $store[$key].Settings) {
                $store[$key] | Add-Member -NotePropertyName 'Settings' -NotePropertyValue ([pscustomobject]@{ Enabled = 'True' }) -Force
            } else {
                $store[$key].Settings.Enabled = 'True'
            }
            Write-CampusMockStore 'scheduled-tasks.json' $store
        }
        return
    }
    Enable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName | Out-Null
}

function Invoke-CampusTaskUnregister {
    param([string]$TaskName, [string]$TaskPath = '\', [switch]$IgnoreErrors)
    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        try { & $provider.UnregisterTask $TaskName $TaskPath | Out-Null }
        catch { if (-not $IgnoreErrors) { throw } }
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        if ($store.ContainsKey($key)) {
            $store.Remove($key)
            Write-CampusMockStore 'scheduled-tasks.json' $store
        } elseif (-not $IgnoreErrors) {
            throw ('Mock scheduled task not found: ' + $TaskPath + $TaskName)
        }
        return
    }
    if ($IgnoreErrors) {
        Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    } else {
        Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Confirm:$false | Out-Null
    }
}

function Invoke-CampusTaskRegisterXml {
    param([string]$TaskName, [string]$TaskPath = '\', [Parameter(Mandatory)][string]$Xml)
    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        & $provider.RegisterTaskXml $TaskName $TaskPath $Xml | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        $jsonPayload = if ($Xml.StartsWith('CAMPUS_MOCK_TASK_JSON:')) { $Xml.Substring('CAMPUS_MOCK_TASK_JSON:'.Length) } else { $Xml }
        $store[$key] = ($jsonPayload | ConvertFrom-Json -ErrorAction Stop)
        Write-CampusMockStore 'scheduled-tasks.json' $store
        return
    }
    Register-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Xml $Xml -Force | Out-Null
}

function Test-CampusTaskOwned {
    [CmdletBinding()]
    param(
        [string]$TaskName = 'CampusAutoLogin',
        [string]$ExpectedRoot = '',
        [string]$TaskPath = '\',
        $IdentityContext = $null,
        [scriptblock]$SidResolver = $null
    )
    if (-not (Test-CampusTaskNameValid $TaskName) -or -not (Test-CampusTaskPathValid $TaskPath)) {
        return [pscustomobject]@{ Exists = $true; Owned = $false; Task = $null; Reason = 'InvalidTaskIdentifier' }
    }
    $normRoot = Resolve-CampusStrictRootedPath $ExpectedRoot -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        return [pscustomobject]@{ Exists = $true; Owned = $false; Task = $null; Reason = 'InvalidExpectedRoot' }
    }
    $query = Invoke-CampusTaskQuery -TaskName $TaskName -TaskPath $TaskPath
    if ($query.QueryFailed) {
        return [pscustomobject]@{ Exists = $true; Owned = $false; Task = $null; Reason = ('TaskQueryFailed: ' + $query.ErrorMessage) }
    }
    $tasks = @($query.Tasks)
    if ($tasks.Count -eq 0) {
        return [pscustomobject]@{ Exists = $false; Owned = $false; Task = $null; Reason = 'NotFound' }
    }
    if ($tasks.Count -gt 1) {
        return [pscustomobject]@{ Exists = $true; Owned = $false; Task = $null; Reason = 'MultipleTasksMatched' }
    }
    $task = $tasks[0]
    $owned = Test-CampusTaskDefinition -Task $task -ExpectedRoot $normRoot -ExpectedTaskPath $TaskPath -ExpectedTaskName $TaskName -IdentityContext $IdentityContext -SidResolver $SidResolver
    return [pscustomobject]@{
        Exists = $true
        Owned = [bool]$owned
        Task = $task
        Reason = $(if ($owned) { 'Owned' } else { 'UnownedDefinition' })
    }
}

function Set-CampusLoginTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$TaskName = 'CampusAutoLogin',
        [string]$TaskPath = '\',
        [string]$AlsoOwnedRootPath = ''
    )
    if (-not (Test-CampusTaskNameValid $TaskName) -or -not (Test-CampusTaskPathValid $TaskPath)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('计划任务名称或路径无效：' + $TaskPath + $TaskName))
    }
    $normRoot = Resolve-CampusStrictRootedPath $RootPath -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('安装根目录路径无效：' + $RootPath))
    }
    $ownership = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath $TaskPath
    $isOwned = (-not $ownership.Exists) -or $ownership.Owned
    if (-not $isOwned -and -not [string]::IsNullOrWhiteSpace($AlsoOwnedRootPath)) {
        $altOwnership = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $AlsoOwnedRootPath -TaskPath $TaskPath
        $isOwned = [bool]$altOwnership.Owned
    }
    if (-not $isOwned) {
        throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('计划任务“' + $TaskPath + $TaskName + '”已存在，但其所属用户、任务路径、解释器或脚本参数无法确认为当前安装（' + $normRoot + '）所有，已拒绝覆盖以保护现有系统配置。'))
    }
    $scriptPath = Join-Path $normRoot 'Login.ps1'
    $winDir = if (-not [string]::IsNullOrWhiteSpace([string]$script:CampusTestHooks['WindowsDirectory'])) {
        [string]$script:CampusTestHooks['WindowsDirectory']
    } elseif (-not [string]::IsNullOrWhiteSpace($env:WINDIR)) {
        $env:WINDIR
    } else {
        [Environment]::GetFolderPath('Windows')
    }
    $powerShell = [IO.Path]::GetFullPath((Join-Path $winDir 'System32\WindowsPowerShell\v1.0\powershell.exe'))
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptPath + '"'
    $currentUserName = [Security.Principal.WindowsIdentity]::GetCurrent().Name

    $provider = $script:CampusTestHooks['TaskProvider']
    if ($null -ne $provider) {
        & $provider.RegisterTask $TaskName $TaskPath $powerShell $arguments $currentUserName | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'scheduled-tasks.json'
        $key = ($TaskPath + $TaskName).ToLowerInvariant()
        $store[$key] = [pscustomobject]@{
            TaskPath = $TaskPath
            TaskName = $TaskName
            Principal = [pscustomobject]@{ UserId = $currentUserName; GroupId = ''; RunLevel = 'Limited'; LogonType = 'Interactive' }
            Actions = @([pscustomobject]@{ Execute = $powerShell; Arguments = $arguments; WorkingDirectory = '' })
            Settings = [pscustomobject]@{ Enabled = 'True' }
        }
        Write-CampusMockStore 'scheduled-tasks.json' $store
        return
    }

    try {
        $action = New-ScheduledTaskAction -Execute $powerShell -Argument $arguments
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUserName
        $trigger.Delay = 'PT5S'
        $principal = New-ScheduledTaskPrincipal -UserId $currentUserName -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden
        Register-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    } catch {
        $ex = $_.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) { $ex = $ex.InnerException }
        if ($ex -is [UnauthorizedAccessException]) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('注册登录计划任务“' + $TaskName + '”被拒绝访问。若系统中存在由管理员创建的同名高权限任务，请先在“任务计划程序”中核实处理后重试。') -InnerException $ex)
        }
        throw
    }
}

function Invoke-CampusRunValueGet {
    param([string]$RunValueName)
    $provider = $script:CampusTestHooks['RunRegistryProvider']
    if ($null -ne $provider) {
        return (& $provider.GetValue $RunValueName)
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'run-registry.json'
        if ($store.ContainsKey($RunValueName) -and $null -ne $store[$RunValueName]) {
            return [pscustomobject]@{ Exists = $true; Value = [string]$store[$RunValueName] }
        }
        return [pscustomobject]@{ Exists = $false; Value = $null }
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (-not (Test-Path -LiteralPath $runKey)) {
        return [pscustomobject]@{ Exists = $false; Value = $null }
    }
    $runProp = Get-ItemProperty -LiteralPath $runKey -Name $RunValueName -ErrorAction SilentlyContinue
    if ($null -eq $runProp -or $null -eq $runProp.PSObject.Properties[$RunValueName]) {
        return [pscustomobject]@{ Exists = $false; Value = $null }
    }
    return [pscustomobject]@{ Exists = $true; Value = [string]$runProp.$RunValueName }
}

function Invoke-CampusRunValueSet {
    param([string]$RunValueName, [string]$Value)
    $provider = $script:CampusTestHooks['RunRegistryProvider']
    if ($null -ne $provider) {
        & $provider.SetValue $RunValueName $Value | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'run-registry.json'
        $store[$RunValueName] = [string]$Value
        Write-CampusMockStore 'run-registry.json' $store
        return
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (-not (Test-Path -LiteralPath $runKey)) { New-Item -Path $runKey -Force | Out-Null }
    Set-ItemProperty -LiteralPath $runKey -Name $RunValueName -Value $Value
}

function Invoke-CampusRunValueRemove {
    param([string]$RunValueName)
    $provider = $script:CampusTestHooks['RunRegistryProvider']
    if ($null -ne $provider) {
        & $provider.RemoveValue $RunValueName | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'run-registry.json'
        if ($store.ContainsKey($RunValueName)) {
            $store.Remove($RunValueName)
            Write-CampusMockStore 'run-registry.json' $store
        }
        return
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path -LiteralPath $runKey) {
        Remove-ItemProperty -LiteralPath $runKey -Name $RunValueName -ErrorAction SilentlyContinue
    }
}

function Get-CampusStartupShortcutPath {
    $overrideDir = [string]$script:CampusTestHooks['StartupDirectory']
    if (-not [string]::IsNullOrWhiteSpace($overrideDir)) {
        return (Join-Path $overrideDir 'CampusAutoLogin.lnk')
    }
    $mockDir = Get-CampusMockStateDir
    if (-not [string]::IsNullOrWhiteSpace($mockDir)) {
        $mockStartup = Join-Path $mockDir 'Startup'
        return (Join-Path $mockStartup 'CampusAutoLogin.lnk')
    }
    $startupDir = [Environment]::GetFolderPath('Startup')
    if ([string]::IsNullOrWhiteSpace($startupDir)) { return '' }
    return (Join-Path $startupDir 'CampusAutoLogin.lnk')
}

function Get-CampusPowerShellEntryScript {
    param([string]$CommandLine)
    $tokens = Split-CampusWindowsCommandLine $CommandLine
    if ($null -eq $tokens -or $tokens.Count -lt 2) { return $null }

    $i = 1
    while ($i -lt $tokens.Count) {
        $tok = $tokens[$i]
        if ([string]::IsNullOrWhiteSpace($tok)) { $i++; continue }
        if ($tok -imatch '^[-/](Command|c|EncodedCommand|e|ec)$') {
            return $null
        }
        if ($tok -imatch '^[-/](NoProfile|nop|NonInteractive|noni|NoLogo|nol|NoExit|noe|STA|MTA|ImportSystemModules)$') {
            $i++
            continue
        }
        if ($tok -imatch '^[-/](ExecutionPolicy|ep|ex|WindowStyle|w|InputFormat|if|OutputFormat|of|ConfigurationName|config|Version|v|WorkingDirectory|wd)$') {
            if (($i + 1) -ge $tokens.Count) { return $null }
            $i += 2
            continue
        }
        if ($tok -imatch '^[-/](File|f)$') {
            if (($i + 1) -ge $tokens.Count) { return $null }
            return (Resolve-CampusNormalizedPath $tokens[$i + 1])
        }
        if ($tok.StartsWith('-')) {
            return $null
        }
        return (Resolve-CampusNormalizedPath $tok)
    }
    return $null
}

function Get-CampusUserRootScopedKernelName {
    param(
        [Parameter(Mandatory)][string]$Component,
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [string]$UserSid = ''
    )
    $sid = if (-not [string]::IsNullOrWhiteSpace($UserSid)) {
        $UserSid.Trim()
    } else {
        [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    }
    $raw = $sid.ToLowerInvariant() + '|' + $NormalizedRoot.TrimEnd('\').ToLowerInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($raw))
        $hex = [BitConverter]::ToString($bytes).Replace('-', '').Substring(0, 24)
        return ('Local\AHUCampusHelper-' + $Component + '-' + $hex)
    } finally {
        $sha.Dispose()
    }
}

function New-CampusCurrentUserMutex {
    param([Parameter(Mandatory)][string]$Name)
    try {
        $winId = [Security.Principal.WindowsIdentity]::GetCurrent()
        if ($null -ne $winId -and $null -ne $winId.User) {
            $createdNew = $false
            $sec = [Security.AccessControl.MutexSecurity]::new()
            $rule = [Security.AccessControl.MutexAccessRule]::new(
                $winId.User,
                [Security.AccessControl.MutexRights]::FullControl,
                [Security.AccessControl.AccessControlType]::Allow)
            $sec.AddAccessRule($rule)
            return [Threading.Mutex]::new($false, $Name, [ref]$createdNew, $sec)
        }
    } catch { }
    return [Threading.Mutex]::new($false, $Name)
}

function Get-CampusCleanPs51ModulePath {
    $winDir = [Environment]::GetFolderPath('Windows')
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $pf = [Environment]::GetFolderPath('ProgramFiles')
    return [string]::Join([IO.Path]::PathSeparator, [string[]]@(
        [IO.Path]::Combine($docs, 'WindowsPowerShell\Modules'),
        [IO.Path]::Combine($pf, 'WindowsPowerShell\Modules'),
        [IO.Path]::Combine($winDir, 'System32\WindowsPowerShell\v1.0\Modules')
    ))
}

function Send-CampusProcessWindowClose {
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return $false }
    if (-not ('AHU.CampusNetwork.InstallWindowCloser' -as [Type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace AHU.CampusNetwork {
    public static class InstallWindowCloser {
        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
        [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
        public static int PostCloseToProcess(int targetPid) {
            int sent = 0;
            uint want = (uint)targetPid;
            EnumWindows((hWnd, lParam) => {
                uint pid;
                GetWindowThreadProcessId(hWnd, out pid);
                if (pid == want) {
                    if (PostMessage(hWnd, 0x0010, IntPtr.Zero, IntPtr.Zero)) sent++;
                }
                return true;
            }, IntPtr.Zero);
            return sent;
        }
    }
}
'@
    }
    try {
        return ([AHU.CampusNetwork.InstallWindowCloser]::PostCloseToProcess($ProcessId) -gt 0)
    } catch {
        return $false
    }
}

function Get-CampusRawProcessCandidates {
    $inspector = $script:CampusTestHooks['ProcessInspector']
    if ($null -ne $inspector) {
        return @(& $inspector)
    }

    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $currentSessionId = -1
    try { $currentSessionId = [int](Get-Process -Id $PID -ErrorAction Stop).SessionId } catch { $currentSessionId = -1 }
    $filter = "Name = 'CampusTray.exe' OR Name = 'CampusPortal.exe' OR Name = 'powershell.exe' OR Name = 'pwsh.exe' OR Name = 'msedgewebview2.exe'"
    $cimList = @(Get-CimInstance -ClassName Win32_Process -Filter $filter -ErrorAction SilentlyContinue)
    $results = [Collections.Generic.List[object]]::new()

    foreach ($cim in $cimList) {
        if ($null -eq $cim) { continue }
        $procId = [int]$cim.ProcessId
        if ($procId -le 0 -or $procId -eq $PID) { continue }

        $live = Get-Process -Id $procId -ErrorAction SilentlyContinue
        if ($null -eq $live) { continue }

        $execRaw = [string]$cim.ExecutablePath
        $cmdRaw = [string]$cim.CommandLine
        $parentPid = 0
        if ($null -ne $cim.PSObject.Properties['ParentProcessId'] -and $null -ne $cim.ParentProcessId) {
            try { $parentPid = [int]$cim.ParentProcessId } catch { $parentPid = 0 }
        }
        $procSessionId = -1
        if ($null -ne $cim.PSObject.Properties['SessionId'] -and $null -ne $cim.SessionId) {
            try { $procSessionId = [int]$cim.SessionId } catch { $procSessionId = -1 }
        } elseif ($null -ne $live) {
            try { $procSessionId = [int]$live.SessionId } catch { $procSessionId = -1 }
        }
        $cimStartUtc = $null
        if ($null -ne $cim.CreationDate -and $cim.CreationDate -is [DateTime]) {
            $cimStartUtc = $cim.CreationDate.ToUniversalTime()
        }

        $liveStartUtc = $null
        $accessDenied = $false
        try {
            $liveStartUtc = $live.StartTime.ToUniversalTime()
        } catch {
            $win32Ex = if ($_.Exception -is [ComponentModel.Win32Exception]) {
                $_.Exception
            } elseif ($_.Exception.InnerException -is [ComponentModel.Win32Exception]) {
                $_.Exception.InnerException
            } else { $null }
            if ($null -ne $win32Ex -and $win32Ex.NativeErrorCode -eq 5) {
                $accessDenied = $true
            }
        }

        if ([string]::IsNullOrWhiteSpace($execRaw) -and -not $accessDenied) {
            try { $execRaw = [string]$live.MainModule.FileName } catch { }
        }

        if ($null -ne $cimStartUtc -and $null -ne $liveStartUtc) {
            if ([Math]::Abs(($liveStartUtc - $cimStartUtc).TotalSeconds) -ge 2.0) {
                continue
            }
        }
        $startUtc = if ($null -ne $liveStartUtc) { $liveStartUtc } else { $cimStartUtc }

        $results.Add([pscustomobject]@{
            ProcessId = $procId
            ParentProcessId = $parentPid
            SessionId = $procSessionId
            CurrentSessionId = $currentSessionId
            Name = [string]$cim.Name
            ExecutablePath = $execRaw
            CommandLine = $cmdRaw
            StartUtc = $startUtc
            AccessDenied = $accessDenied
            CimObject = $cim
            OwnerSid = ''
            OwnerResolved = $false
            CurrentSid = $currentSid
        })
    }
    return $results.ToArray()
}

function Resolve-CampusCandidateOwnerSid {
    param($Candidate)
    if ($Candidate.OwnerResolved) { return }
    $Candidate.OwnerResolved = $true
    if (-not [string]::IsNullOrWhiteSpace([string]$Candidate.OwnerSid)) { return }
    if ($null -eq $Candidate.CimObject) { return }
    try {
        $ownerRes = Invoke-CimMethod -InputObject $Candidate.CimObject -MethodName GetOwnerSid -ErrorAction Stop
        if ($null -ne $ownerRes) {
            if ([int]$ownerRes.ReturnValue -eq 0 -and -not [string]::IsNullOrWhiteSpace([string]$ownerRes.Sid)) {
                $Candidate.OwnerSid = [string]$ownerRes.Sid
            } elseif ([int]$ownerRes.ReturnValue -eq 2) {
                $Candidate.AccessDenied = $true
            }
        }
    } catch { }
}

function Test-CampusCandidateStillAlive {
    param($Candidate)
    if ($null -eq $Candidate) { return $false }
    if ($null -ne $Candidate.PSObject.Properties['MockAlive']) {
        return [bool]$Candidate.MockAlive
    }
    $liveNow = Get-Process -Id ([int]$Candidate.ProcessId) -ErrorAction SilentlyContinue
    if ($null -eq $liveNow) { return $false }
    try {
        if ($liveNow.HasExited) { return $false }
    } catch { }
    return $true
}

function Get-CampusWebView2UserDataDirFromCommandLine {
    param([string]$CommandLine)
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return '' }
    $tokens = Split-CampusWindowsCommandLine $CommandLine
    if ($null -eq $tokens -or $tokens.Count -eq 0) { return '' }
    for ($i = 0; $i -lt $tokens.Count; $i++) {
        $tok = [string]$tokens[$i]
        if ($tok.StartsWith('--user-data-dir=', [StringComparison]::OrdinalIgnoreCase)) {
            $rawVal = $tok.Substring(16).Trim().Trim('"')
            return (Resolve-CampusNormalizedPath $rawVal)
        }
        if ([string]::Equals($tok, '--user-data-dir', [StringComparison]::OrdinalIgnoreCase) -and ($i + 1) -lt $tokens.Count) {
            return (Resolve-CampusNormalizedPath ([string]$tokens[$i + 1]))
        }
    }
    return ''
}

function Get-CampusWebView2HostExeFromCommandLine {
    param([string]$CommandLine)
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return '' }
    $tokens = Split-CampusWindowsCommandLine $CommandLine
    if ($null -eq $tokens -or $tokens.Count -eq 0) { return '' }
    for ($i = 0; $i -lt $tokens.Count; $i++) {
        $tok = [string]$tokens[$i]
        if ($tok.StartsWith('--webview-exe-name=', [StringComparison]::OrdinalIgnoreCase)) {
            return ($tok.Substring(19).Trim().Trim('"'))
        }
        if ([string]::Equals($tok, '--webview-exe-name', [StringComparison]::OrdinalIgnoreCase) -and ($i + 1) -lt $tokens.Count) {
            return (([string]$tokens[$i + 1]).Trim().Trim('"'))
        }
    }
    return ''
}

function Get-CampusOwnedProcesses {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootPath)

    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('安装目录路径无效：' + $RootPath))
    }

    $expectedTrayExe = Join-Path $normRoot 'Tray\CampusTray.exe'
    $expectedPortalExe = Join-Path $normRoot 'bin\CampusPortal.exe'
    $expectedCacheRoot = Join-Path $normRoot 'cache'
    $expectedWorkerScript = Join-Path $normRoot 'Worker.ps1'
    $otherRuntimeScripts = @(
        (Join-Path $normRoot 'Login.ps1'),
        (Join-Path $normRoot 'Invoke-CampusAuthentication.ps1'),
        (Join-Path $normRoot 'Set-CampusCredential.ps1'),
        (Join-Path $normRoot 'Get-CampusNetworkStatus.ps1'),
        (Join-Path $normRoot 'Test-CampusProductionRoute.ps1')
    )
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

    $trayList = [Collections.Generic.List[object]]::new()
    $workerList = [Collections.Generic.List[object]]::new()
    $scriptList = [Collections.Generic.List[object]]::new()
    $portalList = [Collections.Generic.List[object]]::new()
    $webView2List = [Collections.Generic.List[object]]::new()

    $candidates = @(Get-CampusRawProcessCandidates)
    foreach ($cand in $candidates) {
        if ([int]$cand.ProcessId -eq $PID) { continue }
        $procName = [string]$cand.Name
        $normExec = Resolve-CampusNormalizedPath ([string]$cand.ExecutablePath)

        # Tier 1: CampusTray.exe
        if ([string]::Equals($procName, 'CampusTray.exe', [StringComparison]::OrdinalIgnoreCase)) {
            if ([string]::IsNullOrWhiteSpace($normExec)) { continue }
            if (-not [string]::Equals($normExec, $expectedTrayExe, [StringComparison]::OrdinalIgnoreCase)) { continue }
            if (-not [string]::IsNullOrWhiteSpace([string]$cand.CommandLine)) {
                $cmdTokens = Split-CampusWindowsCommandLine ([string]$cand.CommandLine)
                if ($null -ne $cmdTokens -and $cmdTokens.Count -ge 1) {
                    $tok0Norm = Resolve-CampusNormalizedPath $cmdTokens[0]
                    if (-not [string]::IsNullOrWhiteSpace($tok0Norm) -and -not [string]::Equals($tok0Norm, $expectedTrayExe, [StringComparison]::OrdinalIgnoreCase)) {
                        continue
                    }
                }
            }
            Resolve-CampusCandidateOwnerSid $cand
            if (-not (Test-CampusCandidateStillAlive $cand)) { continue }
            if ($cand.AccessDenied -or [string]::IsNullOrWhiteSpace([string]$cand.OwnerSid)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到当前安装目录的托盘程序（' + $expectedTrayExe + '，PID ' + $cand.ProcessId + '）正以管理员/高权限运行或拒绝访问，普通权限安装程序无法自动将其关闭。请先在任务栏右下角右键“校园网助手”图标选择“退出并停止自动连接”（或在任务管理器中结束该高权限进程），然后重新运行安装程序。'))
            }
            if (-not [string]::Equals([string]$cand.OwnerSid, $currentSid, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到当前安装目录的托盘程序（' + $expectedTrayExe + '，PID ' + $cand.ProcessId + '）正由其他 Windows 用户会话运行，无法自动停止。请先从对应账户退出该程序后重试。'))
            }
            if ($null -eq $cand.StartUtc) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法核验托盘进程（PID ' + $cand.ProcessId + '）的启动时间身份，为避免误杀已中止操作。请手动退出校园网助手后重试。'))
            }
            $trayList.Add([pscustomobject]@{
                Role = 'Tray'
                ProcessId = [int]$cand.ProcessId
                ExecutablePath = $normExec
                EntryPath = $normExec
                StartUtc = [DateTime]$cand.StartUtc
                OwnerSid = [string]$cand.OwnerSid
            })
            continue
        }

        # Tier 3: bin\CampusPortal.exe (standalone WebView2 authentication helper)
        if ([string]::Equals($procName, 'CampusPortal.exe', [StringComparison]::OrdinalIgnoreCase)) {
            if ([string]::IsNullOrWhiteSpace($normExec)) { continue }
            if (-not [string]::Equals($normExec, $expectedPortalExe, [StringComparison]::OrdinalIgnoreCase)) { continue }
            if (-not [string]::IsNullOrWhiteSpace([string]$cand.CommandLine)) {
                $cmdTokens = Split-CampusWindowsCommandLine ([string]$cand.CommandLine)
                if ($null -ne $cmdTokens -and $cmdTokens.Count -ge 1) {
                    $tok0Norm = Resolve-CampusNormalizedPath $cmdTokens[0]
                    if (-not [string]::IsNullOrWhiteSpace($tok0Norm) -and -not [string]::Equals($tok0Norm, $expectedPortalExe, [StringComparison]::OrdinalIgnoreCase)) {
                        continue
                    }
                }
            }
            Resolve-CampusCandidateOwnerSid $cand
            if (-not (Test-CampusCandidateStillAlive $cand)) { continue }
            if ($cand.AccessDenied -or [string]::IsNullOrWhiteSpace([string]$cand.OwnerSid)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到当前安装目录的校园网认证辅助程序（' + $expectedPortalExe + '，PID ' + $cand.ProcessId + '）正以管理员/高权限运行或拒绝访问。请等待本次认证结束或在任务管理器中关闭该高权限进程后重试。'))
            }
            if (-not [string]::Equals([string]$cand.OwnerSid, $currentSid, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到当前安装目录的校园网认证辅助程序（' + $expectedPortalExe + '，PID ' + $cand.ProcessId + '）正由其他 Windows 用户运行，请先退出后重试。'))
            }
            if ($null -eq $cand.StartUtc) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法核验认证辅助进程（PID ' + $cand.ProcessId + '）的启动时间身份，为避免误杀已中止操作。请稍后重试。'))
            }
            $portalList.Add([pscustomobject]@{
                Role = 'Portal'
                ProcessId = [int]$cand.ProcessId
                ExecutablePath = $normExec
                EntryPath = $normExec
                StartUtc = [DateTime]$cand.StartUtc
                OwnerSid = [string]$cand.OwnerSid
            })
            continue
        }

        # Tier 2: powershell.exe / pwsh.exe running an actual runtime script entrypoint of $normRoot
        if ($procName -in @('powershell.exe', 'pwsh.exe')) {
            if ([string]::IsNullOrWhiteSpace($normExec)) { continue }
            $exeLeaf = [IO.Path]::GetFileName($normExec)
            if ($exeLeaf -notin @('powershell.exe', 'pwsh.exe')) { continue }
            if ([string]::IsNullOrWhiteSpace([string]$cand.CommandLine)) { continue }

            $entryScript = Get-CampusPowerShellEntryScript ([string]$cand.CommandLine)
            if ([string]::IsNullOrWhiteSpace($entryScript)) { continue }

            $isWorker = [string]::Equals($entryScript, $expectedWorkerScript, [StringComparison]::OrdinalIgnoreCase)
            $isOtherRuntime = $false
            if (-not $isWorker) {
                foreach ($rtPath in $otherRuntimeScripts) {
                    if ([string]::Equals($entryScript, $rtPath, [StringComparison]::OrdinalIgnoreCase)) {
                        $isOtherRuntime = $true
                        break
                    }
                }
            }
            if (-not $isWorker -and -not $isOtherRuntime) { continue }

            Resolve-CampusCandidateOwnerSid $cand
            if (-not (Test-CampusCandidateStillAlive $cand)) { continue }
            if ($cand.AccessDenied -or [string]::IsNullOrWhiteSpace([string]$cand.OwnerSid)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到校园网助手后台脚本进程（' + $entryScript + '，PID ' + $cand.ProcessId + '）正以管理员/高权限运行或拒绝访问。请先关闭该高权限进程后重新运行安装程序。'))
            }
            if (-not [string]::Equals([string]$cand.OwnerSid, $currentSid, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到校园网助手后台脚本进程（' + $entryScript + '，PID ' + $cand.ProcessId + '）正由其他 Windows 用户运行，请先退出后重试。'))
            }
            if ($null -eq $cand.StartUtc) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法核验后台脚本进程（PID ' + $cand.ProcessId + '）的启动时间身份，为避免误杀已中止操作。'))
            }

            $infoObj = [pscustomobject]@{
                Role = $(if ($isWorker) { 'Worker' } else { 'RuntimeScript' })
                ProcessId = [int]$cand.ProcessId
                ExecutablePath = $normExec
                EntryPath = $entryScript
                StartUtc = [DateTime]$cand.StartUtc
                OwnerSid = [string]$cand.OwnerSid
            }
            if ($isWorker) { $workerList.Add($infoObj) } else { $scriptList.Add($infoObj) }
            continue
        }

        # Tier 4: msedgewebview2.exe child processes strictly bound to $normRoot\cache\<w-12hex|AHU-Web-32hex>[\EBWebView] with positive CampusPortal provenance
        if ([string]::Equals($procName, 'msedgewebview2.exe', [StringComparison]::OrdinalIgnoreCase)) {
            if (-not [string]::IsNullOrWhiteSpace($normExec) -and
                (-not [string]::Equals([IO.Path]::GetFileName($normExec), 'msedgewebview2.exe', [StringComparison]::OrdinalIgnoreCase))) {
                continue
            }
            if ([string]::IsNullOrWhiteSpace([string]$cand.CommandLine)) { continue }

            $wvHostRaw = Get-CampusWebView2HostExeFromCommandLine ([string]$cand.CommandLine)
            $hasExplicitCampusHost = $false
            if (-not [string]::IsNullOrWhiteSpace($wvHostRaw)) {
                $wvHostLeaf = [IO.Path]::GetFileName($wvHostRaw)
                if (-not [string]::Equals($wvHostLeaf, 'CampusPortal.exe', [StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
                $hasExplicitCampusHost = $true
            }

            $wvDirRaw = Get-CampusWebView2UserDataDirFromCommandLine ([string]$cand.CommandLine)
            if ([string]::IsNullOrWhiteSpace($wvDirRaw)) { continue }
            $wvDir = Resolve-CampusNormalizedPath $wvDirRaw
            if ([string]::IsNullOrWhiteSpace($wvDir)) { continue }
            $cachePrefix = $expectedCacheRoot.TrimEnd('\', '/') + '\'
            if (-not $wvDir.StartsWith($cachePrefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $relAfterCache = (($wvDir.Substring($cachePrefix.Length) -replace '/', '\').Trim('\'))
            if ([string]::IsNullOrWhiteSpace($relAfterCache)) { continue }
            $relSegs = @($relAfterCache -split '\\')
            if ($relSegs.Count -lt 1 -or $relSegs.Count -gt 2) { continue }
            $wvProfileSeg = $relSegs[0]
            if ([string]::IsNullOrWhiteSpace($wvProfileSeg) -or ($wvProfileSeg -notmatch '^(?i)(w-[0-9a-f]{12}|AHU-Web-[0-9a-f]{32})$')) {
                continue
            }
            if ($relSegs.Count -eq 2 -and (-not [string]::Equals($relSegs[1], 'EBWebView', [StringComparison]::OrdinalIgnoreCase))) {
                continue
            }
            if (Test-CampusItemIsReparsePoint -LiteralPath $expectedCacheRoot) { continue }
            $wvProfileRoot = Join-Path $expectedCacheRoot $wvProfileSeg
            if (Test-CampusItemIsReparsePoint -LiteralPath $wvProfileRoot) { continue }
            if ($relSegs.Count -eq 2 -and (Test-CampusItemIsReparsePoint -LiteralPath $wvDir)) { continue }

            # Verify session marker if present: invalid/corrupt or foreign marker immediately disqualifies ownership
            $wvMarkerPath = Join-Path $wvProfileRoot '.campus-webview2-session.json'
            $hasValidSessionMarker = $false
            if ([IO.File]::Exists($wvMarkerPath) -or [IO.Directory]::Exists($wvMarkerPath)) {
                if (-not (Test-CampusWebView2SessionMarkerOwned -MarkerPath $wvMarkerPath)) {
                    continue
                }
                $hasValidSessionMarker = $true
            }

            # Check whether ParentProcessId positively resolves to this installation's CampusPortal.exe (or rejects a live foreign host)
            $hasVerifiedCampusParent = $false
            if ($null -ne $cand.PSObject.Properties['ParentProcessId'] -and [int]$cand.ParentProcessId -gt 0) {
                $parentPid = [int]$cand.ParentProcessId
                foreach ($pCand in $candidates) {
                    if ([int]$pCand.ProcessId -eq $parentPid -and [string]::Equals([string]$pCand.Name, 'CampusPortal.exe', [StringComparison]::OrdinalIgnoreCase)) {
                        $pExecNorm = Resolve-CampusNormalizedPath ([string]$pCand.ExecutablePath)
                        if ([string]::Equals($pExecNorm, $expectedPortalExe, [StringComparison]::OrdinalIgnoreCase)) {
                            if ($null -eq $cand.StartUtc -or $null -eq $pCand.StartUtc -or ([DateTime]$pCand.StartUtc) -le ([DateTime]$cand.StartUtc).AddSeconds(2)) {
                                $hasVerifiedCampusParent = $true
                            }
                        }
                        break
                    }
                }
                if ((-not $hasVerifiedCampusParent) -and (-not $hasExplicitCampusHost)) {
                    try {
                        $parentLive = Get-Process -Id $parentPid -ErrorAction SilentlyContinue
                        if ($null -ne $parentLive) {
                            $pStartUtc = $parentLive.StartTime.ToUniversalTime()
                            if ($null -eq $cand.StartUtc -or $pStartUtc -le ([DateTime]$cand.StartUtc).AddSeconds(2)) {
                                $pName = [string]$parentLive.ProcessName
                                if ([string]::Equals($pName, 'CampusPortal', [StringComparison]::OrdinalIgnoreCase)) {
                                    $livePathNorm = ''
                                    try { $livePathNorm = Resolve-CampusNormalizedPath ([string]$parentLive.Path) } catch { $livePathNorm = '' }
                                    if ([string]::Equals($livePathNorm, $expectedPortalExe, [StringComparison]::OrdinalIgnoreCase)) {
                                        $hasVerifiedCampusParent = $true
                                    }
                                } elseif ($pName -notin @('msedgewebview2', 'powershell', 'pwsh', 'cmd', 'explorer')) {
                                    continue
                                }
                            }
                        }
                    } catch { }
                }
            }

            Resolve-CampusCandidateOwnerSid $cand
            if (-not (Test-CampusCandidateStillAlive $cand)) { continue }
            if ($cand.AccessDenied -or [string]::IsNullOrWhiteSpace([string]$cand.OwnerSid)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到当前安装目录认证缓存的 WebView2 子进程（PID ' + $cand.ProcessId + '）正以管理员/高权限运行或拒绝访问。请先退出相关高权限进程后重试。'))
            }
            if (-not [string]::Equals([string]$cand.OwnerSid, $currentSid, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到当前安装目录认证缓存的 WebView2 子进程（PID ' + $cand.ProcessId + '）正由其他 Windows 用户运行，请先退出后重试。'))
            }
            if ($null -ne $cand.PSObject.Properties['SessionId'] -and $null -ne $cand.PSObject.Properties['CurrentSessionId'] -and
                [int]$cand.SessionId -ge 0 -and [int]$cand.CurrentSessionId -ge 0 -and ([int]$cand.SessionId -ne [int]$cand.CurrentSessionId)) {
                continue
            }

            # Require positive Campus provenance (explicit CampusPortal host arg, valid CampusPortal session marker, or verified CampusPortal parent)
            if (-not ($hasExplicitCampusHost -or $hasValidSessionMarker -or $hasVerifiedCampusParent)) {
                continue
            }

            if ($null -eq $cand.StartUtc) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法核验 WebView2 认证子进程（PID ' + $cand.ProcessId + '）的启动时间身份，为避免误杀已中止操作。'))
            }
            $webView2List.Add([pscustomobject]@{
                Role = 'WebView2'
                ProcessId = [int]$cand.ProcessId
                ExecutablePath = $normExec
                EntryPath = $wvDir
                StartUtc = [DateTime]$cand.StartUtc
                OwnerSid = [string]$cand.OwnerSid
            })
        }
    }

    return [pscustomobject]@{
        NormalizedRoot = $normRoot
        Tray = $trayList.ToArray()
        Worker = $workerList.ToArray()
        RuntimeScripts = $scriptList.ToArray()
        Portal = $portalList.ToArray()
        WebView2 = $webView2List.ToArray()
        WebView2Count = $webView2List.Count
        TotalCount = ($trayList.Count + $workerList.Count + $scriptList.Count + $portalList.Count)
    }
}

function Test-CampusVerifiedProcessAlive {
    param($OwnedEntry)
    if ($null -eq $OwnedEntry) { return $false }
    $p = Get-Process -Id ([int]$OwnedEntry.ProcessId) -ErrorAction SilentlyContinue
    if ($null -eq $p) { return $false }
    try {
        if ($p.HasExited) { return $false }
        $liveStart = $p.StartTime.ToUniversalTime()
        if ([Math]::Abs(($liveStart - ([DateTime]$OwnedEntry.StartUtc)).TotalSeconds) -ge 2.0) {
            return $false
        }
        return $true
    } catch {
        $win32Ex = if ($_.Exception -is [ComponentModel.Win32Exception]) {
            $_.Exception
        } elseif ($_.Exception.InnerException -is [ComponentModel.Win32Exception]) {
            $_.Exception.InnerException
        } else { $null }
        if ($null -ne $win32Ex -and $win32Ex.NativeErrorCode -eq 5) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法访问校园网助手进程（' + $OwnedEntry.EntryPath + '，PID ' + $OwnedEntry.ProcessId + '：拒绝访问）。请先退出该高权限进程后重新运行安装程序。') -InnerException $win32Ex)
        }
        return $false
    }
}

function Stop-CampusProcessGroupVerified {
    param(
        [object[]]$Entries,
        [int]$GracefulWaitMs,
        [int]$KillWaitMs,
        [System.Collections.Generic.List[object]]$StoppedSequence
    )
    $active = @($Entries | Where-Object { $null -ne $_ })
    if ($active.Count -eq 0) { return }

    $graceDeadline = [DateTime]::UtcNow.AddMilliseconds([Math]::Max(0, $GracefulWaitMs))
    $recordedIds = [Collections.Generic.HashSet[int]]::new()

    while ([DateTime]::UtcNow -lt $graceDeadline) {
        $anyAlive = $false
        foreach ($entry in $active) {
            if (Test-CampusVerifiedProcessAlive $entry) {
                $anyAlive = $true
            } elseif ($recordedIds.Add([int]$entry.ProcessId)) {
                $StoppedSequence.Add([pscustomobject]@{
                    Role = [string]$entry.Role
                    ProcessId = [int]$entry.ProcessId
                    EntryPath = [string]$entry.EntryPath
                    Graceful = $true
                    ExitedUtc = [DateTime]::UtcNow
                })
            }
        }
        if (-not $anyAlive) { return }
        Start-Sleep -Milliseconds 50
    }

    foreach ($entry in $active) {
        if (-not (Test-CampusVerifiedProcessAlive $entry)) {
            if ($recordedIds.Add([int]$entry.ProcessId)) {
                $StoppedSequence.Add([pscustomobject]@{
                    Role = [string]$entry.Role
                    ProcessId = [int]$entry.ProcessId
                    EntryPath = [string]$entry.EntryPath
                    Graceful = $true
                    ExitedUtc = [DateTime]::UtcNow
                })
            }
            continue
        }

        $proc = Get-Process -Id ([int]$entry.ProcessId) -ErrorAction SilentlyContinue
        if ($null -ne $proc) {
            try {
                if (-not $proc.HasExited) {
                    $checkStart = $proc.StartTime.ToUniversalTime()
                    if ([Math]::Abs(($checkStart - ([DateTime]$entry.StartUtc)).TotalSeconds) -lt 2.0) {
                        $proc.Kill()
                    }
                }
            } catch {
                $win32Ex = if ($_.Exception -is [ComponentModel.Win32Exception]) {
                    $_.Exception
                } elseif ($_.Exception.InnerException -is [ComponentModel.Win32Exception]) {
                    $_.Exception.InnerException
                } else { $null }
                if ($null -ne $win32Ex -and $win32Ex.NativeErrorCode -eq 5) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('结束校园网助手进程被拒绝访问（' + $entry.EntryPath + '，PID ' + $entry.ProcessId + '）。请先在托盘右键选择“退出并停止自动连接”或以管理员权限关闭该进程后重试。') -InnerException $win32Ex)
                }
            }
        }

        $killDeadline = [DateTime]::UtcNow.AddMilliseconds([Math]::Max(500, $KillWaitMs))
        while ([DateTime]::UtcNow -lt $killDeadline -and (Test-CampusVerifiedProcessAlive $entry)) {
            Start-Sleep -Milliseconds 50
        }
        if (Test-CampusVerifiedProcessAlive $entry) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('校园网助手进程未能在限定时间内退出（' + $entry.EntryPath + '，PID ' + $entry.ProcessId + '）。请右键任务栏右下角“校园网助手”图标选择“退出并停止自动连接”，或在任务管理器中结束该进程后再试。'))
        }
        if ($recordedIds.Add([int]$entry.ProcessId)) {
            $StoppedSequence.Add([pscustomobject]@{
                Role = [string]$entry.Role
                ProcessId = [int]$entry.ProcessId
                EntryPath = [string]$entry.EntryPath
                Graceful = $false
                ExitedUtc = [DateTime]::UtcNow
            })
        }
    }
}

function Send-CampusGracefulWorkerStop {
    param([Parameter(Mandatory)][string]$NormalizedRoot)
    $statePath = Join-Path $NormalizedRoot 'worker-state.json'
    $commandPath = Join-Path $NormalizedRoot 'command.json'
    if (-not [IO.File]::Exists($statePath) -or -not [IO.Directory]::Exists($NormalizedRoot)) { return $false }

    try {
        $rawState = $null
        for ($try = 0; $try -lt 6; $try++) {
            try {
                $fs = [IO.File]::Open($statePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                try {
                    $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
                    try { $rawState = $sr.ReadToEnd() } finally { $sr.Dispose() }
                } finally { $fs.Dispose() }
                break
            } catch [IO.IOException] { Start-Sleep -Milliseconds 25 }
        }
        if ([string]::IsNullOrWhiteSpace($rawState)) { return $false }
        $stateObj = $rawState | ConvertFrom-Json -ErrorAction Stop
        $instId = if ($null -ne $stateObj.PSObject.Properties['instanceId']) { [string]$stateObj.instanceId } else { '' }
        if ([string]::IsNullOrWhiteSpace($instId)) { return $false }

        $nowUtc = [DateTime]::UtcNow
        $stopPayload = [ordered]@{
            schemaVersion = 1
            commandId = [Guid]::NewGuid().ToString('N')
            action = 'Stop'
            issuedUtc = $nowUtc.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            expiresUtc = $nowUtc.AddSeconds(30).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            targetInstanceId = $instId
        } | ConvertTo-Json -Depth 4

        $tmpCmd = Join-Path $NormalizedRoot ('.stp-' + [Guid]::NewGuid().ToString('N').Substring(0, 10) + '.tmp')
        [IO.File]::WriteAllText($tmpCmd, $stopPayload, [Text.UTF8Encoding]::new($false))
        try {
            if ([IO.File]::Exists($commandPath)) {
                [IO.File]::Replace($tmpCmd, $commandPath, [NullString]::Value)
            } else {
                [IO.File]::Move($tmpCmd, $commandPath)
            }
        } finally {
            if ([IO.File]::Exists($tmpCmd)) { try { [IO.File]::Delete($tmpCmd) } catch { } }
        }

        $fullCmdPath = [IO.Path]::GetFullPath($commandPath).TrimEnd('\').ToLowerInvariant()
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $suffix = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fullCmdPath))).Replace('-', '').Substring(0, 24)
            $sigName = 'Local\AHUCampusHelper-CommandSignal-' + $suffix
            $sigHandle = $null
            if ([Threading.EventWaitHandle]::TryOpenExisting($sigName, [ref]$sigHandle)) {
                try { $null = $sigHandle.Set() } finally { $sigHandle.Dispose() }
            }
        } finally { $sha.Dispose() }
        return $true
    } catch {
        return $false
    }
}

function Send-CampusGracefulTrayExit {
    param([Parameter(Mandatory)][string]$NormalizedRoot)
    $signaled = $false
    $exitEventName = Get-CampusUserRootScopedKernelName -Component 'TrayExit' -NormalizedRoot $NormalizedRoot
    $handle = $null
    try {
        if ([Threading.EventWaitHandle]::TryOpenExisting($exitEventName, [ref]$handle)) {
            try {
                $null = $handle.Set()
                $signaled = $true
            } finally {
                $handle.Dispose()
            }
        }
    } catch { }
    return $signaled
}

function Stop-CampusOwnedProcesses {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [int]$TrayGracefulWaitMs = 2000,
        [int]$WorkerGracefulWaitMs = 3500,
        [int]$PortalGracefulWaitMs = 1200,
        [int]$KillWaitMs = 5000
    )

    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('安装目录路径无效：' + $RootPath))
    }

    $stoppedSeq = [Collections.Generic.List[object]]::new()
    $hadTray = $false
    $hadWorker = $false
    $hadPortal = $false

    for ($pass = 0; $pass -lt 2; $pass++) {
        # Step 1: Strictly stop Tray (CampusTray.exe) FIRST so MonitorWorker can never respawn Worker.ps1
        $scan1 = Get-CampusOwnedProcesses -RootPath $normRoot
        if ($scan1.Tray.Count -gt 0) {
            $hadTray = $true
            $signaledTray = Send-CampusGracefulTrayExit -NormalizedRoot $normRoot
            if (-not $signaledTray) {
                foreach ($t in $scan1.Tray) {
                    $null = Send-CampusProcessWindowClose -ProcessId ([int]$t.ProcessId)
                }
            }
            $trayWait = if ($signaledTray) { $TrayGracefulWaitMs } else { [Math]::Min($TrayGracefulWaitMs, 700) }
            Stop-CampusProcessGroupVerified -Entries $scan1.Tray -GracefulWaitMs $trayWait -KillWaitMs $KillWaitMs -StoppedSequence $stoppedSeq
        }

        # Step 2: Strictly stop Worker.ps1 (and any owned one-shot runtime PowerShell scripts) SECOND so nothing can spawn CampusPortal.exe
        $scan2 = Get-CampusOwnedProcesses -RootPath $normRoot
        if ($scan2.Worker.Count -gt 0) {
            $hadWorker = $true
            $sentStop = Send-CampusGracefulWorkerStop -NormalizedRoot $normRoot
            $wWait = if ($sentStop) { $WorkerGracefulWaitMs } else { [Math]::Min($WorkerGracefulWaitMs, 700) }
            Stop-CampusProcessGroupVerified -Entries $scan2.Worker -GracefulWaitMs $wWait -KillWaitMs $KillWaitMs -StoppedSequence $stoppedSeq
        }
        if ($scan2.RuntimeScripts.Count -gt 0) {
            Stop-CampusProcessGroupVerified -Entries $scan2.RuntimeScripts -GracefulWaitMs 800 -KillWaitMs $KillWaitMs -StoppedSequence $stoppedSeq
        }

        # Step 3: Strictly stop bin\CampusPortal.exe THIRD
        $scan3 = Get-CampusOwnedProcesses -RootPath $normRoot
        if ($scan3.Portal.Count -gt 0) {
            $hadPortal = $true
            foreach ($pt in $scan3.Portal) {
                $null = Send-CampusProcessWindowClose -ProcessId ([int]$pt.ProcessId)
            }
            Stop-CampusProcessGroupVerified -Entries $scan3.Portal -GracefulWaitMs $PortalGracefulWaitMs -KillWaitMs $KillWaitMs -StoppedSequence $stoppedSeq
        }

        # Step 4: Wait for and drain any lingering msedgewebview2.exe child processes exclusively bound to $normRoot\cache\*
        $scanWv = Get-CampusOwnedProcesses -RootPath $normRoot
        if ($null -ne $scanWv.PSObject.Properties['WebView2'] -and @($scanWv.WebView2).Count -gt 0) {
            Stop-CampusProcessGroupVerified -Entries $scanWv.WebView2 -GracefulWaitMs 1500 -KillWaitMs $KillWaitMs -StoppedSequence $stoppedSeq
        }

        $verifyScan = Get-CampusOwnedProcesses -RootPath $normRoot
        $wvRem = if ($null -ne $verifyScan.PSObject.Properties['WebView2Count']) { [int]$verifyScan.WebView2Count } else { 0 }
        if ($verifyScan.TotalCount -eq 0 -and $wvRem -eq 0) { break }
        if ($pass -eq 1 -and ($verifyScan.TotalCount -gt 0 -or $wvRem -gt 0)) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('校园网助手仍有运行中的进程未能停止（目录：' + $normRoot + '）。请在任务栏右下角右键托盘图标选择“退出并停止自动连接”后重新运行安装或卸载程序。'))
        }
    }

    return [pscustomobject]@{
        NormalizedRoot = $normRoot
        HadTrayRunning = $hadTray
        HadWorkerRunning = $hadWorker
        HadPortalRunning = $hadPortal
        StoppedCount = $stoppedSeq.Count
        StoppedSequence = $stoppedSeq.ToArray()
    }
}

function Test-CampusDirectoryWriteProbe {
    param([Parameter(Mandatory)][string]$DirectoryPath)
    if (-not [IO.Directory]::Exists($DirectoryPath)) { return }
    $dirItem = Get-Item -LiteralPath $DirectoryPath -Force -ErrorAction Stop
    if (($dirItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('目标目录包含不受支持的符号链接或重解析点，已拒绝写入：' + $DirectoryPath))
    }
    $probe = Join-Path $DirectoryPath ('.wp-' + [Guid]::NewGuid().ToString('N').Substring(0, 10) + '.tmp')
    try {
        $fs = [IO.File]::Open($probe, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $fs.Dispose()
    } catch {
        $ex = $_.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
            $ex = $ex.InnerException
        }
        if ($ex -is [UnauthorizedAccessException]) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('安装目录缺少写入权限（拒绝访问）：' + $DirectoryPath + '。请检查当前 Windows 用户对该目录的读写权限，确认未被管理员或只读策略锁定后重试。') -InnerException $ex)
        }
        if ($ex -is [IO.IOException]) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('安装目录当前无法写入（可能正被占用）：' + $DirectoryPath + '。请关闭占用该目录的程序后重试。') -InnerException $ex)
        }
        throw
    } finally {
        if ([IO.File]::Exists($probe)) {
            try { [IO.File]::Delete($probe) } catch { }
        }
    }
}

function Test-CampusTargetFilesWritable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [Parameter(Mandatory)][string[]]$RelativeFiles,
        [int]$TimeoutMs = 4000
    )
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if (-not [IO.Directory]::Exists($normRoot)) { return }

    foreach ($sub in @('', 'Tray', 'bin', 'bin\x86', 'bin\x64', 'bin\arm64')) {
        $dirPath = if ([string]::IsNullOrEmpty($sub)) { $normRoot } else { Join-Path $normRoot $sub }
        if ([IO.Directory]::Exists($dirPath)) {
            Test-CampusDirectoryWriteProbe -DirectoryPath $dirPath
        }
    }

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $budgetMs = [Math]::Max(0, $TimeoutMs)
    $checkedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($rel in $RelativeFiles) {
        if ([string]::IsNullOrWhiteSpace($rel)) { continue }
        $fullPath = [IO.Path]::GetFullPath((Join-Path $normRoot $rel))
        if (-not $checkedSet.Add($fullPath)) { continue }

        if ([IO.Directory]::Exists($fullPath)) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('目标程序文件路径被同名文件夹占用，无法写入：' + $fullPath + '。请移除或重命名该同名文件夹后重新运行安装程序。'))
        }
        if (-not [IO.File]::Exists($fullPath)) { continue }

        while ($true) {
            $retryDelayMs = 0
            try {
                $item = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
                if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('目标程序文件包含不受支持的符号链接或重解析点，已拒绝覆盖：' + $fullPath))
                }
                if (($item.Attributes -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                    throw [UnauthorizedAccessException]::new('Target file is marked ReadOnly: ' + $fullPath)
                }
                $stream = [IO.File]::Open($fullPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $stream.Dispose()
                break
            } catch {
                $ex = $_.Exception
                if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
                    $ex = $ex.InnerException
                }
                if (-not [string]::IsNullOrWhiteSpace((Get-CampusInstallErrorCode $ex))) {
                    throw $ex
                }
                if ($ex -is [UnauthorizedAccessException]) {
                    if ($watch.ElapsedMilliseconds -lt [Math]::Min($budgetMs, 300)) {
                        $retryDelayMs = 75
                    } else {
                        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法覆盖程序文件（拒绝访问或只读保护）：' + $fullPath + '。请检查：1) 右键任务栏右下角“校园网助手”图标选择“退出并停止自动连接”（若曾以管理员身份启动请先退出该高权限进程）；2) 确认该文件未设为只读且当前 Windows 用户拥有写入权限，然后重新运行安装程序。') -InnerException $ex)
                    }
                } elseif ($ex -is [IO.IOException]) {
                    if ($watch.ElapsedMilliseconds -lt $budgetMs) {
                        $retryDelayMs = 100
                    } else {
                        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('程序文件或组件正被占用，无法安全覆盖：' + $fullPath + '。请先右键任务栏右下角“校园网助手”图标选择“退出并停止自动连接”，并关闭正在占用该文件的窗口、杀毒扫描或终端后再重新运行安装程序（原程序与账号配置均保持完整未改动）。') -InnerException $ex)
                    }
                } else {
                    throw
                }
            }
            if ($retryDelayMs -gt 0) {
                Start-Sleep -Milliseconds $retryDelayMs
            }
        }
    }
}

function Restore-CampusPriorRunningState {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [bool]$RestoreWorker,
        [bool]$RestoreTray
    )
    if (-not $RestoreWorker -and -not $RestoreTray) { return }
    $cleanModulePath = Get-CampusCleanPs51ModulePath

    if ($RestoreWorker) {
        $workerScript = Join-Path $NormalizedRoot 'Worker.ps1'
        $ps51 = Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if ([IO.File]::Exists($workerScript) -and [IO.File]::Exists($ps51)) {
            try {
                $wPsi = [Diagnostics.ProcessStartInfo]::new($ps51, ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $workerScript + '"'))
                $wPsi.UseShellExecute = $false
                $wPsi.CreateNoWindow = $true
                $wPsi.WorkingDirectory = $NormalizedRoot
                $wPsi.EnvironmentVariables['PSModulePath'] = $cleanModulePath
                [void][Diagnostics.Process]::Start($wPsi)
            } catch { }
        }
    }

    if ($RestoreTray) {
        $trayExe = Join-Path $NormalizedRoot 'Tray\CampusTray.exe'
        if ([IO.File]::Exists($trayExe)) {
            try {
                $tPsi = [Diagnostics.ProcessStartInfo]::new($trayExe, '')
                $tPsi.UseShellExecute = $false
                $tPsi.CreateNoWindow = $true
                $tPsi.WorkingDirectory = $NormalizedRoot
                $tPsi.EnvironmentVariables['PSModulePath'] = $cleanModulePath
                [void][Diagnostics.Process]::Start($tPsi)
            } catch { }
        }
    }
}

function Test-CampusPrerequisites {
    [CmdletBinding()]
    param([string]$RootPath)
    $powerShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not [IO.File]::Exists($powerShell)) {
        throw (New-CampusInstallException -Code 'PREREQUISITE_OR_CREDENTIAL_ERROR' -Message '当前系统缺少 Windows PowerShell 5.1，无法安装运行。')
    }
    $release = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -Name Release -ErrorAction SilentlyContinue
    if ($null -eq $release -or [int]$release.Release -lt 528040) {
        throw (New-CampusInstallException -Code 'PREREQUISITE_OR_CREDENTIAL_ERROR' -Message '当前系统需要 .NET Framework 4.8 或更高版本。')
    }
    if (-not [string]::IsNullOrWhiteSpace($RootPath)) {
        foreach ($credFileName in @('credential.xml', 'dot1x-credential.xml')) {
            $credential = Join-Path $RootPath $credFileName
            if ([IO.Directory]::Exists($credential)) {
                $credDirItem = Get-Item -LiteralPath $credential -Force -ErrorAction SilentlyContinue
                if ($null -ne $credDirItem -and ($credDirItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('目标安装目录凭据路径包含符号链接或目录联接，已拒绝读取：' + $credential))
                }
                throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('目标凭据文件路径被同名文件夹占用：' + $credential))
            }
            if ([IO.File]::Exists($credential)) {
                $credFileItem = Get-Item -LiteralPath $credential -Force -ErrorAction Stop
                if (($credFileItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('目标安装目录凭据文件包含不受支持的符号链接或重解析点，已拒绝读取：' + $credential))
                }
                try {
                    $saved = Import-Clixml -LiteralPath $credential
                    if ($saved -isnot [Management.Automation.PSCredential]) { throw 'Invalid credential.' }
                    $null = $saved.GetNetworkCredential().Password
                    if ($null -ne $saved.PSObject.Properties['CampusAccounts'] -and -not [string]::IsNullOrWhiteSpace([string]$saved.CampusAccounts)) {
                        $extra = ([string]$saved.CampusAccounts) | ConvertFrom-Json -ErrorAction Stop
                        if ($null -eq $extra -or $extra.schema -ne 1 -or $extra.entries -isnot [array]) {
                            throw 'Invalid secondary CampusAccounts payload.'
                        }
                        foreach ($item in $extra.entries) {
                            if ($null -eq $item -or [string]::IsNullOrWhiteSpace([string]$item.user) -or [string]::IsNullOrWhiteSpace([string]$item.cipher)) {
                                throw 'Invalid secondary CampusAccounts entry.'
                            }
                            $secObj = ConvertTo-SecureString -String ([string]$item.cipher) -ErrorAction Stop
                            if ($null -eq $secObj -or $secObj.Length -le 0) {
                                throw 'Empty secondary DPAPI password.'
                            }
                        }
                    }
                } catch {
                    throw (New-CampusInstallException -Code 'PREREQUISITE_OR_CREDENTIAL_ERROR' -Message ('目标安装目录中已有的校园网账号凭据（' + $credential + '）无法由当前 Windows 用户解密，为避免损坏已有账号已中止升级。请确认当前登录的是原安装账户。') -InnerException $_.Exception)
                }
            }
        }
    }
}

function Test-CampusShortcutOwned {
    param($Shortcut, [string]$RootPath)
    if ($null -eq $Shortcut -or [string]::IsNullOrWhiteSpace($RootPath)) { return $false }
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) { return $false }
    $login = Join-Path $normRoot 'Login.ps1'
    $target = ([string]$Shortcut.TargetPath).Trim().Trim('"')
    $isPsTarget = ([string]::Equals($target, 'powershell.exe', [StringComparison]::OrdinalIgnoreCase) -or $target -ilike '*\powershell.exe')
    if (-not $isPsTarget) { return $false }

    $tokens = Split-CampusWindowsCommandLine ([string]$Shortcut.Arguments)
    if ($null -eq $tokens -or $tokens.Count -eq 0) { return $false }
    for ($i = 0; $i -lt $tokens.Count; $i++) {
        if ($tokens[$i] -imatch '^[-/](File|f)$' -and ($i + 1) -lt $tokens.Count) {
            $candPath = Resolve-CampusNormalizedPath $tokens[$i + 1]
            return (-not [string]::IsNullOrWhiteSpace($candPath) -and [string]::Equals($candPath, $login, [StringComparison]::OrdinalIgnoreCase))
        }
    }
    return $false
}

function Test-CampusRunValueOwned {
    param($Value, [string]$RootPath)
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace($RootPath)) { return $false }
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) { return $false }
    $expected = Join-Path $normRoot 'Tray\CampusTray.exe'
    $rawText = ([string]$Value).Trim()
    if ([string]::IsNullOrWhiteSpace($rawText)) { return $false }
    $tokens = Split-CampusWindowsCommandLine $rawText
    if ($null -eq $tokens -or $tokens.Count -ne 1) { return $false }
    $actual = Resolve-CampusNormalizedPath $tokens[0]
    return (-not [string]::IsNullOrWhiteSpace($actual) -and [string]::Equals($actual, $expected, [StringComparison]::OrdinalIgnoreCase))
}

function Get-CampusAppShortcutName {
    return 'AHU 校园网助手.lnk'
}

function Test-CampusAppShortcutOwned {
    [CmdletBinding()]
    param(
        $Shortcut,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ($null -eq $Shortcut -or [string]::IsNullOrWhiteSpace($RootPath)) { return $false }
    $expectedRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($expectedRoot)) { return $false }
    $expectedTrayDir = Join-Path $expectedRoot 'Tray'
    $expectedExe = Join-Path $expectedTrayDir 'CampusTray.exe'

    $rawTarget = ''
    try { $rawTarget = [string]$Shortcut.TargetPath } catch { $rawTarget = '' }
    $actualTarget = Resolve-CampusNormalizedPath $rawTarget
    if ([string]::IsNullOrWhiteSpace($actualTarget)) { return $false }
    if (-not [string]::Equals($actualTarget, $expectedExe, [StringComparison]::OrdinalIgnoreCase)) { return $false }

    $rawArgs = ''
    try { $rawArgs = [string]$Shortcut.Arguments } catch { $rawArgs = '' }
    $trimmedArgs = if ($null -eq $rawArgs) { '' } else { $rawArgs.Trim() }
    if ($trimmedArgs -ne '' -and -not [string]::Equals($trimmedArgs, '-ShowWindow', [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $rawWorkDir = ''
    try { $rawWorkDir = [string]$Shortcut.WorkingDirectory } catch { $rawWorkDir = '' }
    if (-not [string]::IsNullOrWhiteSpace($rawWorkDir)) {
        $actualWorkDir = Resolve-CampusNormalizedPath $rawWorkDir
        if ([string]::IsNullOrWhiteSpace($actualWorkDir)) { return $false }
        if (-not [string]::Equals($actualWorkDir, $expectedRoot, [StringComparison]::OrdinalIgnoreCase) -and
            -not [string]::Equals($actualWorkDir, $expectedTrayDir, [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    $rawIcon = ''
    try { $rawIcon = [string]$Shortcut.IconLocation } catch { $rawIcon = '' }
    $trimmedIcon = if ($null -eq $rawIcon) { '' } else { $rawIcon.Trim() }
    if ($trimmedIcon -ne '' -and $trimmedIcon -ne ',0') {
        $iconFile = $trimmedIcon
        $iconIndex = '0'
        if ($trimmedIcon -match '^(.*),\s*(-?\d+)$') {
            $iconFile = $Matches[1]
            $iconIndex = $Matches[2]
        }
        if ($iconIndex -ne '0') { return $false }
        if (-not [string]::IsNullOrWhiteSpace($iconFile)) {
            $actualIconFile = Resolve-CampusNormalizedPath $iconFile
            if ([string]::IsNullOrWhiteSpace($actualIconFile)) { return $false }
            if (-not [string]::Equals($actualIconFile, $expectedExe, [StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        }
    }

    $winStyle = $null
    try { $winStyle = $Shortcut.WindowStyle } catch { $winStyle = $null }
    if ($null -ne $winStyle -and [string]$winStyle -ne '') {
        $styleNum = 0
        if (-not [int]::TryParse([string]$winStyle, [ref]$styleNum) -or ($styleNum -notin @(0, 1))) {
            return $false
        }
    }

    return $true
}

function Test-CampusAppShortcutFileOwned {
    [CmdletBinding()]
    param(
        [string]$ShortcutPath,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ([string]::IsNullOrWhiteSpace($ShortcutPath)) {
        return [pscustomobject]@{
            Exists = $false; Owned = $false; IsDirectory = $false; IsLegacyNoArgs = $false
            TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = ''
        }
    }
    if ([IO.Directory]::Exists($ShortcutPath)) {
        return [pscustomobject]@{
            Exists = $true; Owned = $false; IsDirectory = $true; IsLegacyNoArgs = $false
            TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = ''
        }
    }
    if (-not [IO.File]::Exists($ShortcutPath)) {
        return [pscustomobject]@{
            Exists = $false; Owned = $false; IsDirectory = $false; IsLegacyNoArgs = $false
            TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = ''
        }
    }
    try {
        $item = Get-Item -LiteralPath $ShortcutPath -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            return [pscustomobject]@{
                Exists = $true; Owned = $false; IsDirectory = $false; IsLegacyNoArgs = $false
                TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = ''
            }
        }
    } catch {
        return [pscustomobject]@{
            Exists = $true; Owned = $false; IsDirectory = $false; IsLegacyNoArgs = $false
            TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = ''
        }
    }

    $shell = New-Object -ComObject WScript.Shell
    try {
        $sc = $shell.CreateShortcut($ShortcutPath)
        $owned = Test-CampusAppShortcutOwned -Shortcut $sc -RootPath $RootPath
        $targetText = [string]$sc.TargetPath
        $argsText = [string]$sc.Arguments
        $workDirText = [string]$sc.WorkingDirectory
        $iconText = [string]$sc.IconLocation
        return [pscustomobject]@{
            Exists = $true
            Owned = [bool]$owned
            IsDirectory = $false
            IsLegacyNoArgs = ([bool]$owned -and $argsText.Trim() -eq '')
            TargetPath = $targetText
            Arguments = $argsText
            WorkingDirectory = $workDirText
            IconLocation = $iconText
        }
    } catch {
        return [pscustomobject]@{
            Exists = $true; Owned = $false; IsDirectory = $false; IsLegacyNoArgs = $false
            TargetPath = ''; Arguments = ''; WorkingDirectory = ''; IconLocation = ''
        }
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    }
}

function Get-CampusAllowedManagedRelativeFiles {
    return @(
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
        'bin\CampusNetwork.Core.dll',
        '卸载.cmd',
        'Uninstall-Release.ps1',
        'CampusSetup.exe',
        '启动托盘.cmd',
        '使用说明.txt',
        'config.json',
        'credential.xml',
        'dot1x-credential.xml',
        'wifi-target.bin',
        'auth-record.json',
        'release-check.json',
        'worker-state.json',
        'worker-state.json.heartbeat.json',
        'command.json',
        'install-manifest.json',
        'Setup.ps1',
        'Setup.cmd',
        'Install.ps1',
        'ConfigureStartup.ps1',
        'Uninstall.ps1',
        'Uninstall.cmd'
    )
}

function Get-CampusAllowedManagedSubdirectories {
    return @('Tray', 'bin\x86', 'bin\x64', 'bin\arm64', 'bin', 'cache')
}

function Get-CampusBackupEligibleRelativeFiles {
    $excluded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($ex in @('release-check.json', 'command.json', 'worker-state.json', 'worker-state.json.heartbeat.json')) {
        [void]$excluded.Add($ex)
    }
    $eligible = [Collections.Generic.List[string]]::new()
    foreach ($rel in @(Get-CampusAllowedManagedRelativeFiles)) {
        if (-not $excluded.Contains($rel)) {
            $eligible.Add($rel)
        }
    }
    return $eligible.ToArray()
}

function Get-CampusInstallPathLengthBudget {
    [CmdletBinding()]
    param()
    # Traditional Win32 MAX_PATH limits (never modifies user system LongPathsEnabled policy;
    # guarantees .NET Framework 4.8 CampusSetup.exe / CampusTray.exe / CampusPortal.exe & PS5.1 compatibility)
    $win32MaxFile = 259
    $win32MaxDir = 247

    $maxManagedFileOverhead = 0
    foreach ($rel in (@(Get-CampusAllowedManagedRelativeFiles) + @('campus-activity.log.00000000'))) {
        $ov = 1 + ([string]$rel).Length
        if ($ov -gt $maxManagedFileOverhead) { $maxManagedFileOverhead = $ov }
    }

    $maxManagedDirOverhead = 0
    foreach ($sub in @(Get-CampusAllowedManagedSubdirectories)) {
        $ov = 1 + ([string]$sub).Length
        if ($ov -gt $maxManagedDirOverhead) { $maxManagedDirOverhead = $ov }
    }

    $standardBackupDirOverhead = 1 + ('campus-backup-00000000000000-0000').Length
    $standardBackupNestedDirOverhead = $standardBackupDirOverhead + $maxManagedDirOverhead
    $standardBackupFileOverhead = $standardBackupDirOverhead + $maxManagedFileOverhead

    $compactBackupDirOverhead = 1 + ('campus-backup-00000000').Length
    $compactBackupFileOverhead = $compactBackupDirOverhead + ('\startup.lnk').Length

    $installWriteProbeOverhead = $maxManagedDirOverhead + ('\.wp-0000000000.tmp').Length
    $installManifestTempOverhead = ('\.man-000000000000.tmp').Length
    $installStopTempOverhead = ('\.stp-0000000000.tmp').Length
    $runtimeStorageTempOverhead = ('\.campus-' + ('0' * 32) + '.tmp').Length
    $maxTempFileOverhead = [Math]::Max(
        [Math]::Max($installWriteProbeOverhead, $installManifestTempOverhead),
        [Math]::Max($installStopTempOverhead, $runtimeStorageTempOverhead)
    )

    $maxNewFileOverhead = [Math]::Max([Math]::Max($maxManagedFileOverhead, $standardBackupFileOverhead), $maxTempFileOverhead)
    $maxNewDirOverhead = [Math]::Max($maxManagedDirOverhead, $standardBackupNestedDirOverhead)
    $maxInstallRootLength = [Math]::Min(($win32MaxFile - $maxNewFileOverhead), ($win32MaxDir - $maxNewDirOverhead))

    $maxExistingFileOverhead = [Math]::Max([Math]::Max($maxManagedFileOverhead, $compactBackupFileOverhead), $maxTempFileOverhead)
    $maxExistingDirOverhead = [Math]::Max($maxManagedDirOverhead, $compactBackupDirOverhead)
    $maxExistingLongRootUpgradeLength = [Math]::Min(($win32MaxFile - $maxExistingFileOverhead), ($win32MaxDir - $maxExistingDirOverhead))

    $maxMigrateSourceFileOverhead = [Math]::Max($maxManagedFileOverhead, $installStopTempOverhead)
    $maxMigrateSourceRootLength = [Math]::Min(($win32MaxFile - $maxMigrateSourceFileOverhead), ($win32MaxDir - $maxManagedDirOverhead))

    $maxSourceRootLength = $win32MaxFile - $maxManagedFileOverhead
    $maxPackageRootLength = $win32MaxFile - ('\scripts\Uninstall-Release.ps1').Length
    $maxShortcutDirectoryLength = $win32MaxFile - (1 + (Get-CampusUninstallShortcutName).Length)

    return [pscustomobject]@{
        Win32MaxFileLength = $win32MaxFile
        Win32MaxDirectoryLength = $win32MaxDir
        MaxManagedFileOverhead = $maxManagedFileOverhead
        MaxManagedDirectoryOverhead = $maxManagedDirOverhead
        StandardBackupDirectoryOverhead = $standardBackupDirOverhead
        StandardBackupFileOverhead = $standardBackupFileOverhead
        CompactBackupDirectoryOverhead = $compactBackupDirOverhead
        CompactBackupFileOverhead = $compactBackupFileOverhead
        MaxTempFileOverhead = $maxTempFileOverhead
        MaxInstallRootLength = $maxInstallRootLength
        MaxExistingLongRootUpgradeLength = $maxExistingLongRootUpgradeLength
        MaxMigrateSourceRootLength = $maxMigrateSourceRootLength
        MaxSourceRootLength = $maxSourceRootLength
        MaxPackageRootLength = $maxPackageRootLength
        MaxShortcutDirectoryLength = $maxShortcutDirectoryLength
    }
}

function Test-CampusItemIsReparsePoint {
    param([string]$LiteralPath)
    if ([string]::IsNullOrWhiteSpace($LiteralPath)) { return $false }
    if (-not [IO.File]::Exists($LiteralPath) -and -not [IO.Directory]::Exists($LiteralPath)) { return $false }
    try {
        $item = Get-Item -LiteralPath $LiteralPath -Force -ErrorAction Stop
        return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        return $true
    }
}

function Assert-CampusRelativeTargetNoReparseOrEscape {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [Parameter(Mandatory)][string]$RelativePath
    )
    $cleanRel = (($RelativePath -replace '/', '\').Trim()).TrimStart('\')
    if ([string]::IsNullOrWhiteSpace($cleanRel) -or [IO.Path]::IsPathRooted($cleanRel) -or
        $cleanRel.Contains(':') -or $cleanRel -match '(^|\\)\.\.(\\|$)' -or $cleanRel -match '[\x00-\x1f*?]') {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到非法相对路径或路径逃逸风险，已拒绝操作：' + $RelativePath))
    }
    $fullTarget = Resolve-CampusNormalizedPath (Join-Path $NormalizedRoot $cleanRel)
    $rootPrefix = $NormalizedRoot.TrimEnd('\', '/') + '\'
    if ([string]::IsNullOrWhiteSpace($fullTarget) -or -not $fullTarget.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到目标路径越出安装根目录边界，已拒绝操作：' + $RelativePath))
    }
    $segments = $cleanRel -split '\\'
    $cur = $NormalizedRoot.TrimEnd('\', '/')
    for ($si = 0; $si -lt $segments.Count; $si++) {
        $cur = Join-Path $cur $segments[$si]
        if ([IO.File]::Exists($cur) -or [IO.Directory]::Exists($cur)) {
            if (Test-CampusItemIsReparsePoint -LiteralPath $cur) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到受管路径包含符号链接或目录联接（重解析点），为防止越界访问外部文件已拒绝操作：' + $cur))
            }
        }
    }
    return $fullTarget
}

function Initialize-CampusFileIdentityNative {
    if ($null -ne ('AHU.CampusNetwork.CampusFileIdentityNative' -as [type])) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Microsoft.Win32.SafeHandles;

namespace AHU.CampusNetwork {
    public static class CampusFileIdentityNative {
        private const uint GENERIC_READ = 0x80000000;
        private const uint GENERIC_WRITE = 0x40000000;
        private const uint DELETE_ACCESS = 0x00010000;
        private const uint FILE_READ_ATTRIBUTES = 0x00000080;
        private const uint FILE_SHARE_READ = 0x00000001;
        private const uint FILE_SHARE_WRITE = 0x00000002;
        private const uint FILE_SHARE_DELETE = 0x00000004;
        private const uint CREATE_ALWAYS = 2;
        private const uint OPEN_EXISTING = 3;
        private const uint FILE_ATTRIBUTE_READONLY = 0x00000001;
        private const uint FILE_ATTRIBUTE_DIRECTORY = 0x00000010;
        private const uint FILE_ATTRIBUTE_REPARSE_POINT = 0x00000400;
        private const uint INVALID_FILE_ATTRIBUTES = 0xFFFFFFFF;
        private const uint FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
        private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
        private const int FileDispositionInfoClass = 4;

        [StructLayout(LayoutKind.Sequential)]
        private struct FILETIME {
            public uint dwLowDateTime;
            public uint dwHighDateTime;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct BY_HANDLE_FILE_INFORMATION {
            public uint dwFileAttributes;
            public FILETIME ftCreationTime;
            public FILETIME ftLastAccessTime;
            public FILETIME ftLastWriteTime;
            public uint dwVolumeSerialNumber;
            public uint nFileSizeHigh;
            public uint nFileSizeLow;
            public uint nNumberOfLinks;
            public uint nFileIndexHigh;
            public uint nFileIndexLow;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FILE_DISPOSITION_INFO {
            [MarshalAs(UnmanagedType.U1)]
            public bool DeleteFile;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(
            string lpFileName,
            uint dwDesiredAccess,
            uint dwShareMode,
            IntPtr lpSecurityAttributes,
            uint dwCreationDisposition,
            uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(
            SafeFileHandle hFile,
            out BY_HANDLE_FILE_INFORMATION lpFileInformation);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetFinalPathNameByHandleW(
            SafeFileHandle hFile,
            StringBuilder lpszFilePath,
            uint cchFilePath,
            uint dwFlags);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(
            SafeFileHandle hFile,
            int FileInformationClass,
            ref FILE_DISPOSITION_INFO lpFileInformation,
            uint dwBufferSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool ReadFile(
            SafeFileHandle hFile,
            byte[] lpBuffer,
            uint nNumberOfBytesToRead,
            out uint lpNumberOfBytesRead,
            IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool WriteFile(
            SafeFileHandle hFile,
            byte[] lpBuffer,
            uint nNumberOfBytesToWrite,
            out uint lpNumberOfBytesWritten,
            IntPtr lpOverlapped);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetFileAttributesW(string lpFileName);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool SetFileAttributesW(string lpFileName, uint dwFileAttributes);

        public static string ToExtendedPath(string path) {
            if (String.IsNullOrEmpty(path)) return path;
            if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
            if (path.StartsWith(@"\\", StringComparison.Ordinal)) return @"\\?\UNC\" + path.Substring(2);
            return @"\\?\" + path;
        }

        public static string NormalizeFinalPath(string rawPath) {
            if (String.IsNullOrEmpty(rawPath)) return String.Empty;
            string p = rawPath;
            if (p.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase)) {
                p = @"\\" + p.Substring(8);
            } else if (p.StartsWith(@"\\?\", StringComparison.OrdinalIgnoreCase)) {
                p = p.Substring(4);
            }
            if (p.Length > 3) {
                p = p.TrimEnd('\\', '/');
            }
            return p;
        }

        private static string ReadFinalPath(SafeFileHandle handle) {
            StringBuilder sb = new StringBuilder(512);
            uint len = GetFinalPathNameByHandleW(handle, sb, (uint)sb.Capacity, 0);
            if (len >= (uint)sb.Capacity) {
                sb = new StringBuilder((int)len + 4);
                len = GetFinalPathNameByHandleW(handle, sb, (uint)sb.Capacity, 0);
            }
            if (len == 0) return String.Empty;
            return NormalizeFinalPath(sb.ToString(0, (int)len));
        }

        private static string ComputeSha256OnHandle(SafeFileHandle handle) {
            using (SHA256 sha = SHA256.Create()) {
                byte[] buf = new byte[16384];
                while (true) {
                    uint read = 0;
                    if (!ReadFile(handle, buf, (uint)buf.Length, out read, IntPtr.Zero)) {
                        return null;
                    }
                    if (read == 0) break;
                    sha.TransformBlock(buf, 0, (int)read, null, 0);
                }
                sha.TransformFinalBlock(buf, 0, 0);
                return BitConverter.ToString(sha.Hash).Replace("-", "").ToLowerInvariant();
            }
        }

        public static bool TryInspectPath(
            string normalizedPath,
            bool computeSha256,
            out bool exists,
            out bool isDirectory,
            out bool isReparsePoint,
            out uint volumeSerial,
            out ulong fileIndex,
            out long fileSize,
            out string finalPath,
            out string sha256Hex,
            out int win32Error) {
            exists = false;
            isDirectory = false;
            isReparsePoint = false;
            volumeSerial = 0;
            fileIndex = 0;
            fileSize = 0;
            finalPath = String.Empty;
            sha256Hex = String.Empty;
            win32Error = 0;
            if (String.IsNullOrWhiteSpace(normalizedPath)) {
                win32Error = 87;
                return false;
            }
            string extPath = ToExtendedPath(normalizedPath);
            uint access = FILE_READ_ATTRIBUTES | (computeSha256 ? GENERIC_READ : 0);
            using (SafeFileHandle h = CreateFileW(
                extPath,
                access,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                IntPtr.Zero)) {
                if (h.IsInvalid) {
                    win32Error = Marshal.GetLastWin32Error();
                    exists = (win32Error != 2 && win32Error != 3);
                    return false;
                }
                exists = true;
                BY_HANDLE_FILE_INFORMATION info;
                if (!GetFileInformationByHandle(h, out info)) {
                    win32Error = Marshal.GetLastWin32Error();
                    return false;
                }
                isDirectory = ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0);
                isReparsePoint = ((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0);
                volumeSerial = info.dwVolumeSerialNumber;
                fileIndex = (((ulong)info.nFileIndexHigh) << 32) | info.nFileIndexLow;
                fileSize = (((long)info.nFileSizeHigh) << 32) | (uint)info.nFileSizeLow;
                finalPath = ReadFinalPath(h);
                if (computeSha256 && !isDirectory && !isReparsePoint) {
                    string sha = ComputeSha256OnHandle(h);
                    if (sha == null) {
                        win32Error = Marshal.GetLastWin32Error();
                        return false;
                    }
                    sha256Hex = sha;
                }
                return true;
            }
        }

        public static string DeleteBoundFile(
            string normalizedFilePath,
            string expectedCanonicalRoot,
            string expectedCanonicalFile,
            bool enforceSnapshot,
            uint expectedVol,
            ulong expectedIdx,
            long expectedSize,
            string expectedSha256,
            out int win32Error) {
            win32Error = 0;
            if (String.IsNullOrWhiteSpace(normalizedFilePath)) return "Missing";

            string normRootTrim = expectedCanonicalRoot.TrimEnd('\\', '/');
            string rootPrefix = normRootTrim + "\\";
            string parentDir = Path.GetDirectoryName(normalizedFilePath);
            if (!String.IsNullOrEmpty(parentDir)) {
                string cur = normRootTrim;
                bool rootChecked = false;
                string relDir = String.Empty;
                if (String.Equals(parentDir.TrimEnd('\\', '/'), normRootTrim, StringComparison.OrdinalIgnoreCase)) {
                    relDir = String.Empty;
                } else if (parentDir.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase)) {
                    relDir = parentDir.Substring(rootPrefix.Length).Trim('\\', '/');
                }
                string[] segs = String.IsNullOrEmpty(relDir) ? new string[0] : relDir.Split(new char[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
                for (int i = -1; i < segs.Length; i++) {
                    string checkDir = (i < 0) ? cur : (cur + "\\" + segs[i]);
                    if (i >= 0) cur = checkDir;
                    bool dEx, dDir, dRep;
                    uint dVol;
                    ulong dIdx;
                    long dSz;
                    string dFinal, dSha;
                    int dErr;
                    if (!TryInspectPath(checkDir, false, out dEx, out dDir, out dRep, out dVol, out dIdx, out dSz, out dFinal, out dSha, out dErr)) {
                        if (!dEx || dErr == 2 || dErr == 3) return "Missing";
                        win32Error = dErr;
                        return (dErr == 5) ? "AccessDenied" : "SharingViolation";
                    }
                    if (dRep || !dDir) {
                        win32Error = 5;
                        return "ReparseOrPathEscape";
                    }
                    if (!rootChecked) {
                        rootChecked = true;
                        if (!String.Equals(dFinal, normRootTrim, StringComparison.OrdinalIgnoreCase)) {
                            win32Error = 5;
                            return "ReparseOrPathEscape";
                        }
                    } else {
                        if (!dFinal.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase)) {
                            win32Error = 5;
                            return "ReparseOrPathEscape";
                        }
                    }
                }
            }

            string extFile = ToExtendedPath(normalizedFilePath);
            uint curVol = 0;
            ulong curIdx = 0;
            long curSize = 0;
            uint curWriteLow = 0;
            uint curWriteHigh = 0;
            uint origAttr = 0;
            bool wasReadOnly = false;

            bool needSha = enforceSnapshot && !String.IsNullOrEmpty(expectedSha256);
            uint verifyAccess = FILE_READ_ATTRIBUTES | (needSha ? GENERIC_READ : 0);
            using (SafeFileHandle vh = CreateFileW(
                extFile,
                verifyAccess,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                IntPtr.Zero)) {
                if (vh.IsInvalid) {
                    int err = Marshal.GetLastWin32Error();
                    if (err == 2 || err == 3) return "Missing";
                    uint rawAttr = GetFileAttributesW(extFile);
                    if (rawAttr != INVALID_FILE_ATTRIBUTES) {
                        if ((rawAttr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                            win32Error = 5;
                            return "ReparseOrPathEscape";
                        }
                        if ((rawAttr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                            win32Error = 32;
                            return "DirectoryCollision";
                        }
                    }
                    win32Error = err;
                    return (err == 5) ? "AccessDenied" : "SharingViolation";
                }
                BY_HANDLE_FILE_INFORMATION vInfo;
                if (!GetFileInformationByHandle(vh, out vInfo)) {
                    win32Error = Marshal.GetLastWin32Error();
                    return "SharingViolation";
                }
                origAttr = vInfo.dwFileAttributes;
                if ((origAttr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                    win32Error = 5;
                    return "ReparseOrPathEscape";
                }
                if ((origAttr & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                    win32Error = 32;
                    return "DirectoryCollision";
                }
                string vFinal = ReadFinalPath(vh);
                if (String.IsNullOrEmpty(vFinal) ||
                    !vFinal.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase) ||
                    (!String.IsNullOrEmpty(expectedCanonicalFile) && !String.Equals(vFinal, expectedCanonicalFile, StringComparison.OrdinalIgnoreCase))) {
                    win32Error = 5;
                    return "ReparseOrPathEscape";
                }
                curVol = vInfo.dwVolumeSerialNumber;
                curIdx = (((ulong)vInfo.nFileIndexHigh) << 32) | vInfo.nFileIndexLow;
                curSize = (((long)vInfo.nFileSizeHigh) << 32) | (uint)vInfo.nFileSizeLow;
                curWriteLow = vInfo.ftLastWriteTime.dwLowDateTime;
                curWriteHigh = vInfo.ftLastWriteTime.dwHighDateTime;
                wasReadOnly = ((origAttr & FILE_ATTRIBUTE_READONLY) != 0);

                if (enforceSnapshot) {
                    if (curVol != expectedVol || curIdx != expectedIdx || curSize != expectedSize) {
                        return "IdentityOrContentChanged";
                    }
                    if (needSha) {
                        string shaNow = ComputeSha256OnHandle(vh);
                        if (shaNow == null) {
                            win32Error = Marshal.GetLastWin32Error();
                            return "SharingViolation";
                        }
                        if (!String.Equals(shaNow, expectedSha256, StringComparison.OrdinalIgnoreCase)) {
                            return "IdentityOrContentChanged";
                        }
                    }
                }
            }

            if (wasReadOnly) {
                SetFileAttributesW(extFile, origAttr & (~FILE_ATTRIBUTE_READONLY));
            }

            using (SafeFileHandle dh = CreateFileW(
                extFile,
                DELETE_ACCESS | FILE_READ_ATTRIBUTES,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_OPEN_REPARSE_POINT,
                IntPtr.Zero)) {
                if (dh.IsInvalid) {
                    int err = Marshal.GetLastWin32Error();
                    if (wasReadOnly) SetFileAttributesW(extFile, origAttr);
                    if (err == 2 || err == 3) return "Missing";
                    win32Error = err;
                    return (err == 5) ? "AccessDenied" : "SharingViolation";
                }
                BY_HANDLE_FILE_INFORMATION dInfo;
                if (!GetFileInformationByHandle(dh, out dInfo)) {
                    win32Error = Marshal.GetLastWin32Error();
                    if (wasReadOnly) SetFileAttributesW(extFile, origAttr);
                    return "SharingViolation";
                }
                if ((dInfo.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
                    (dInfo.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                    if (wasReadOnly) SetFileAttributesW(extFile, origAttr);
                    win32Error = 5;
                    return "ReparseOrPathEscape";
                }
                string dFinal = ReadFinalPath(dh);
                if (String.IsNullOrEmpty(dFinal) ||
                    !dFinal.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase) ||
                    (!String.IsNullOrEmpty(expectedCanonicalFile) && !String.Equals(dFinal, expectedCanonicalFile, StringComparison.OrdinalIgnoreCase))) {
                    if (wasReadOnly) SetFileAttributesW(extFile, origAttr);
                    win32Error = 5;
                    return "ReparseOrPathEscape";
                }
                ulong dIdx = (((ulong)dInfo.nFileIndexHigh) << 32) | dInfo.nFileIndexLow;
                long dSize = (((long)dInfo.nFileSizeHigh) << 32) | (uint)dInfo.nFileSizeLow;
                if (dInfo.dwVolumeSerialNumber != curVol || dIdx != curIdx || dSize != curSize ||
                    dInfo.ftLastWriteTime.dwLowDateTime != curWriteLow || dInfo.ftLastWriteTime.dwHighDateTime != curWriteHigh) {
                    if (wasReadOnly) SetFileAttributesW(extFile, origAttr);
                    return "IdentityOrContentChanged";
                }
                FILE_DISPOSITION_INFO disp = new FILE_DISPOSITION_INFO();
                disp.DeleteFile = true;
                if (!SetFileInformationByHandle(dh, FileDispositionInfoClass, ref disp, 1)) {
                    win32Error = Marshal.GetLastWin32Error();
                    if (wasReadOnly) SetFileAttributesW(extFile, origAttr);
                    return (win32Error == 5) ? "AccessDenied" : "SharingViolation";
                }
                return "Deleted";
            }
        }

        public static bool WriteAdsBytes(string directoryPath, string streamName, byte[] data) {
            if (String.IsNullOrWhiteSpace(directoryPath) || String.IsNullOrWhiteSpace(streamName) || data == null) return false;
            uint attr = GetFileAttributesW(ToExtendedPath(directoryPath));
            if (attr == INVALID_FILE_ATTRIBUTES || (attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return false;
            string streamPath = ToExtendedPath(directoryPath.TrimEnd('\\', '/')) + ":" + streamName;
            using (SafeFileHandle h = CreateFileW(
                streamPath,
                GENERIC_WRITE,
                FILE_SHARE_READ,
                IntPtr.Zero,
                CREATE_ALWAYS,
                FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                IntPtr.Zero)) {
                if (h.IsInvalid) return false;
                uint written = 0;
                return WriteFile(h, data, (uint)data.Length, out written, IntPtr.Zero) && (written == (uint)data.Length);
            }
        }

        public static byte[] ReadAdsBytes(string directoryPath, string streamName) {
            if (String.IsNullOrWhiteSpace(directoryPath) || String.IsNullOrWhiteSpace(streamName)) return null;
            uint attr = GetFileAttributesW(ToExtendedPath(directoryPath));
            if (attr == INVALID_FILE_ATTRIBUTES || (attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return null;
            string streamPath = ToExtendedPath(directoryPath.TrimEnd('\\', '/')) + ":" + streamName;
            using (SafeFileHandle h = CreateFileW(
                streamPath,
                GENERIC_READ,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                IntPtr.Zero)) {
                if (h.IsInvalid) return null;
                using (MemoryStream ms = new MemoryStream()) {
                    byte[] buf = new byte[4096];
                    while (true) {
                        uint read = 0;
                        if (!ReadFile(h, buf, (uint)buf.Length, out read, IntPtr.Zero)) return null;
                        if (read == 0) break;
                        ms.Write(buf, 0, (int)read);
                        if (ms.Length > 262144) return null;
                    }
                    return ms.ToArray();
                }
            }
        }
    }
}
'@
}

function Get-CampusChildItemsStrict {
    param(
        [Parameter(Mandatory)][string]$LiteralPath,
        [switch]$Directory,
        [switch]$File,
        [string]$Filter = ''
    )
    if ([string]::IsNullOrWhiteSpace($LiteralPath) -or -not [IO.Directory]::Exists($LiteralPath)) {
        return @()
    }
    try {
        $gciParams = @{
            LiteralPath = $LiteralPath
            Force = $true
            ErrorAction = 'Stop'
        }
        if ($Directory) { $gciParams['Directory'] = $true }
        if ($File) { $gciParams['File'] = $true }
        if (-not [string]::IsNullOrWhiteSpace($Filter)) { $gciParams['Filter'] = $Filter }
        return @(Get-ChildItem @gciParams)
    } catch {
        $ex = $_.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
            $ex = $ex.InnerException
        }
        $cur = $ex
        while ($null -ne $cur) {
            if ($cur -is [UnauthorizedAccessException] -or $cur -is [Security.SecurityException]) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法列举或访问目录（权限不足或被拒绝访问）：' + $LiteralPath + '。卸载程序未删除重试入口，请恢复当前用户对该目录的访问权限后从原入口重试。') -InnerException $ex)
            }
            $cur = $cur.InnerException
        }
        if ($ex -is [IO.DirectoryNotFoundException]) {
            return @()
        }
        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('列举目录内容时目录正被占用或无法读取：' + $LiteralPath + '。卸载重试入口已完整保留，请稍后重试。') -InnerException $ex)
    }
}

function Get-CampusDirectoryIdentitySnapshot {
    param([Parameter(Mandatory)][string]$DirectoryPath)
    Initialize-CampusFileIdentityNative
    $exists = $false; $isDir = $false; $isRep = $false
    [uint32]$vol = 0; [uint64]$idx = 0; [int64]$sz = 0
    $finalPath = ''; $sha = ''; [int]$wErr = 0
    $ok = [AHU.CampusNetwork.CampusFileIdentityNative]::TryInspectPath(
        $DirectoryPath, $false,
        [ref]$exists, [ref]$isDir, [ref]$isRep,
        [ref]$vol, [ref]$idx, [ref]$sz,
        [ref]$finalPath, [ref]$sha, [ref]$wErr
    )
    if (-not $ok) {
        if (-not $exists) { return $null }
        if ($wErr -eq 5) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('无法读取目录身份信息（拒绝访问）：' + $DirectoryPath))
        }
        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('读取目录身份信息时目录被占用：' + $DirectoryPath))
    }
    if ($isRep -or (-not $isDir)) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到受管目录为符号链接、目录联接或非目录对象，已拒绝操作：' + $DirectoryPath))
    }
    return [pscustomobject]@{
        Path = $DirectoryPath
        CanonicalPath = $finalPath
        VolumeSerial = $vol
        FileIndex = $idx
    }
}

function Assert-CampusDirectorySnapshotsUnchanged {
    param(
        [Parameter(Mandatory)][string]$ExpectedCanonicalRoot,
        [object[]]$DirectorySnapshots
    )
    if ($null -eq $DirectorySnapshots -or $DirectorySnapshots.Count -eq 0) { return }
    Initialize-CampusFileIdentityNative
    $rootPrefix = $ExpectedCanonicalRoot.TrimEnd('\', '/') + '\'
    foreach ($snap in $DirectorySnapshots) {
        if ($null -eq $snap) { continue }
        $exists = $false; $isDir = $false; $isRep = $false
        [uint32]$vol = 0; [uint64]$idx = 0; [int64]$sz = 0
        $finalPath = ''; $sha = ''; [int]$wErr = 0
        $ok = [AHU.CampusNetwork.CampusFileIdentityNative]::TryInspectPath(
            [string]$snap.Path, $false,
            [ref]$exists, [ref]$isDir, [ref]$isRep,
            [ref]$vol, [ref]$idx, [ref]$sz,
            [ref]$finalPath, [ref]$sha, [ref]$wErr
        )
        if (-not $ok) {
            if (-not $exists) { continue }
            if ($wErr -eq 5) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('复核目录归属身份时遇到拒绝访问，已安全中止以保留重试入口：' + $snap.Path))
            }
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('复核目录归属身份时目录正被占用，已安全中止以保留重试入口：' + $snap.Path))
        }
        if ($isRep -or (-not $isDir) -or ($vol -ne [uint32]$snap.VolumeSerial) -or ($idx -ne [uint64]$snap.FileIndex) -or
            (-not [string]::Equals($finalPath, [string]$snap.CanonicalPath, [StringComparison]::OrdinalIgnoreCase))) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到受管目录在预检后被替换、移动或改为目录联接（' + $snap.Path + '），为防止越界误删外部文件已立即中止操作，卸载重试入口保持完整可用。'))
        }
        if (-not [string]::Equals($finalPath, $ExpectedCanonicalRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (-not $finalPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase))) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到目录规范路径越出安装根目录边界，已立即中止操作：' + $snap.Path))
        }
    }
}

function Get-CampusFileIdentitySnapshot {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$ExpectedCanonicalRoot
    )
    Initialize-CampusFileIdentityNative
    $exists = $false; $isDir = $false; $isRep = $false
    [uint32]$vol = 0; [uint64]$idx = 0; [int64]$sz = 0
    $finalPath = ''; $sha = ''; [int]$wErr = 0
    $ok = [AHU.CampusNetwork.CampusFileIdentityNative]::TryInspectPath(
        $FilePath, $true,
        [ref]$exists, [ref]$isDir, [ref]$isRep,
        [ref]$vol, [ref]$idx, [ref]$sz,
        [ref]$finalPath, [ref]$sha, [ref]$wErr
    )
    if (-not $ok) { return $null }
    if ($isRep) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到待清理文件为符号链接或重解析点，已中止卸载：' + $FilePath))
    }
    if ($isDir) {
        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('待清理文件路径被同名文件夹占用，已中止卸载：' + $FilePath))
    }
    $rootPrefix = $ExpectedCanonicalRoot.TrimEnd('\', '/') + '\'
    if ([string]::IsNullOrWhiteSpace($finalPath) -or (-not $finalPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase))) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到文件规范路径越出安装根目录边界，已中止卸载：' + $FilePath))
    }
    return [pscustomobject]@{
        FilePath = $FilePath
        CanonicalPath = $finalPath
        VolumeSerial = $vol
        FileIndex = $idx
        FileSize = $sz
        Sha256 = $sha
    }
}

function Remove-CampusVerifiedFileBound {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$ExpectedCanonicalRoot,
        $Snapshot = $null
    )
    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        return [pscustomobject]@{ Deleted = $false; Status = 'Missing' }
    }
    Initialize-CampusFileIdentityNative
    $normFile = Resolve-CampusNormalizedPath $FilePath
    $relFromRoot = ''
    $normRootPrefix = $ExpectedCanonicalRoot.TrimEnd('\', '/') + '\'
    $expectedCanonFile = if ($null -ne $Snapshot -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot.CanonicalPath)) {
        [string]$Snapshot.CanonicalPath
    } else {
        $normFile
    }
    $enforceSnap = ($null -ne $Snapshot)
    [uint32]$expVol = if ($enforceSnap) { [uint32]$Snapshot.VolumeSerial } else { 0 }
    [uint64]$expIdx = if ($enforceSnap) { [uint64]$Snapshot.FileIndex } else { 0 }
    [int64]$expSz   = if ($enforceSnap) { [int64]$Snapshot.FileSize } else { 0 }
    [string]$expSha = if ($enforceSnap) { [string]$Snapshot.Sha256 } else { '' }
    [int]$wErr = 0

    $status = [AHU.CampusNetwork.CampusFileIdentityNative]::DeleteBoundFile(
        $normFile,
        $ExpectedCanonicalRoot,
        $expectedCanonFile,
        $enforceSnap,
        $expVol,
        $expIdx,
        $expSz,
        $expSha,
        [ref]$wErr
    )
    switch ($status) {
        'Deleted' { return [pscustomobject]@{ Deleted = $true; Status = 'Deleted' } }
        'Missing' { return [pscustomobject]@{ Deleted = $false; Status = 'Missing' } }
        'IdentityOrContentChanged' { return [pscustomobject]@{ Deleted = $false; Status = 'IdentityOrContentChanged' } }
        'ReparseOrPathEscape' {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('清理期间检测到文件路径或上级目录被替换为目录联接/符号链接，为防止越界误删外部文件已立即中止卸载（卸载重试入口已完整保留）：' + $FilePath))
        }
        'DirectoryCollision' {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('待清理文件路径被同名文件夹占用，已安全中止卸载（卸载重试入口保持完整可用）：' + $FilePath))
        }
        'AccessDenied' {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('清理文件时遇到权限不足或高权限拒绝访问：' + $FilePath + '。卸载重试入口已完整保留，请确认无管理员进程占用且当前用户拥有删除权限后从原入口重试。'))
        }
        default {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('清理文件期间检测到该文件正被其他进程占用或锁定：' + $FilePath + '。卸载重试入口已完整保留，请关闭占用该文件的程序后从原入口重试。'))
        }
    }
}

function Remove-CampusVerifiedFileStrict {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$ExpectedCanonicalRoot = '',
        $Snapshot = $null
    )
    if ([string]::IsNullOrWhiteSpace($FilePath)) { return $false }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCanonicalRoot)) {
        $res = Remove-CampusVerifiedFileBound -FilePath $FilePath -ExpectedCanonicalRoot $ExpectedCanonicalRoot -Snapshot $Snapshot
        return [bool]$res.Deleted
    }
    if ([IO.Directory]::Exists($FilePath)) {
        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('待清理文件路径被同名文件夹占用，已安全中止卸载：' + $FilePath + '。卸载重试入口保持完整可用。'))
    }
    if (-not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到待清理文件被替换为符号链接或重解析点，为防止越界误删已中止卸载：' + $FilePath))
    }
    try {
        $attr = [IO.File]::GetAttributes($FilePath)
        if (($attr -band [IO.FileAttributes]::ReadOnly) -ne 0) {
            [IO.File]::SetAttributes($FilePath, ($attr -band (-bnot [IO.FileAttributes]::ReadOnly)))
        }
        [IO.File]::Delete($FilePath)
        return $true
    } catch {
        $ex = $_.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
            $ex = $ex.InnerException
        }
        if (-not [string]::IsNullOrWhiteSpace((Get-CampusInstallErrorCode $ex))) {
            throw $ex
        }
        if ($ex -is [UnauthorizedAccessException]) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('清理文件时遇到权限不足或高权限拒绝访问：' + $FilePath + '。卸载重试入口已完整保留，请确认无管理员进程占用且当前用户拥有删除权限后从原入口重试。') -InnerException $ex)
        }
        if ($ex -is [IO.IOException]) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('清理文件期间检测到该文件正被其他进程占用或锁定：' + $FilePath + '。卸载重试入口已完整保留，请关闭占用该文件的程序后从原入口重试。') -InnerException $ex)
        }
        throw
    }
}

function Remove-CampusManagedDirectoryTreeSafely {
    param(
        [Parameter(Mandatory)][string]$DirectoryPath,
        [switch]$ThrowOnFailure
    )
    if ([string]::IsNullOrWhiteSpace($DirectoryPath) -or -not [IO.Directory]::Exists($DirectoryPath)) { return }
    $rootItem = Get-Item -LiteralPath $DirectoryPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $rootItem) { return }
    if (($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        if ($ThrowOnFailure) {
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测到受管目录被替换为符号链接或目录联接，为防止误删外部文件已中止卸载：' + $DirectoryPath))
        }
        return
    }

    $children = if ($ThrowOnFailure) { @(Get-CampusChildItemsStrict -LiteralPath $DirectoryPath) } else { @(Get-ChildItem -LiteralPath $DirectoryPath -Force -ErrorAction SilentlyContinue) }
    foreach ($child in $children) {
        $isReparse = (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($child.PSIsContainer) {
            if ($isReparse) {
                try {
                    [IO.Directory]::Delete($child.FullName, $false)
                } catch {
                    if ($ThrowOnFailure) {
                        $exJ = $_.Exception
                        if ($exJ -is [Management.Automation.MethodInvocationException] -and $null -ne $exJ.InnerException) { $exJ = $exJ.InnerException }
                        if ($exJ -is [UnauthorizedAccessException]) {
                            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('解绑目录联接时权限不足：' + $child.FullName) -InnerException $exJ)
                        }
                        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('解绑目录联接时目录正被占用：' + $child.FullName) -InnerException $exJ)
                    }
                }
            } else {
                Remove-CampusManagedDirectoryTreeSafely -DirectoryPath $child.FullName -ThrowOnFailure:$ThrowOnFailure
            }
        } else {
            if ($ThrowOnFailure) {
                if ($isReparse) {
                    try {
                        [IO.File]::Delete($child.FullName)
                    } catch {
                        $exR = $_.Exception
                        if ($exR -is [Management.Automation.MethodInvocationException] -and $null -ne $exR.InnerException) { $exR = $exR.InnerException }
                        if ($exR -is [UnauthorizedAccessException]) {
                            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('清理符号链接文件时权限不足：' + $child.FullName) -InnerException $exR)
                        }
                        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('清理符号链接文件时文件正被占用：' + $child.FullName) -InnerException $exR)
                    }
                } else {
                    $null = Remove-CampusVerifiedFileStrict -FilePath $child.FullName
                }
            } else {
                try {
                    if (-not $isReparse -and (($child.Attributes -band [IO.FileAttributes]::ReadOnly) -ne 0)) {
                        [IO.File]::SetAttributes($child.FullName, ([IO.FileAttributes]::Normal))
                    }
                    [IO.File]::Delete($child.FullName)
                } catch { }
            }
        }
    }
    try {
        $remCheck = if ($ThrowOnFailure) { @(Get-CampusChildItemsStrict -LiteralPath $DirectoryPath) } else { @(Get-ChildItem -LiteralPath $DirectoryPath -Force -ErrorAction SilentlyContinue) }
        if ($remCheck.Count -eq 0) {
            [IO.Directory]::Delete($DirectoryPath, $false)
        }
    } catch {
        if ($ThrowOnFailure) {
            $exD = $_.Exception
            if ($exD -is [Management.Automation.MethodInvocationException] -and $null -ne $exD.InnerException) { $exD = $exD.InnerException }
            if (-not [string]::IsNullOrWhiteSpace((Get-CampusInstallErrorCode $exD))) { throw $exD }
            if ($exD -is [UnauthorizedAccessException]) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('移除空缓存子目录时权限不足：' + $DirectoryPath) -InnerException $exD)
            }
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('移除空缓存子目录时目录正被占用：' + $DirectoryPath) -InnerException $exD)
        }
    }
    if ($ThrowOnFailure -and [IO.Directory]::Exists($DirectoryPath)) {
        $remAfter = @(Get-CampusChildItemsStrict -LiteralPath $DirectoryPath)
        if ($remAfter.Count -gt 0) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('清理缓存子目录期间出现新创建或仍被占用的文件，已中止卸载以保留重试入口：' + $remAfter[0].FullName))
        }
    }
}

function Get-CampusConfirmedBackupRelativeFiles {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [System.Collections.Generic.HashSet[string]]$VerifiedUserDataSet = $null
    )
    # Zero-trust: even if install-manifest.json is tampered with a valid recomputed hash,
    # backup candidates NEVER exceed Get-CampusBackupEligibleRelativeFiles, and user-data
    # files (credential.xml, wifi-target.bin, config.json, auth-record.json) are ONLY backed
    # up when verified Campus-owned (never sealing external PSCredential or unowned files).
    $null = Read-CampusInstallManifest -RootPath $NormalizedRoot
    $userDataNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($un in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json', 'auth-record.json')) { [void]$userDataNames.Add($un) }

    $confirmed = [Collections.Generic.List[string]]::new()
    foreach ($rel in @(Get-CampusBackupEligibleRelativeFiles)) {
        $fullPath = Assert-CampusRelativeTargetNoReparseOrEscape -NormalizedRoot $NormalizedRoot -RelativePath $rel
        if ([IO.Directory]::Exists($fullPath)) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('目标受管程序文件路径被同名文件夹占用，无法安全备份升级：' + $fullPath))
        }
        if ([IO.File]::Exists($fullPath)) {
            if ($userDataNames.Contains($rel)) {
                if ($null -ne $VerifiedUserDataSet) {
                    if (-not $VerifiedUserDataSet.Contains($rel)) { continue }
                } else {
                    if (-not (Test-CampusManagedFileContentByPath -FilePath $fullPath -RelativePath $rel)) { continue }
                }
            }
            $confirmed.Add($rel)
        }
    }
    return $confirmed.ToArray()
}

function Get-CampusBackupIndexCanonicalDigest {
    param(
        [string]$OwnerSid,
        [string]$BackupPath,
        [bool]$IsCompact,
        [object[]]$Files
    )
    $normBak = $BackupPath.TrimEnd('\', '/').ToLowerInvariant()
    $entries = [Collections.Generic.List[string]]::new()
    foreach ($rec in @($Files)) {
        if ($null -eq $rec) { continue }
        $slot = ([string]$rec.slot -replace '/', '\').Trim().ToLowerInvariant()
        $rel  = ([string]$rec.relativePath -replace '/', '\').Trim().ToLowerInvariant()
        $sha  = ([string]$rec.sha256).Trim().ToLowerInvariant()
        $entries.Add(($slot + '=' + $rel + ':' + $sha))
    }
    $arr = $entries.ToArray()
    [Array]::Sort($arr, [StringComparer]::Ordinal)
    $canon = [string]::Join('|', [string[]]@(
        'v1', 'AHU-Campus-Helper-Windows', $OwnerSid.ToLowerInvariant(), $normBak,
        $IsCompact.ToString().ToLowerInvariant(), ($arr -join ';')
    ))
    $shaObj = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($shaObj.ComputeHash([Text.Encoding]::UTF8.GetBytes($canon))).Replace('-', '').ToLowerInvariant())
    } finally {
        $shaObj.Dispose()
    }
}

function New-CampusUpgradeBackup {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [string]$TaskXml = '',
        [System.Collections.Generic.HashSet[string]]$VerifiedUserDataSet = $null
    )
    $budget = Get-CampusInstallPathLengthBudget
    $useCompact = ($NormalizedRoot.Length -gt $budget.MaxInstallRootLength)
    $confirmedRelatives = @(Get-CampusConfirmedBackupRelativeFiles -NormalizedRoot $NormalizedRoot -VerifiedUserDataSet $VerifiedUserDataSet)

    $backupDir = ''
    for ($attempt = 0; $attempt -lt 64; $attempt++) {
        $script:CampusBackupCounter = ($script:CampusBackupCounter + 1) % 256
        if (-not $useCompact) {
            $suffix = $script:CampusBackupCounter.ToString('x2') + [Guid]::NewGuid().ToString('N').Substring(0, 2)
            $candDir = Join-Path $NormalizedRoot ('campus-backup-' + [DateTime]::UtcNow.ToString('yyyyMMddHHmmss') + '-' + $suffix)
        } else {
            $epochSec = [int64]([DateTime]::UtcNow - [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalSeconds
            $hex6 = ($epochSec -band 0xFFFFFFL).ToString('x6')
            $candDir = Join-Path $NormalizedRoot ('campus-backup-' + $hex6 + $script:CampusBackupCounter.ToString('x2'))
        }
        if (-not [IO.Directory]::Exists($candDir) -and -not [IO.File]::Exists($candDir)) {
            $backupDir = $candDir
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($backupDir)) {
        throw (New-CampusInstallException -Code 'INSTALL_FAILED' -Message ('无法在安装目录下分配唯一升级备份目录：' + $NormalizedRoot))
    }

    New-Item -ItemType Directory -Path $backupDir | Out-Null
    Set-CampusDirectoryAcl -Path $backupDir

    $fileMap = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    $indexRecords = [Collections.Generic.List[object]]::new()
    $slotIdx = 0

    foreach ($rel in $confirmedRelatives) {
        $srcPath = Assert-CampusRelativeTargetNoReparseOrEscape -NormalizedRoot $NormalizedRoot -RelativePath $rel
        if (-not [IO.File]::Exists($srcPath)) { continue }
        $slotName = ''
        if ($useCompact) {
            $slotName = 'f' + $slotIdx.ToString('000', [Globalization.CultureInfo]::InvariantCulture) + '.bak'
            $dstPath = Join-Path $backupDir $slotName
            $slotIdx++
        } else {
            $slotName = ($rel -replace '/', '\').Trim()
            $dstPath = Join-Path $backupDir $slotName
            $dstParent = Split-Path -Parent $dstPath
            if (-not [IO.Directory]::Exists($dstParent)) {
                New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
            }
        }
        [IO.File]::Copy($srcPath, $dstPath, $true)
        $fileMap[$rel] = $dstPath
        $isUserDataSlot = ($rel -in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json', 'auth-record.json'))
        $allowLegacyCredInBackup = ($isUserDataSlot -and $null -ne $VerifiedUserDataSet -and $VerifiedUserDataSet.Contains($rel))
        if (Test-CampusManagedFileContentByPath -FilePath $dstPath -RelativePath $rel -AllowLegacyManifestVerifiedCredential:$allowLegacyCredInBackup) {
            $copiedSha = Get-CampusSha256HexFromFile -FilePath $dstPath
            $indexRecords.Add([pscustomobject]@{
                slot = $slotName
                relativePath = $rel
                sha256 = $copiedSha
            })
        }
    }

    if (-not [string]::IsNullOrEmpty($TaskXml)) {
        $taskXmlPath = Join-Path $backupDir 'task.xml'
        [IO.File]::WriteAllText($taskXmlPath, $TaskXml, [Text.UTF8Encoding]::new($false))
        $indexRecords.Add([pscustomobject]@{
            slot = 'task.xml'
            relativePath = 'task.xml'
            sha256 = (Get-CampusSha256HexFromFile -FilePath $taskXmlPath)
        })
    }

    try {
        Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
        $curSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $digest = Get-CampusBackupIndexCanonicalDigest -OwnerSid $curSid -BackupPath $backupDir -IsCompact $useCompact -Files $indexRecords.ToArray()
        $sealBytes = [Security.Cryptography.ProtectedData]::Protect(
            [Text.Encoding]::UTF8.GetBytes($digest),
            [Text.Encoding]::UTF8.GetBytes('AHU.BackupIndex.v1'),
            [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        $idxEnvelope = [ordered]@{
            schemaVersion = 1
            appId = 'AHU-Campus-Helper-Windows'
            ownerSid = $curSid
            backupPath = $backupDir
            isCompact = [bool]$useCompact
            files = $indexRecords.ToArray()
            integritySha256 = $digest
            sealDpapi = [Convert]::ToBase64String($sealBytes)
        }
        [IO.File]::WriteAllText((Join-Path $backupDir 'index.json'), ([pscustomobject]$idxEnvelope | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    } catch {
        if ($useCompact) {
            [IO.File]::WriteAllText((Join-Path $backupDir 'index.json'), ($indexRecords.ToArray() | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
        }
    }

    return [pscustomobject]@{
        BackupPath = $backupDir
        IsCompact = $useCompact
        BackedUpCount = $fileMap.Count
        FileMap = $fileMap
    }
}

function Resolve-CampusDefaultShortcutDirectory {
    param([Parameter(Mandatory)][ValidateSet('Desktop', 'StartMenu')][string]$Kind)
    if ($Kind -eq 'Desktop') {
        $envOverride = [Environment]::GetEnvironmentVariable('CAMPUS_INSTALL_MOCK_DESKTOP_DIR')
        if (-not [string]::IsNullOrWhiteSpace($envOverride)) {
            return (Resolve-CampusNormalizedPath $envOverride)
        }
        $mockDir = Get-CampusMockStateDir
        if (-not [string]::IsNullOrWhiteSpace($mockDir)) {
            return (Join-Path $mockDir 'Desktop')
        }
        $d = [Environment]::GetFolderPath('DesktopDirectory')
        if ([string]::IsNullOrWhiteSpace($d)) { $d = [Environment]::GetFolderPath('Desktop') }
        return (Resolve-CampusNormalizedPath $d)
    } else {
        $envOverride = [Environment]::GetEnvironmentVariable('CAMPUS_INSTALL_MOCK_STARTMENU_DIR')
        if (-not [string]::IsNullOrWhiteSpace($envOverride)) {
            return (Resolve-CampusNormalizedPath $envOverride)
        }
        $mockDir = Get-CampusMockStateDir
        if (-not [string]::IsNullOrWhiteSpace($mockDir)) {
            return (Join-Path $mockDir 'StartMenu')
        }
        return (Resolve-CampusNormalizedPath ([Environment]::GetFolderPath('Programs')))
    }
}

function Test-CampusIsSameOrDescendantPath {
    param([string]$CandidatePath, [string]$BasePath)
    $normCand = Resolve-CampusNormalizedPath $CandidatePath
    $normBase = Resolve-CampusNormalizedPath $BasePath
    if ([string]::IsNullOrWhiteSpace($normCand) -or [string]::IsNullOrWhiteSpace($normBase)) { return $false }
    if ([string]::Equals($normCand, $normBase, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = if ($normBase.EndsWith('\')) { $normBase } else { $normBase + '\' }
    return $normCand.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}

function Test-CampusPathOverlap {
    [CmdletBinding()]
    param([string]$PathA, [string]$PathB)
    $normA = Resolve-CampusNormalizedPath $PathA
    $normB = Resolve-CampusNormalizedPath $PathB
    if ([string]::IsNullOrWhiteSpace($normA) -or [string]::IsNullOrWhiteSpace($normB)) { return $false }
    return ((Test-CampusIsSameOrDescendantPath -CandidatePath $normA -BasePath $normB) -or
            (Test-CampusIsSameOrDescendantPath -CandidatePath $normB -BasePath $normA))
}

function Test-CampusRawPathSyntaxSafe {
    param([string]$RawPath)
    if ([string]::IsNullOrWhiteSpace($RawPath)) {
        return [pscustomobject]@{ Safe = $false; Reason = '路径不能为空。' }
    }
    $trimmed = $RawPath.Trim()
    if ($trimmed.StartsWith('"') -and $trimmed.EndsWith('"') -and $trimmed.Length -ge 2) {
        $trimmed = $trimmed.Substring(1, $trimmed.Length - 2).Trim()
    }
    if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.Contains('"')) {
        return [pscustomobject]@{ Safe = $false; Reason = '路径格式无效或包含非法引号字符。' }
    }
    if ($trimmed -match '[\x00-\x1f]') {
        return [pscustomobject]@{ Safe = $false; Reason = '路径包含非法控制字符。' }
    }
    if ($trimmed.StartsWith('\\?\') -or $trimmed.StartsWith('\\.\')) {
        return [pscustomobject]@{ Safe = $false; Reason = '不支持设备命名空间路径（\\?\ 或 \\.\），请选择常规本地磁盘目录。' }
    }
    if ($trimmed -match '(^|[\\/])\.\.([\\/]|$)') {
        return [pscustomobject]@{ Safe = $false; Reason = '路径不能包含上级目录穿越段（..）。' }
    }
    $expanded = [Environment]::ExpandEnvironmentVariables($trimmed)
    if ($expanded.Contains('%')) {
        return [pscustomobject]@{ Safe = $false; Reason = '路径包含未展开的环境变量符号（%）。' }
    }
    if ($expanded -match '(^|[\\/])\.\.([\\/]|$)') {
        return [pscustomobject]@{ Safe = $false; Reason = '路径展开后不能包含目录穿越段（..）。' }
    }
    if ($expanded.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) {
        return [pscustomobject]@{ Safe = $false; Reason = '路径包含 Windows 不允许的非法字符。' }
    }
    if ($expanded -notmatch '^[A-Za-z]:[\\/]') {
        return [pscustomobject]@{ Safe = $false; Reason = '仅支持本地磁盘绝对路径（如 D:\Apps），不支持相对路径或网络共享路径（UNC）。' }
    }
    $afterDrive = $expanded.Substring(3)
    if (-not [string]::IsNullOrEmpty($afterDrive)) {
        $rawSegments = $afterDrive -split '[\\/]'
        foreach ($seg in $rawSegments) {
            if ([string]::IsNullOrEmpty($seg)) { continue }
            if ($seg -eq '.') {
                return [pscustomobject]@{ Safe = $false; Reason = '路径不能包含相对点目录段（.）。' }
            }
            if ($seg.EndsWith(' ') -or $seg.EndsWith('.')) {
                return [pscustomobject]@{ Safe = $false; Reason = ('文件夹名称“' + $seg + '”末尾不能以空格或句点结尾。') }
            }
            if ($seg.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
                return [pscustomobject]@{ Safe = $false; Reason = ('文件夹名称“' + $seg + '”包含非法文件名字符。') }
            }
            if ($seg -imatch '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$') {
                return [pscustomobject]@{ Safe = $false; Reason = ('路径包含 Windows 保留设备名“' + $seg + '”。') }
            }
        }
    }
    return [pscustomobject]@{ Safe = $true; Reason = ''; Expanded = $expanded }
}

function Test-CampusPathHasReparsePoint {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TargetPath)
    $norm = Resolve-CampusNormalizedPath $TargetPath
    if ([string]::IsNullOrWhiteSpace($norm)) {
        return [pscustomobject]@{ HasReparsePoint = $false; Path = '' }
    }
    $rootPart = [IO.Path]::GetPathRoot($norm)
    $relPart = $norm.Substring($rootPart.Length).Trim('\', '/')
    $current = $rootPart.TrimEnd('\', '/') + '\'

    if (-not [string]::IsNullOrEmpty($relPart)) {
        foreach ($seg in ($relPart -split '[\\/]')) {
            if ([string]::IsNullOrEmpty($seg)) { continue }
            $current = Join-Path $current $seg
            if ([IO.Directory]::Exists($current) -or [IO.File]::Exists($current)) {
                try {
                    $item = Get-Item -LiteralPath $current -Force -ErrorAction Stop
                    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                        return [pscustomobject]@{ HasReparsePoint = $true; Path = $current }
                    }
                } catch {
                    return [pscustomobject]@{ HasReparsePoint = $true; Path = $current }
                }
            }
        }
    }

    if ([IO.Directory]::Exists($norm)) {
        foreach ($sub in @(Get-CampusAllowedManagedSubdirectories)) {
            $subFull = Join-Path $norm $sub
            if ([IO.Directory]::Exists($subFull) -or [IO.File]::Exists($subFull)) {
                try {
                    $subItem = Get-Item -LiteralPath $subFull -Force -ErrorAction Stop
                    if (($subItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                        return [pscustomobject]@{ HasReparsePoint = $true; Path = $subFull }
                    }
                } catch {
                    return [pscustomobject]@{ HasReparsePoint = $true; Path = $subFull }
                }
            }
        }
        foreach ($leafRel in @(Get-CampusAllowedManagedRelativeFiles)) {
            $leafFull = Join-Path $norm $leafRel
            if ([IO.File]::Exists($leafFull) -or [IO.Directory]::Exists($leafFull)) {
                try {
                    $leafItem = Get-Item -LiteralPath $leafFull -Force -ErrorAction Stop
                    if (($leafItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                        return [pscustomobject]@{ HasReparsePoint = $true; Path = $leafFull }
                    }
                } catch {
                    return [pscustomobject]@{ HasReparsePoint = $true; Path = $leafFull }
                }
            }
        }
    }
    return [pscustomobject]@{ HasReparsePoint = $false; Path = '' }
}

function Test-CampusProtectedLocation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$NormalizedPath)
    $norm = Resolve-CampusNormalizedPath $NormalizedPath
    if ([string]::IsNullOrWhiteSpace($norm)) {
        return [pscustomobject]@{ Protected = $true; Reason = '安装路径无效。' }
    }
    $rootPart = [IO.Path]::GetPathRoot($norm)
    if ([string]::Equals($norm, $rootPart, [StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Protected = $true; Reason = ('不能直接将磁盘根目录（' + $rootPart + '）作为安装目录，请选择父目录以创建专属子文件夹 AHU-Campus-Helper-Windows。') }
    }

    $protectedTrees = [Collections.Generic.List[string]]::new()
    foreach ($cand in @(
        $env:WINDIR,
        [Environment]::GetFolderPath('Windows'),
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        $env:ProgramW6432,
        [Environment]::GetFolderPath('ProgramFiles'),
        [Environment]::GetFolderPath('ProgramFilesX86'),
        [Environment]::GetFolderPath('CommonProgramFiles'),
        [Environment]::GetFolderPath('CommonProgramFilesX86'),
        $env:ProgramData,
        [Environment]::GetFolderPath('CommonApplicationData'),
        [Environment]::GetFolderPath('StartMenu'),
        [Environment]::GetFolderPath('Programs'),
        [Environment]::GetFolderPath('Startup'),
        (Join-Path $rootPart '$Recycle.Bin'),
        (Join-Path $rootPart 'System Volume Information'),
        (Join-Path $rootPart 'Recovery'),
        (Join-Path $rootPart 'Boot'),
        (Join-Path $rootPart 'PerfLogs'),
        (Join-Path $rootPart 'Windows.old')
    )) {
        $n = Resolve-CampusNormalizedPath $cand
        if (-not [string]::IsNullOrWhiteSpace($n) -and -not $protectedTrees.Contains($n)) {
            $protectedTrees.Add($n)
        }
    }
    foreach ($tree in $protectedTrees) {
        if (Test-CampusIsSameOrDescendantPath -CandidatePath $norm -BasePath $tree) {
            return [pscustomobject]@{
                Protected = $true
                Reason = ('目录“' + $norm + '”位于系统受保护位置（' + $tree + '）内。本程序采用当前用户免管理员权限与私有 DPAPI 权限保护，请选择 D 盘普通目录（如 D:\Apps）或用户本地目录。')
            }
        }
    }

    $exactProtectedShellDirs = [Collections.Generic.List[string]]::new()
    $userProf = [Environment]::GetFolderPath('UserProfile')
    foreach ($exactCand in @(
        $userProf,
        $env:USERPROFILE,
        $env:LOCALAPPDATA,
        $env:APPDATA,
        [Environment]::GetFolderPath('LocalApplicationData'),
        [Environment]::GetFolderPath('ApplicationData'),
        [Environment]::GetFolderPath('DesktopDirectory'),
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('MyDocuments'),
        [Environment]::GetFolderPath('MyPictures'),
        [Environment]::GetFolderPath('MyMusic'),
        [Environment]::GetFolderPath('MyVideos'),
        [Environment]::GetFolderPath('Favorites'),
        [Environment]::GetFolderPath('Recent'),
        [Environment]::GetFolderPath('SendTo'),
        [Environment]::GetFolderPath('Templates'),
        $(if (-not [string]::IsNullOrWhiteSpace($userProf)) { Join-Path $userProf 'Downloads' } else { '' }),
        ([IO.Path]::GetTempPath())
    )) {
        $ne = Resolve-CampusNormalizedPath $exactCand
        if (-not [string]::IsNullOrWhiteSpace($ne)) { $exactProtectedShellDirs.Add($ne) }
    }
    foreach ($exactDir in $exactProtectedShellDirs) {
        if ([string]::Equals($norm, $exactDir, [StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{
                Protected = $true
                Reason = ('不能直接将用户主目录或系统文件夹本身（' + $exactDir + '）作为程序安装根目录，请在其下使用专属子目录 AHU-Campus-Helper-Windows。')
            }
        }
    }

    return [pscustomobject]@{ Protected = $false; Reason = '' }
}

function Get-CampusSha256HexFromBytes {
    param([byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-CampusSha256HexFromFile {
    param([Parameter(Mandatory)][string]$FilePath)
    $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            return [BitConverter]::ToString($sha.ComputeHash($fs)).Replace('-', '').ToLowerInvariant()
        } finally {
            $sha.Dispose()
        }
    } finally {
        $fs.Dispose()
    }
}

function Get-CampusManifestCanonicalDigest {
    param($Manifest)
    $normRoot = Resolve-CampusNormalizedPath ([string]$Manifest.installRoot)
    $rootKey = if ($null -eq $normRoot) { '' } else { $normRoot.ToLowerInvariant() }

    $fileEntries = [Collections.Generic.List[string]]::new()
    if ($null -ne $Manifest.PSObject.Properties['managedFiles'] -and $null -ne $Manifest.managedFiles) {
        foreach ($mf in @($Manifest.managedFiles)) {
            if ($null -eq $mf) { continue }
            $rp = (([string]$mf.relativePath) -replace '/', '\').Trim().ToLowerInvariant()
            $sh = ([string]$mf.sha256).Trim().ToLowerInvariant()
            $ct = ([string]$mf.category).Trim().ToLowerInvariant()
            $fileEntries.Add(($rp + '=' + $sh + ':' + $ct))
        }
    }
    $fileArr = $fileEntries.ToArray()
    [Array]::Sort($fileArr, [StringComparer]::Ordinal)
    $sortedFiles = $fileArr -join ';'

    $dirEntries = [Collections.Generic.List[string]]::new()
    if ($null -ne $Manifest.PSObject.Properties['managedDirectories'] -and $null -ne $Manifest.managedDirectories) {
        foreach ($md in @($Manifest.managedDirectories)) {
            if ($null -eq $md) { continue }
            $dirEntries.Add((([string]$md) -replace '/', '\').Trim().ToLowerInvariant())
        }
    }
    $dirArr = $dirEntries.ToArray()
    [Array]::Sort($dirArr, [StringComparer]::Ordinal)
    $sortedDirs = $dirArr -join ';'

    $se = $Manifest.systemEntries
    $taskPart = if ($null -ne $se -and $null -ne $se.PSObject.Properties['task'] -and $null -ne $se.task) {
        ([bool]$se.task.registered).ToString().ToLowerInvariant() + ':' + ([string]$se.task.taskPath) + ':' + ([string]$se.task.taskName)
    } else { '' }
    $runPart = if ($null -ne $se -and $null -ne $se.PSObject.Properties['runRegistry'] -and $null -ne $se.runRegistry) {
        ([bool]$se.runRegistry.registered).ToString().ToLowerInvariant() + ':' + ([string]$se.runRegistry.valueName)
    } else { '' }
    $uninstPart = if ($null -ne $se -and $null -ne $se.PSObject.Properties['uninstallRegistry'] -and $null -ne $se.uninstallRegistry) {
        ([bool]$se.uninstallRegistry.registered).ToString().ToLowerInvariant() + ':' + ([string]$se.uninstallRegistry.keyName)
    } else { '' }
    $deskPart = if ($null -ne $se -and $null -ne $se.PSObject.Properties['desktopShortcut'] -and $null -ne $se.desktopShortcut) {
        ([bool]$se.desktopShortcut.requested).ToString().ToLowerInvariant() + ':' + ([string]$se.desktopShortcut.fileName)
    } else { '' }
    $startPart = if ($null -ne $se -and $null -ne $se.PSObject.Properties['startMenuShortcut'] -and $null -ne $se.startMenuShortcut) {
        ([bool]$se.startMenuShortcut.requested).ToString().ToLowerInvariant() + ':' + ([string]$se.startMenuShortcut.fileName)
    } else { '' }
    $startUninstPart = if ($null -ne $se -and $null -ne $se.PSObject.Properties['startMenuUninstallShortcut'] -and $null -ne $se.startMenuUninstallShortcut) {
        ([bool]$se.startMenuUninstallShortcut.requested).ToString().ToLowerInvariant() + ':' + ([string]$se.startMenuUninstallShortcut.fileName)
    } else { '' }

    $canonical = [string]::Join('|', [string[]]@(
        ('v' + [string]$Manifest.schemaVersion),
        ([string]$Manifest.appId),
        ([string]$Manifest.appVersion),
        ([string]$Manifest.ownerSid).ToLowerInvariant(),
        $rootKey,
        $sortedFiles,
        $sortedDirs,
        $taskPart,
        $runPart,
        $uninstPart,
        $deskPart,
        $startPart,
        $startUninstPart
    ))
    return (Get-CampusSha256HexFromBytes ([Text.Encoding]::UTF8.GetBytes($canonical)))
}

function Test-CampusInstallManifest {
    [CmdletBinding()]
    param(
        $Manifest,
        [Parameter(Mandatory)][string]$ExpectedRoot,
        [string]$ExpectedOwnerSid = ''
    )
    if ($null -eq $Manifest) {
        return [pscustomobject]@{ Valid = $false; Reason = 'ManifestNull' }
    }
    $normExpectedRoot = Resolve-CampusNormalizedPath $ExpectedRoot
    if ([string]::IsNullOrWhiteSpace($normExpectedRoot)) {
        return [pscustomobject]@{ Valid = $false; Reason = 'InvalidExpectedRoot' }
    }
    $wantSid = if (-not [string]::IsNullOrWhiteSpace($ExpectedOwnerSid)) {
        $ExpectedOwnerSid.Trim()
    } else {
        [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    }

    foreach ($reqProp in @('schemaVersion', 'appId', 'appVersion', 'ownerSid', 'installRoot', 'managedFiles', 'managedDirectories', 'systemEntries', 'integritySha256')) {
        if ($null -eq $Manifest.PSObject.Properties[$reqProp]) {
            return [pscustomobject]@{ Valid = $false; Reason = ('MissingProperty:' + $reqProp) }
        }
    }
    if ([int]$Manifest.schemaVersion -ne 1 -or [string]$Manifest.appId -cne 'AHU-Campus-Helper-Windows') {
        return [pscustomobject]@{ Valid = $false; Reason = 'UnsupportedSchemaOrAppId' }
    }
    if (-not [string]::Equals([string]$Manifest.ownerSid, $wantSid, [StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Valid = $false; Reason = 'OwnerSidMismatch' }
    }
    $manifestRoot = Resolve-CampusNormalizedPath ([string]$Manifest.installRoot)
    if ([string]::IsNullOrWhiteSpace($manifestRoot) -or -not [string]::Equals($manifestRoot, $normExpectedRoot, [StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Valid = $false; Reason = 'InstallRootMismatch' }
    }

    # Zero-trust whitelist boundary: manifest itself can NEVER grant authority over arbitrary paths
    $allowedFilesSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($af in @(Get-CampusAllowedManagedRelativeFiles)) { [void]$allowedFilesSet.Add($af) }

    $allowedDirsSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($ad in @(Get-CampusAllowedManagedSubdirectories)) { [void]$allowedDirsSet.Add($ad) }

    foreach ($mf in @($Manifest.managedFiles)) {
        if ($null -eq $mf -or $null -eq $mf.PSObject.Properties['relativePath']) {
            return [pscustomobject]@{ Valid = $false; Reason = 'MalformedFileEntry' }
        }
        $rel = (([string]$mf.relativePath) -replace '/', '\').Trim()
        if ([string]::IsNullOrWhiteSpace($rel) -or [IO.Path]::IsPathRooted($rel) -or
            $rel.Contains(':') -or $rel -match '(^|\\)\.\.(\\|$)' -or $rel -match '[\x00-\x1f*?]') {
            return [pscustomobject]@{ Valid = $false; Reason = ('UnsafeManifestPath:' + $rel) }
        }
        if (-not $allowedFilesSet.Contains($rel) -or [string]::Equals($rel, 'install-manifest.json', [StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ Valid = $false; Reason = ('UnauthorizedManifestFile:' + $rel) }
        }
        $shaText = ([string]$mf.sha256).Trim()
        if ($shaText -notmatch '^[0-9a-fA-F]{64}$') {
            return [pscustomobject]@{ Valid = $false; Reason = ('InvalidFileSha256:' + $rel) }
        }
    }

    foreach ($md in @($Manifest.managedDirectories)) {
        $dirRel = (([string]$md) -replace '/', '\').Trim()
        if ([string]::IsNullOrWhiteSpace($dirRel) -or [IO.Path]::IsPathRooted($dirRel) -or
            $dirRel.Contains(':') -or $dirRel -match '(^|\\)\.\.(\\|$)' -or -not $allowedDirsSet.Contains($dirRel)) {
            return [pscustomobject]@{ Valid = $false; Reason = ('UnauthorizedManifestDirectory:' + $dirRel) }
        }
    }

    $se = $Manifest.systemEntries
    if ($null -eq $se) { return [pscustomobject]@{ Valid = $false; Reason = 'SystemEntriesNull' } }
    if ($null -ne $se.PSObject.Properties['task'] -and $null -ne $se.task) {
        if ([string]$se.task.taskPath -cne '\' -or ([string]$se.task.taskName -notin @('AHUCampusHelper', 'CampusAutoLogin'))) {
            return [pscustomobject]@{ Valid = $false; Reason = 'UnauthorizedManifestTask' }
        }
    }
    if ($null -ne $se.PSObject.Properties['runRegistry'] -and $null -ne $se.runRegistry) {
        if ([string]$se.runRegistry.valueName -notin @('AHUCampusHelperTray', 'CampusAutoLoginTray')) {
            return [pscustomobject]@{ Valid = $false; Reason = 'UnauthorizedManifestRunValue' }
        }
    }
    if ($null -ne $se.PSObject.Properties['uninstallRegistry'] -and $null -ne $se.uninstallRegistry) {
        if ([string]$se.uninstallRegistry.keyName -cne 'AHUCampusHelper') {
            return [pscustomobject]@{ Valid = $false; Reason = 'UnauthorizedManifestUninstallKey' }
        }
    }
    if ($null -ne $se.PSObject.Properties['desktopShortcut'] -and $null -ne $se.desktopShortcut) {
        if ([string]$se.desktopShortcut.fileName -cne (Get-CampusAppShortcutName)) {
            return [pscustomobject]@{ Valid = $false; Reason = 'UnauthorizedManifestDesktopShortcut' }
        }
    }
    if ($null -ne $se.PSObject.Properties['startMenuShortcut'] -and $null -ne $se.startMenuShortcut) {
        if ([string]$se.startMenuShortcut.fileName -cne (Get-CampusAppShortcutName)) {
            return [pscustomobject]@{ Valid = $false; Reason = 'UnauthorizedManifestStartMenuShortcut' }
        }
    }
    if ($null -ne $se.PSObject.Properties['startMenuUninstallShortcut'] -and $null -ne $se.startMenuUninstallShortcut) {
        if ([string]$se.startMenuUninstallShortcut.fileName -cne (Get-CampusUninstallShortcutName)) {
            return [pscustomobject]@{ Valid = $false; Reason = 'UnauthorizedManifestStartMenuUninstallShortcut' }
        }
    }

    $expectedDigest = Get-CampusManifestCanonicalDigest -Manifest $Manifest
    if (-not [string]::Equals([string]$Manifest.integritySha256, $expectedDigest, [StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Valid = $false; Reason = 'IntegrityHashMismatch' }
    }

    return [pscustomobject]@{ Valid = $true; Reason = 'Valid' }
}

function Read-CampusInstallManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootPath)
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        return [pscustomobject]@{ Exists = $false; Valid = $false; Reason = 'InvalidRoot'; Manifest = $null }
    }
    $manifestPath = Join-Path $normRoot 'install-manifest.json'
    if (-not [IO.File]::Exists($manifestPath)) {
        return [pscustomobject]@{ Exists = $false; Valid = $false; Reason = 'Missing'; Manifest = $null }
    }
    try {
        $item = Get-Item -LiteralPath $manifestPath -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            return [pscustomobject]@{ Exists = $true; Valid = $false; Reason = 'ReparsePoint'; Manifest = $null }
        }
        $raw = [IO.File]::ReadAllText($manifestPath, [Text.Encoding]::UTF8)
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        $check = Test-CampusInstallManifest -Manifest $parsed -ExpectedRoot $normRoot
        return [pscustomobject]@{
            Exists = $true
            Valid = [bool]$check.Valid
            Reason = [string]$check.Reason
            Manifest = $(if ($check.Valid) { $parsed } else { $null })
        }
    } catch {
        return [pscustomobject]@{ Exists = $true; Valid = $false; Reason = 'ParseError'; Manifest = $null }
    }
}

function Write-CampusInstallManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$AppVersion = '',
        [string]$TaskName = 'AHUCampusHelper',
        [bool]$TaskRegistered = $false,
        [string]$RunValueName = 'AHUCampusHelperTray',
        [bool]$RunRegistered = $false,
        [string]$UninstallKeyName = 'AHUCampusHelper',
        [bool]$UninstallRegistered = $false,
        [bool]$DesktopRequested = $false,
        [string]$DesktopStatus = 'NotRequested',
        [bool]$StartMenuRequested = $false,
        [string]$StartMenuStatus = 'NotRequested',
        [bool]$StartMenuUninstallRequested = $false,
        [string]$StartMenuUninstallStatus = 'NotRequested',
        [string]$MigratedFromRoot = '',
        [string[]]$VerifiedUserDataFiles = $null
    )
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot) -or -not [IO.Directory]::Exists($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('无法写入归属清单，安装目录无效：' + $RootPath))
    }
    $effVer = if (-not [string]::IsNullOrWhiteSpace($AppVersion)) { $AppVersion.Trim() } else { Get-CampusAppVersion }
    $ownerSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

    $payloadSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pf in @(Get-CampusPayloadRelativeFiles)) { [void]$payloadSet.Add($pf) }
    $convSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($cf in @('卸载.cmd', 'Uninstall-Release.ps1', 'CampusSetup.exe', '启动托盘.cmd', '使用说明.txt')) { [void]$convSet.Add($cf) }
    $verifiedUserSet = $null
    if ($PSBoundParameters.ContainsKey('VerifiedUserDataFiles') -and $null -ne $VerifiedUserDataFiles) {
        $verifiedUserSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($vuf in $VerifiedUserDataFiles) {
            if (-not [string]::IsNullOrWhiteSpace($vuf)) { [void]$verifiedUserSet.Add($vuf.Trim()) }
        }
    }

    $fileRecords = [Collections.Generic.List[object]]::new()
    foreach ($rel in @(Get-CampusPayloadRelativeFiles) + @('卸载.cmd', 'Uninstall-Release.ps1', 'CampusSetup.exe', '启动托盘.cmd', '使用说明.txt', 'config.json', 'credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'auth-record.json')) {
        $full = Join-Path $normRoot $rel
        if ([IO.File]::Exists($full) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $full))) {
            $cat = if ($payloadSet.Contains($rel)) { 'payload' } elseif ($convSet.Contains($rel)) { 'convenience' } else { 'userData' }
            if ($cat -eq 'userData') {
                if ($null -ne $verifiedUserSet) {
                    if (-not $verifiedUserSet.Contains($rel)) { continue }
                } else {
                    if (-not (Test-CampusManagedFileContentByPath -FilePath $full -RelativePath $rel)) { continue }
                }
            }
            $fileRecords.Add([pscustomobject]@{
                relativePath = $rel
                sha256 = (Get-CampusSha256HexFromFile -FilePath $full)
                category = $cat
            })
        }
    }

    $safeTaskName = if ($TaskName -in @('AHUCampusHelper', 'CampusAutoLogin')) { $TaskName } else { 'AHUCampusHelper' }
    $safeRunName = if ($RunValueName -in @('AHUCampusHelperTray', 'CampusAutoLoginTray')) { $RunValueName } else { 'AHUCampusHelperTray' }
    $safeUninstKey = if ($UninstallKeyName -eq 'AHUCampusHelper') { $UninstallKeyName } else { 'AHUCampusHelper' }

    $manifestObj = [ordered]@{
        schemaVersion = 1
        appId = 'AHU-Campus-Helper-Windows'
        appVersion = $effVer
        ownerSid = $ownerSid
        installRoot = $normRoot
        updatedUtc = [DateTime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        migratedFromRoot = $(if ([string]::IsNullOrWhiteSpace($MigratedFromRoot)) { '' } else { [string](Resolve-CampusNormalizedPath $MigratedFromRoot) })
        managedFiles = $fileRecords.ToArray()
        managedDirectories = @('Tray', 'bin', 'bin\x86', 'bin\x64', 'bin\arm64', 'cache')
        systemEntries = [pscustomobject]@{
            task = [pscustomobject]@{ registered = $TaskRegistered; taskPath = '\'; taskName = $safeTaskName }
            runRegistry = [pscustomobject]@{ registered = $RunRegistered; valueName = $safeRunName }
            uninstallRegistry = [pscustomobject]@{ registered = $UninstallRegistered; keyName = $safeUninstKey }
            desktopShortcut = [pscustomobject]@{ requested = $DesktopRequested; status = $DesktopStatus; fileName = (Get-CampusAppShortcutName) }
            startMenuShortcut = [pscustomobject]@{ requested = $StartMenuRequested; status = $StartMenuStatus; fileName = (Get-CampusAppShortcutName) }
            startMenuUninstallShortcut = [pscustomobject]@{ requested = $StartMenuUninstallRequested; status = $StartMenuUninstallStatus; fileName = (Get-CampusUninstallShortcutName) }
        }
        integritySha256 = ''
    }
    $psObj = [pscustomobject]$manifestObj
    $psObj.integritySha256 = Get-CampusManifestCanonicalDigest -Manifest $psObj

    $manifestPath = Join-Path $normRoot 'install-manifest.json'
    $tmpPath = Join-Path $normRoot ('.man-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + '.tmp')
    [IO.File]::WriteAllText($tmpPath, ($psObj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    try {
        if ([IO.File]::Exists($manifestPath)) {
            [IO.File]::Replace($tmpPath, $manifestPath, [NullString]::Value)
        } else {
            [IO.File]::Move($tmpPath, $manifestPath)
        }
    } finally {
        if ([IO.File]::Exists($tmpPath)) { try { [IO.File]::Delete($tmpPath) } catch { } }
    }
    return $psObj
}

function Test-CampusConfigIntegerRange {
    param($Value, [int]$Minimum, [int]$Maximum)
    if ($null -eq $Value -or $Value -is [bool] -or $Value -is [string]) { return $false }
    if ($Value -isnot [byte] -and $Value -isnot [sbyte] -and $Value -isnot [int16] -and
        $Value -isnot [uint16] -and $Value -isnot [int] -and $Value -isnot [uint32] -and
        $Value -isnot [int64] -and $Value -isnot [uint64]) { return $false }
    return ([decimal]$Value -ge $Minimum -and [decimal]$Value -le $Maximum)
}

function Test-CampusConfigNumberRange {
    param($Value, [double]$Minimum, [double]$Maximum)
    if ($null -eq $Value -or $Value -is [bool] -or $Value -is [string]) { return $false }
    if ($Value -isnot [byte] -and $Value -isnot [sbyte] -and $Value -isnot [int16] -and
        $Value -isnot [uint16] -and $Value -isnot [int] -and $Value -isnot [uint32] -and
        $Value -isnot [int64] -and $Value -isnot [uint64] -and $Value -isnot [single] -and
        $Value -isnot [double] -and $Value -isnot [decimal]) { return $false }
    $num = [double]$Value
    if ([double]::IsNaN($num) -or [double]::IsInfinity($num)) { return $false }
    return ($num -ge $Minimum -and $num -le $Maximum)
}

function Test-CampusConfigContentOwned {
    [CmdletBinding()]
    param(
        [string]$FilePath,
        [switch]$RequireCampusSpecificFields
    )
    # Format-compatibility validation for Campus v1 config.json (must match Get-CampusConfig in CampusConfig.psm1).
    # Note: config.json format compatibility alone NEVER establishes directory provenance in Get-CampusRootOwnershipEvaluation.
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fi = [IO.FileInfo]::new($FilePath)
        if ($fi.Length -le 2 -or $fi.Length -gt 524288L) { return $false }
        $rawText = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
        if ($rawText.IndexOf([char]0) -ge 0) { return $false }
        $cfgRaw = $rawText | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $cfgRaw -or $cfgRaw -isnot [System.Management.Automation.PSCustomObject]) {
            return $false
        }
        if ($null -eq $cfgRaw.PSObject.Properties['schemaVersion'] -or
            (-not (Test-CampusConfigIntegerRange $cfgRaw.schemaVersion 1 1))) {
            return $false
        }
        if ($null -eq $cfgRaw.PSObject.Properties['worker'] -or
            $null -eq $cfgRaw.worker -or
            $cfgRaw.worker -isnot [System.Management.Automation.PSCustomObject]) {
            return $false
        }

        $allowedRootKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($rk in @('schemaVersion', 'worker', 'app', 'logging')) { [void]$allowedRootKeys.Add($rk) }
        foreach ($p in $cfgRaw.PSObject.Properties) {
            if (-not $allowedRootKeys.Contains($p.Name)) { return $false }
        }

        $workerIntBounds = @{
            wifiRadioCheckSeconds = @(2, 300)
            wifiConnectCheckSeconds = @(2, 300)
            wiredBroadbandCheckSeconds = @(5, 600)
            checkIntervalSeconds = @(15, 3600)
            internetCheckSeconds = @(30, 3600)
            autoEnableWifiDelaySeconds = @(0, 3600)
            wifiRetryBaseSeconds = @(10, 1800)
            retryBaseSeconds = @(1, 86400)
            wifiEnablePollSeconds = @(1, 10)
            wifiEnableTimeoutSeconds = @(5, 60)
            wifiRetryMaxSeconds = @(60, 1800)
            retryMaxSeconds = @(1, 86400)
            requestTimeoutSeconds = @(1, 60)
            networkReadyTimeoutSeconds = @(1, 3600)
            heartbeatIntervalSeconds = @(5, 60)
        }
        $workerBoolSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($wb in @('enabled', 'checkAfterResume', 'reconnectWifi', 'autoEnableWifiWhenNoBroadband')) { [void]$workerBoolSet.Add($wb) }

        $appBoolSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($ab in @('startWithWindows', 'loginScriptEnabled', 'startWorkerOnLaunch', 'closeToTray', 'showNotifications', 'checkForUpdates')) { [void]$appBoolSet.Add($ab) }

        $workerFieldCount = 0
        $specificFieldCount = 0

        foreach ($wp in $cfgRaw.worker.PSObject.Properties) {
            $wName = $wp.Name
            $wVal  = $wp.Value
            if ($workerBoolSet.Contains($wName)) {
                if ($wVal -isnot [bool]) { return $false }
            } elseif ($workerIntBounds.ContainsKey($wName)) {
                $b = $workerIntBounds[$wName]
                if (-not (Test-CampusConfigIntegerRange $wVal $b[0] $b[1])) { return $false }
            } elseif ($wName -ceq 'networkChangeDebounceSeconds') {
                if (-not (Test-CampusConfigNumberRange $wVal 0.5 30.0)) { return $false }
            } elseif ($wName -ceq 'intervalPreset') {
                if ($wVal -isnot [string] -or ($wVal -notin @('powerSaving', 'balanced', 'fast', 'custom'))) { return $false }
            } elseif ($wName -ceq 'targetWifiProfile') {
                if ($wVal -isnot [string] -or $wVal.Length -gt 256) { return $false }
            } else {
                return $false
            }
            $workerFieldCount++
            if ($wName -cne 'enabled') { $specificFieldCount++ }
        }
        if ($workerFieldCount -lt 1) { return $false }
        if ($null -ne $cfgRaw.worker.PSObject.Properties['retryBaseSeconds'] -and $null -ne $cfgRaw.worker.PSObject.Properties['retryMaxSeconds']) {
            if ([int]$cfgRaw.worker.retryMaxSeconds -lt [int]$cfgRaw.worker.retryBaseSeconds) { return $false }
        }
        if ($null -ne $cfgRaw.worker.PSObject.Properties['wifiRetryBaseSeconds'] -and $null -ne $cfgRaw.worker.PSObject.Properties['wifiRetryMaxSeconds']) {
            if ([int]$cfgRaw.worker.wifiRetryMaxSeconds -lt [int]$cfgRaw.worker.wifiRetryBaseSeconds) { return $false }
        }

        if ($null -ne $cfgRaw.PSObject.Properties['app']) {
            if ($null -eq $cfgRaw.app -or $cfgRaw.app -isnot [System.Management.Automation.PSCustomObject]) { return $false }
            foreach ($ap in $cfgRaw.app.PSObject.Properties) {
                if ($appBoolSet.Contains($ap.Name)) {
                    if ($ap.Value -isnot [bool]) { return $false }
                } elseif ($ap.Name -ceq 'uiRefreshIntervalSeconds') {
                    if (-not (Test-CampusConfigIntegerRange $ap.Value 2 60)) { return $false }
                } elseif ($ap.Name -ceq 'themeMode') {
                    if ($ap.Value -isnot [string] -or ($ap.Value -notin @('system', 'light', 'dark'))) { return $false }
                } else {
                    return $false
                }
                $specificFieldCount++
            }
        }
        if ($null -ne $cfgRaw.PSObject.Properties['logging']) {
            if ($null -eq $cfgRaw.logging -or $cfgRaw.logging -isnot [System.Management.Automation.PSCustomObject]) { return $false }
            foreach ($lp in $cfgRaw.logging.PSObject.Properties) {
                if ($lp.Name -ceq 'retentionDays') {
                    if (-not (Test-CampusConfigIntegerRange $lp.Value 1 365)) { return $false }
                } elseif ($lp.Name -ceq 'maxFileSizeMb') {
                    if (-not (Test-CampusConfigIntegerRange $lp.Value 1 100)) { return $false }
                } else {
                    return $false
                }
                $specificFieldCount++
            }
        }

        if ($RequireCampusSpecificFields -and $specificFieldCount -lt 1) { return $false }
        return $true
    } catch {
        return $false
    }
}

function Test-CampusCredentialContentOwned {
    [CmdletBinding()]
    param(
        [string]$FilePath,
        [switch]$AllowLegacyManifestVerified
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fi = [IO.FileInfo]::new($FilePath)
        if ($fi.Length -le 10 -or $fi.Length -gt 1048576L) { return $false }
        $credObj = Import-Clixml -LiteralPath $FilePath -ErrorAction Stop
        if ($credObj -is [Management.Automation.PSCredential]) {
            if ([string]::IsNullOrWhiteSpace([string]$credObj.UserName)) { return $false }
            if ($null -eq $credObj.Password -or $credObj.Password.Length -le 0) { return $false }
            $plainPwd = $credObj.GetNetworkCredential().Password
            if ([string]::IsNullOrEmpty($plainPwd)) { return $false }

            $hasCampusAppTag = ($null -ne $credObj.PSObject.Properties['CampusCredentialApp'] -and
                [string]::Equals([string]$credObj.CampusCredentialApp, 'AHU-Campus-Helper-Windows', [StringComparison]::Ordinal))
            $hasDefaultVerTag = ($null -ne $credObj.PSObject.Properties['DefaultCredentialVersion'] -and
                ([string]$credObj.DefaultCredentialVersion) -cmatch '^[0-9a-f]{64}$')
            $hasCampusAccounts = $false

            if ($null -ne $credObj.PSObject.Properties['CampusAccounts'] -and -not [string]::IsNullOrWhiteSpace([string]$credObj.CampusAccounts)) {
                $extra = ([string]$credObj.CampusAccounts) | ConvertFrom-Json -ErrorAction Stop
                if ($null -eq $extra -or [int]$extra.schema -ne 1 -or $extra.entries -isnot [array]) { return $false }
                foreach ($ent in $extra.entries) {
                    if ($null -eq $ent -or [string]::IsNullOrWhiteSpace([string]$ent.user) -or [string]::IsNullOrWhiteSpace([string]$ent.cipher)) {
                        return $false
                    }
                    $secItem = ConvertTo-SecureString -String ([string]$ent.cipher) -ErrorAction Stop
                    if ($null -eq $secItem -or $secItem.Length -le 0) { return $false }
                }
                $hasCampusAccounts = $true
            }
            return ($hasCampusAppTag -or $hasDefaultVerTag -or $hasCampusAccounts -or [bool]$AllowLegacyManifestVerified)
        }
    } catch { }
    return $false
}

function Test-CampusWifiTargetContentOwned {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $plain = $null
    try {
        $fi = [IO.FileInfo]::new($FilePath)
        if ($fi.Length -le 8 -or $fi.Length -gt 262144L) { return $false }
        Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
        $cipher = [IO.File]::ReadAllBytes($FilePath)
        $entropy = [Text.Encoding]::UTF8.GetBytes('AHU.WifiTarget.v1')
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($cipher, $entropy, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        $xmlText = [Text.Encoding]::UTF8.GetString($plain)
        return ($xmlText.IndexOf('<WLANProfile', [StringComparison]::OrdinalIgnoreCase) -ge 0)
    } catch {
        return $false
    } finally {
        if ($null -ne $plain) { [Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Test-CampusLogFileOwned {
    [CmdletBinding()]
    param(
        [string]$FilePath,
        [switch]$RequireStrictFormat
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $leaf = [IO.Path]::GetFileName($FilePath)
    if ($leaf -notmatch '^campus(-(?:worker|startup|auth|tray|install|activity))?\.log(?:\.1|\.20\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))?$') {
        return $false
    }
    $allowedLogFields = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($lfKey in @('status', 'result', 'reason', 'attempts', 'submissions', 'interfaceIndex', 'errorType')) {
        [void]$allowedLogFields.Add($lfKey)
    }
    try {
        $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try {
            if ($fs.Length -le 0L -or $fs.Length -gt 134217728L) { return $false }
            $probeLen = [int][Math]::Min(8192L, $fs.Length)
            $buf = New-Object byte[] $probeLen
            $read = $fs.Read($buf, 0, $probeLen)
            for ($bi = 0; $bi -lt $read; $bi++) {
                if ($buf[$bi] -eq 0) { return $false }
            }
            $fs.Position = 0L
            $reader = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
            $checkedLines = 0
            while (-not $reader.EndOfStream -and $checkedLines -lt 32) {
                $line = $reader.ReadLine()
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                $trimmed = $line.Trim()
                $checkedLines++

                if ((-not $trimmed.StartsWith('{')) -or (-not $trimmed.EndsWith('}'))) {
                    return $false
                }
                $logObj = $trimmed | ConvertFrom-Json -ErrorAction Stop
                if ($null -eq $logObj -or $logObj -isnot [System.Management.Automation.PSCustomObject]) {
                    return $false
                }
                foreach ($lp in $logObj.PSObject.Properties) {
                    if ($lp.Name -cnotin @('timeUtc', 'component', 'level', 'event', 'fields')) {
                        return $false
                    }
                }
                $hasRawIsoTime = ($trimmed -match '"timeUtc"\s*:\s*"20\d{2}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}')
                $timePropVal = $logObj.PSObject.Properties['timeUtc']
                if ((-not $hasRawIsoTime) -or $null -eq $timePropVal -or $null -eq $timePropVal.Value -or
                    (($timePropVal.Value -isnot [string]) -and ($timePropVal.Value -isnot [DateTime]) -and ($timePropVal.Value -isnot [DateTimeOffset]))) {
                    return $false
                }
                if ($logObj.component -isnot [string] -or ([string]$logObj.component) -cnotin @('Worker', 'Startup', 'Auth', 'Tray', 'Install', 'Activity')) {
                    return $false
                }
                if ($logObj.level -isnot [string] -or ([string]$logObj.level) -cnotin @('Info', 'Warn', 'Error')) {
                    return $false
                }
                if ($logObj.event -isnot [string] -or ([string]$logObj.event) -notmatch '^[A-Za-z0-9_-]{1,48}$') {
                    return $false
                }
                if ($null -eq $logObj.PSObject.Properties['fields'] -or $null -eq $logObj.fields -or $logObj.fields -isnot [System.Management.Automation.PSCustomObject]) {
                    return $false
                }
                foreach ($fp in $logObj.fields.PSObject.Properties) {
                    if (-not $allowedLogFields.Contains($fp.Name)) {
                        return $false
                    }
                }
            }
            return ($checkedLines -gt 0)
        } finally {
            $fs.Dispose()
        }
    } catch {
        return $false
    }
}

function Write-CampusRetainedRootProvenance {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [string[]]$RetainedFileNames
    )
    if ([string]::IsNullOrWhiteSpace($NormalizedRoot) -or -not [IO.Directory]::Exists($NormalizedRoot)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $NormalizedRoot) { return $false }
    if ($null -eq $RetainedFileNames -or $RetainedFileNames.Count -eq 0) { return $false }
    try {
        Initialize-CampusFileIdentityNative
        Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
        $records = [Collections.Generic.List[object]]::new()
        foreach ($fn in $RetainedFileNames) {
            if ([string]::IsNullOrWhiteSpace($fn)) { continue }
            $fp = Join-Path $NormalizedRoot $fn
            if ([IO.File]::Exists($fp) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $fp))) {
                $records.Add([pscustomobject]@{
                    name = $fn
                    sha256 = (Get-CampusSha256HexFromFile -FilePath $fp)
                })
            }
        }
        if ($records.Count -eq 0) { return $false }
        $curSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $payload = [ordered]@{
            schemaVersion = 1
            appId = 'AHU-Campus-Helper-Windows'
            ownerSid = $curSid
            installRoot = $NormalizedRoot
            retainedUtc = [DateTime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            files = $records.ToArray()
        }
        $jsonBytes = [Text.Encoding]::UTF8.GetBytes(([pscustomobject]$payload | ConvertTo-Json -Depth 5 -Compress))
        $cipher = [Security.Cryptography.ProtectedData]::Protect(
            $jsonBytes,
            [Text.Encoding]::UTF8.GetBytes('AHU.RetainedRoot.v1'),
            [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        return [AHU.CampusNetwork.CampusFileIdentityNative]::WriteAdsBytes($NormalizedRoot, 'ahu-campus-retained', $cipher)
    } catch {
        return $false
    }
}

function Get-CampusRetainedRootProvenance {
    param([Parameter(Mandatory)][string]$NormalizedRoot)
    $emptyMap = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ([string]::IsNullOrWhiteSpace($NormalizedRoot) -or -not [IO.Directory]::Exists($NormalizedRoot)) {
        return [pscustomobject]@{ Valid = $false; FileHashMap = $emptyMap }
    }
    if (Test-CampusItemIsReparsePoint -LiteralPath $NormalizedRoot) {
        return [pscustomobject]@{ Valid = $false; FileHashMap = $emptyMap }
    }
    try {
        Initialize-CampusFileIdentityNative
        $cipher = [AHU.CampusNetwork.CampusFileIdentityNative]::ReadAdsBytes($NormalizedRoot, 'ahu-campus-retained')
        if ($null -eq $cipher -or $cipher.Length -lt 16) {
            return [pscustomobject]@{ Valid = $false; FileHashMap = $emptyMap }
        }
        Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
        $plain = [Security.Cryptography.ProtectedData]::Unprotect(
            $cipher,
            [Text.Encoding]::UTF8.GetBytes('AHU.RetainedRoot.v1'),
            [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        $obj = ([Text.Encoding]::UTF8.GetString($plain)) | ConvertFrom-Json -ErrorAction Stop
        $curSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        if ($null -eq $obj -or [int]$obj.schemaVersion -ne 1 -or
            (-not [string]::Equals([string]$obj.appId, 'AHU-Campus-Helper-Windows', [StringComparison]::Ordinal)) -or
            (-not [string]::Equals([string]$obj.ownerSid, $curSid, [StringComparison]::OrdinalIgnoreCase)) -or
            (-not [string]::Equals([string]$obj.installRoot, $NormalizedRoot, [StringComparison]::OrdinalIgnoreCase))) {
            return [pscustomobject]@{ Valid = $false; FileHashMap = $emptyMap }
        }
        foreach ($rec in @($obj.files)) {
            if ($null -ne $rec -and -not [string]::IsNullOrWhiteSpace([string]$rec.name) -and
                ([string]$rec.sha256 -match '^[0-9a-fA-F]{64}$')) {
                $emptyMap[[string]$rec.name] = ([string]$rec.sha256).ToLowerInvariant()
            }
        }
        return [pscustomobject]@{ Valid = ($emptyMap.Count -gt 0); FileHashMap = $emptyMap }
    } catch {
        return [pscustomobject]@{ Valid = $false; FileHashMap = $emptyMap }
    }
}

function Test-CampusPeBinaryOwned {
    param(
        [string]$FilePath,
        [string[]]$RequiredAsciiTokens
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try {
            if ($fs.Length -lt 2048L -or $fs.Length -gt 33554432L) { return $false }
            $bytes = New-Object byte[] ([int]$fs.Length)
            $offset = 0
            while ($offset -lt $bytes.Length) {
                $r = $fs.Read($bytes, $offset, ($bytes.Length - $offset))
                if ($r -le 0) { break }
                $offset += $r
            }
            if ($offset -lt 256 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return $false }
            $lfanew = [BitConverter]::ToInt32($bytes, 0x3C)
            if ($lfanew -lt 0x40 -or ($lfanew + 4) -gt $offset) { return $false }
            if ($bytes[$lfanew] -ne 0x50 -or $bytes[$lfanew + 1] -ne 0x45 -or $bytes[$lfanew + 2] -ne 0 -or $bytes[$lfanew + 3] -ne 0) {
                return $false
            }
            if ($null -eq $RequiredAsciiTokens -or $RequiredAsciiTokens.Count -eq 0) { return $true }
            $latin1 = [Text.Encoding]::GetEncoding('ISO-8859-1').GetString($bytes, 0, $offset)
            foreach ($tok in $RequiredAsciiTokens) {
                if (-not [string]::IsNullOrEmpty($tok) -and $latin1.IndexOf($tok, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    return $true
                }
            }
            return $false
        } finally {
            $fs.Dispose()
        }
    } catch {
        return $false
    }
}

function Test-CampusTextComponentOwned {
    param(
        [string]$FilePath,
        [string]$RelativePath
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $normRel = (($RelativePath -replace '/', '\').Trim()).TrimStart('\')
    try {
        $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        $text = ''
        try {
            if ($fs.Length -lt 8L -or $fs.Length -gt 4194304L) { return $false }
            $probeLen = [int][Math]::Min(8192L, $fs.Length)
            $buf = New-Object byte[] $probeLen
            $r = $fs.Read($buf, 0, $probeLen)
            for ($i = 0; $i -lt $r; $i++) {
                if ($buf[$i] -eq 0) { return $false }
            }
            $fs.Position = 0L
            $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
            $text = $sr.ReadToEnd()
        } finally {
            $fs.Dispose()
        }

        switch ($normRel.ToLowerInvariant()) {
            'campusinstall.psm1' {
                return ($text.IndexOf('Install-CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('Uninstall-CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campusnetwork.psm1' {
                return ($text.IndexOf('ConvertFrom-PortalJson', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('Get-PortalStatus', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campusstorage.psm1' {
                return ($text.IndexOf('Write-CampusAtomicJson', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('Read-CampusJson', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campusconfig.psm1' {
                return ($text.IndexOf('checkIntervalSeconds', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                        $text.IndexOf('New-DefaultCampusConfig', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                        $text.IndexOf('Get-CampusConfig', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campusdetection.psm1' {
                return ($text.IndexOf('CampusNetwork', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        ($text.IndexOf('172.16.253.3', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                         $text.IndexOf('Portal', [StringComparison]::OrdinalIgnoreCase) -ge 0))
            }
            'campusauthentication.psm1' {
                return ($text.IndexOf('auth-record.json', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                        $text.IndexOf('CampusPortal.exe', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campuscommands.psm1' {
                return ($text.IndexOf('Send-CampusWorkerCommand', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('Read-CampusWorkerCommand', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campusworker.psm1' {
                return ($text.IndexOf('worker-state.json', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('Campus', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'campusdiagnostics.psm1' {
                return ($text.IndexOf('Write-CampusLog', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('Export-CampusDiagnostics', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'login.ps1' {
                return (($text.IndexOf('CampusConfig', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                         $text.IndexOf('CampusAuthentication', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                         $text.IndexOf('CampusNetwork', [StringComparison]::OrdinalIgnoreCase) -ge 0) -and
                        ($text.IndexOf('Write-CampusLog', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                         $text.IndexOf('Invoke-Campus', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                         $text.IndexOf('172.16.253.3', [StringComparison]::OrdinalIgnoreCase) -ge 0))
            }
            'worker.ps1' {
                return ($text.IndexOf('CampusWorker', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                        $text.IndexOf('Start-CampusWorker', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'invoke-campusauthentication.ps1' {
                return ($text.IndexOf('CampusAuthentication', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('CampusConfig', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'runtime.ps1' {
                return ($text.IndexOf('PSModulePath', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'set-campuscredential.ps1' {
                return ($text.IndexOf('CampusStorage.psm1', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('CredentialPath', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'uninstall-release.ps1' {
                return ($text.IndexOf('Uninstall-CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('CampusInstall.psm1', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            '卸载.cmd' {
                return ($text.IndexOf('Uninstall-Release.ps1', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            '启动托盘.cmd' {
                return ($text.IndexOf('CampusTray.exe', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            '使用说明.txt' {
                return ($text.IndexOf('AHU 校园网助手', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $text.IndexOf('172.16.253.3', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            'bin\webview2-license.txt' {
                return ($text.IndexOf('WebView2', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                        $text.IndexOf('Microsoft', [StringComparison]::OrdinalIgnoreCase) -ge 0)
            }
            default {
                if ($normRel -imatch '^(setup\.ps1|setup\.cmd|install\.ps1|configurestartup\.ps1|uninstall\.ps1|uninstall\.cmd)$') {
                    return ($text.IndexOf('CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                            $text.IndexOf('AHUCampusHelper', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                            $text.IndexOf('CampusInstall', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                            $text.IndexOf('172.16.253.3', [StringComparison]::OrdinalIgnoreCase) -ge 0)
                }
                return $false
            }
        }
    } catch {
        return $false
    }
}

function Test-CampusUtcIsoTimestampValue {
    param(
        [Parameter(Mandatory)][string]$RawJson,
        [Parameter(Mandatory)][string]$PropertyName,
        $Value,
        [bool]$AllowEmpty = $false
    )
    $escaped = [Regex]::Escape($PropertyName)
    if ($AllowEmpty -and ($Value -is [string]) -and ($Value.Length -eq 0)) {
        return ($RawJson -match ('"' + $escaped + '"\s*:\s*""'))
    }
    if ($null -eq $Value) { return $false }
    if (($Value -isnot [string]) -and ($Value -isnot [DateTime]) -and ($Value -isnot [DateTimeOffset])) {
        return $false
    }
    $isIsoLiteral = ($RawJson -match ('"' + $escaped + '"\s*:\s*"20\d{2}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[^"]*"'))
    $isPs51DateLiteral = ($RawJson -match ('"' + $escaped + '"\s*:\s*"\\/Date\(\d{12,15}(?:[+-]\d{4})?\)\\/"'))
    if ((-not $isIsoLiteral) -and (-not $isPs51DateLiteral)) {
        return $false
    }
    if ($Value -is [string]) {
        if ($isPs51DateLiteral) {
            return ($Value -match '^/Date\(\d{12,15}(?:[+-]\d{4})?\)/$')
        }
        $dto = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dto)) {
            return $false
        }
    }
    return $true
}

function Test-CampusRuntimeJsonOwned {
    param(
        [string]$FilePath,
        [string]$RelativePath
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $normRel = (($RelativePath -replace '/', '\').Trim()).TrimStart('\').ToLowerInvariant()
    try {
        $fi = [IO.FileInfo]::new($FilePath)
        if ($fi.Length -lt 2L -or $fi.Length -gt 524288L) { return $false }
        $raw = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
        if ($raw.IndexOf([char]0) -ge 0) { return $false }
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $obj -or $obj -isnot [System.Management.Automation.PSCustomObject]) { return $false }

        switch ($normRel) {
            'auth-record.json' {
                $allowedAuthKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($ak in @('schemaVersion', 'attemptId', 'pending', 'lastAttemptUtc', 'cooldownUntilUtc',
                    'credentialVersion', 'configVersion', 'outcome', 'consecutiveFailures', 'paused',
                    'pauseCredentialVersion', 'lastReason', 'clockRollbackCorrected')) {
                    [void]$allowedAuthKeys.Add($ak)
                }
                foreach ($p in $obj.PSObject.Properties) {
                    if (-not $allowedAuthKeys.Contains($p.Name)) { return $false }
                }
                if ($null -eq $obj.PSObject.Properties['schemaVersion'] -or (-not (Test-CampusConfigIntegerRange $obj.schemaVersion 1 1))) { return $false }
                if ($null -eq $obj.PSObject.Properties['pending'] -or ($obj.pending -isnot [bool])) { return $false }
                if ($null -eq $obj.PSObject.Properties['paused'] -or ($obj.paused -isnot [bool])) { return $false }
                if ($null -ne $obj.PSObject.Properties['clockRollbackCorrected'] -and ($obj.clockRollbackCorrected -isnot [bool])) { return $false }
                if ($null -eq $obj.PSObject.Properties['consecutiveFailures'] -or (-not (Test-CampusConfigIntegerRange $obj.consecutiveFailures 0 ([int]::MaxValue)))) { return $false }
                foreach ($reqStr in @('attemptId', 'credentialVersion', 'configVersion', 'outcome', 'pauseCredentialVersion', 'lastReason')) {
                    if ($null -eq $obj.PSObject.Properties[$reqStr] -or ($obj.$reqStr -isnot [string])) { return $false }
                }
                if ($obj.outcome -cnotin @('None', 'Pending', 'Accepted', 'AlreadyOnline', 'ConfirmedOnline', 'Rejected', 'Unconfirmed', 'CredentialUpdated', 'Resumed')) {
                    return $false
                }
                if ($obj.lastReason -cnotmatch '^[A-Za-z]{1,48}$') { return $false }
                $parsedGuid = [Guid]::Empty
                if ($obj.attemptId.Length -gt 0 -and (-not [Guid]::TryParse($obj.attemptId, [ref]$parsedGuid))) { return $false }
                foreach ($verKey in @('credentialVersion', 'pauseCredentialVersion')) {
                    if ($obj.$verKey.Length -gt 0 -and ($obj.$verKey -cnotmatch '^[0-9a-f]{64}$')) { return $false }
                }
                if ($obj.configVersion.Length -gt 0 -and ($obj.configVersion -cne 'default') -and ($obj.configVersion -cnotmatch '^[0-9a-f]{64}$')) {
                    return $false
                }
                foreach ($tsKey in @('lastAttemptUtc', 'cooldownUntilUtc')) {
                    if ($null -eq $obj.PSObject.Properties[$tsKey]) { return $false }
                    if (-not (Test-CampusUtcIsoTimestampValue -RawJson $raw -PropertyName $tsKey -Value $obj.$tsKey -AllowEmpty $true)) { return $false }
                }
                return $true
            }
            'release-check.json' {
                if ($fi.Length -gt 4096L) { return $false }
                $allowedRelKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($rk in @('Format', 'LastSuccess', 'LastFailure', 'Notified', 'Skipped')) {
                    [void]$allowedRelKeys.Add($rk)
                }
                foreach ($p in $obj.PSObject.Properties) {
                    if (-not $allowedRelKeys.Contains($p.Name)) { return $false }
                }
                if ($null -eq $obj.PSObject.Properties['Format'] -or ($obj.Format -isnot [string]) -or ($obj.Format -cne 'AHU.CampusHelper.ReleaseCheck.1')) {
                    return $false
                }
                foreach ($tickKey in @('LastSuccess', 'LastFailure')) {
                    if ($null -ne $obj.PSObject.Properties[$tickKey]) {
                        $tv = $obj.$tickKey
                        if ($null -eq $tv -or $tv -is [bool] -or $tv -is [string]) { return $false }
                        if (-not ($tv -is [int] -or $tv -is [long] -or $tv -is [decimal])) { return $false }
                        $dec = [decimal]$tv
                        if ([math]::Floor($dec) -ne $dec -or $dec -lt 0 -or $dec -gt [decimal][long]::MaxValue) { return $false }
                    }
                }
                foreach ($verKey in @('Notified', 'Skipped')) {
                    if ($null -ne $obj.PSObject.Properties[$verKey] -and $null -ne $obj.$verKey) {
                        if ($obj.$verKey -isnot [string]) { return $false }
                        if ($obj.$verKey.Length -gt 0 -and ($obj.$verKey -cnotmatch '^(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}$')) {
                            return $false
                        }
                    }
                }
                return $true
            }
            'worker-state.json' {
                $allowedStateKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($sk in @(
                    'schemaVersion', 'instanceId', 'pid', 'startedUtc', 'heartbeatUtc', 'heartbeatIntervalSeconds',
                    'intervalPreset', 'lastCheckUtc', 'nextCheckUtc', 'nextAllowedUtc', 'lastCheckElapsedMs',
                    'nextCheckElapsedMs', 'lastWakeUtc', 'automaticPaused', 'wlanFailures', 'wlanLastAttemptUtc',
                    'lastWlanOutcome', 'wlanStatus', 'wlanReason', 'wlanRadioState', 'wlanNextAttemptUtc',
                    'wlanAutoEnablePhase', 'wlanAutoEnableDelaySeconds', 'wlanRadioEnableFailures',
                    'wlanRadioEnableLastAttemptUtc', 'wlanRadioEnableNextAttemptUtc', 'wlanAirplaneMode',
                    'broadbandState', 'accessMedium', 'campusWifiKind', 'lastWlanRetryResult', 'lastCommandId', 'lastCommandAction',
                    'lastCommandOutcome', 'lastCommandAtUtc', 'lastDetectResult', 'lastLoginReply',
                    'lastAuthFromClick', 'networkStage', 'lastDetectionKind', 'lastAuthOutcome', 'lastReason',
                    'configState', 'configReliable', 'usingLastValidConfig', 'paused', 'totalSubmissions',
                    'stateWriteFailed', 'running'
                )) {
                    [void]$allowedStateKeys.Add($sk)
                }
                foreach ($p in $obj.PSObject.Properties) {
                    if (-not $allowedStateKeys.Contains($p.Name)) { return $false }
                }
                if ($null -eq $obj.PSObject.Properties['schemaVersion'] -or (-not (Test-CampusConfigIntegerRange $obj.schemaVersion 1 1))) {
                    return $false
                }
                if ($null -eq $obj.PSObject.Properties['instanceId'] -or ($obj.instanceId -isnot [string]) -or ($obj.instanceId -cnotmatch '^[A-Za-z0-9_.:-]{2,128}$')) {
                    return $false
                }
                if ($null -eq $obj.PSObject.Properties['pid'] -or (-not (Test-CampusConfigIntegerRange $obj.pid 0 ([int]::MaxValue)))) {
                    return $false
                }
                if ($null -eq $obj.PSObject.Properties['running'] -or ($obj.running -isnot [bool])) {
                    return $false
                }
                foreach ($bKey in @('paused', 'automaticPaused', 'configReliable', 'usingLastValidConfig', 'stateWriteFailed', 'lastAuthFromClick')) {
                    if ($null -ne $obj.PSObject.Properties[$bKey] -and ($obj.$bKey -isnot [bool])) { return $false }
                }
                foreach ($intKey in @('wlanFailures', 'wlanAutoEnableDelaySeconds', 'wlanRadioEnableFailures', 'totalSubmissions')) {
                    if ($null -ne $obj.PSObject.Properties[$intKey] -and (-not (Test-CampusConfigIntegerRange $obj.$intKey 0 ([int]::MaxValue)))) { return $false }
                }
                if ($null -ne $obj.PSObject.Properties['heartbeatIntervalSeconds'] -and (-not (Test-CampusConfigIntegerRange $obj.heartbeatIntervalSeconds 1 3600))) {
                    return $false
                }
                $validNetworkStages = @('Starting', 'WaitingForNetwork', 'NetworkMismatch', 'Unknown', 'OnlineExternalFailure', 'Online', 'ExternalAvailable', 'AuthenticationNeeded')
                if ($null -eq $obj.PSObject.Properties['networkStage'] -or ($obj.networkStage -isnot [string]) -or ($obj.networkStage -cnotin $validNetworkStages)) {
                    return $false
                }
                if ($null -ne $obj.PSObject.Properties['accessMedium']) {
                    if ($obj.accessMedium -isnot [string] -or $obj.accessMedium -cnotin @('Wifi', 'Wired', 'Other', 'None', 'Unknown')) { return $false }
                }
                if ($null -ne $obj.PSObject.Properties['campusWifiKind']) {
                    if ($obj.campusWifiKind -isnot [string] -or $obj.campusWifiKind -cnotin @('AhuPortal', 'AhuDot1x', 'OtherWifi', 'None')) { return $false }
                }
                if ($null -eq $obj.PSObject.Properties['startedUtc'] -or $null -eq $obj.PSObject.Properties['heartbeatUtc']) {
                    return $false
                }
                foreach ($utcKey in @('startedUtc', 'heartbeatUtc', 'lastCheckUtc', 'nextCheckUtc', 'nextAllowedUtc', 'lastWakeUtc', 'wlanLastAttemptUtc', 'wlanNextAttemptUtc', 'wlanRadioEnableLastAttemptUtc', 'wlanRadioEnableNextAttemptUtc', 'lastCommandAtUtc')) {
                    if ($null -ne $obj.PSObject.Properties[$utcKey]) {
                        if (-not (Test-CampusUtcIsoTimestampValue -RawJson $raw -PropertyName $utcKey -Value $obj.$utcKey -AllowEmpty $true)) { return $false }
                    }
                }
                $hasCampusSubsystemField = $false
                foreach ($subKey in @('wlanStatus', 'wlanRadioState', 'configState', 'paused', 'automaticPaused', 'lastDetectionKind', 'lastCommandId')) {
                    if ($null -ne $obj.PSObject.Properties[$subKey]) { $hasCampusSubsystemField = $true; break }
                }
                return $hasCampusSubsystemField
            }
            'worker-state.json.heartbeat.json' {
                $allowedHbKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($hk in @('schemaVersion', 'instanceId', 'pid', 'heartbeatIntervalSeconds', 'heartbeatUtc')) {
                    [void]$allowedHbKeys.Add($hk)
                }
                foreach ($p in $obj.PSObject.Properties) {
                    if (-not $allowedHbKeys.Contains($p.Name)) { return $false }
                }
                if ($null -eq $obj.PSObject.Properties['schemaVersion'] -or (-not (Test-CampusConfigIntegerRange $obj.schemaVersion 1 1))) { return $false }
                if ($null -eq $obj.PSObject.Properties['instanceId'] -or ($obj.instanceId -isnot [string]) -or ($obj.instanceId -cnotmatch '^[A-Za-z0-9_.:-]{1,128}$')) { return $false }
                if ($null -eq $obj.PSObject.Properties['pid'] -or (-not (Test-CampusConfigIntegerRange $obj.pid 1 ([int]::MaxValue)))) { return $false }
                if ($null -ne $obj.PSObject.Properties['heartbeatIntervalSeconds'] -and (-not (Test-CampusConfigIntegerRange $obj.heartbeatIntervalSeconds 1 3600))) { return $false }
                if ($null -eq $obj.PSObject.Properties['heartbeatUtc'] -or (-not (Test-CampusUtcIsoTimestampValue -RawJson $raw -PropertyName 'heartbeatUtc' -Value $obj.heartbeatUtc -AllowEmpty $false))) { return $false }
                return $true
            }
            'command.json' {
                $allowedCmdKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($ck in @('schemaVersion', 'commandId', 'action', 'issuedUtc', 'expiresUtc', 'targetInstanceId')) {
                    [void]$allowedCmdKeys.Add($ck)
                }
                foreach ($p in $obj.PSObject.Properties) {
                    if (-not $allowedCmdKeys.Contains($p.Name)) { return $false }
                }
                if ($null -eq $obj.PSObject.Properties['schemaVersion'] -or (-not (Test-CampusConfigIntegerRange $obj.schemaVersion 1 1))) { return $false }
                if ($null -eq $obj.PSObject.Properties['action'] -or ($obj.action -isnot [string]) -or
                    ($obj.action -cnotin @('Detect', 'Authenticate', 'Pause', 'Resume', 'Stop', 'ReconnectWifi'))) {
                    return $false
                }
                if ($null -eq $obj.PSObject.Properties['commandId'] -or ($obj.commandId -isnot [string]) -or ($obj.commandId -cnotmatch '^[A-Za-z0-9_-]{4,64}$')) {
                    return $false
                }
                if ($null -eq $obj.PSObject.Properties['targetInstanceId'] -or ($obj.targetInstanceId -isnot [string]) -or ($obj.targetInstanceId -cnotmatch '^[A-Za-z0-9_.:-]{2,128}$')) {
                    return $false
                }
                $hasIssued = ($null -ne $obj.PSObject.Properties['issuedUtc'])
                $hasExpires = ($null -ne $obj.PSObject.Properties['expiresUtc'])
                if ($hasIssued -ne $hasExpires) { return $false }
                if ($hasIssued) {
                    if (-not (Test-CampusUtcIsoTimestampValue -RawJson $raw -PropertyName 'issuedUtc' -Value $obj.issuedUtc -AllowEmpty $false)) { return $false }
                    if (-not (Test-CampusUtcIsoTimestampValue -RawJson $raw -PropertyName 'expiresUtc' -Value $obj.expiresUtc -AllowEmpty $false)) { return $false }
                }
                return $true
            }
            default { return $false }
        }
    } catch {
        return $false
    }
}

function Test-CampusManagedFileContentByPath {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$RelativePath,
        [switch]$AllowLegacyManifestVerifiedCredential
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $cleanRel = (($RelativePath -replace '/', '\').Trim()).TrimStart('\')
    $relLower = $cleanRel.ToLowerInvariant()
    switch ($relLower) {
        'config.json' { return (Test-CampusConfigContentOwned -FilePath $FilePath) }
        'credential.xml' { return (Test-CampusCredentialContentOwned -FilePath $FilePath -AllowLegacyManifestVerified:$AllowLegacyManifestVerifiedCredential) }
        'dot1x-credential.xml' { return (Test-CampusCredentialContentOwned -FilePath $FilePath -AllowLegacyManifestVerified:$AllowLegacyManifestVerifiedCredential) }
        'wifi-target.bin' { return (Test-CampusWifiTargetContentOwned -FilePath $FilePath) }
        'auth-record.json' { return (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath $cleanRel) }
        'release-check.json' { return (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath $cleanRel) }
        'worker-state.json' { return (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath $cleanRel) }
        'worker-state.json.heartbeat.json' { return (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath $cleanRel) }
        'command.json' { return (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath $cleanRel) }
        'install-manifest.json' {
            try {
                $fi = [IO.FileInfo]::new($FilePath)
                if ($fi.Length -lt 10L -or $fi.Length -gt 524288L) { return $false }
                $mRaw = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
                if ($mRaw.IndexOf([char]0) -ge 0) { return $false }
                $mObj = $mRaw | ConvertFrom-Json -ErrorAction Stop
                if ($null -eq $mObj -or $mObj -isnot [System.Management.Automation.PSCustomObject]) { return $false }
                $curSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                return (([string]$mObj.appId -ceq 'AHU-Campus-Helper-Windows' -or [string]$mObj.appId -ceq 'AHUCampusHelper') -and
                        [string]::Equals([string]$mObj.ownerSid, $curSid, [StringComparison]::OrdinalIgnoreCase))
            } catch {
                return $false
            }
        }
        'tray\campustray.exe' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('AHU.CampusNetwork', 'CampusTray')) }
        'tray\campusnetwork.core.dll' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('AHU.CampusNetwork', 'NativeCampusWlanReconnector')) }
        'bin\campusportal.exe' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('AHU.CampusNetwork', 'CampusPortal')) }
        'bin\campusnetwork.core.dll' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('AHU.CampusNetwork', 'NativeCampusWlanReconnector')) }
        'campussetup.exe' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('AHU.CampusNetwork.Setup', 'UninstallWizardWindow')) }
        'bin\microsoft.web.webview2.core.dll' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('Microsoft.Web.WebView2.Core')) }
        'bin\x86\webview2loader.dll' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('CreateCoreWebView2Environment', 'WebView2Loader')) }
        'bin\x64\webview2loader.dll' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('CreateCoreWebView2Environment', 'WebView2Loader')) }
        'bin\arm64\webview2loader.dll' { return (Test-CampusPeBinaryOwned -FilePath $FilePath -RequiredAsciiTokens @('CreateCoreWebView2Environment', 'WebView2Loader')) }
        'task.xml' {
            try {
                $fi = [IO.FileInfo]::new($FilePath)
                if ($fi.Length -lt 5L -or $fi.Length -gt 524288L) { return $false }
                $tRaw = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
                return ($tRaw.IndexOf([char]0) -lt 0 -and (
                    $tRaw.IndexOf('<Task', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                    $tRaw.StartsWith('CAMPUS_MOCK_TASK_JSON:', [StringComparison]::Ordinal)
                ))
            } catch { return $false }
        }
        'startup.lnk' {
            try {
                $fi = [IO.FileInfo]::new($FilePath)
                if ($fi.Length -lt 76L -or $fi.Length -gt 262144L) { return $false }
                $hdr = New-Object byte[] 4
                $s = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                try { $r = $s.Read($hdr, 0, 4) } finally { $s.Dispose() }
                return ($r -eq 4 -and $hdr[0] -eq 0x4C -and $hdr[1] -eq 0 -and $hdr[2] -eq 0 -and $hdr[3] -eq 0)
            } catch { return $false }
        }
        default {
            return (Test-CampusTextComponentOwned -FilePath $FilePath -RelativePath $cleanRel)
        }
    }
}

function Test-CampusManagedRelativeFileOwned {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [Parameter(Mandatory)][string]$RelativePath,
        $ManifestRead = $null
    )
    $cleanRel = (($RelativePath -replace '/', '\').Trim()).TrimStart('\')
    if ([string]::IsNullOrWhiteSpace($cleanRel)) { return $false }
    $fullPath = Join-Path $NormalizedRoot $cleanRel
    if (-not [IO.File]::Exists($fullPath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $fullPath) { return $false }

    $relLower = $cleanRel.ToLowerInvariant()
    if ($relLower -eq 'install-manifest.json') {
        if ($null -ne $ManifestRead -and $ManifestRead.Valid) { return $true }
        return (Test-CampusManagedFileContentByPath -FilePath $fullPath -RelativePath $cleanRel)
    }

    $manifestRecord = $null
    if ($null -ne $ManifestRead -and $ManifestRead.Valid -and $null -ne $ManifestRead.Manifest) {
        foreach ($mf in @($ManifestRead.Manifest.managedFiles)) {
            if ($null -ne $mf -and [string]::Equals((([string]$mf.relativePath -replace '/', '\').Trim()), $cleanRel, [StringComparison]::OrdinalIgnoreCase)) {
                $manifestRecord = $mf
                break
            }
        }
    }

    # If a valid install-manifest.json recorded a payload or convenience component, its SHA-256 must match unmodified
    if ($null -ne $manifestRecord -and ([string]$manifestRecord.category -in @('payload', 'convenience'))) {
        try {
            $actualSha = Get-CampusSha256HexFromFile -FilePath $fullPath
            if (-not [string]::Equals($actualSha, [string]$manifestRecord.sha256, [StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
        } catch {
            return $false
        }
    }

    if ($relLower -eq 'credential.xml' -or $relLower -eq 'dot1x-credential.xml') {
        if (Test-CampusCredentialContentOwned -FilePath $fullPath) { return $true }
        $credLegacyVerified = $false
        try {
            $curCredSha = Get-CampusSha256HexFromFile -FilePath $fullPath
            if ($null -ne $manifestRecord -and [string]::Equals($curCredSha, [string]$manifestRecord.sha256, [StringComparison]::OrdinalIgnoreCase)) {
                $credLegacyVerified = $true
            } else {
                $retProv = Get-CampusRetainedRootProvenance -NormalizedRoot $NormalizedRoot
                if ($retProv.Valid -and $retProv.FileHashMap.ContainsKey($relLower) -and
                    [string]::Equals($curCredSha, $retProv.FileHashMap[$relLower], [StringComparison]::OrdinalIgnoreCase)) {
                    $credLegacyVerified = $true
                }
            }
        } catch { }
        if ($credLegacyVerified) {
            return (Test-CampusCredentialContentOwned -FilePath $fullPath -AllowLegacyManifestVerified)
        }
        return $false
    }

    return (Test-CampusManagedFileContentByPath -FilePath $fullPath -RelativePath $cleanRel)
}

function Test-CampusWebView2SessionMarkerOwned {
    param([string]$MarkerPath)
    if ([string]::IsNullOrWhiteSpace($MarkerPath) -or -not [IO.File]::Exists($MarkerPath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $MarkerPath) { return $false }
    try {
        $fi = [IO.FileInfo]::new($MarkerPath)
        if ($fi.Length -lt 10L -or $fi.Length -gt 16384L) { return $false }
        $obj = ([IO.File]::ReadAllText($MarkerPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $obj -or $obj -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        foreach ($mp in $obj.PSObject.Properties) {
            if ($mp.Name -cnotin @('appId', 'hostExe', 'ownerPid')) { return $false }
        }
        if (-not [string]::Equals([string]$obj.appId, 'AHU-Campus-Helper-Windows', [StringComparison]::Ordinal)) {
            return $false
        }
        if ($null -ne $obj.PSObject.Properties['hostExe'] -and
            (($obj.hostExe -isnot [string]) -or (-not [string]::Equals([string]$obj.hostExe, 'CampusPortal.exe', [StringComparison]::OrdinalIgnoreCase)))) {
            return $false
        }
        if ($null -ne $obj.PSObject.Properties['ownerPid'] -and (-not (Test-CampusConfigIntegerRange $obj.ownerPid 1 ([int]::MaxValue)))) {
            return $false
        }
        return $true
    } catch {
        return $false
    }
}

function Test-CampusMinidumpHeader {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try {
            if ($fs.Length -lt 32L) { return $false }
            $hdr = New-Object byte[] 6
            if ($fs.Read($hdr, 0, 6) -ne 6) { return $false }
            return ($hdr[0] -eq 0x4D -and $hdr[1] -eq 0x44 -and $hdr[2] -eq 0x4D -and $hdr[3] -eq 0x50 -and $hdr[4] -eq 0x93 -and $hdr[5] -eq 0xA7)
        } finally {
            $fs.Dispose()
        }
    } catch {
        return $false
    }
}

function Test-CampusChromiumPmaHeader {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try {
            if ($fs.Length -lt 4096L -or ($fs.Length % 4096L) -ne 0L) { return $false }
            $hdr = New-Object byte[] 4
            if ($fs.Read($hdr, 0, 4) -ne 4) { return $false }
            return ($hdr[0] -eq 0xDC -and $hdr[1] -eq 0x05 -and $hdr[2] -eq 0x83 -and $hdr[3] -eq 0x40)
        } finally {
            $fs.Dispose()
        }
    } catch {
        return $false
    }
}

function Test-CampusWebView2DirectorySegmentsOwned {
    param([string[]]$DirSegments)
    if ($null -eq $DirSegments -or $DirSegments.Count -eq 0) { return $true }
    $top = $DirSegments[0]

    if ([string]::Equals($top, 'Default', [StringComparison]::OrdinalIgnoreCase)) {
        if ($DirSegments.Count -eq 1) { return $true }
        $defSub = $DirSegments[1]
        if ($defSub -in @('Network', 'Sessions', 'Top Sites', 'Trust Tokens')) {
            return ($DirSegments.Count -eq 2)
        }
        $diskCacheDefaultSubs = @('Cache', 'Code Cache', 'GPUCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache', 'Shared Dictionary', 'Service Worker')
        if ($defSub -in $diskCacheDefaultSubs) {
            for ($i = 2; $i -lt $DirSegments.Count; $i++) {
                $seg = $DirSegments[$i]
                if (($seg -notin @('Cache_Data', 'No_Vary_Search', 'js', 'wasm', 'webui_js', 'index-dir', 'cache', 'CacheStorage', 'ScriptCache', 'Database')) -and
                    ($seg -cnotmatch '^(?:[0-9a-f]{16,64}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9]{1,4})$')) {
                    return $false
                }
            }
            return $true
        }
        $levelDbDefaultSubs = @(
            'Local Storage', 'Session Storage', 'IndexedDB', 'blob_storage', 'databases', 'File System',
            'Platform Notifications', 'Sync Data', 'Web Applications', 'AutofillStrikeDatabase', 'BudgetDatabase',
            'ClientCertificates', 'commerce_subscription_db', 'coupon_db', 'discounts_db', 'discount_infos_db',
            'shared_proto_db', 'SharedProtoDB', 'Download Service', 'Extension Rules', 'Extension Scripts',
            'Extension State', 'Feature Engagement Tracker', 'GCM Store', 'optimization_guide_hint_cache_store',
            'optimization_guide_model_and_features_store', 'parcel_tracking_db', 'PersistentOriginTrials',
            'Safe Browsing Network', 'Search Logos', 'Segmentation Platform', 'Site Characteristics Database',
            'Storage', 'VideoDecodeStats', 'WebrtcVideoStats'
        )
        if ($defSub -in $levelDbDefaultSubs) {
            for ($i = 2; $i -lt $DirSegments.Count; $i++) {
                $seg = $DirSegments[$i]
                if (($seg -notin @('leveldb', 'LevelDB', 'metadata', 'EntryDB', 'Files', 'AvailabilityDB', 'EventDB', 'Encryption', 'SegmentInfoDB', 'SignalDB', 'SignalStorageConfigDB', 'ext', '000')) -and
                    ($seg -notmatch '^(?:[a-zA-Z0-9_.-]+@[0-9]+|[a-zA-Z]+_[a-zA-Z0-9_.-]+_[0-9]+)\.indexeddb\.(?:leveldb|blob)$') -and
                    ($seg -cnotmatch '^(?:[0-9a-f]{16,64}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$')) {
                    return $false
                }
            }
            return $true
        }
        return $false
    }

    if ([string]::Equals($top, 'BrowserMetrics', [StringComparison]::OrdinalIgnoreCase)) {
        return ($DirSegments.Count -eq 1)
    }
    if ([string]::Equals($top, 'Crashpad', [StringComparison]::OrdinalIgnoreCase)) {
        return ($DirSegments.Count -eq 1 -or ($DirSegments.Count -eq 2 -and ($DirSegments[1] -in @('reports', 'attachments'))))
    }
    if ([string]::Equals($top, 'GPUPersistentCache', [StringComparison]::OrdinalIgnoreCase)) {
        if ($DirSegments.Count -eq 1) { return $true }
        if ($DirSegments[1] -notin @('DawnGraphiteCache', 'DawnWebGPUCache', 'ShaderCache')) { return $false }
        if ($DirSegments.Count -eq 2) { return $true }
        return ($DirSegments.Count -eq 3 -and ($DirSegments[2] -cmatch '^[A-Z0-9]{16,64}$'))
    }
    if ($top -in @('ShaderCache', 'GrShaderCache', 'GraphiteDawnCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache')) {
        return ($DirSegments.Count -eq 1 -or ($DirSegments.Count -eq 2 -and ($DirSegments[1] -in @('Cache_Data', 'index-dir'))))
    }
    if ([string]::Equals($top, 'SmartScreen', [StringComparison]::OrdinalIgnoreCase)) {
        return ($DirSegments.Count -eq 1 -or ($DirSegments.Count -eq 2 -and [string]::Equals($DirSegments[1], 'RemoteData', [StringComparison]::OrdinalIgnoreCase)))
    }
    if ($top -in @('component_crx_cache', 'Component CRX Cache', 'extensions_crx_cache')) {
        return ($DirSegments.Count -eq 1)
    }
    if ([string]::Equals($top, 'Subresource Filter', [StringComparison]::OrdinalIgnoreCase)) {
        if ($DirSegments.Count -eq 1) { return $true }
        if ($DirSegments[1] -in @('Unindexed Rules', 'Indexed Rules')) {
            if ($DirSegments.Count -eq 2) { return $true }
            if ($DirSegments.Count -eq 3) { return ($DirSegments[2] -match '^\d+(?:\.\d+){0,4}$') }
            return ($DirSegments.Count -eq 4 -and ($DirSegments[2] -match '^\d+$') -and ($DirSegments[3] -match '^\d+(?:\.\d+){1,4}$'))
        }
        return ($DirSegments.Count -eq 2 -and ($DirSegments[1] -match '^\d+(?:\.\d+){1,4}$'))
    }
    $componentTopDirs = @(
        'Speech Recognition', 'TrustTokenKeyCommitments', 'CertificateRevocation',
        'OriginTrials', 'PKIMetadata', 'Safe Browsing', 'Trust Protection Lists', 'ZxcvbnData', 'MEIPreload',
        'FirstPartySetsPreloaded', 'hyphen-data', 'WidevineCdm', 'SwReporter', 'Snapshots',
        'AutoLaunchProtocolsComponent', 'ClientSidePhishing', 'Crowd Deny', 'DesktopSharingHub',
        'FileTypePolicies', 'InterventionPolicyDatabase', 'OptimizationHints', 'SafetyTips',
        'SSLErrorAssistant', 'TLSDeprecationConfig', 'TpcdMetadata', 'WebStore'
    )
    if ($top -in $componentTopDirs) {
        return ($DirSegments.Count -eq 1 -or ($DirSegments.Count -eq 2 -and ($DirSegments[1] -match '^\d+(?:\.\d+){1,4}$')))
    }
    return $false
}

function Test-CampusBackupOrUserCopyName {
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return $true }
    if ($Name.EndsWith('~', [StringComparison]::Ordinal) -or $Name.EndsWith('#', [StringComparison]::Ordinal) -or $Name.StartsWith('.#', [StringComparison]::Ordinal)) { return $true }
    $ext = [IO.Path]::GetExtension($Name)
    if ((-not [string]::IsNullOrEmpty($ext)) -and ($ext -in @('.bak', '.old', '.orig', '.backup', '.bkp', '.copy', '.save', '.sav', '.tmp', '.temp', '.swp', '.swo'))) {
        return $true
    }
    return ($Name -imatch '(?: - Copy(?:$|\s|\.)| - \u526F\u672C(?:$|\s|\.)|[._\s-]\u526F\u672C(?:$|\s|\.)|^\u526F\u672C\s|\s\(\d+\)(?:$|\.)|[._-](?:bak|old|orig|backup|bkp|copy|save|sav|tmp|temp)(?:$|\.|[0-9_-]))')
}

function Test-CampusChromiumPreferencesBackupOwned {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fi = [IO.FileInfo]::new($FilePath)
        if ($fi.Length -lt 128L -or $fi.Length -gt 4194304L) { return $false }
        $obj = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $obj -or $obj -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        $profProp = $obj.PSObject.Properties['profile']
        if ($null -eq $profProp -or $null -eq $profProp.Value -or $profProp.Value -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        $prof = $profProp.Value
        $verProp = $prof.PSObject.Properties['created_by_version']
        $timeProp = $prof.PSObject.Properties['creation_time']
        $exitProp = $prof.PSObject.Properties['exit_type']
        if ($null -eq $verProp -or ($verProp.Value -isnot [string]) -or ($verProp.Value -cnotmatch '^\d+\.\d+\.\d+\.\d+$')) { return $false }
        if ($null -eq $timeProp -or ($timeProp.Value -isnot [string]) -or ($timeProp.Value -cnotmatch '^\d{10,25}$')) { return $false }
        if ($null -eq $exitProp -or ($exitProp.Value -isnot [string]) -or ($exitProp.Value -cnotmatch '^[A-Za-z]{3,32}$')) { return $false }
        $sessProp = $obj.PSObject.Properties['sessions']
        if ($null -ne $sessProp -and $null -ne $sessProp.Value -and $sessProp.Value -is [System.Management.Automation.PSCustomObject]) {
            return $true
        }
        $extProp = $obj.PSObject.Properties['extensions']
        if ($null -ne $extProp -and $null -ne $extProp.Value -and $extProp.Value -is [System.Management.Automation.PSCustomObject]) {
            $lastVerProp = $extProp.Value.PSObject.Properties['last_chrome_version']
            if ($null -ne $lastVerProp -and ($lastVerProp.Value -is [string]) -and ($lastVerProp.Value -cmatch '^\d+\.\d+\.\d+\.\d+$')) {
                return $true
            }
        }
        return $false
    } catch {
        return $false
    }
}

function Test-CampusChromiumSecurePreferencesBackupOwned {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    try {
        $fi = [IO.FileInfo]::new($FilePath)
        if ($fi.Length -lt 128L -or $fi.Length -gt 4194304L) { return $false }
        $obj = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $obj -or $obj -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        $protProp = $obj.PSObject.Properties['protection']
        if ($null -eq $protProp -or $null -eq $protProp.Value -or $protProp.Value -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        $macsProp = $protProp.Value.PSObject.Properties['macs']
        $superProp = $protProp.Value.PSObject.Properties['super_mac']
        if ($null -eq $macsProp -or $null -eq $macsProp.Value -or $macsProp.Value -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        if (@($macsProp.Value.PSObject.Properties).Count -eq 0) { return $false }
        return ($null -ne $superProp -and ($superProp.Value -is [string]) -and ($superProp.Value -cmatch '^[0-9A-F]{64}$'))
    } catch {
        return $false
    }
}

function Test-CampusWebView2InternalFileOwned {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$EbWebViewRoot,
        [bool]$HasOwnedSessionMarker = $false
    )
    # Positive item-by-item Chromium WebView2 artifact predicate (1-to-1 consistent with CampusPortal.cs).
    # Requires verified session provenance ($HasOwnedSessionMarker), rejects backup/user-copy suffixes unless verified Chromium PrefStore backup schema matches, and verifies binary magic headers.
    if (-not $HasOwnedSessionMarker) { return $false }
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $normFile = Resolve-CampusNormalizedPath $FilePath
    $normEb = Resolve-CampusNormalizedPath $EbWebViewRoot
    if ([string]::IsNullOrWhiteSpace($normFile) -or [string]::IsNullOrWhiteSpace($normEb)) { return $false }
    $ebPrefix = $normEb.TrimEnd('\', '/') + '\'
    if (-not $normFile.StartsWith($ebPrefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }

    $relInEb = (($normFile.Substring($ebPrefix.Length) -replace '/', '\').Trim('\'))
    if ([string]::IsNullOrWhiteSpace($relInEb)) { return $false }
    $segs = @($relInEb -split '\\')
    if ($segs.Count -gt 1) {
        $parentSegs = [string[]]@($segs[0..($segs.Count - 2)])
        foreach ($pSeg in $parentSegs) {
            if (Test-CampusBackupOrUserCopyName -Name $pSeg) { return $false }
        }
        if (-not (Test-CampusWebView2DirectorySegmentsOwned -DirSegments $parentSegs)) {
            return $false
        }
    }
    $fn = $segs[$segs.Count - 1]
    if ($segs.Count -eq 2 -and [string]::Equals($segs[0], 'Default', [StringComparison]::OrdinalIgnoreCase)) {
        if ([string]::Equals($fn, 'Preferences.bak', [StringComparison]::Ordinal)) {
            return (Test-CampusChromiumPreferencesBackupOwned -FilePath $normFile)
        }
        if ([string]::Equals($fn, 'Secure Preferences.bak', [StringComparison]::Ordinal)) {
            return (Test-CampusChromiumSecurePreferencesBackupOwned -FilePath $normFile)
        }
    }
    if (Test-CampusBackupOrUserCopyName -Name $fn) { return $false }

    # 1. Direct child of EBWebView\ (exact Chromium root artifact names only; backup-suffixed & user copies excluded)
    if ($segs.Count -eq 1) {
        return ($fn -cin @(
            'Local State', 'First Run', 'Last Version', 'Last Browser',
            'LOCK', 'lockfile', 'LOG', 'Variations', 'VariationsSeed',
            'VariationsSeedV1', 'VariationsSeedV2', 'VariationsSafeSeed', 'VariationsSafeSeedV1',
            'VariationsSafeSeedV2', 'VariationsRuntimeSeed', 'VariationsRuntimeSeedV1',
            'VariationsRuntimeSeedV2', 'DevToolsActivePort',
            'CrashpadMetrics.pma', 'CrashpadMetrics-active.pma',
            'BrowserMetrics-spare.pma', 'DeferredBrowserMetrics-spare.pma'
        ))
    }

    $topDir = $segs[0]

    # 2. Under EBWebView\Default\...
    if ([string]::Equals($topDir, 'Default', [StringComparison]::OrdinalIgnoreCase)) {
        if ($segs.Count -eq 2) {
            if ([string]::Equals($fn, 'README', [StringComparison]::Ordinal)) {
                return $HasOwnedSessionMarker
            }
            if ($fn -cin @(
                'Preferences', 'Secure Preferences',
                'Cookies', 'Cookies-journal', 'Cookies-wal', 'Cookies-shm',
                'History', 'History-journal', 'History-wal', 'History-shm',
                'Favicons', 'Favicons-journal', 'Favicons-wal', 'Favicons-shm',
                'Web Data', 'Web Data-journal', 'Web Data-wal', 'Web Data-shm',
                'Top Sites', 'Top Sites-journal', 'Top Sites-wal', 'Top Sites-shm',
                'Shortcuts', 'Shortcuts-journal',
                'Login Data', 'Login Data-journal', 'Login Data For Account', 'Login Data For Account-journal',
                'Visited Links', 'Network Persistent State', 'TransportSecurity',
                'Reporting and NEL', 'Reporting and NEL-journal',
                'Trust Tokens', 'Trust Tokens-journal',
                'DIPS', 'DIPS-journal', 'DIPS-wal', 'DIPS-shm',
                'Shared Dictionary', 'QuotaManager', 'QuotaManager-journal',
                'ServerCertificate', 'ServerCertificate-journal',
                'Vpn Tokens', 'Vpn Tokens-journal',
                'BookmarkMergedSurfaceOrdering', 'Bookmarks',
                'heavy_ad_intervention_opt_out.db', 'heavy_ad_intervention_opt_out.db-journal',
                'declarative_performance_observer.db', 'declarative_performance_observer.db-journal',
                'Network Action Predictor', 'Network Action Predictor-journal',
                'DownloadMetadata', 'Affiliation Database', 'Affiliation Database-journal',
                'BrowsingTopicsSiteData', 'BrowsingTopicsSiteData-journal', 'BrowsingTopicsState',
                'MediaDeviceSalts', 'MediaDeviceSalts-journal',
                'LOCK', 'LOG', 'CURRENT'
            )) {
                return $true
            }
            return ($fn -cmatch '^(?:MANIFEST-\d{6}|[0-9]{6}\.(?:log|ldb))$')
        }

        $defSub = $segs[1]
        if ([string]::Equals($defSub, 'Network', [StringComparison]::OrdinalIgnoreCase)) {
            return ($segs.Count -eq 3 -and ($fn -cin @(
                'Cookies', 'Cookies-journal', 'Cookies-wal', 'Cookies-shm',
                'Network Persistent State', 'NetworkDataMigrated',
                'Reporting and NEL', 'Reporting and NEL-journal',
                'Trust Tokens', 'Trust Tokens-journal',
                'TransportSecurity', 'ServerCertificate', 'ServerCertificate-journal',
                'Device Bound Sessions', 'Device Bound Sessions-journal',
                'SCT Auditing Pending Reports', 'Sdch Dictionaries',
                'FirstPartySets.db', 'FirstPartySets.db-journal', 'LOCK', 'LOG'
            )))
        }
        if ([string]::Equals($defSub, 'Sessions', [StringComparison]::OrdinalIgnoreCase)) {
            return ($segs.Count -eq 3 -and (($fn -cin @('LOCK', 'LOG', 'CURRENT')) -or ($fn -cmatch '^(?:Session_[0-9]+|Tabs_[0-9]+)$')))
        }
        if ($defSub -in @('Top Sites', 'Trust Tokens')) {
            return ($segs.Count -eq 3 -and ($fn -cin @('Top Sites', 'Top Sites-journal', 'Trust Tokens', 'Trust Tokens-journal', 'LOCK', 'LOG')))
        }
        if ($defSub -in @('Cache', 'Code Cache', 'GPUCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache', 'Shared Dictionary', 'Service Worker')) {
            if ($fn -cin @('index', 'the-real-index', 'data_0', 'data_1', 'data_2', 'data_3', 'data_4', 'data_5', 'journal', 'db', 'db-journal', 'LOCK', 'LOG', 'CURRENT')) {
                return $true
            }
            return ($fn -cmatch '^(?:f_[0-9a-f]{6,8}|[0-9a-f]{16}_[0-9s]|MANIFEST-\d{6}|[0-9]{6}\.(?:log|ldb))$')
        }
        # Verified LevelDB / ProtoDB / Storage subsystem under Default\<defSub>
        if ($fn -cin @('LOCK', 'LOG', 'CURRENT', 'Version')) {
            return $true
        }
        return ($fn -cmatch '^(?:MANIFEST-\d{6}|[0-9]{6}\.(?:log|ldb|sst))$')
    }

    # 3. Non-Default top-level Chromium directories under EBWebView\
    if ([string]::Equals($topDir, 'BrowserMetrics', [StringComparison]::OrdinalIgnoreCase)) {
        return ($segs.Count -eq 2 -and ($fn -cmatch '^BrowserMetrics-[0-9A-F]{8}-[0-9A-F]{1,8}\.pma$') -and (Test-CampusChromiumPmaHeader -FilePath $normFile))
    }
    if ([string]::Equals($topDir, 'Crashpad', [StringComparison]::OrdinalIgnoreCase)) {
        if ($segs.Count -eq 2) {
            return ($fn -cin @('metadata', 'settings.dat', 'throttle_store.dat'))
        }
        return ($segs.Count -eq 3 -and
                [string]::Equals($segs[1], 'reports', [StringComparison]::OrdinalIgnoreCase) -and
                ($fn -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.dmp$') -and
                (Test-CampusMinidumpHeader -FilePath $normFile))
    }
    if ([string]::Equals($topDir, 'GPUPersistentCache', [StringComparison]::OrdinalIgnoreCase)) {
        return ($fn -cin @('cache.db', 'cache.db-wal', 'cache.db-shm', 'cache.journal', 'index', 'data_0', 'data_1', 'data_2', 'data_3'))
    }
    if ($topDir -in @('ShaderCache', 'GrShaderCache', 'GraphiteDawnCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache')) {
        if ($fn -cin @('index', 'the-real-index', 'data_0', 'data_1', 'data_2', 'data_3', 'data_4', 'data_5')) {
            return $true
        }
        return ($fn -cmatch '^(?:f_[0-9a-f]{6,8}|[0-9a-f]{16}_[0-9s])$')
    }
    if ([string]::Equals($topDir, 'SmartScreen', [StringComparison]::OrdinalIgnoreCase)) {
        return ($segs.Count -eq 3 -and [string]::Equals($segs[1], 'RemoteData', [StringComparison]::OrdinalIgnoreCase) -and
                ($fn -cmatch '^(?:customSettings(?:_[0-9A-F]{32})?|edgeSettings(?:_[0-9]+(?:\.[0-9]+)*-[0-9]+)?|topTraffic(?:_[0-9]{10,24})?|warnList(?:_[0-9]+(?:\.[0-9]+)*-[0-9]+)?)$'))
    }
    if ($topDir -in @('component_crx_cache', 'Component CRX Cache', 'extensions_crx_cache')) {
        return ($segs.Count -eq 2 -and ([string]::Equals($fn, 'metadata.json', [StringComparison]::Ordinal) -or ($fn -cmatch '^(?:[a-p]{32}_[0-9]+\.[0-9a-f]{64}|[0-9a-f]{64})$')))
    }
    return $false
}

function Assert-CampusFileNotActivelyOpen {
    param([Parameter(Mandatory)][string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return }
    Initialize-CampusFileIdentityNative
    $extPath = [AHU.CampusNetwork.CampusFileIdentityNative]::ToExtendedPath((Resolve-CampusNormalizedPath $FilePath))
    try {
        $fs = [IO.File]::Open($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
        $fs.Dispose()
    } catch {
        $ex = $_.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) { $ex = $ex.InnerException }
        if ($ex -is [UnauthorizedAccessException]) {
            # Note: ReadOnly attribute does NOT block FileAccess::Read; UnauthorizedAccess on FileAccess::Read is a real DACL denial
            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('检测缓存或组件文件权限时被拒绝访问：' + $FilePath + '。卸载重试入口已完整保留，请恢复访问权限后从原入口重试。') -InnerException $ex)
        }
        if ($ex -is [IO.FileNotFoundException] -or $ex -is [IO.DirectoryNotFoundException]) { return }
        if ($ex -is [IO.IOException]) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('清理文件期间检测到该文件正被其他进程占用或锁定：' + $FilePath + '。卸载重试入口已完整保留，请关闭占用该文件的程序后从原入口重试。') -InnerException $ex)
        }
        throw
    }
}

function Get-CampusNonReparseFilesRecursiveStrict {
    param([Parameter(Mandatory)][string]$DirectoryPath)
    $collected = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($DirectoryPath) -or -not [IO.Directory]::Exists($DirectoryPath)) {
        return $collected.ToArray()
    }
    if (Test-CampusItemIsReparsePoint -LiteralPath $DirectoryPath) {
        return $collected.ToArray()
    }
    foreach ($child in @(Get-CampusChildItemsStrict -LiteralPath $DirectoryPath)) {
        if (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        if ($child.PSIsContainer) {
            foreach ($subF in @(Get-CampusNonReparseFilesRecursiveStrict -DirectoryPath $child.FullName)) {
                $collected.Add($subF)
            }
        } else {
            $collected.Add($child.FullName)
        }
    }
    return $collected.ToArray()
}

function Test-CampusEbWebViewTreeOnlyOwnedEmptyDirs {
    param(
        [Parameter(Mandatory)][string]$CurrentDir,
        [Parameter(Mandatory)][string]$EbWebViewRoot
    )
    if ([string]::IsNullOrWhiteSpace($CurrentDir) -or -not [IO.Directory]::Exists($CurrentDir)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $CurrentDir) { return $false }
    $normCur = Resolve-CampusNormalizedPath $CurrentDir
    $normEb = Resolve-CampusNormalizedPath $EbWebViewRoot
    if ([string]::IsNullOrWhiteSpace($normCur) -or [string]::IsNullOrWhiteSpace($normEb)) { return $false }
    $ebPrefix = $normEb.TrimEnd('\', '/') + '\'
    $dirSegs = [string[]]@()
    if (-not [string]::Equals($normCur.TrimEnd('\', '/'), $normEb.TrimEnd('\', '/'), [StringComparison]::OrdinalIgnoreCase)) {
        if (-not $normCur.StartsWith($ebPrefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        $relDir = (($normCur.Substring($ebPrefix.Length) -replace '/', '\').Trim('\'))
        if (-not [string]::IsNullOrWhiteSpace($relDir)) {
            $dirSegs = [string[]]@($relDir -split '\\')
        }
    }
    if (-not (Test-CampusWebView2DirectorySegmentsOwned -DirSegments $dirSegs)) { return $false }
    foreach ($child in @(Get-CampusChildItemsStrict -LiteralPath $CurrentDir)) {
        if (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        if (-not $child.PSIsContainer) { return $false }
        if (-not (Test-CampusEbWebViewTreeOnlyOwnedEmptyDirs -CurrentDir $child.FullName -EbWebViewRoot $EbWebViewRoot)) {
            return $false
        }
    }
    return $true
}

function Get-CampusWebView2ProfileCleanupPlan {
    param(
        [Parameter(Mandatory)][string]$ProfileDirectoryPath,
        [switch]$CheckActiveHandles
    )
    if ([string]::IsNullOrWhiteSpace($ProfileDirectoryPath) -or -not [IO.Directory]::Exists($ProfileDirectoryPath)) {
        return [pscustomobject]@{ Owned = $false; Files = @(); HasPersonalResidual = $false }
    }
    if (Test-CampusItemIsReparsePoint -LiteralPath $ProfileDirectoryPath) {
        return [pscustomobject]@{ Owned = $false; Files = @(); HasPersonalResidual = $false }
    }
    $leaf = [IO.Path]::GetFileName($ProfileDirectoryPath.TrimEnd('\', '/'))
    if ($leaf -notmatch '^(?i)(w-[0-9a-f]{12}|AHU-Web-[0-9a-f]{32})$') {
        return [pscustomobject]@{ Owned = $false; Files = @(); HasPersonalResidual = $false }
    }

    $topItems = @(Get-CampusChildItemsStrict -LiteralPath $ProfileDirectoryPath)
    if ($topItems.Count -eq 0) {
        return [pscustomobject]@{ Owned = $true; Files = @(); HasPersonalResidual = $false }
    }

    if ($CheckActiveHandles) {
        foreach ($anyFile in @(Get-CampusNonReparseFilesRecursiveStrict -DirectoryPath $ProfileDirectoryPath)) {
            Assert-CampusFileNotActivelyOpen -FilePath $anyFile
        }
    }

    $markerPath = Join-Path $ProfileDirectoryPath '.campus-webview2-session.json'
    $hasOwnedMarker = Test-CampusWebView2SessionMarkerOwned -MarkerPath $markerPath
    $ebDir = Join-Path $ProfileDirectoryPath 'EBWebView'
    $hasEbDir = ([IO.Directory]::Exists($ebDir) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $ebDir)))

    $markerFileToDelete = ''
    $filesToDelete = [Collections.Generic.List[string]]::new()
    $hasPersonal = $false

    foreach ($ti in $topItems) {
        $isRep = (($ti.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($ti.PSIsContainer) {
            if ($isRep) { $hasPersonal = $true; continue }
            if ([string]::Equals($ti.Name, 'EBWebView', [StringComparison]::OrdinalIgnoreCase)) {
                foreach ($ebf in @(Get-CampusNonReparseFilesRecursiveStrict -DirectoryPath $ti.FullName)) {
                    if ($hasOwnedMarker -and (Test-CampusWebView2InternalFileOwned -FilePath $ebf -EbWebViewRoot $ti.FullName -HasOwnedSessionMarker $hasOwnedMarker)) {
                        $filesToDelete.Add($ebf)
                    } else {
                        $hasPersonal = $true
                    }
                }
            } else {
                $hasPersonal = $true
            }
        } else {
            if ($isRep) { $hasPersonal = $true; continue }
            if ([string]::Equals($ti.Name, '.campus-webview2-session.json', [StringComparison]::OrdinalIgnoreCase) -and $hasOwnedMarker) {
                $markerFileToDelete = $ti.FullName
            } elseif ($hasOwnedMarker -and $ti.Length -eq 0L -and ($ti.Name -ceq 'LOCK')) {
                $filesToDelete.Add($ti.FullName)
            } else {
                $hasPersonal = $true
            }
        }
    }

    if (-not [string]::IsNullOrEmpty($markerFileToDelete)) {
        $filesToDelete.Add($markerFileToDelete)
    }

    $ebOnlyOwnedEmptyDirs = ($hasEbDir -and (Test-CampusEbWebViewTreeOnlyOwnedEmptyDirs -CurrentDir $ebDir -EbWebViewRoot $ebDir))
    # Reliable session provenance ($hasOwnedMarker) is mandatory for deleting any files; a single unmarked candidate file never self-certifies session ownership.
    $profileOwned = ($hasOwnedMarker -or ($ebOnlyOwnedEmptyDirs -and (-not $hasPersonal)))
    return [pscustomobject]@{
        Owned = $profileOwned
        Files = $(if ($hasOwnedMarker) { $filesToDelete.ToArray() } else { @() })
        HasPersonalResidual = $hasPersonal
    }
}

function Test-CampusWebView2ProfileDirectoryOwned {
    [CmdletBinding()]
    param([string]$ProfileDirectoryPath)
    $plan = Get-CampusWebView2ProfileCleanupPlan -ProfileDirectoryPath $ProfileDirectoryPath
    return [bool]$plan.Owned
}

function Get-CampusRootOwnershipEvaluation {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [bool]$HasOwnedSystemEntry = $false,
        [switch]$AllowEmptyDedicatedRoot
    )
    $leaf = Split-Path -Leaf $NormalizedRoot
    $isDedicatedLeaf = ($leaf -in @('AHU-Campus-Helper-Windows', 'AHUCampusHelper', 'CampusAutoLogin'))
    $topEntries = @(Get-CampusChildItemsStrict -LiteralPath $NormalizedRoot)
    $manRead = Read-CampusInstallManifest -RootPath $NormalizedRoot

    if ($manRead.Exists -and $manRead.Reason -eq 'OwnerSidMismatch') {
        return [pscustomobject]@{
            Confirmed = $false; Status = 'ForeignOwner'; Basis = 'ForeignOwner'; ManifestRead = $manRead
            HasCred = $false; HasWifi = $false; HasConfig = $false; OwnedLogs = @(); TopEntries = $topEntries; IsDedicatedLeaf = $isDedicatedLeaf
        }
    }
    if ($manRead.Exists -and $manRead.Reason -eq 'ReparsePoint') {
        return [pscustomobject]@{
            Confirmed = $false; Status = 'ReparsePoint'; Basis = 'ReparsePoint'; ManifestRead = $manRead
            HasCred = $false; HasWifi = $false; HasConfig = $false; OwnedLogs = @(); TopEntries = $topEntries; IsDedicatedLeaf = $isDedicatedLeaf
        }
    }

    $coreProgramCandidates = @(
        'Tray\CampusTray.exe', 'Tray\CampusNetwork.Core.dll', 'bin\CampusPortal.exe', 'bin\CampusNetwork.Core.dll',
        'CampusSetup.exe', 'CampusInstall.psm1', 'CampusNetwork.psm1', 'CampusWorker.psm1', 'CampusAuthentication.psm1',
        'CampusConfig.psm1', 'CampusStorage.psm1', 'CampusDiagnostics.psm1', 'CampusDetection.psm1', 'CampusCommands.psm1',
        'Login.ps1', 'Worker.ps1', 'Set-CampusCredential.ps1', 'Uninstall-Release.ps1', 'Setup.ps1', 'Install.ps1'
    )
    $strongAnchors = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($sa in @('Tray\CampusTray.exe', 'bin\CampusPortal.exe', 'CampusSetup.exe', 'CampusInstall.psm1', 'CampusNetwork.psm1', 'CampusWorker.psm1', 'Uninstall-Release.ps1')) {
        [void]$strongAnchors.Add($sa)
    }
    $verifiedProgramCount = 0
    $hasVerifiedAnchor = $false
    $hasForeignProgramCollision = $false
    foreach ($cRel in $coreProgramCandidates) {
        $cFull = Join-Path $NormalizedRoot $cRel
        if ([IO.File]::Exists($cFull)) {
            if (Test-CampusManagedRelativeFileOwned -NormalizedRoot $NormalizedRoot -RelativePath $cRel -ManifestRead $manRead) {
                $verifiedProgramCount++
                if ($strongAnchors.Contains($cRel)) { $hasVerifiedAnchor = $true }
            } else {
                $hasForeignProgramCollision = $true
            }
        }
    }

    $retProv = Get-CampusRetainedRootProvenance -NormalizedRoot $NormalizedRoot

    $credPath = Join-Path $NormalizedRoot 'credential.xml'
    $hasCred = Test-CampusManagedRelativeFileOwned -NormalizedRoot $NormalizedRoot -RelativePath 'credential.xml' -ManifestRead $manRead
    $hasLegacyDecryptableCred = ((-not $manRead.Exists) -and (-not $retProv.Valid) -and (-not $hasCred) -and [IO.File]::Exists($credPath) -and (Test-CampusCredentialContentOwned -FilePath $credPath -AllowLegacyManifestVerified))
    $hasForeignCred = ([IO.File]::Exists($credPath) -and (-not $hasCred) -and (-not $hasLegacyDecryptableCred))

    $wifiPath = Join-Path $NormalizedRoot 'wifi-target.bin'
    $hasWifi = Test-CampusWifiTargetContentOwned -FilePath $wifiPath
    $hasForeignWifi = ([IO.File]::Exists($wifiPath) -and (-not $hasWifi))

    $cfgPath = Join-Path $NormalizedRoot 'config.json'
    $hasCfg = Test-CampusConfigContentOwned -FilePath $cfgPath
    $hasForeignConfig = ([IO.File]::Exists($cfgPath) -and (-not $hasCfg))

    $hasAnyForeignManagedCollision = ($hasForeignProgramCollision -or $hasForeignCred -or $hasForeignWifi -or $hasForeignConfig)

    $topFiles = @(Get-CampusChildItemsStrict -LiteralPath $NormalizedRoot -File)
    $strictOwnedLogs = @($topFiles | Where-Object {
        Test-CampusLogFileOwned -FilePath $_.FullName -RequireStrictFormat
    })
    $allOwnedLogs = $strictOwnedLogs

    # Count how many top-level items are strictly accounted for as Campus retained artifacts.
    # Note: config.json format compatibility ($hasCfg) accounts for config.json when provenance is
    # independently proven, but NEVER acts as a standalone provenance trigger on its own.
    $strictRetainedAccountedCount = 0
    $legacyPreManifestAccountedCount = 0
    $provMatchedCount = 0
    foreach ($te in $topEntries) {
        if ($te.PSIsContainer) { continue }
        $isAccounted = $false
        if ($retProv.Valid -and $retProv.FileHashMap.ContainsKey($te.Name)) {
            try {
                $teSha = Get-CampusSha256HexFromFile -FilePath $te.FullName
                if ([string]::Equals($teSha, $retProv.FileHashMap[$te.Name], [StringComparison]::OrdinalIgnoreCase)) {
                    $isAccounted = $true
                    $provMatchedCount++
                }
            } catch { }
        }
        if (-not $isAccounted) {
            if ([string]::Equals($te.Name, 'wifi-target.bin', [StringComparison]::OrdinalIgnoreCase) -and $hasWifi) { $isAccounted = $true }
            elseif ([string]::Equals($te.Name, 'credential.xml', [StringComparison]::OrdinalIgnoreCase) -and $hasCred) { $isAccounted = $true }
            elseif ([string]::Equals($te.Name, 'config.json', [StringComparison]::OrdinalIgnoreCase) -and $hasCfg) { $isAccounted = $true }
            elseif (Test-CampusLogFileOwned -FilePath $te.FullName -RequireStrictFormat) { $isAccounted = $true }
        }
        if ($isAccounted) {
            $strictRetainedAccountedCount++
            $legacyPreManifestAccountedCount++
        } elseif ([string]::Equals($te.Name, 'credential.xml', [StringComparison]::OrdinalIgnoreCase) -and $hasLegacyDecryptableCred) {
            $legacyPreManifestAccountedCount++
        }
    }
    $allTopEntriesStrictlyRetained = ($topEntries.Count -gt 0 -and (-not $hasAnyForeignManagedCollision) -and ($strictRetainedAccountedCount -eq $topEntries.Count))
    $allTopEntriesLegacyPreManifest = ((-not $manRead.Exists) -and (-not $retProv.Valid) -and $topEntries.Count -gt 0 -and (-not $hasAnyForeignManagedCollision) -and ($legacyPreManifestAccountedCount -eq $topEntries.Count))
    $hasValidRetainedProvenance = ($retProv.Valid -and $provMatchedCount -ge 1 -and (-not $hasForeignProgramCollision))

    $confirmed = $false
    $basis = 'Unconfirmed'
    if ($manRead.Exists -and $manRead.Valid) {
        $confirmed = $true
        $basis = 'ValidManifest'
    } elseif (($verifiedProgramCount -ge 2) -or ($isDedicatedLeaf -and $hasVerifiedAnchor)) {
        $confirmed = $true
        $basis = $(if ($manRead.Exists) { 'OwnedComponentWithAnomalousManifest' } else { 'OwnedComponentSignature' })
    } elseif ($hasValidRetainedProvenance) {
        $confirmed = $true
        $basis = $(if ($hasWifi -or $hasCred -or $hasCfg) { 'OwnedRetainedData' } else { 'OwnedRetainedLogs' })
    } elseif ((-not $hasAnyForeignManagedCollision) -and ($hasWifi -or $hasCred)) {
        $confirmed = $true
        $basis = 'OwnedRetainedData'
    } elseif ((-not $hasAnyForeignManagedCollision) -and ($strictOwnedLogs.Count -ge 1 -and $allTopEntriesStrictlyRetained)) {
        $confirmed = $true
        $basis = 'OwnedRetainedLogs'
    } elseif ($HasOwnedSystemEntry -and (-not $hasAnyForeignManagedCollision) -and ($verifiedProgramCount -ge 1 -or $hasWifi -or $hasCred -or $hasCfg -or $strictOwnedLogs.Count -ge 1)) {
        $confirmed = $true
        $basis = 'OwnedSystemEntry'
    } elseif ($AllowEmptyDedicatedRoot -and $topEntries.Count -eq 0 -and $isDedicatedLeaf) {
        $confirmed = $true
        $basis = 'EmptyDedicatedRoot'
    }

    $legacyPreManifestCredAuthorized = (
        $confirmed -and
        $hasLegacyDecryptableCred -and
        (-not $manRead.Exists) -and
        (-not $retProv.Valid) -and
        (($verifiedProgramCount -ge 2) -or ($isDedicatedLeaf -and $hasVerifiedAnchor) -or $allTopEntriesLegacyPreManifest)
    )

    return [pscustomobject]@{
        Confirmed = $confirmed
        Status = $(if ($confirmed) { 'Owned' } else { 'UnownedConflict' })
        Basis = $basis
        ManifestRead = $manRead
        HasCred = $hasCred
        HasLegacyPreManifestCred = $legacyPreManifestCredAuthorized
        HasWifi = $hasWifi
        HasConfig = $hasCfg
        OwnedLogs = $strictOwnedLogs
        StrictOwnedLogs = $strictOwnedLogs
        TopEntries = $topEntries
        IsDedicatedLeaf = $isDedicatedLeaf
    }
}

function Get-CampusVerifiedUserDataRelativeSet {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [bool]$HasOwnedSystemEntry = $false
    )
    $list = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($NormalizedRoot) -or -not [IO.Directory]::Exists($NormalizedRoot)) {
        return ([string[]]@())
    }
    $eval = Get-CampusRootOwnershipEvaluation -NormalizedRoot $NormalizedRoot -HasOwnedSystemEntry $HasOwnedSystemEntry
    $manRead = $eval.ManifestRead
    foreach ($rel in @('config.json', 'dot1x-credential.xml', 'wifi-target.bin', 'auth-record.json')) {
        if (Test-CampusManagedRelativeFileOwned -NormalizedRoot $NormalizedRoot -RelativePath $rel -ManifestRead $manRead) {
            $list.Add($rel)
        }
    }
    if ($eval.HasCred -or $eval.HasLegacyPreManifestCred) {
        $list.Add('credential.xml')
    }
    return ([string[]]$list.ToArray())
}

function Test-CampusTempFileOwned {
    param(
        [string]$FilePath,
        [bool]$IncludeSensitiveDataTemps = $true
    )
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not [IO.File]::Exists($FilePath)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $FilePath) { return $false }
    $leaf = [IO.Path]::GetFileName($FilePath)
    try {
        if ($leaf -imatch '^(\.wp-[0-9a-f]{10}\.tmp|\.campus-write-probe-[0-9a-f]{32}\.tmp)$') {
            return (([IO.FileInfo]::new($FilePath)).Length -eq 0L)
        }
        if ($leaf -imatch '^(\.stp-[0-9a-f]{10}\.tmp|\.campus-stop-[0-9a-f]{32}\.tmp)$') {
            return (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath 'command.json')
        }
        if ($leaf -imatch '^(\.man-[0-9a-f]{12}\.tmp|\.manifest-[0-9a-f]{32}\.tmp)$') {
            return (Test-CampusManagedFileContentByPath -FilePath $FilePath -RelativePath 'install-manifest.json')
        }
        if ($leaf -imatch '^\.campus-[0-9a-f]{12,32}\.tmp$') {
            if (Test-CampusConfigContentOwned -FilePath $FilePath) { return $true }
            foreach ($rtRel in @('auth-record.json', 'release-check.json', 'worker-state.json', 'worker-state.json.heartbeat.json', 'command.json')) {
                if (Test-CampusRuntimeJsonOwned -FilePath $FilePath -RelativePath $rtRel) { return $true }
            }
            return $false
        }
        if ($IncludeSensitiveDataTemps) {
            if ($leaf -imatch '^(\.account-[0-9a-f]{12}\.tmp|\.uic-[0-9a-f]{12}|\.ui-test-cred-backup-[0-9a-f]{32})$') {
                return (Test-CampusCredentialContentOwned -FilePath $FilePath)
            }
            if ($leaf -imatch '^wifi-target\.bin\.[0-9a-f]{12,32}\.tmp$') {
                return (Test-CampusWifiTargetContentOwned -FilePath $FilePath)
            }
            if ($leaf -imatch '^(\.cfg-[0-9a-f]{12}\.json|\.config-candidate-[0-9a-f]{32}\.json)$') {
                return (Test-CampusConfigContentOwned -FilePath $FilePath)
            }
        }
    } catch {
        return $false
    }
    return $false
}

function Read-CampusBackupIndex {
    param(
        [Parameter(Mandatory)][string]$BackupDirectory,
        [bool]$ExpectCompact = $false
    )
    $emptyHashes = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    $idxFile = Join-Path $BackupDirectory 'index.json'
    if (-not [IO.File]::Exists($idxFile)) {
        return [pscustomobject]@{ Exists = $false; Valid = $true; Sealed = $false; Records = @(); HashBySlot = $emptyHashes }
    }
    if (Test-CampusItemIsReparsePoint -LiteralPath $idxFile) {
        return [pscustomobject]@{ Exists = $true; Valid = $false; Sealed = $false; Records = @(); HashBySlot = $emptyHashes; Reason = 'ReparsePoint' }
    }
    $allowedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($af in (@(Get-CampusAllowedManagedRelativeFiles) + @('task.xml', 'startup.lnk'))) { [void]$allowedSet.Add($af) }

    try {
        $rawObj = ([IO.File]::ReadAllText($idxFile, [Text.Encoding]::UTF8)) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $rawObj) {
            return [pscustomobject]@{ Exists = $true; Valid = $false; Sealed = $false; Records = @(); HashBySlot = $emptyHashes }
        }

        $isEnvelope = ($rawObj -is [System.Management.Automation.PSCustomObject] -and
            $null -ne $rawObj.PSObject.Properties['appId'] -and
            $null -ne $rawObj.PSObject.Properties['files'])

        $rawRecords = if ($isEnvelope) { @($rawObj.files) } else { @($rawObj) }
        $cleanRecords = [Collections.Generic.List[object]]::new()
        foreach ($rec in $rawRecords) {
            if ($null -eq $rec) { continue }
            $slot = (([string]$rec.slot) -replace '/', '\').Trim()
            $rel = (([string]$rec.relativePath) -replace '/', '\').Trim()
            if ([string]::IsNullOrWhiteSpace($slot) -or [string]::IsNullOrWhiteSpace($rel) -or (-not $allowedSet.Contains($rel))) {
                return [pscustomobject]@{ Exists = $true; Valid = $false; Sealed = $false; Records = @(); HashBySlot = $emptyHashes }
            }
            if ($ExpectCompact -and ($slot -notin @('task.xml', 'startup.lnk')) -and ($slot -notmatch '^f\d{3}\.bak$')) {
                return [pscustomobject]@{ Exists = $true; Valid = $false; Sealed = $false; Records = @(); HashBySlot = $emptyHashes }
            }
            if ((-not $ExpectCompact) -and (-not [string]::Equals($slot, $rel, [StringComparison]::OrdinalIgnoreCase))) {
                return [pscustomobject]@{ Exists = $true; Valid = $false; Sealed = $false; Records = @(); HashBySlot = $emptyHashes }
            }
            $sha = if ($null -ne $rec.PSObject.Properties['sha256'] -and ([string]$rec.sha256 -match '^[0-9a-fA-F]{64}$')) {
                ([string]$rec.sha256).ToLowerInvariant()
            } else { '' }
            $cleanRecords.Add([pscustomobject]@{ slot = $slot; relativePath = $rel; sha256 = $sha })
        }

        $sealed = $false
        if ($isEnvelope -and $null -ne $rawObj.PSObject.Properties['sealDpapi'] -and
            -not [string]::IsNullOrWhiteSpace([string]$rawObj.sealDpapi)) {
            try {
                Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
                $curSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                if ([int]$rawObj.schemaVersion -eq 1 -and
                    [string]::Equals([string]$rawObj.appId, 'AHU-Campus-Helper-Windows', [StringComparison]::Ordinal) -and
                    [string]::Equals([string]$rawObj.ownerSid, $curSid, [StringComparison]::OrdinalIgnoreCase)) {
                    $expectedDigest = Get-CampusBackupIndexCanonicalDigest -OwnerSid ([string]$rawObj.ownerSid) -BackupPath ([string]$rawObj.backupPath) -IsCompact ([bool]$rawObj.isCompact) -Files $cleanRecords.ToArray()
                    $unsealedBytes = [Security.Cryptography.ProtectedData]::Unprotect(
                        [Convert]::FromBase64String([string]$rawObj.sealDpapi),
                        [Text.Encoding]::UTF8.GetBytes('AHU.BackupIndex.v1'),
                        [Security.Cryptography.DataProtectionScope]::CurrentUser
                    )
                    $unsealedDigest = [Text.Encoding]::UTF8.GetString($unsealedBytes)
                    if ([string]::Equals($expectedDigest, [string]$rawObj.integritySha256, [StringComparison]::OrdinalIgnoreCase) -and
                        [string]::Equals($unsealedDigest, $expectedDigest, [StringComparison]::OrdinalIgnoreCase)) {
                        $sealed = $true
                        foreach ($cr in $cleanRecords) {
                            if (-not [string]::IsNullOrEmpty($cr.sha256)) {
                                $emptyHashes[$cr.slot] = $cr.sha256
                            }
                        }
                    }
                }
            } catch {
                $sealed = $false
            }
        }

        return [pscustomobject]@{
            Exists = $true
            Valid = $true
            Sealed = $sealed
            Records = $cleanRecords.ToArray()
            HashBySlot = $emptyHashes
        }
    } catch {
        return [pscustomobject]@{ Exists = $true; Valid = $false; Sealed = $false; Records = @(); HashBySlot = $emptyHashes }
    }
}

function Test-CampusBackupDirectoryOwned {
    [CmdletBinding()]
    param([string]$DirectoryPath)
    if ([string]::IsNullOrWhiteSpace($DirectoryPath) -or -not [IO.Directory]::Exists($DirectoryPath)) {
        return [pscustomobject]@{ Owned = $false; Kind = 'Missing'; VerifiedSlots = @() }
    }
    if (Test-CampusItemIsReparsePoint -LiteralPath $DirectoryPath) {
        return [pscustomobject]@{ Owned = $false; Kind = 'ReparsePoint'; VerifiedSlots = @() }
    }
    $leaf = [IO.Path]::GetFileName($DirectoryPath.TrimEnd('\', '/'))
    if ($leaf -match '^campus-backup-(20\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?:[01]\d|2[0-3])[0-5]\d[0-5]\d)-([0-9a-fA-F]{4}|[0-9a-fA-F]{32})$') {
        $stdIdx = Read-CampusBackupIndex -BackupDirectory $DirectoryPath -ExpectCompact $false
        if ($stdIdx.Exists -and (-not $stdIdx.Valid)) {
            return [pscustomobject]@{ Owned = $false; Kind = 'Disguised'; VerifiedSlots = @() }
        }
        return [pscustomobject]@{ Owned = $true; Kind = 'Standard'; VerifiedSlots = @(); IndexInfo = $stdIdx }
    }
    if ($leaf -match '^campus-backup-[0-9a-fA-F]{8}$') {
        $cmpIdx = Read-CampusBackupIndex -BackupDirectory $DirectoryPath -ExpectCompact $true
        if ($cmpIdx.Exists) {
            if (-not $cmpIdx.Valid) {
                return [pscustomobject]@{ Owned = $false; Kind = 'Disguised'; VerifiedSlots = @() }
            }
            $slots = @($cmpIdx.Records | ForEach-Object { [string]$_.slot })
            return [pscustomobject]@{ Owned = $true; Kind = 'Compact'; VerifiedSlots = $slots; IndexInfo = $cmpIdx }
        }
        $entries = @(Get-CampusChildItemsStrict -LiteralPath $DirectoryPath)
        if ($entries.Count -eq 0 -or
            [IO.File]::Exists((Join-Path $DirectoryPath 'task.xml')) -or
            [IO.File]::Exists((Join-Path $DirectoryPath 'startup.lnk'))) {
            return [pscustomobject]@{ Owned = $true; Kind = 'Compact'; VerifiedSlots = @(); IndexInfo = $cmpIdx }
        }
    }
    return [pscustomobject]@{ Owned = $false; Kind = 'Disguised'; VerifiedSlots = @() }
}

function Test-CampusExistingRootOwned {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootPath)
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        return [pscustomobject]@{ Status = 'InvalidPath'; Adoptable = $false; IsExistingInstall = $false; Reason = '目标路径格式无效。' }
    }
    if ([IO.File]::Exists($normRoot)) {
        return [pscustomobject]@{ Status = 'FileCollision'; Adoptable = $false; IsExistingInstall = $false; Reason = ('目标安装路径已被同名文件占用：' + $normRoot) }
    }
    if (-not [IO.Directory]::Exists($normRoot)) {
        return [pscustomobject]@{ Status = 'Missing'; Adoptable = $true; IsExistingInstall = $false; Reason = '' }
    }
    $rep = Test-CampusPathHasReparsePoint -TargetPath $normRoot
    if ($rep.HasReparsePoint) {
        return [pscustomobject]@{ Status = 'ReparsePoint'; Adoptable = $false; IsExistingInstall = $false; Reason = ('目标路径包含符号链接或目录联接（重解析点）：' + $rep.Path) }
    }
    $children = $null
    try {
        $children = @(Get-ChildItem -LiteralPath $normRoot -Force -ErrorAction Stop)
    } catch {
        return [pscustomobject]@{ Status = 'AccessDenied'; Adoptable = $false; IsExistingInstall = $false; Reason = ('无法访问目标目录（拒绝访问）：' + $normRoot) }
    }
    if ($children.Count -eq 0) {
        return [pscustomobject]@{ Status = 'Empty'; Adoptable = $true; IsExistingInstall = $false; Reason = '' }
    }

    $eval = $null
    try {
        $eval = Get-CampusRootOwnershipEvaluation -NormalizedRoot $normRoot
    } catch {
        return [pscustomobject]@{ Status = 'AccessDenied'; Adoptable = $false; IsExistingInstall = $false; Reason = ('无法访问目标目录（拒绝访问）：' + $normRoot) }
    }
    if ($eval.Status -eq 'ForeignOwner') {
        return [pscustomobject]@{
            Status = 'ForeignOwner'
            Adoptable = $false
            IsExistingInstall = $false
            Reason = ('目标目录（' + $normRoot + '）由本机其他 Windows 用户安装所有，为保护账户数据安全已拒绝接管。')
        }
    }
    if ($eval.Status -eq 'ReparsePoint') {
        return [pscustomobject]@{
            Status = 'ReparsePoint'
            Adoptable = $false
            IsExistingInstall = $false
            Reason = ('目标目录归属清单包含符号链接或重解析点：' + (Join-Path $normRoot 'install-manifest.json'))
        }
    }
    if ($eval.Confirmed) {
        return [pscustomobject]@{ Status = 'Owned'; Adoptable = $true; IsExistingInstall = $true; Reason = $eval.Basis }
    }

    return [pscustomobject]@{
        Status = 'UnownedConflict'
        Adoptable = $false
        IsExistingInstall = $false
        Reason = ('目标目录“' + $normRoot + '”已存在且包含非本程序的文件或文件夹。为保护您的现有文件与目录权限，安装程序不会接管或覆盖非空无关目录，请选择其他空目录或父目录。')
    }
}

function Resolve-CampusInstallTargetPath {
    [CmdletBinding()]
    param(
        [string]$SelectedPath,
        [string]$ExistingOwnedRoot = '',
        [switch]$IsInPlaceUpgrade
    )
    if ($IsInPlaceUpgrade -and -not [string]::IsNullOrWhiteSpace($ExistingOwnedRoot)) {
        $syntaxExisting = Test-CampusRawPathSyntaxSafe -RawPath $ExistingOwnedRoot
        if (-not $syntaxExisting.Safe) { return $null }
        return (Resolve-CampusNormalizedPath $ExistingOwnedRoot)
    }

    $syntax = Test-CampusRawPathSyntaxSafe -RawPath $SelectedPath
    if (-not $syntax.Safe) { return $null }
    $normSelected = Resolve-CampusNormalizedPath $syntax.Expanded
    if ([string]::IsNullOrWhiteSpace($normSelected)) { return $null }

    if (-not [string]::IsNullOrWhiteSpace($ExistingOwnedRoot)) {
        $normExist = Resolve-CampusNormalizedPath $ExistingOwnedRoot
        if (-not [string]::IsNullOrWhiteSpace($normExist) -and [string]::Equals($normSelected, $normExist, [StringComparison]::OrdinalIgnoreCase)) {
            return $normExist
        }
    }

    $rootPart = [IO.Path]::GetPathRoot($normSelected)
    $dedicatedLeaf = Get-CampusDedicatedFolderName
    if ([string]::Equals($normSelected, $rootPart, [StringComparison]::OrdinalIgnoreCase)) {
        return (Join-Path $normSelected $dedicatedLeaf)
    }

    $leaf = Split-Path -Leaf $normSelected
    if ([string]::Equals($leaf, $dedicatedLeaf, [StringComparison]::OrdinalIgnoreCase)) {
        return $normSelected
    }

    $ownedCheck = Test-CampusExistingRootOwned -RootPath $normSelected
    if ($ownedCheck.IsExistingInstall -and $ownedCheck.Adoptable) {
        return $normSelected
    }

    return (Join-Path $normSelected $dedicatedLeaf)
}

function Test-CampusDiskSpaceSufficient {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetRoot,
        [string]$SourceRoot = '',
        [string]$ExistingTargetRoot = '',
        [string]$MigrateFromRoot = '',
        [int64]$MinimumHeadroomBytes = 33554432
    )
    $normTarget = Resolve-CampusNormalizedPath $TargetRoot
    if ([string]::IsNullOrWhiteSpace($normTarget)) {
        return [pscustomobject]@{ Sufficient = $false; AvailableBytes = 0L; RequiredBytes = $MinimumHeadroomBytes; Reason = '目标路径无效。' }
    }
    $driveRoot = [IO.Path]::GetPathRoot($normTarget)
    $driveInfo = $null
    try {
        $driveInfo = [IO.DriveInfo]::new($driveRoot)
    } catch {
        return [pscustomobject]@{ Sufficient = $false; AvailableBytes = 0L; RequiredBytes = $MinimumHeadroomBytes; Reason = ('无法识别目标磁盘驱动器：' + $driveRoot) }
    }
    if ($driveInfo.DriveType -notin @([IO.DriveType]::Fixed, [IO.DriveType]::Removable) -or -not $driveInfo.IsReady) {
        return [pscustomobject]@{
            Sufficient = $false
            AvailableBytes = 0L
            RequiredBytes = $MinimumHeadroomBytes
            Reason = ('目标驱动器（' + $driveRoot + '，类型：' + $driveInfo.DriveType + '）不是就绪的本地可写磁盘。请选择本地固定磁盘（如 C 盘、D 盘）。')
        }
    }

    $payloadBytes = 2097152L
    if (-not [string]::IsNullOrWhiteSpace($SourceRoot) -and [IO.Directory]::Exists($SourceRoot)) {
        try {
            $sumSrc = 0L
            foreach ($rel in @(Get-CampusPayloadRelativeFiles)) {
                $sf = Join-Path $SourceRoot $rel
                if ([IO.File]::Exists($sf) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $sf))) {
                    $sumSrc += ([IO.FileInfo]::new($sf)).Length
                }
            }
            if ($sumSrc -gt 0) { $payloadBytes = $sumSrc }
        } catch { }
    }
    $backupBytes = 0L
    if (-not [string]::IsNullOrWhiteSpace($ExistingTargetRoot) -and [IO.Directory]::Exists($ExistingTargetRoot)) {
        try {
            foreach ($rel in @(Get-CampusBackupEligibleRelativeFiles)) {
                $ef = Join-Path $ExistingTargetRoot $rel
                if ([IO.File]::Exists($ef) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $ef))) {
                    $backupBytes += ([IO.FileInfo]::new($ef)).Length
                }
            }
        } catch { }
    }
    $migrateBytes = 0L
    if (-not [string]::IsNullOrWhiteSpace($MigrateFromRoot) -and [IO.Directory]::Exists($MigrateFromRoot)) {
        try {
            foreach ($rel in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json', 'auth-record.json')) {
                $mf = Join-Path $MigrateFromRoot $rel
                if ([IO.File]::Exists($mf) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $mf))) {
                    $migrateBytes += ([IO.FileInfo]::new($mf)).Length
                }
            }
            foreach ($lf in @(Get-ChildItem -LiteralPath $MigrateFromRoot -File -Force -ErrorAction SilentlyContinue | Where-Object {
                (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) -and ($_.Name -imatch '^campus(-(activity|worker|startup|auth|tray|install))?\.log(\.(1|\d{8}))?$')
            })) {
                $migrateBytes += $lf.Length
            }
        } catch { }
    }

    $required = $MinimumHeadroomBytes + (2L * $payloadBytes) + $backupBytes + $migrateBytes
    $overrideFree = $script:CampusTestHooks['FreeSpaceBytesOverride']
    $available = if ($null -ne $overrideFree) { [int64]$overrideFree } else { [int64]$driveInfo.AvailableFreeSpace }

    if ($available -lt $required) {
        $reqMb = [Math]::Round($required / 1MB, 1)
        $availMb = [Math]::Round($available / 1MB, 1)
        return [pscustomobject]@{
            Sufficient = $false
            AvailableBytes = $available
            RequiredBytes = $required
            Reason = ('目标磁盘（' + $driveRoot + '）可用空间不足：当前可用 ' + $availMb + ' MB，安全安装与回滚备份至少需要 ' + $reqMb + ' MB。请清理磁盘空间或选择其他磁盘。')
        }
    }
    return [pscustomobject]@{ Sufficient = $true; AvailableBytes = $available; RequiredBytes = $required; Reason = '' }
}

function Test-CampusInstallPathSafety {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$SourceRoot = '',
        [string]$PackageRoot = '',
        [string]$MigrateFromRoot = '',
        [switch]$ProbeWriteAccess
    )
    $syntax = Test-CampusRawPathSyntaxSafe -RawPath $RootPath
    if (-not $syntax.Safe) {
        return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = ''; Reason = $syntax.Reason; ExistingState = $null; AvailableBytes = 0L }
    }
    $normRoot = Resolve-CampusNormalizedPath $syntax.Expanded
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = ''; Reason = ('无法解析规范安装路径：' + $RootPath); ExistingState = $null; AvailableBytes = 0L }
    }
    $budget = Get-CampusInstallPathLengthBudget

    if (-not [string]::IsNullOrWhiteSpace($SourceRoot)) {
        $normSrcLenCheck = Resolve-CampusNormalizedPath $SourceRoot
        if (-not [string]::IsNullOrWhiteSpace($normSrcLenCheck) -and $normSrcLenCheck.Length -gt $budget.MaxSourceRootLength) {
            return [pscustomobject]@{
                Valid = $false
                Code = 'INVALID_PARAMETER_OR_CONFLICT'
                NormalizedRoot = $normRoot
                Reason = ('安装包解压源目录路径过长（' + $normSrcLenCheck.Length + ' 字符，上限 ' + $budget.MaxSourceRootLength + ' 字符，否则源程序组件超出 Windows 260 字符路径上限）。请先将正式安装包解压到层级更浅的本地目录（如 D:\Temp）后再运行。')
                ExistingState = $null
                AvailableBytes = 0L
            }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
        $normPkgLenCheck = Resolve-CampusNormalizedPath $PackageRoot
        if (-not [string]::IsNullOrWhiteSpace($normPkgLenCheck) -and $normPkgLenCheck.Length -gt $budget.MaxPackageRootLength) {
            return [pscustomobject]@{
                Valid = $false
                Code = 'INVALID_PARAMETER_OR_CONFLICT'
                NormalizedRoot = $normRoot
                Reason = ('安装包目录路径过长（' + $normPkgLenCheck.Length + ' 字符，上限 ' + $budget.MaxPackageRootLength + ' 字符，否则安装脚本路径超出 Windows 260 字符路径上限）。请将安装包解压到层级更浅的本地目录后再运行。')
                ExistingState = $null
                AvailableBytes = 0L
            }
        }
    }
    $normOldForLen = ''
    if (-not [string]::IsNullOrWhiteSpace($MigrateFromRoot)) {
        $normOldForLen = Resolve-CampusNormalizedPath $MigrateFromRoot
        if (-not [string]::IsNullOrWhiteSpace($normOldForLen) -and -not [string]::Equals($normRoot, $normOldForLen, [StringComparison]::OrdinalIgnoreCase)) {
            if ($normOldForLen.Length -gt $budget.MaxMigrateSourceRootLength) {
                return [pscustomobject]@{
                    Valid = $false
                    Code = 'INVALID_PARAMETER_OR_CONFLICT'
                    NormalizedRoot = $normRoot
                    Reason = ('待迁移的原安装目录路径过长（' + $normOldForLen.Length + ' 字符，超出 Windows 260 字符路径上限允许的组件读取长度 ' + $budget.MaxMigrateSourceRootLength + ' 字符），为避免不完整读取且不修改系统长路径策略已中止操作。')
                    ExistingState = $null
                    AvailableBytes = 0L
                }
            }
        }
    }

    if ($normRoot.Length -gt $budget.MaxExistingLongRootUpgradeLength) {
        $migrateHint = if ([IO.Directory]::Exists($normRoot) -and $normRoot.Length -le $budget.MaxMigrateSourceRootLength) {
            '若该目录为已有安装，请在安装向导中选择“迁移现有安装到新位置”迁移至层级更浅的目录（如 D:\Apps）；'
        } else { '' }
        return [pscustomobject]@{
            Valid = $false
            Code = 'INVALID_PARAMETER_OR_CONFLICT'
            NormalizedRoot = $normRoot
            Reason = ('安装目录路径过长（' + $normRoot.Length + ' 字符，超出 Windows 260 字符路径上限允许的安全根长度 ' + $budget.MaxInstallRootLength + ' 字符，且超过已有长路径兼容升级上限 ' + $budget.MaxExistingLongRootUpgradeLength + ' 字符）。' + $migrateHint + '程序未修改系统长路径策略且未改动现有文件，请选择层级更浅的父目录。')
            ExistingState = $null
            AvailableBytes = 0L
        }
    }

    $prot = Test-CampusProtectedLocation -NormalizedPath $normRoot
    if ($prot.Protected) {
        return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = $normRoot; Reason = $prot.Reason; ExistingState = $null; AvailableBytes = 0L }
    }

    $reparse = Test-CampusPathHasReparsePoint -TargetPath $normRoot
    if ($reparse.HasReparsePoint) {
        return [pscustomobject]@{
            Valid = $false
            Code = 'ACCESS_DENIED_OR_ELEVATED'
            NormalizedRoot = $normRoot
            Reason = ('目标路径或其受管子项包含符号链接、目录联接或云端重解析点（' + $reparse.Path + '），为防止越权跳转读写外部文件与权限变更已拒绝操作。请选择普通本地文件夹。')
            ExistingState = $null
            AvailableBytes = 0L
        }
    }

    $isMigrationTargetRoot = (-not [string]::IsNullOrWhiteSpace($normOldForLen)) -and (-not [string]::Equals($normRoot, $normOldForLen, [StringComparison]::OrdinalIgnoreCase))
    if ($normRoot.Length -gt $budget.MaxInstallRootLength) {
        $allowExistingLongRootUpgrade = $false
        if ((-not $isMigrationTargetRoot) -and [IO.Directory]::Exists($normRoot)) {
            $longExistingProbe = Test-CampusExistingRootOwned -RootPath $normRoot
            if ($longExistingProbe.IsExistingInstall -and $longExistingProbe.Adoptable) {
                $allowExistingLongRootUpgrade = $true
            }
        }
        if (-not $allowExistingLongRootUpgrade) {
            return [pscustomobject]@{
                Valid = $false
                Code = 'INVALID_PARAMETER_OR_CONFLICT'
                NormalizedRoot = $normRoot
                Reason = ('安装目录路径过长（' + $normRoot.Length + ' 字符，新安装或迁移目标路径需不超过 ' + $budget.MaxInstallRootLength + ' 字符，以确保程序组件、升级备份与临时文件均不超出 Windows 260 字符路径上限），请选择层级更浅的目录。')
                ExistingState = $null
                AvailableBytes = 0L
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($SourceRoot)) {
        if (Test-CampusPathOverlap -PathA $normRoot -PathB $SourceRoot) {
            return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = $normRoot; Reason = ('目标安装目录不能与安装包源目录（' + $SourceRoot + '）相同或相互包含，请选择安装包之外的其他本地目录。'); ExistingState = $null; AvailableBytes = 0L }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
        if (Test-CampusPathOverlap -PathA $normRoot -PathB $PackageRoot) {
            return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = $normRoot; Reason = ('目标安装目录不能位于当前解压的安装包目录（' + $PackageRoot + '）内，请选择其他本地安装位置。'); ExistingState = $null; AvailableBytes = 0L }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($MigrateFromRoot)) {
        $normOld = Resolve-CampusNormalizedPath $MigrateFromRoot
        if (-not [string]::IsNullOrWhiteSpace($normOld) -and -not [string]::Equals($normRoot, $normOld, [StringComparison]::OrdinalIgnoreCase)) {
            if (Test-CampusPathOverlap -PathA $normRoot -PathB $normOld) {
                return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = $normRoot; Reason = ('迁移目标目录（' + $normRoot + '）不能与原安装目录（' + $normOld + '）相互嵌套或交叠，请选择独立的父目录。'); ExistingState = $null; AvailableBytes = 0L }
            }
        }
    }

    $spaceCheck = Test-CampusDiskSpaceSufficient -TargetRoot $normRoot -SourceRoot $SourceRoot -ExistingTargetRoot $(if ([IO.Directory]::Exists($normRoot)) { $normRoot } else { '' }) -MigrateFromRoot $MigrateFromRoot
    if (-not $spaceCheck.Sufficient) {
        $spaceCode = if ($spaceCheck.Reason -like '*可用空间不足*') { 'PREREQUISITE_OR_CREDENTIAL_ERROR' } else { 'INVALID_PARAMETER_OR_CONFLICT' }
        return [pscustomobject]@{ Valid = $false; Code = $spaceCode; NormalizedRoot = $normRoot; Reason = $spaceCheck.Reason; ExistingState = $null; AvailableBytes = $spaceCheck.AvailableBytes }
    }

    $existingState = Test-CampusExistingRootOwned -RootPath $normRoot
    if (-not $existingState.Adoptable) {
        $adoptCode = if ($existingState.Status -in @('AccessDenied', 'ReparsePoint')) { 'ACCESS_DENIED_OR_ELEVATED' } else { 'OWNERSHIP_CONFLICT' }
        return [pscustomobject]@{ Valid = $false; Code = $adoptCode; NormalizedRoot = $normRoot; Reason = $existingState.Reason; ExistingState = $existingState; AvailableBytes = $spaceCheck.AvailableBytes }
    }

    # Verify credential decryptability after confirming root adoptability so unrelated folders fail with OWNERSHIP_CONFLICT first
    $credCandidateInSafety = Join-Path $normRoot 'credential.xml'
    if ([IO.Directory]::Exists($normRoot) -and ([IO.File]::Exists($credCandidateInSafety) -or [IO.Directory]::Exists($credCandidateInSafety))) {
        try {
            Test-CampusPrerequisites -RootPath $normRoot
        } catch {
            $cCode = Get-CampusInstallErrorCode $_
            if ([string]::IsNullOrWhiteSpace($cCode)) { $cCode = 'PREREQUISITE_OR_CREDENTIAL_ERROR' }
            return [pscustomobject]@{ Valid = $false; Code = $cCode; NormalizedRoot = $normRoot; Reason = $_.Exception.Message; ExistingState = $existingState; AvailableBytes = $spaceCheck.AvailableBytes }
        }
    }

    if ($ProbeWriteAccess) {
        $probeDir = $normRoot
        while (-not [string]::IsNullOrWhiteSpace($probeDir) -and -not [IO.Directory]::Exists($probeDir)) {
            $parentProbe = Split-Path -Parent $probeDir
            if ([string]::IsNullOrWhiteSpace($parentProbe) -or [string]::Equals($parentProbe, $probeDir, [StringComparison]::OrdinalIgnoreCase)) { break }
            $probeDir = $parentProbe
        }
        if ([string]::IsNullOrWhiteSpace($probeDir) -or -not [IO.Directory]::Exists($probeDir)) {
            return [pscustomobject]@{ Valid = $false; Code = 'INVALID_PARAMETER_OR_CONFLICT'; NormalizedRoot = $normRoot; Reason = ('目标路径所属上级目录不存在：' + $normRoot); ExistingState = $existingState; AvailableBytes = $spaceCheck.AvailableBytes }
        }
        try {
            Test-CampusDirectoryWriteProbe -DirectoryPath $probeDir
        } catch {
            $wCode = Get-CampusInstallErrorCode $_
            if ([string]::IsNullOrWhiteSpace($wCode)) { $wCode = 'ACCESS_DENIED_OR_ELEVATED' }
            return [pscustomobject]@{ Valid = $false; Code = $wCode; NormalizedRoot = $normRoot; Reason = $_.Exception.Message; ExistingState = $existingState; AvailableBytes = $spaceCheck.AvailableBytes }
        }
    }

    return [pscustomobject]@{
        Valid = $true
        Code = ''
        NormalizedRoot = $normRoot
        Reason = ''
        ExistingState = $existingState
        AvailableBytes = $spaceCheck.AvailableBytes
    }
}

function Copy-CampusFileWithRetry {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestinationPath,
        [string]$RelativeLabel = '',
        [int]$TimeoutMs = 1200
    )
    $parent = Split-Path -Parent $DestinationPath
    if (-not [string]::IsNullOrWhiteSpace($parent)) {
        if ([IO.Directory]::Exists($parent) -or [IO.File]::Exists($parent)) {
            if (Test-CampusItemIsReparsePoint -LiteralPath $parent) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('目标上级目录包含不受支持的符号链接或目录联接，已拒绝写入：' + $parent))
            }
        } else {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
    }

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $budgetMs = [Math]::Max(0, $TimeoutMs)
    $copyHook = $script:CampusTestHooks['CopyFaultHook']
    while ($true) {
        $delayMs = 0
        try {
            if ($null -ne $copyHook) {
                & $copyHook $SourcePath $DestinationPath $RelativeLabel
            }
            if ([IO.File]::Exists($DestinationPath)) {
                $dstItem = Get-Item -LiteralPath $DestinationPath -Force -ErrorAction Stop
                if (($dstItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('目标文件包含不受支持的符号链接或重解析点，已拒绝覆盖：' + $DestinationPath))
                }
                if (($dstItem.Attributes -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                    throw [UnauthorizedAccessException]::new('Target file is ReadOnly: ' + $DestinationPath)
                }
            }
            [IO.File]::Copy($SourcePath, $DestinationPath, $true)
            return
        } catch {
            $ex = $_.Exception
            if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
                $ex = $ex.InnerException
            }
            if (-not [string]::IsNullOrWhiteSpace((Get-CampusInstallErrorCode $ex))) {
                throw $ex
            }
            if ($ex -is [UnauthorizedAccessException]) {
                if ($watch.ElapsedMilliseconds -lt [Math]::Min($budgetMs, 300)) {
                    $delayMs = 75
                } else {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('复制程序文件时被拒绝访问或受只读保护：' + $DestinationPath + '。请确认无高权限进程占用且当前用户拥有写入权限后重试。') -InnerException $ex)
                }
            } elseif ($ex -is [IO.IOException]) {
                if ($watch.ElapsedMilliseconds -lt $budgetMs) {
                    $delayMs = 100
                } else {
                    throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('复制程序文件期间检测到文件正被其他进程临时锁定或占用：' + $DestinationPath + '。原安装与配置已自动回滚保护，请关闭占用该文件的程序后重新运行安装程序。') -InnerException $ex)
                }
            } else {
                throw
            }
        }
        if ($delayMs -gt 0) {
            Start-Sleep -Milliseconds $delayMs
        }
    }
}

function Get-CampusUninstallShortcutName {
    return '卸载 AHU 校园网助手.lnk'
}

function Get-CampusUninstallCommandSpec {
    param([Parameter(Mandatory)][string]$RootPath)
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('卸载目标路径无效：' + $RootPath))
    }
    $winDir = if (-not [string]::IsNullOrWhiteSpace([string]$script:CampusTestHooks['WindowsDirectory'])) {
        [string]$script:CampusTestHooks['WindowsDirectory']
    } elseif (-not [string]::IsNullOrWhiteSpace($env:WINDIR)) {
        $env:WINDIR
    } else {
        [Environment]::GetFolderPath('Windows')
    }
    $sys32 = [IO.Path]::GetFullPath((Join-Path $winDir 'System32'))
    $ps51 = [IO.Path]::GetFullPath((Join-Path $sys32 'WindowsPowerShell\v1.0\powershell.exe'))
    $uninstallPs1 = Join-Path $normRoot 'Uninstall-Release.ps1'
    $setupExe = Join-Path $normRoot 'CampusSetup.exe'
    $trayExe = Join-Path $normRoot 'Tray\CampusTray.exe'
    $useGuiSetup = [IO.File]::Exists($setupExe) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $setupExe))
    $psInteractiveArgs = '-NoProfile -ExecutionPolicy Bypass -File "' + $uninstallPs1 + '" -InstallRoot "' + $normRoot + '"'
    $guiInteractiveArgs = '-Uninstall -InstallRoot "' + $normRoot + '"'
    $quietArgs = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $uninstallPs1 + '" -InstallRoot "' + $normRoot + '" -RemoveTask -Quiet'
    return [pscustomobject]@{
        NormalizedRoot = $normRoot
        System32Directory = $sys32
        PowerShellPath = $ps51
        SetupExePath = $setupExe
        UninstallScriptPath = $uninstallPs1
        DisplayIcon = ($trayExe + ',0')
        ShortcutTargetPath = $(if ($useGuiSetup) { $setupExe } else { $ps51 })
        ShortcutArguments = $(if ($useGuiSetup) { $guiInteractiveArgs } else { $psInteractiveArgs })
        UninstallString = $(if ($useGuiSetup) { '"' + $setupExe + '" ' + $guiInteractiveArgs } else { '"' + $ps51 + '" ' + $psInteractiveArgs })
        QuietUninstallString = ('"' + $ps51 + '" ' + $quietArgs)
    }
}

function Test-CampusUninstallCommandTokensOwned {
    param(
        [string[]]$Tokens,
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [switch]$HasLeadingExecutable,
        [switch]$ExpectGuiSetup
    )
    if ($null -eq $Tokens) { return $false }
    $startIdx = 0
    $isGuiSetup = [bool]$ExpectGuiSetup
    $expectedSetupExe = Join-Path $NormalizedRoot 'CampusSetup.exe'

    if ($HasLeadingExecutable) {
        if ($Tokens.Count -lt 2) { return $false }
        $exePsNorm = Resolve-CampusStrictRootedPath $Tokens[0] -AllowedEnvVars @('SystemRoot', 'WINDIR')
        $exePsOk = $false
        if (-not [string]::IsNullOrWhiteSpace($exePsNorm)) {
            foreach ($ae in @(Get-CampusAllowedPowerShell51Paths)) {
                if ([string]::Equals($exePsNorm, $ae, [StringComparison]::OrdinalIgnoreCase)) { $exePsOk = $true; break }
            }
        }
        if ($exePsOk) {
            if ($ExpectGuiSetup) { return $false }
            if ($Tokens.Count -lt 3) { return $false }
            $isGuiSetup = $false
            $startIdx = 1
        } else {
            $exeSetupNorm = Resolve-CampusStrictRootedPath $Tokens[0] -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
            if ([string]::IsNullOrWhiteSpace($exeSetupNorm) -or -not [string]::Equals($exeSetupNorm, $expectedSetupExe, [StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }
            $isGuiSetup = $true
            $startIdx = 1
        }
    } else {
        if ($isGuiSetup) {
            if ($Tokens.Count -lt 1) { return $false }
        } else {
            if ($Tokens.Count -lt 2) { return $false }
        }
    }

    if ($isGuiSetup) {
        $sawUninstall = $false
        $sawInstallRoot = $false
        $i = $startIdx
        while ($i -lt $Tokens.Count) {
            $tok = $Tokens[$i]
            if ([string]::Equals($tok, '-Uninstall', [StringComparison]::OrdinalIgnoreCase)) {
                if ($sawUninstall) { return $false }
                $sawUninstall = $true
                $i++
                continue
            }
            if ([string]::Equals($tok, '-InstallRoot', [StringComparison]::OrdinalIgnoreCase)) {
                if ($sawInstallRoot -or ($i + 1) -ge $Tokens.Count) { return $false }
                $rootCand = Resolve-CampusStrictRootedPath $Tokens[$i + 1] -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
                if ([string]::IsNullOrWhiteSpace($rootCand) -or -not [string]::Equals($rootCand, $NormalizedRoot, [StringComparison]::OrdinalIgnoreCase)) { return $false }
                $sawInstallRoot = $true
                $i += 2
                continue
            }
            return $false
        }
        return ($sawUninstall -and $sawInstallRoot)
    }

    $expectedScript = Join-Path $NormalizedRoot 'Uninstall-Release.ps1'
    $sawFile = $false
    $i = $startIdx
    while ($i -lt $Tokens.Count) {
        $tok = $Tokens[$i]
        if ([string]::Equals($tok, '-NoProfile', [StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($tok, '-NonInteractive', [StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($tok, '-RemoveTask', [StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($tok, '-Quiet', [StringComparison]::OrdinalIgnoreCase)) {
            $i++
            continue
        }
        if ([string]::Equals($tok, '-ExecutionPolicy', [StringComparison]::OrdinalIgnoreCase)) {
            if (($i + 1) -ge $Tokens.Count -or -not [string]::Equals($Tokens[$i + 1], 'Bypass', [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $i += 2
            continue
        }
        if ([string]::Equals($tok, '-WindowStyle', [StringComparison]::OrdinalIgnoreCase)) {
            if (($i + 1) -ge $Tokens.Count -or -not [string]::Equals($Tokens[$i + 1], 'Hidden', [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $i += 2
            continue
        }
        if ([string]::Equals($tok, '-File', [StringComparison]::OrdinalIgnoreCase)) {
            if ($sawFile -or ($i + 1) -ge $Tokens.Count) { return $false }
            $scriptCand = Resolve-CampusStrictRootedPath $Tokens[$i + 1] -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
            if ([string]::IsNullOrWhiteSpace($scriptCand) -or -not [string]::Equals($scriptCand, $expectedScript, [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $sawFile = $true
            $i += 2
            continue
        }
        if ([string]::Equals($tok, '-InstallRoot', [StringComparison]::OrdinalIgnoreCase)) {
            if (($i + 1) -ge $Tokens.Count) { return $false }
            $rootCand = Resolve-CampusStrictRootedPath $Tokens[$i + 1] -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
            if ([string]::IsNullOrWhiteSpace($rootCand) -or -not [string]::Equals($rootCand, $NormalizedRoot, [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $i += 2
            continue
        }
        return $false
    }
    return $sawFile
}

function Test-CampusUninstallShortcutOwned {
    [CmdletBinding()]
    param(
        $Shortcut,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ($null -eq $Shortcut -or [string]::IsNullOrWhiteSpace($RootPath)) { return $false }
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) { return $false }

    $rawTarget = ''
    try { $rawTarget = [string]$Shortcut.TargetPath } catch { $rawTarget = '' }
    $normPsTarget = Resolve-CampusStrictRootedPath $rawTarget -AllowedEnvVars @('SystemRoot', 'WINDIR')
    $exeMatchedPs = $false
    if (-not [string]::IsNullOrWhiteSpace($normPsTarget)) {
        foreach ($allowedPs in @(Get-CampusAllowedPowerShell51Paths)) {
            if ([string]::Equals($normPsTarget, $allowedPs, [StringComparison]::OrdinalIgnoreCase)) { $exeMatchedPs = $true; break }
        }
    }
    $exeMatchedGui = $false
    if (-not $exeMatchedPs) {
        $expectedSetupExe = Join-Path $normRoot 'CampusSetup.exe'
        $normGuiTarget = Resolve-CampusStrictRootedPath $rawTarget -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
        if (-not [string]::IsNullOrWhiteSpace($normGuiTarget) -and [string]::Equals($normGuiTarget, $expectedSetupExe, [StringComparison]::OrdinalIgnoreCase)) {
            $exeMatchedGui = $true
        }
    }
    if (-not $exeMatchedPs -and -not $exeMatchedGui) { return $false }

    $rawArgs = ''
    try { $rawArgs = [string]$Shortcut.Arguments } catch { $rawArgs = '' }
    $tokens = Split-CampusWindowsCommandLine $rawArgs
    if ($exeMatchedGui) {
        if (-not (Test-CampusUninstallCommandTokensOwned -Tokens $tokens -NormalizedRoot $normRoot -ExpectGuiSetup)) { return $false }
    } else {
        if (-not (Test-CampusUninstallCommandTokensOwned -Tokens $tokens -NormalizedRoot $normRoot)) { return $false }
    }

    $rawWorkDir = ''
    try { $rawWorkDir = [string]$Shortcut.WorkingDirectory } catch { $rawWorkDir = '' }
    if (-not [string]::IsNullOrWhiteSpace($rawWorkDir)) {
        $normWd = Resolve-CampusNormalizedPath $rawWorkDir
        if ([string]::IsNullOrWhiteSpace($normWd)) { return $false }
        $winDir = if (-not [string]::IsNullOrWhiteSpace($env:WINDIR)) { $env:WINDIR } else { [Environment]::GetFolderPath('Windows') }
        $sys32 = Resolve-CampusNormalizedPath (Join-Path $winDir 'System32')
        $sysWow = Resolve-CampusNormalizedPath (Join-Path $winDir 'SysWOW64')
        if (-not [string]::Equals($normWd, $normRoot, [StringComparison]::OrdinalIgnoreCase) -and
            -not [string]::Equals($normWd, $sys32, [StringComparison]::OrdinalIgnoreCase) -and
            -not [string]::Equals($normWd, $sysWow, [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    $expectedExe = Join-Path $normRoot 'Tray\CampusTray.exe'
    $expectedSetupIcon = Join-Path $normRoot 'CampusSetup.exe'
    $rawIcon = ''
    try { $rawIcon = [string]$Shortcut.IconLocation } catch { $rawIcon = '' }
    $trimmedIcon = if ($null -eq $rawIcon) { '' } else { $rawIcon.Trim() }
    if ($trimmedIcon -ne '' -and $trimmedIcon -ne ',0') {
        $iconFile = $trimmedIcon
        $iconIdx = '0'
        if ($trimmedIcon -match '^(.*),\s*(-?\d+)$') {
            $iconFile = $Matches[1]
            $iconIdx = $Matches[2]
        }
        if ($iconIdx -ne '0') { return $false }
        if (-not [string]::IsNullOrWhiteSpace($iconFile)) {
            $normIcon = Resolve-CampusNormalizedPath $iconFile
            if ([string]::IsNullOrWhiteSpace($normIcon) -or
                (-not [string]::Equals($normIcon, $expectedExe, [StringComparison]::OrdinalIgnoreCase) -and
                 -not [string]::Equals($normIcon, $expectedSetupIcon, [StringComparison]::OrdinalIgnoreCase))) {
                return $false
            }
        }
    }
    return $true
}

function Test-CampusUninstallShortcutFileOwned {
    [CmdletBinding()]
    param(
        [string]$ShortcutPath,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ([string]::IsNullOrWhiteSpace($ShortcutPath)) {
        return [pscustomobject]@{ Exists = $false; Owned = $false; TargetPath = ''; Arguments = '' }
    }
    if ([IO.Directory]::Exists($ShortcutPath)) {
        return [pscustomobject]@{ Exists = $true; Owned = $false; TargetPath = ''; Arguments = '' }
    }
    if (-not [IO.File]::Exists($ShortcutPath)) {
        return [pscustomobject]@{ Exists = $false; Owned = $false; TargetPath = ''; Arguments = '' }
    }
    try {
        $item = Get-Item -LiteralPath $ShortcutPath -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            return [pscustomobject]@{ Exists = $true; Owned = $false; TargetPath = ''; Arguments = '' }
        }
    } catch {
        return [pscustomobject]@{ Exists = $true; Owned = $false; TargetPath = ''; Arguments = '' }
    }
    $shell = New-Object -ComObject WScript.Shell
    try {
        $sc = $shell.CreateShortcut($ShortcutPath)
        $owned = Test-CampusUninstallShortcutOwned -Shortcut $sc -RootPath $RootPath
        return [pscustomobject]@{
            Exists = $true
            Owned = [bool]$owned
            TargetPath = [string]$sc.TargetPath
            Arguments = [string]$sc.Arguments
        }
    } catch {
        return [pscustomobject]@{ Exists = $true; Owned = $false; TargetPath = ''; Arguments = '' }
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    }
}

function Set-CampusUninstallShortcut {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$RootPath,
        [string]$AlsoOwnedRootPath = ''
    )
    $fullDir = Resolve-CampusNormalizedPath $Directory
    $fullRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($fullDir) -or [string]::IsNullOrWhiteSpace($fullRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message '开始菜单卸载快捷方式路径无效。')
    }
    $shortcutPath = Join-Path $fullDir (Get-CampusUninstallShortcutName)
    $info = Test-CampusUninstallShortcutFileOwned -ShortcutPath $shortcutPath -RootPath $fullRoot
    $isOwned = (-not $info.Exists) -or $info.Owned
    if (-not $isOwned -and -not [string]::IsNullOrWhiteSpace($AlsoOwnedRootPath)) {
        $altInfo = Test-CampusUninstallShortcutFileOwned -ShortcutPath $shortcutPath -RootPath $AlsoOwnedRootPath
        $isOwned = [bool]$altInfo.Owned
    }
    if ($info.Exists -and -not $isOwned) {
        return [pscustomobject]@{
            Status = 'SkippedUnowned'
            Kind = 'UninstallShortcut'
            Path = $shortcutPath
            ExistedBefore = $true
            BackupBytes = $null
            CreatedDirectory = $null
        }
    }
    $backupBytes = if ($info.Exists) { [IO.File]::ReadAllBytes($shortcutPath) } else { $null }
    $createdDir = $null
    if (-not [IO.Directory]::Exists($fullDir)) {
        New-Item -ItemType Directory -Path $fullDir -Force | Out-Null
        $createdDir = $fullDir
    }
    $spec = Get-CampusUninstallCommandSpec -RootPath $fullRoot
    $shell = New-Object -ComObject WScript.Shell
    try {
        $sc = $shell.CreateShortcut($shortcutPath)
        $sc.TargetPath = $spec.ShortcutTargetPath
        $sc.Arguments = $spec.ShortcutArguments
        $sc.WorkingDirectory = $spec.System32Directory
        $sc.IconLocation = $spec.DisplayIcon
        $sc.Description = '卸载 AHU 校园网助手'
        $sc.WindowStyle = 1
        $sc.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    }
    return [pscustomobject]@{
        Status = $(if ($info.Exists) { 'Updated' } else { 'Created' })
        Kind = 'UninstallShortcut'
        Path = $shortcutPath
        ExistedBefore = [bool]$info.Exists
        BackupBytes = $backupBytes
        CreatedDirectory = $createdDir
    }
}

function Remove-CampusUninstallShortcutIfOwned {
    [CmdletBinding()]
    param(
        [string]$Directory,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ([string]::IsNullOrWhiteSpace($Directory)) { return 'Skipped' }
    $fullDir = Resolve-CampusNormalizedPath $Directory
    if ([string]::IsNullOrWhiteSpace($fullDir) -or -not [IO.Directory]::Exists($fullDir)) { return 'Missing' }
    if (Test-CampusItemIsReparsePoint -LiteralPath $fullDir) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('开始菜单快捷方式目录为符号链接或目录联接，已拒绝删除：' + $fullDir))
    }
    $shortcutPath = Join-Path $fullDir (Get-CampusUninstallShortcutName)
    $info = Test-CampusUninstallShortcutFileOwned -ShortcutPath $shortcutPath -RootPath $RootPath
    if (-not $info.Exists) { return 'Missing' }
    if (-not $info.Owned) { return 'PreservedUnowned' }
    $null = Remove-CampusVerifiedFileStrict -FilePath $shortcutPath
    return 'Removed'
}

function Invoke-CampusUninstallEntryGet {
    param([string]$KeyName = 'AHUCampusHelper')
    $provider = $script:CampusTestHooks['UninstallRegistryProvider']
    if ($null -ne $provider) {
        return (& $provider.GetEntry $KeyName)
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'uninstall-registry.json'
        if ($store.ContainsKey($KeyName) -and $null -ne $store[$KeyName]) {
            return [pscustomobject]@{ Exists = $true; Properties = $store[$KeyName] }
        }
        return [pscustomobject]@{ Exists = $false; Properties = $null }
    }
    $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\' + $KeyName
    if (-not (Test-Path -LiteralPath $regPath)) {
        return [pscustomobject]@{ Exists = $false; Properties = $null }
    }
    $propObj = Get-ItemProperty -LiteralPath $regPath -ErrorAction SilentlyContinue
    if ($null -eq $propObj) {
        return [pscustomobject]@{ Exists = $false; Properties = $null }
    }
    $clean = [ordered]@{}
    foreach ($p in $propObj.PSObject.Properties) {
        if ($p.Name -notin @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')) {
            $clean[$p.Name] = $p.Value
        }
    }
    return [pscustomobject]@{ Exists = $true; Properties = ([pscustomobject]$clean) }
}

function Invoke-CampusUninstallEntrySet {
    param([string]$KeyName = 'AHUCampusHelper', [Parameter(Mandatory)]$Properties)
    $provider = $script:CampusTestHooks['UninstallRegistryProvider']
    if ($null -ne $provider) {
        & $provider.SetEntry $KeyName $Properties | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'uninstall-registry.json'
        $store[$KeyName] = $Properties
        Write-CampusMockStore 'uninstall-registry.json' $store
        return
    }
    $parentKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    $regPath = $parentKey + '\' + $KeyName
    if (-not (Test-Path -LiteralPath $regPath)) {
        New-Item -Path $regPath -Force | Out-Null
    }
    $propMap = if ($Properties -is [Collections.IDictionary]) { $Properties } else {
        $ht = [ordered]@{}
        foreach ($p in $Properties.PSObject.Properties) { $ht[$p.Name] = $p.Value }
        $ht
    }
    foreach ($entry in $propMap.GetEnumerator()) {
        $val = $entry.Value
        if ($val -is [int]) {
            New-ItemProperty -LiteralPath $regPath -Name ([string]$entry.Key) -Value ([int]$val) -PropertyType DWord -Force | Out-Null
        } else {
            New-ItemProperty -LiteralPath $regPath -Name ([string]$entry.Key) -Value ([string]$val) -PropertyType String -Force | Out-Null
        }
    }
}

function Invoke-CampusUninstallEntryRemove {
    param([string]$KeyName = 'AHUCampusHelper')
    $provider = $script:CampusTestHooks['UninstallRegistryProvider']
    if ($null -ne $provider) {
        & $provider.RemoveEntry $KeyName | Out-Null
        return
    }
    if (-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) {
        $store = Read-CampusMockStore 'uninstall-registry.json'
        if ($store.ContainsKey($KeyName)) {
            $store.Remove($KeyName)
            Write-CampusMockStore 'uninstall-registry.json' $store
        }
        return
    }
    $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\' + $KeyName
    if (Test-Path -LiteralPath $regPath) {
        Remove-Item -LiteralPath $regPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-CampusUninstallRegistryOwned {
    [CmdletBinding()]
    param(
        $Entry,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ($null -eq $Entry -or [string]::IsNullOrWhiteSpace($RootPath)) { return $false }
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) { return $false }

    $instLoc = if ($Entry -is [Collections.IDictionary]) { [string]$Entry['InstallLocation'] }
    elseif ($null -ne $Entry.PSObject.Properties['InstallLocation']) { [string]$Entry.InstallLocation } else { '' }
    $normInstLoc = Resolve-CampusStrictRootedPath $instLoc -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
    if ([string]::IsNullOrWhiteSpace($normInstLoc) -or -not [string]::Equals($normInstLoc, $normRoot, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $uninstStr = if ($Entry -is [Collections.IDictionary]) { [string]$Entry['UninstallString'] }
    elseif ($null -ne $Entry.PSObject.Properties['UninstallString']) { [string]$Entry.UninstallString } else { '' }
    $uTokens = Split-CampusWindowsCommandLine $uninstStr
    if (-not (Test-CampusUninstallCommandTokensOwned -Tokens $uTokens -NormalizedRoot $normRoot -HasLeadingExecutable)) {
        return $false
    }

    $quietStr = if ($Entry -is [Collections.IDictionary]) { [string]$Entry['QuietUninstallString'] }
    elseif ($null -ne $Entry.PSObject.Properties['QuietUninstallString']) { [string]$Entry.QuietUninstallString } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($quietStr)) {
        $qTokens = Split-CampusWindowsCommandLine $quietStr
        if (-not (Test-CampusUninstallCommandTokensOwned -Tokens $qTokens -NormalizedRoot $normRoot -HasLeadingExecutable)) {
            return $false
        }
    }

    $dispIcon = if ($Entry -is [Collections.IDictionary]) { [string]$Entry['DisplayIcon'] }
    elseif ($null -ne $Entry.PSObject.Properties['DisplayIcon']) { [string]$Entry.DisplayIcon } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($dispIcon)) {
        $iconPathPart = $dispIcon.Trim()
        $iconIdx = '0'
        if ($iconPathPart -match '^(.*),\s*(-?\d+)$') {
            $iconPathPart = $Matches[1]
            $iconIdx = $Matches[2]
        }
        if ($iconIdx -ne '0') { return $false }
        $normIcon = Resolve-CampusStrictRootedPath $iconPathPart -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
        $expectedTray = Join-Path $normRoot 'Tray\CampusTray.exe'
        if ([string]::IsNullOrWhiteSpace($normIcon) -or -not [string]::Equals($normIcon, $expectedTray, [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    return $true
}

function Set-CampusUninstallRegistryEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$KeyName = 'AHUCampusHelper',
        [string]$AppVersion = '',
        [string]$AlsoOwnedRootPath = ''
    )
    $normRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('注册应用安装位置路径无效：' + $RootPath))
    }
    $existing = Invoke-CampusUninstallEntryGet -KeyName $KeyName
    $isOwned = (-not $existing.Exists) -or (Test-CampusUninstallRegistryOwned -Entry $existing.Properties -RootPath $normRoot)
    if (-not $isOwned -and -not [string]::IsNullOrWhiteSpace($AlsoOwnedRootPath)) {
        $isOwned = Test-CampusUninstallRegistryOwned -Entry $existing.Properties -RootPath $AlsoOwnedRootPath
    }
    if ($existing.Exists -and -not $isOwned) {
        return [pscustomobject]@{
            Status = 'SkippedUnowned'
            KeyName = $KeyName
            ExistedBefore = $true
            PriorProperties = $existing.Properties
        }
    }

    $effVer = if (-not [string]::IsNullOrWhiteSpace($AppVersion)) { $AppVersion.Trim() } else { Get-CampusAppVersion }
    $spec = Get-CampusUninstallCommandSpec -RootPath $normRoot
    $sizeKb = 1536
    if ([IO.Directory]::Exists($normRoot)) {
        try {
            $totalBytes = 0L
            foreach ($rel in @(Get-CampusBackupEligibleRelativeFiles)) {
                $mf = Join-Path $normRoot $rel
                if ([IO.File]::Exists($mf) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $mf))) {
                    $totalBytes += ([IO.FileInfo]::new($mf)).Length
                }
            }
            if ($totalBytes -gt 0) { $sizeKb = [int][Math]::Max(64, [Math]::Ceiling($totalBytes / 1024.0)) }
        } catch { }
    }

    $props = [pscustomobject][ordered]@{
        DisplayName = 'AHU 校园网助手'
        DisplayVersion = $effVer
        Publisher = 'AHU Campus Helper Project'
        DisplayIcon = $spec.DisplayIcon
        InstallLocation = $normRoot
        InstallDate = [DateTime]::Now.ToString('yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture)
        UninstallString = $spec.UninstallString
        QuietUninstallString = $spec.QuietUninstallString
        NoModify = [int]1
        NoRepair = [int]1
        EstimatedSize = [int]$sizeKb
    }
    Invoke-CampusUninstallEntrySet -KeyName $KeyName -Properties $props
    return [pscustomobject]@{
        Status = $(if ($existing.Exists) { 'Updated' } else { 'Created' })
        KeyName = $KeyName
        ExistedBefore = [bool]$existing.Exists
        PriorProperties = $existing.Properties
    }
}

function Remove-CampusUninstallRegistryIfOwned {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$KeyName = 'AHUCampusHelper'
    )
    $existing = Invoke-CampusUninstallEntryGet -KeyName $KeyName
    if (-not $existing.Exists) { return 'Missing' }
    if (-not (Test-CampusUninstallRegistryOwned -Entry $existing.Properties -RootPath $RootPath)) {
        return 'PreservedUnowned'
    }
    Invoke-CampusUninstallEntryRemove -KeyName $KeyName
    return 'Removed'
}

function Find-CampusExistingInstallations {
    [CmdletBinding()]
    param(
        [string]$DesktopDirectory = '',
        [string]$StartMenuDirectory = '',
        [string]$UninstallKeyName = 'AHUCampusHelper'
    )
    $effDesk = if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { Resolve-CampusNormalizedPath $DesktopDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind Desktop }
    $effStart = if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { Resolve-CampusNormalizedPath $StartMenuDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind StartMenu }

    $candidates = [Collections.Generic.List[object]]::new()
    $seenRoots = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    $addCandidate = {
        param([string]$CandPath, [string]$SourceTag, [bool]$ForceLegacy = $false)
        if ([string]::IsNullOrWhiteSpace($CandPath)) { return }
        $norm = Resolve-CampusNormalizedPath $CandPath
        if ([string]::IsNullOrWhiteSpace($norm)) { return }
        if (-not $seenRoots.Add($norm)) { return }
        $leafName = Split-Path -Leaf $norm
        $isLegacy = $ForceLegacy -or ([string]::Equals($leafName, 'CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase))
        $candidates.Add([pscustomobject]@{
            RootPath = $norm
            DiscoverySource = $SourceTag
            IsLegacyCampusAutoLogin = $isLegacy
        })
    }

    # 1. Registered Windows Installed Apps entry
    $uninstEntry = Invoke-CampusUninstallEntryGet -KeyName $UninstallKeyName
    if ($uninstEntry.Exists -and $null -ne $uninstEntry.Properties) {
        $regLoc = if ($uninstEntry.Properties -is [Collections.IDictionary]) { [string]$uninstEntry.Properties['InstallLocation'] }
        elseif ($null -ne $uninstEntry.Properties.PSObject.Properties['InstallLocation']) { [string]$uninstEntry.Properties.InstallLocation } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($regLoc) -and (Test-CampusUninstallRegistryOwned -Entry $uninstEntry.Properties -RootPath $regLoc)) {
            & $addCandidate $regLoc 'UninstallRegistry' $false
        }
    }

    # 2. Owned HKCU Run entry
    $runCheck = Invoke-CampusRunValueGet -RunValueName 'AHUCampusHelperTray'
    if ($runCheck.Exists -and -not [string]::IsNullOrWhiteSpace([string]$runCheck.Value)) {
        $rToks = Split-CampusWindowsCommandLine ([string]$runCheck.Value)
        if ($null -ne $rToks -and $rToks.Count -eq 1) {
            $exeCand = Resolve-CampusNormalizedPath $rToks[0]
            if (-not [string]::IsNullOrWhiteSpace($exeCand) -and [string]::Equals([IO.Path]::GetFileName($exeCand), 'CampusTray.exe', [StringComparison]::OrdinalIgnoreCase)) {
                $trayDirCand = Split-Path -Parent $exeCand
                if (-not [string]::IsNullOrWhiteSpace($trayDirCand) -and [string]::Equals((Split-Path -Leaf $trayDirCand), 'Tray', [StringComparison]::OrdinalIgnoreCase)) {
                    $rootCand = Split-Path -Parent $trayDirCand
                    if (Test-CampusRunValueOwned $runCheck.Value $rootCand) {
                        & $addCandidate $rootCand 'RunRegistry' $false
                    }
                }
            }
        }
    }

    # 3. Owned Scheduled Task \AHUCampusHelper
    $tQuery = Invoke-CampusTaskQuery -TaskName 'AHUCampusHelper' -TaskPath '\'
    if (-not $tQuery.QueryFailed -and @($tQuery.Tasks).Count -eq 1) {
        $tObj = @($tQuery.Tasks)[0]
        if ($null -ne $tObj -and $null -ne $tObj.PSObject.Properties['Actions'] -and @($tObj.Actions).Count -eq 1) {
            $act = @($tObj.Actions)[0]
            if ($null -ne $act -and $null -ne $act.PSObject.Properties['Arguments']) {
                $aToks = Split-CampusWindowsCommandLine ([string]$act.Arguments)
                if ($null -ne $aToks -and $aToks.Count -ge 2 -and [string]::Equals($aToks[$aToks.Count - 2], '-File', [StringComparison]::OrdinalIgnoreCase)) {
                    $loginCand = Resolve-CampusStrictRootedPath $aToks[$aToks.Count - 1] -AllowedEnvVars @('LOCALAPPDATA', 'USERPROFILE')
                    if (-not [string]::IsNullOrWhiteSpace($loginCand) -and [string]::Equals([IO.Path]::GetFileName($loginCand), 'Login.ps1', [StringComparison]::OrdinalIgnoreCase)) {
                        $tRootCand = Split-Path -Parent $loginCand
                        if (Test-CampusTaskDefinition -Task $tObj -ExpectedRoot $tRootCand -ExpectedTaskPath '\' -ExpectedTaskName 'AHUCampusHelper') {
                            & $addCandidate $tRootCand 'ScheduledTask' $false
                        }
                    }
                }
            }
        }
    }

    # 4. Owned Desktop / StartMenu app shortcut
    foreach ($scDirInfo in @(
        @{ Dir = $effDesk; Tag = 'DesktopShortcut' },
        @{ Dir = $effStart; Tag = 'StartMenuShortcut' }
    )) {
        if (-not [string]::IsNullOrWhiteSpace($scDirInfo.Dir)) {
            $lnkCand = Join-Path $scDirInfo.Dir (Get-CampusAppShortcutName)
            if ([IO.File]::Exists($lnkCand)) {
                $shell = New-Object -ComObject WScript.Shell
                try {
                    $scObj = $shell.CreateShortcut($lnkCand)
                    $scTarget = Resolve-CampusNormalizedPath ([string]$scObj.TargetPath)
                    if (-not [string]::IsNullOrWhiteSpace($scTarget) -and [string]::Equals([IO.Path]::GetFileName($scTarget), 'CampusTray.exe', [StringComparison]::OrdinalIgnoreCase)) {
                        $scTrayDir = Split-Path -Parent $scTarget
                        if (-not [string]::IsNullOrWhiteSpace($scTrayDir) -and [string]::Equals((Split-Path -Leaf $scTrayDir), 'Tray', [StringComparison]::OrdinalIgnoreCase)) {
                            $scRoot = Split-Path -Parent $scTrayDir
                            if ((Test-CampusAppShortcutFileOwned -ShortcutPath $lnkCand -RootPath $scRoot).Owned) {
                                & $addCandidate $scRoot $scDirInfo.Tag $false
                            }
                        }
                    }
                } catch { } finally {
                    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
                }
            }
        }
    }

    # 5. Standard LOCALAPPDATA locations + Legacy CampusAutoLogin explicit-confirmation boundary
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        & $addCandidate (Join-Path $env:LOCALAPPDATA (Get-CampusDedicatedFolderName)) 'LocalAppDataDedicated' $false
        & $addCandidate (Join-Path $env:LOCALAPPDATA 'AHUCampusHelper') 'LocalAppDataDefault' $false
        & $addCandidate (Join-Path $env:LOCALAPPDATA 'CampusAutoLogin') 'LocalAppDataLegacy' $true
    }

    $verified = [Collections.Generic.List[object]]::new()
    foreach ($cand in $candidates) {
        $ownCheck = Test-CampusExistingRootOwned -RootPath $cand.RootPath
        if (-not $ownCheck.IsExistingInstall -or -not $ownCheck.Adoptable) { continue }

        $taskNameForCand = if ($cand.IsLegacyCampusAutoLogin) { 'CampusAutoLogin' } else { 'AHUCampusHelper' }
        $runNameForCand = if ($cand.IsLegacyCampusAutoLogin) { 'CampusAutoLoginTray' } else { 'AHUCampusHelperTray' }

        $manifestInfo = Read-CampusInstallManifest -RootPath $cand.RootPath
        $ver = if ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest) { [string]$manifestInfo.Manifest.appVersion } else { '' }

        $credFile = Join-Path $cand.RootPath 'credential.xml'
        $hasCred = [IO.File]::Exists($credFile)
        $credOk = $false
        $defaultUser = ''
        $accountCount = 0
        if ($hasCred) {
            try {
                $loadedCred = Import-Clixml -LiteralPath $credFile
                if ($loadedCred -is [Management.Automation.PSCredential] -and -not [string]::IsNullOrWhiteSpace($loadedCred.UserName)) {
                    $null = $loadedCred.GetNetworkCredential().Password
                    $credOk = $true
                    $defaultUser = $loadedCred.UserName.Trim()
                    $accountCount = 1
                    if ($null -ne $loadedCred.PSObject.Properties['CampusAccounts'] -and -not [string]::IsNullOrWhiteSpace([string]$loadedCred.CampusAccounts)) {
                        $extraObj = ([string]$loadedCred.CampusAccounts) | ConvertFrom-Json -ErrorAction SilentlyContinue
                        if ($null -ne $extraObj -and $null -ne $extraObj.PSObject.Properties['entries'] -and $extraObj.entries -is [array]) {
                            $accountCount += @($extraObj.entries).Count
                        }
                    }
                }
            } catch {
                $credOk = $false
            }
        }
        if ($hasCred -and -not $credOk) { continue }

        $hasDeskLnk = (-not [string]::IsNullOrWhiteSpace($effDesk)) -and (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $effDesk (Get-CampusAppShortcutName)) -RootPath $cand.RootPath).Owned
        $hasStartLnk = (-not [string]::IsNullOrWhiteSpace($effStart)) -and (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $effStart (Get-CampusAppShortcutName)) -RootPath $cand.RootPath).Owned
        $taskOwn = Test-CampusTaskOwned -TaskName $taskNameForCand -ExpectedRoot $cand.RootPath -TaskPath '\'
        $hasTask = [bool]$taskOwn.Owned
        $rVal = Invoke-CampusRunValueGet -RunValueName $runNameForCand
        $hasRun = [bool]($rVal.Exists -and (Test-CampusRunValueOwned $rVal.Value $cand.RootPath))
        $uVal = Invoke-CampusUninstallEntryGet -KeyName $UninstallKeyName
        $hasUninstReg = [bool]($uVal.Exists -and (Test-CampusUninstallRegistryOwned -Entry $uVal.Properties -RootPath $cand.RootPath))

        $prefDesk = if ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest) {
            [bool]$manifestInfo.Manifest.systemEntries.desktopShortcut.requested
        } elseif ($hasDeskLnk -or $hasStartLnk) {
            [bool]$hasDeskLnk
        } else { $true }

        $prefStart = if ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest) {
            [bool]$manifestInfo.Manifest.systemEntries.startMenuShortcut.requested
        } else { $true }

        $prefTask = if ($hasTask) { $true }
        elseif ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest) { [bool]$manifestInfo.Manifest.systemEntries.task.registered }
        else { $false }

        $prefRun = if ($hasRun) { $true }
        elseif ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest) { [bool]$manifestInfo.Manifest.systemEntries.runRegistry.registered }
        else { $false }

        $verified.Add([pscustomobject]@{
            RootPath = $cand.RootPath
            DiscoverySource = $cand.DiscoverySource
            IsLegacyCampusAutoLogin = [bool]$cand.IsLegacyCampusAutoLogin
            RequiresExplicitConfirmation = [bool]$cand.IsLegacyCampusAutoLogin
            TaskName = $taskNameForCand
            RunValueName = $runNameForCand
            AppVersion = $ver
            HasSavedCredential = $hasCred
            DefaultUserName = $defaultUser
            AccountCount = $accountCount
            HasWifiTarget = [IO.File]::Exists((Join-Path $cand.RootPath 'wifi-target.bin'))
            HasConfig = [IO.File]::Exists((Join-Path $cand.RootPath 'config.json'))
            HasAuthRecord = [IO.File]::Exists((Join-Path $cand.RootPath 'auth-record.json'))
            HasDesktopShortcut = $hasDeskLnk
            HasStartMenuShortcut = $hasStartLnk
            HasLoginTask = $hasTask
            HasRunStartup = $hasRun
            HasUninstallRegistry = $hasUninstReg
            PreferredDesktopShortcut = $prefDesk
            PreferredStartMenuShortcut = $prefStart
            PreferredLoginTask = $prefTask
            PreferredRunStartup = $prefRun
        })
    }

    return $verified.ToArray()
}

function Get-CampusUpgradeTargetPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$TaskName = '',
        [string]$RunValueName = '',
        [string]$UninstallKeyName = '',
        [string]$DesktopDirectory = '',
        [string]$StartMenuDirectory = ''
    )

    $syntax = Test-CampusRawPathSyntaxSafe -RawPath $RootPath
    if (-not $syntax.Safe) {
        return [pscustomobject]@{
            CanUpgrade = $false
            Code = 'INVALID_PARAMETER_OR_CONFLICT'
            Reason = $syntax.Reason
            NormalizedRoot = ''
        }
    }
    $normRoot = Resolve-CampusNormalizedPath $syntax.Expanded
    if ([string]::IsNullOrWhiteSpace($normRoot) -or -not [IO.Directory]::Exists($normRoot)) {
        return [pscustomobject]@{
            CanUpgrade = $false
            Code = 'INVALID_PARAMETER_OR_CONFLICT'
            Reason = ('目标安装目录不存在：' + $RootPath)
            NormalizedRoot = $normRoot
        }
    }

    $rep = Test-CampusPathHasReparsePoint -TargetPath $normRoot
    if ($rep.HasReparsePoint) {
        return [pscustomobject]@{
            CanUpgrade = $false
            Code = 'ACCESS_DENIED_OR_ELEVATED'
            Reason = ('目标安装目录包含符号链接或重解析点（' + $rep.Path + '），已拒绝一键升级。')
            NormalizedRoot = $normRoot
        }
    }

    $parentOfRoot = Split-Path -Parent $normRoot
    $rootLeaf = Split-Path -Leaf $normRoot
    $selfHasSource = (
        [IO.File]::Exists((Join-Path $normRoot 'Build-All.ps1')) -or
        [IO.File]::Exists((Join-Path $normRoot 'Package-Release.ps1')) -or
        [IO.Directory]::Exists((Join-Path $normRoot '.git')) -or
        [IO.File]::Exists((Join-Path $normRoot '.git')) -or
        [IO.Directory]::Exists((Join-Path $normRoot 'src\Tray')) -or
        [IO.File]::Exists((Join-Path $normRoot 'build\Build-CampusTray.ps1'))
    )
    $parentHasSource = (-not [string]::IsNullOrWhiteSpace($parentOfRoot)) -and
        ($rootLeaf -in @('src', 'release')) -and (
            [IO.File]::Exists((Join-Path $parentOfRoot 'Build-All.ps1')) -or
            [IO.File]::Exists((Join-Path $parentOfRoot 'Package-Release.ps1')) -or
            [IO.Directory]::Exists((Join-Path $parentOfRoot '.git')) -or
            [IO.File]::Exists((Join-Path $parentOfRoot '.git'))
        )
    if ($selfHasSource -or $parentHasSource) {
        return [pscustomobject]@{
            CanUpgrade = $false
            Code = 'SOURCE_TREE_DETECTED'
            Reason = ('检测到目标目录为源码仓库或开发构建目录（' + $normRoot + '），已禁用一键升级以保护源码不被改动。')
            NormalizedRoot = $normRoot
        }
    }

    $ownCheck = Test-CampusExistingRootOwned -RootPath $normRoot
    if (-not $ownCheck.IsExistingInstall -or -not $ownCheck.Adoptable) {
        return [pscustomobject]@{
            CanUpgrade = $false
            Code = 'OWNERSHIP_CONFLICT'
            Reason = ('无法确认目标目录（' + $normRoot + '）为本程序有效安装目录，为避免误改无关目录已中止一键升级。')
            NormalizedRoot = $normRoot
        }
    }

    $manifestInfo = Read-CampusInstallManifest -RootPath $normRoot
    $isLegacy = [string]::Equals($rootLeaf, 'CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase)

    $effTaskName = if (-not [string]::IsNullOrWhiteSpace($TaskName)) {
        $TaskName.Trim()
    } elseif ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest -and $null -ne $manifestInfo.Manifest.systemEntries.task -and -not [string]::IsNullOrWhiteSpace([string]$manifestInfo.Manifest.systemEntries.task.taskName)) {
        [string]$manifestInfo.Manifest.systemEntries.task.taskName
    } elseif ($isLegacy) { 'CampusAutoLogin' } else { 'AHUCampusHelper' }

    $effRunName = if (-not [string]::IsNullOrWhiteSpace($RunValueName)) {
        $RunValueName.Trim()
    } elseif ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest -and $null -ne $manifestInfo.Manifest.systemEntries.runRegistry -and -not [string]::IsNullOrWhiteSpace([string]$manifestInfo.Manifest.systemEntries.runRegistry.valueName)) {
        [string]$manifestInfo.Manifest.systemEntries.runRegistry.valueName
    } elseif ($isLegacy) { 'CampusAutoLoginTray' } else { 'AHUCampusHelperTray' }

    $effUninstKey = if (-not [string]::IsNullOrWhiteSpace($UninstallKeyName)) {
        $UninstallKeyName.Trim()
    } elseif ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest -and $null -ne $manifestInfo.Manifest.systemEntries.uninstallRegistry -and -not [string]::IsNullOrWhiteSpace([string]$manifestInfo.Manifest.systemEntries.uninstallRegistry.keyName)) {
        [string]$manifestInfo.Manifest.systemEntries.uninstallRegistry.keyName
    } else { 'AHUCampusHelper' }

    $effDesk = if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { Resolve-CampusNormalizedPath $DesktopDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind Desktop }
    $effStart = if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { Resolve-CampusNormalizedPath $StartMenuDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind StartMenu }

    $hasDeskLnk = (-not [string]::IsNullOrWhiteSpace($effDesk)) -and (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $effDesk (Get-CampusAppShortcutName)) -RootPath $normRoot).Owned
    $hasStartLnk = (-not [string]::IsNullOrWhiteSpace($effStart)) -and (Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $effStart (Get-CampusAppShortcutName)) -RootPath $normRoot).Owned
    $hasStartUninstLnk = (-not [string]::IsNullOrWhiteSpace($effStart)) -and (Test-CampusUninstallShortcutFileOwned -ShortcutPath (Join-Path $effStart (Get-CampusUninstallShortcutName)) -RootPath $normRoot).Owned
    $hasTask = [bool](Test-CampusTaskOwned -TaskName $effTaskName -ExpectedRoot $normRoot -TaskPath '\').Owned
    $rVal = Invoke-CampusRunValueGet -RunValueName $effRunName
    $hasRun = [bool]($rVal.Exists -and (Test-CampusRunValueOwned $rVal.Value $normRoot))
    $uVal = Invoke-CampusUninstallEntryGet -KeyName $effUninstKey
    $hasUninstReg = [bool]($uVal.Exists -and (Test-CampusUninstallRegistryOwned -Entry $uVal.Properties -RootPath $normRoot))

    $manifestVersion = if ($manifestInfo.Valid -and $null -ne $manifestInfo.Manifest) { [string]$manifestInfo.Manifest.appVersion } else { '' }
    $binaryVersion = ''
    $trayExe = Join-Path $normRoot 'Tray\CampusTray.exe'
    if ([IO.File]::Exists($trayExe) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $trayExe))) {
        try {
            $pv = ([string][Diagnostics.FileVersionInfo]::GetVersionInfo($trayExe).ProductVersion).Trim()
            if ($pv -cmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z') {
                $binaryVersion = $pv
            }
        } catch { }
    }

    return [pscustomobject]@{
        CanUpgrade = $true
        Code = ''
        Reason = ''
        NormalizedRoot = $normRoot
        TaskName = $effTaskName
        RunValueName = $effRunName
        UninstallKeyName = $effUninstKey
        ManifestVersion = $manifestVersion
        BinaryVersion = $binaryVersion
        AppVersion = $(if (-not [string]::IsNullOrWhiteSpace($binaryVersion)) { $binaryVersion } else { $manifestVersion })
        HasDesktopShortcut = [bool]$hasDeskLnk
        HasStartMenuShortcut = [bool]$hasStartLnk
        HasStartMenuUninstallShortcut = [bool]$hasStartUninstLnk
        HasLoginTask = [bool]$hasTask
        HasRunStartup = [bool]$hasRun
        HasUninstallRegistry = [bool]$hasUninstReg
    }
}

function Set-CampusAppShortcut {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$RootPath,
        [string]$AlsoOwnedRootPath = ''
    )
    $fullDir = Resolve-CampusNormalizedPath $Directory
    if ([string]::IsNullOrWhiteSpace($fullDir)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('快捷方式目录路径无效：' + $Directory))
    }
    $fullRoot = Resolve-CampusNormalizedPath $RootPath
    if ([string]::IsNullOrWhiteSpace($fullRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('安装目录路径无效：' + $RootPath))
    }
    $exePath = Join-Path (Join-Path $fullRoot 'Tray') 'CampusTray.exe'
    $shortcutPath = Join-Path $fullDir (Get-CampusAppShortcutName)
    $info = Test-CampusAppShortcutFileOwned -ShortcutPath $shortcutPath -RootPath $fullRoot
    $isOwned = (-not $info.Exists) -or $info.Owned
    if (-not $isOwned -and -not [string]::IsNullOrWhiteSpace($AlsoOwnedRootPath)) {
        $altInfo = Test-CampusAppShortcutFileOwned -ShortcutPath $shortcutPath -RootPath $AlsoOwnedRootPath
        $isOwned = [bool]$altInfo.Owned
    }
    if ($info.Exists -and -not $isOwned) {
        return [pscustomobject]@{
            Status = 'SkippedUnowned'
            Kind = 'AppShortcut'
            Path = $shortcutPath
            ExistedBefore = $true
            BackupBytes = $null
            CreatedDirectory = $null
        }
    }
    $backupBytes = $null
    if ($info.Exists) {
        $backupBytes = [IO.File]::ReadAllBytes($shortcutPath)
    }
    $createdDir = $null
    if (-not [IO.Directory]::Exists($fullDir)) {
        New-Item -ItemType Directory -Path $fullDir -Force | Out-Null
        $createdDir = $fullDir
    }
    $shell = New-Object -ComObject WScript.Shell
    try {
        $sc = $shell.CreateShortcut($shortcutPath)
        $sc.TargetPath = $exePath
        $sc.Arguments = '-ShowWindow'
        $sc.WorkingDirectory = $fullRoot
        $sc.IconLocation = ($exePath + ',0')
        $sc.Description = 'AHU 校园网助手'
        $sc.WindowStyle = 1
        $sc.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    }
    return [pscustomobject]@{
        Status = $(if ($info.Exists) { 'Updated' } else { 'Created' })
        Kind = 'AppShortcut'
        Path = $shortcutPath
        ExistedBefore = [bool]$info.Exists
        BackupBytes = $backupBytes
        CreatedDirectory = $createdDir
    }
}

function Remove-CampusAppShortcutIfOwned {
    [CmdletBinding()]
    param(
        [string]$Directory,
        [Parameter(Mandatory)][string]$RootPath
    )
    if ([string]::IsNullOrWhiteSpace($Directory)) { return 'Skipped' }
    $fullDir = Resolve-CampusNormalizedPath $Directory
    if ([string]::IsNullOrWhiteSpace($fullDir) -or -not [IO.Directory]::Exists($fullDir)) { return 'Missing' }
    if (Test-CampusItemIsReparsePoint -LiteralPath $fullDir) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('快捷方式目录为符号链接或目录联接，已拒绝删除：' + $fullDir))
    }
    $shortcutPath = Join-Path $fullDir (Get-CampusAppShortcutName)
    $info = Test-CampusAppShortcutFileOwned -ShortcutPath $shortcutPath -RootPath $RootPath
    if (-not $info.Exists) { return 'Missing' }
    if (-not $info.Owned) { return 'PreservedUnowned' }
    $null = Remove-CampusVerifiedFileStrict -FilePath $shortcutPath
    return 'Removed'
}

function Invoke-CampusInstallProgress {
    param([scriptblock]$Callback, [int]$Percent, [string]$StageMessage, [bool]$AllowCancel = $true)
    if ($null -eq $Callback) { return }
    $keepGoing = & $Callback $Percent $StageMessage $AllowCancel
    if ($AllowCancel -and ($keepGoing -is [bool]) -and (-not $keepGoing)) {
        throw (New-CampusInstallException -Code 'USER_CANCELLED' -Message '用户已取消安装操作，原有程序与系统入口已保持原状。')
    }
}

function Install-CampusAutoLogin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceRoot,
        [string]$RootPath = (Join-Path $env:LOCALAPPDATA 'CampusAutoLogin'),
        [string]$ParentDirectory = '',
        [string]$MigrateFrom = '',
        [string]$MigrateFromTaskName = '',
        [string]$MigrateFromRunValueName = '',
        [string]$TaskName = 'CampusAutoLogin',
        [string]$RunValueName = 'CampusAutoLoginTray',
        [switch]$RegisterTask,
        [switch]$StartWithWindows,
        [switch]$CreateDesktopShortcut,
        [switch]$CreateStartMenuShortcut,
        [switch]$CreateStartMenuUninstallShortcut,
        [switch]$RegisterUninstallEntry,
        [switch]$SyncSystemEntries,
        [string]$UninstallKeyName = 'AHUCampusHelper',
        [string]$AppVersion = '',
        [string]$DesktopDirectory = '',
        [string]$StartMenuDirectory = '',
        [string]$PackageRoot = '',
        [int]$FileLockTimeoutMs = 4000,
        [int]$InstallMutexWaitMs = 3000,
        [bool]$RestoreRunningOnFailure = $true,
        [scriptblock]$ProgressCallback = $null
    )

    if (-not [string]::IsNullOrWhiteSpace($ParentDirectory) -and -not $PSBoundParameters.ContainsKey('RootPath')) {
        $resolvedTarget = Resolve-CampusInstallTargetPath -SelectedPath $ParentDirectory
        if ([string]::IsNullOrWhiteSpace($resolvedTarget)) {
            $pSyn = Test-CampusRawPathSyntaxSafe -RawPath $ParentDirectory
            $pMsg = if (-not $pSyn.Safe) { $pSyn.Reason } else { ('所选安装父目录无效：' + $ParentDirectory) }
            throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message $pMsg)
        }
        $RootPath = $resolvedTarget
    }

    $normSource = Resolve-CampusNormalizedPath $SourceRoot
    if ([string]::IsNullOrWhiteSpace($normSource) -or -not [IO.Directory]::Exists($normSource)) {
        throw (New-CampusInstallException -Code 'INCOMPLETE_RELEASE_PACKAGE' -Message ('安装源目录不存在或路径无效：' + $SourceRoot))
    }

    $isMigration = $false
    $normOldRoot = ''
    if (-not [string]::IsNullOrWhiteSpace($MigrateFrom)) {
        $oldSyn = Test-CampusRawPathSyntaxSafe -RawPath $MigrateFrom
        if (-not $oldSyn.Safe) {
            throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('迁移源目录路径无效：' + $oldSyn.Reason))
        }
        $normOldRoot = Resolve-CampusNormalizedPath $oldSyn.Expanded
        if ([string]::IsNullOrWhiteSpace($normOldRoot)) {
            throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('迁移源目录路径无效：' + $MigrateFrom))
        }
    }

    $pathCheck = Test-CampusInstallPathSafety -RootPath $RootPath -SourceRoot $normSource -PackageRoot $PackageRoot -MigrateFromRoot $normOldRoot -ProbeWriteAccess
    if (-not $pathCheck.Valid) {
        throw (New-CampusInstallException -Code $pathCheck.Code -Message $pathCheck.Reason)
    }
    $normRoot = $pathCheck.NormalizedRoot

    if (-not [string]::IsNullOrWhiteSpace($normOldRoot)) {
        if ([string]::Equals($normOldRoot, $normRoot, [StringComparison]::OrdinalIgnoreCase)) {
            $normOldRoot = ''
            $isMigration = $false
        } else {
            $isMigration = $true
        }
    }

    # Acquire per-user+root mutex(es) in deterministic lexicographical order to prevent concurrent race & A<->B deadlock
    $mutexNames = [Collections.Generic.List[string]]::new()
    $mutexNames.Add((Get-CampusUserRootScopedKernelName -Component 'Install' -NormalizedRoot $normRoot))
    if ($isMigration) {
        $oldMutexName = Get-CampusUserRootScopedKernelName -Component 'Install' -NormalizedRoot $normOldRoot
        if (-not $mutexNames.Contains($oldMutexName)) { $mutexNames.Add($oldMutexName) }
    }
    $sortedMutexNames = @($mutexNames | Sort-Object)
    $acquiredMutexes = [Collections.Generic.List[Threading.Mutex]]::new()
    $allMutexObjects = [Collections.Generic.List[Threading.Mutex]]::new()

    try {
        foreach ($mName in $sortedMutexNames) {
            $mObj = New-CampusCurrentUserMutex -Name $mName
            $allMutexObjects.Add($mObj)
            $locked = $false
            try { $locked = $mObj.WaitOne([Math]::Max(0, $InstallMutexWaitMs)) }
            catch [Threading.AbandonedMutexException] { $locked = $true }
            if (-not $locked) {
                throw (New-CampusInstallException -Code 'INSTALL_CONCURRENT_BUSY' -Message ('检测到当前安装或迁移目录（' + $normRoot + '）正在执行另一项安装、升级或卸载操作。请等待当前操作完成后再重试。'))
            }
            $acquiredMutexes.Add($mObj)
        }

        Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 8 -StageMessage '正在执行环境、目录归属与系统入口安全预检...' -AllowCancel $true

        # --- Phase 1: Read-Only Pre-Flight Checks & Prior-State Snapshot (ZERO system mutations) ---
        $files = @(Get-CampusPayloadRelativeFiles)
        $missingSources = [Collections.Generic.List[string]]::new()
        foreach ($relative in $files) {
            $srcFile = Join-Path $normSource $relative
            if (-not [IO.File]::Exists($srcFile)) {
                $missingSources.Add($relative)
            }
        }
        if ($missingSources.Count -gt 0) {
            throw (New-CampusInstallException -Code 'INCOMPLETE_RELEASE_PACKAGE' -Message ('安装源缺少必需的程序文件（共 ' + $missingSources.Count + ' 项，首项：' + $missingSources[0] + '），无法安全执行安装或升级。'))
        }

        if ($isMigration) {
            if (-not [IO.Directory]::Exists($normOldRoot)) {
                throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('待迁移的原安装目录不存在：' + $normOldRoot))
            }
            $oldRep = Test-CampusPathHasReparsePoint -TargetPath $normOldRoot
            if ($oldRep.HasReparsePoint) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('待迁移的原安装目录包含符号链接或重解析点（' + $oldRep.Path + '），已拒绝迁移。'))
            }
            Test-CampusPrerequisites -RootPath $normOldRoot
            $oldOwn = Test-CampusExistingRootOwned -RootPath $normOldRoot
            if (-not $oldOwn.IsExistingInstall -or -not $oldOwn.Adoptable) {
                throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('无法确认待迁移源目录（' + $normOldRoot + '）为本程序有效安装目录，为防止误操作无关目录已中止迁移。'))
            }
        }

        $convenienceEntries = [Collections.Generic.List[object]]::new()
        if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
            $normPkg = Resolve-CampusNormalizedPath $PackageRoot
            if (-not [string]::IsNullOrWhiteSpace($normPkg)) {
                foreach ($entry in @(
                    @{ Src = (Join-Path $normPkg 'scripts\Uninstall-Release.ps1'); Rel = 'Uninstall-Release.ps1' },
                    @{ Src = (Join-Path $normPkg 'scripts\CampusSetup.exe'); Rel = 'CampusSetup.exe' },
                    @{ Src = (Join-Path $normPkg 'scripts\启动托盘.cmd'); Rel = '启动托盘.cmd' },
                    @{ Src = (Join-Path $normPkg '使用说明.txt'); Rel = '使用说明.txt' }
                )) {
                    if ([IO.File]::Exists($entry.Src)) {
                        $convenienceEntries.Add([pscustomobject]@{ Source = $entry.Src; Relative = $entry.Rel })
                    }
                }
            }
        }

        $resolvedDesktopDir = ''
        $migrateCheckDeskDir = ''
        if ($CreateDesktopShortcut) {
            $resolvedDesktopDir = if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { Resolve-CampusNormalizedPath $DesktopDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind Desktop }
            if ([string]::IsNullOrWhiteSpace($resolvedDesktopDir)) {
                throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('桌面快捷方式目录路径无效：' + $DesktopDirectory))
            }
            $migrateCheckDeskDir = $resolvedDesktopDir
        } elseif ($isMigration -or $SyncSystemEntries) {
            $migrateCheckDeskDir = if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { Resolve-CampusNormalizedPath $DesktopDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind Desktop }
        }

        $wantStartMenuUninstallPre = if ($PSBoundParameters.ContainsKey('CreateStartMenuUninstallShortcut')) {
            [bool]$CreateStartMenuUninstallShortcut
        } else {
            [bool]$CreateStartMenuShortcut
        }
        $resolvedStartMenuDir = ''
        $migrateCheckStartDir = ''
        if ($CreateStartMenuShortcut -or $wantStartMenuUninstallPre) {
            $resolvedStartMenuDir = if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { Resolve-CampusNormalizedPath $StartMenuDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind StartMenu }
            if ([string]::IsNullOrWhiteSpace($resolvedStartMenuDir)) {
                throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('开始菜单快捷方式目录路径无效：' + $StartMenuDirectory))
            }
            $migrateCheckStartDir = $resolvedStartMenuDir
        } elseif ($isMigration -or $SyncSystemEntries) {
            $migrateCheckStartDir = if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { Resolve-CampusNormalizedPath $StartMenuDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind StartMenu }
        }

        $lengthBudget = Get-CampusInstallPathLengthBudget
        if (-not [string]::IsNullOrWhiteSpace($resolvedDesktopDir) -and $resolvedDesktopDir.Length -gt $lengthBudget.MaxShortcutDirectoryLength) {
            throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('桌面快捷方式目录路径过长（' + $resolvedDesktopDir.Length + ' 字符，上限 ' + $lengthBudget.MaxShortcutDirectoryLength + ' 字符），超出 Windows 260 字符路径限制。'))
        }
        if (-not [string]::IsNullOrWhiteSpace($resolvedStartMenuDir) -and $resolvedStartMenuDir.Length -gt $lengthBudget.MaxShortcutDirectoryLength) {
            throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('开始菜单快捷方式目录路径过长（' + $resolvedStartMenuDir.Length + ' 字符，上限 ' + $lengthBudget.MaxShortcutDirectoryLength + ' 字符），超出 Windows 260 字符路径限制。'))
        }

        $hadRoot = [IO.Directory]::Exists($normRoot)
        Test-CampusPrerequisites -RootPath $normRoot

        # Scheduled Task ownership pre-flight (checks target task AND migration source task)
        $effOldTaskName = ''
        if ($isMigration) {
            $effOldTaskName = if (-not [string]::IsNullOrWhiteSpace($MigrateFromTaskName)) { $MigrateFromTaskName.Trim() }
            elseif ([string]::Equals((Split-Path -Leaf $normOldRoot), 'CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase)) { 'CampusAutoLogin' }
            else { $TaskName }
        }

        $targetTaskCheck = $null
        $taskExisted = $false
        $taskOwnedByTarget = $false
        $taskOwnedByOld = $false
        $taskWasEnabled = $false
        if ($RegisterTask -or $isMigration -or $SyncSystemEntries) {
            $targetTaskCheck = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath '\'
            $taskExisted = [bool]$targetTaskCheck.Exists
            $taskOwnedByTarget = [bool]$targetTaskCheck.Owned
            if ($isMigration -and $taskExisted -and -not $taskOwnedByTarget) {
                $altTaskCheck = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normOldRoot -TaskPath '\'
                $taskOwnedByOld = [bool]$altTaskCheck.Owned
            }
            if ($RegisterTask -and $taskExisted -and (-not $taskOwnedByTarget) -and (-not $taskOwnedByOld)) {
                throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('计划任务“' + $TaskName + '”已存在，但其所属用户、任务路径、解释器或参数不属于当前安装目录（' + $normRoot + '），为保护现有系统配置已拒绝覆盖。'))
            }
            $taskObjForState = if ($null -ne $targetTaskCheck -and $null -ne $targetTaskCheck.Task) { $targetTaskCheck.Task } else { $null }
            if ($taskExisted -and ($taskOwnedByTarget -or $taskOwnedByOld) -and $null -ne $taskObjForState -and $null -ne $taskObjForState.PSObject.Properties['Settings'] -and $null -ne $taskObjForState.Settings) {
                $taskWasEnabled = ([string]$taskObjForState.Settings.Enabled -ne 'False')
            }
        }

        $separateOldTask = ($isMigration -and -not [string]::IsNullOrWhiteSpace($effOldTaskName) -and -not [string]::Equals($effOldTaskName, $TaskName, [StringComparison]::OrdinalIgnoreCase))
        $oldTaskExisted = $false
        $oldTaskOwned = $false
        $oldTaskWasEnabled = $false
        if ($separateOldTask) {
            $oldTCheck = Test-CampusTaskOwned -TaskName $effOldTaskName -ExpectedRoot $normOldRoot -TaskPath '\'
            $oldTaskExisted = [bool]$oldTCheck.Exists
            $oldTaskOwned = [bool]$oldTCheck.Owned
            if ($oldTaskOwned -and $null -ne $oldTCheck.Task -and $null -ne $oldTCheck.Task.PSObject.Properties['Settings'] -and $null -ne $oldTCheck.Task.Settings) {
                $oldTaskWasEnabled = ([string]$oldTCheck.Task.Settings.Enabled -ne 'False')
            }
        }

        # Run registry pre-flight (checks target Run value AND migration source Run value)
        $effOldRunName = ''
        if ($isMigration) {
            $effOldRunName = if (-not [string]::IsNullOrWhiteSpace($MigrateFromRunValueName)) { $MigrateFromRunValueName.Trim() }
            elseif ([string]::Equals((Split-Path -Leaf $normOldRoot), 'CampusAutoLogin', [StringComparison]::OrdinalIgnoreCase)) { 'CampusAutoLoginTray' }
            else { $RunValueName }
        }
        $runSnapshot = Invoke-CampusRunValueGet -RunValueName $RunValueName
        $runExisted = [bool]$runSnapshot.Exists
        $runValue = $runSnapshot.Value
        $runOwnedByTarget = ($runExisted -and (Test-CampusRunValueOwned $runValue $normRoot))
        $runOwnedByOld = ($isMigration -and $runExisted -and (Test-CampusRunValueOwned $runValue $normOldRoot))
        if ($StartWithWindows -and $runExisted -and (-not $runOwnedByTarget) -and (-not $runOwnedByOld)) {
            throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('Windows 登录自启动项“' + $RunValueName + '”已被其他路径占用，为保护现有系统配置已拒绝覆盖。'))
        }

        $separateOldRun = ($isMigration -and -not [string]::IsNullOrWhiteSpace($effOldRunName) -and -not [string]::Equals($effOldRunName, $RunValueName, [StringComparison]::OrdinalIgnoreCase))
        $oldRunSnapshot = if ($separateOldRun) { Invoke-CampusRunValueGet -RunValueName $effOldRunName } else { [pscustomobject]@{ Exists = $false; Value = $null } }
        $oldRunExisted = [bool]$oldRunSnapshot.Exists
        $oldRunValue = $oldRunSnapshot.Value
        $oldRunOwned = ($separateOldRun -and $oldRunExisted -and (Test-CampusRunValueOwned $oldRunValue $normOldRoot))

        # Uninstall registry snapshot (also retargets during migration if existing entry belonged to $normOldRoot)
        $uninstRegSnapshot = Invoke-CampusUninstallEntryGet -KeyName $UninstallKeyName
        $uninstRegExisted = [bool]$uninstRegSnapshot.Exists
        $uninstRegPriorProps = $uninstRegSnapshot.Properties
        $uninstRegOwnedByOld = ($isMigration -and $uninstRegExisted -and (Test-CampusUninstallRegistryOwned -Entry $uninstRegPriorProps -RootPath $normOldRoot))
        $shouldWriteUninstallReg = ([bool]$RegisterUninstallEntry -or $uninstRegOwnedByOld)

        # Read-only process scan records prior running state AND catches elevated/foreign blocking processes BEFORE touching anything
        $oldProcScan = if ($isMigration) {
            Get-CampusOwnedProcesses -RootPath $normOldRoot
        } else {
            [pscustomobject]@{ Tray = @(); Worker = @(); RuntimeScripts = @(); Portal = @(); TotalCount = 0 }
        }
        $oldHadTrayRunning = ($oldProcScan.Tray.Count -gt 0)
        $oldHadWorkerRunning = ($oldProcScan.Worker.Count -gt 0)

        $initialProcScan = if ($hadRoot) {
            Get-CampusOwnedProcesses -RootPath $normRoot
        } else {
            [pscustomobject]@{ Tray = @(); Worker = @(); RuntimeScripts = @(); Portal = @(); TotalCount = 0 }
        }
        $hadTrayRunning = ($initialProcScan.Tray.Count -gt 0)
        $hadWorkerRunning = ($initialProcScan.Worker.Count -gt 0)

        # --- Phase 2: Transactional Quiesce, Task XML Backup, Lock Precheck, Staging & Verification ---
        $backup = $null
        $backupInfo = $null
        $taskXmlBackup = $null
        $oldTaskXmlBackup = $null
        $taskDisabledByUs = $false
        $oldTaskDisabledByUs = $false
        $registeredTaskThisRun = $false
        $unregisteredTargetTaskThisRun = $false
        $unregisteredOldTaskThisRun = $false
        $modifiedRunThisRun = $false
        $removedOldRunThisRun = $false
        $modifiedUninstallRegThisRun = $false
        $createdDirsChain = [Collections.Generic.List[string]]::new()
        $createdNewConfig = $false
        $wroteManifestThisRun = $false
        $manifestExistedBefore = ($hadRoot -and [IO.File]::Exists((Join-Path $normRoot 'install-manifest.json')))
        $oldShortcut = ''
        $oldShortcutBackupBytes = $null
        $removedOldStartupLnk = $false
        $stoppedTargetProcsThisRun = $false
        $stoppedOldProcsThisRun = $false
        $shortcutRollbacks = [Collections.Generic.List[object]]::new()
        $overwrittenRelatives = [Collections.Generic.List[string]]::new()
        $newlyCreatedRelatives = [Collections.Generic.List[string]]::new()
        $preservedNotices = [Collections.Generic.List[string]]::new()
        $desktopShortcutStatus = 'NotRequested'
        $desktopShortcutPath = ''
        $startMenuShortcutStatus = 'NotRequested'
        $startMenuShortcutPath = ''
        $startMenuUninstallShortcutStatus = 'NotRequested'
        $startMenuUninstallShortcutPath = ''
        $uninstallRegistryStatus = 'NotRequested'
        $oldRootCleanupStatus = 'NotApplicable'

        try {
            # Re-verify task ownership live right before exporting XML and disabling
            if ($taskExisted -and ($taskOwnedByTarget -or $taskOwnedByOld)) {
                $livePreChk = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath '\'
                $livePreOwned = [bool]$livePreChk.Owned
                if (-not $livePreOwned -and $isMigration) {
                    $livePreOwned = [bool](Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normOldRoot -TaskPath '\').Owned
                }
                if ($livePreChk.Exists -and $livePreOwned) {
                    $taskXmlBackup = Invoke-CampusTaskExportXml -TaskName $TaskName -TaskPath '\'
                    if ($taskWasEnabled) {
                        Invoke-CampusTaskDisable -TaskName $TaskName -TaskPath '\'
                        $taskDisabledByUs = $true
                    }
                } elseif ($RegisterTask -and $livePreChk.Exists -and (-not $livePreOwned)) {
                    throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('计划任务“' + $TaskName + '”在安装预检后被外部修改为其他目标，已安全中止覆盖。'))
                }
            }
            if ($separateOldTask -and $oldTaskExisted -and $oldTaskOwned) {
                $liveOldChk = Test-CampusTaskOwned -TaskName $effOldTaskName -ExpectedRoot $normOldRoot -TaskPath '\'
                if ($liveOldChk.Exists -and $liveOldChk.Owned) {
                    $oldTaskXmlBackup = Invoke-CampusTaskExportXml -TaskName $effOldTaskName -TaskPath '\'
                    if ($oldTaskWasEnabled) {
                        Invoke-CampusTaskDisable -TaskName $effOldTaskName -TaskPath '\'
                        $oldTaskDisabledByUs = $true
                    }
                }
            }

            if ($isMigration) {
                Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 22 -StageMessage ('正在有序停止原安装目录运行进程：' + $normOldRoot) -AllowCancel $true
                $stoppedOldProcsThisRun = $true
                $stopOldRes = Stop-CampusOwnedProcesses -RootPath $normOldRoot
                $oldHadTrayRunning = ($oldHadTrayRunning -or $stopOldRes.HadTrayRunning)
                $oldHadWorkerRunning = ($oldHadWorkerRunning -or $stopOldRes.HadWorkerRunning)
            }

            if ($hadRoot) {
                Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 32 -StageMessage ('正在停止目标目录进程并校验全部文件占用：' + $normRoot) -AllowCancel $true
                $stoppedTargetProcsThisRun = $true
                $stopRes = Stop-CampusOwnedProcesses -RootPath $normRoot
                $hadTrayRunning = ($hadTrayRunning -or $stopRes.HadTrayRunning)
                $hadWorkerRunning = ($hadWorkerRunning -or $stopRes.HadWorkerRunning)

                # Apply private-data DACL ONLY to $normRoot itself (NEVER parent!)
                Set-CampusDirectoryAcl -Path $normRoot

                # Verify ALL target files and DLLs are unlocked and writable BEFORE overwriting a single file
                $allTargetRelatives = [Collections.Generic.List[string]]::new()
                foreach ($r in $files) { $allTargetRelatives.Add($r) }
                foreach ($extra in @('卸载.cmd', 'Uninstall-Release.ps1', 'CampusSetup.exe', '启动托盘.cmd', '使用说明.txt', 'install-manifest.json')) {
                    $allTargetRelatives.Add($extra)
                }
                if ($isMigration) {
                    foreach ($mData in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json', 'auth-record.json')) {
                        $allTargetRelatives.Add($mData)
                    }
                }
                Test-CampusTargetFilesWritable -RootPath $normRoot -RelativeFiles $allTargetRelatives.ToArray() -TimeoutMs $FileLockTimeoutMs
            } else {
                Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 32 -StageMessage ('正在创建专属安装目录并配置当前用户私有权限：' + $normRoot) -AllowCancel $true
                # Record exact chain of missing directories so rollback never deletes user's pre-existing parent directory
                $missingChain = [Collections.Generic.List[string]]::new()
                $curCheckDir = $normRoot
                while (-not [string]::IsNullOrWhiteSpace($curCheckDir) -and -not [IO.Directory]::Exists($curCheckDir)) {
                    $missingChain.Add($curCheckDir)
                    $pDir = Split-Path -Parent $curCheckDir
                    if ([string]::IsNullOrWhiteSpace($pDir) -or [string]::Equals($pDir, $curCheckDir, [StringComparison]::OrdinalIgnoreCase)) { break }
                    $curCheckDir = $pDir
                }
                for ($ci = $missingChain.Count - 1; $ci -ge 0; $ci--) {
                    New-Item -ItemType Directory -Path $missingChain[$ci] -Force | Out-Null
                    $createdDirsChain.Add($missingChain[$ci])
                }
                # Apply private-data DACL ONLY to $normRoot itself, protecting parent directory permissions!
                Set-CampusDirectoryAcl -Path $normRoot
                Test-CampusDirectoryWriteProbe -DirectoryPath $normRoot
            }

            $verifiedTargetUserDataSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            if ($hadRoot) {
                foreach ($vRel in @(Get-CampusVerifiedUserDataRelativeSet -NormalizedRoot $normRoot -HasOwnedSystemEntry ($taskOwnedByTarget -or $runOwnedByTarget))) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$vRel)) { [void]$verifiedTargetUserDataSet.Add([string]$vRel) }
                }
            }

            if ($hadRoot) {
                $backupInfo = New-CampusUpgradeBackup -NormalizedRoot $normRoot -TaskXml $taskXmlBackup -VerifiedUserDataSet $verifiedTargetUserDataSet
                $backup = $backupInfo.BackupPath
            }

            Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 52 -StageMessage '正在部署程序组件与运行依赖...' -AllowCancel $true

            foreach ($relative in $files) {
                $source = Join-Path $normSource $relative
                $destination = Join-Path $normRoot $relative
                $existedInRoot = [IO.File]::Exists($destination)
                Copy-CampusFileWithRetry -SourcePath $source -DestinationPath $destination -RelativeLabel $relative
                if ($existedInRoot) { $overwrittenRelatives.Add($relative) } else { $newlyCreatedRelatives.Add($relative) }
            }

            foreach ($conv in $convenienceEntries) {
                $dstConv = Join-Path $normRoot $conv.Relative
                $existedConv = [IO.File]::Exists($dstConv)
                Copy-CampusFileWithRetry -SourcePath $conv.Source -DestinationPath $dstConv -RelativeLabel ([string]$conv.Relative)
                if ($existedConv) { $overwrittenRelatives.Add([string]$conv.Relative) } else { $newlyCreatedRelatives.Add([string]$conv.Relative) }
            }

            # Retire legacy owned 卸载.cmd in installed directory when graphical CampusSetup.exe is present (restorable via rollback backup)
            if ($hadRoot -and [IO.File]::Exists((Join-Path $normRoot 'CampusSetup.exe'))) {
                $legacyUninstCmd = Join-Path $normRoot '卸载.cmd'
                if ([IO.File]::Exists($legacyUninstCmd) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $legacyUninstCmd)) -and
                    (Test-CampusManagedRelativeFileOwned -NormalizedRoot $normRoot -RelativePath '卸载.cmd')) {
                    Remove-Item -LiteralPath $legacyUninstCmd -Force -Confirm:$false
                    $overwrittenRelatives.Add('卸载.cmd')
                }
            }

            # --- Phase 3 (Migration): Cross-Drive Safe Copy & Hash/DPAPI Verification of User State (NO stale command.json!) ---
            $migratedLogNames = [Collections.Generic.List[string]]::new()
            $migratedVerifiedStateSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            if ($isMigration) {
                Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 68 -StageMessage '正在迁移并校验 DPAPI 多账号、Wi-Fi 目标、设置与必要日志...' -AllowCancel $true
                $verifiedOldUserDataSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($voRel in @(Get-CampusVerifiedUserDataRelativeSet -NormalizedRoot $normOldRoot -HasOwnedSystemEntry ($taskOwnedByOld -or $oldTaskOwned -or $runOwnedByOld -or $oldRunOwned -or $uninstRegOwnedByOld))) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$voRel)) { [void]$verifiedOldUserDataSet.Add([string]$voRel) }
                }
                foreach ($stateRel in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json', 'auth-record.json')) {
                    $oldStateFile = Assert-CampusRelativeTargetNoReparseOrEscape -NormalizedRoot $normOldRoot -RelativePath $stateRel
                    if ([IO.File]::Exists($oldStateFile)) {
                        if (-not $verifiedOldUserDataSet.Contains($stateRel)) {
                            $preservedNotices.Add(('原安装目录中的同名文件无法确认为本程序创建的数据，已安全保留在原目录未迁移：' + $oldStateFile))
                            continue
                        }
                        $dstStateFile = Assert-CampusRelativeTargetNoReparseOrEscape -NormalizedRoot $normRoot -RelativePath $stateRel
                        $existedState = [IO.File]::Exists($dstStateFile)
                        $srcHash = Get-CampusSha256HexFromFile -FilePath $oldStateFile
                        Copy-CampusFileWithRetry -SourcePath $oldStateFile -DestinationPath $dstStateFile -RelativeLabel $stateRel
                        if ($existedState) { $overwrittenRelatives.Add($stateRel) } else { $newlyCreatedRelatives.Add($stateRel) }
                        $dstHash = Get-CampusSha256HexFromFile -FilePath $dstStateFile
                        if (-not [string]::Equals($srcHash, $dstHash, [StringComparison]::OrdinalIgnoreCase)) {
                            throw (New-CampusInstallException -Code 'INSTALL_FAILED' -Message ('迁移用户数据文件哈希核验不一致（' + $stateRel + '），已自动中止并回滚。'))
                        }
                        if ($stateRel -eq 'credential.xml' -or $stateRel -eq 'dot1x-credential.xml') {
                            Test-CampusPrerequisites -RootPath $normRoot
                        }
                        [void]$verifiedTargetUserDataSet.Add($stateRel)
                        [void]$migratedVerifiedStateSet.Add($stateRel)
                    }
                }

                # Migrate verified Campus logs only (never prose/unowned logs, reparse points, command.json, worker-state.json*, *.tmp, or cache)
                $oldLogFiles = @(Get-ChildItem -LiteralPath $normOldRoot -File -Force -ErrorAction SilentlyContinue | Where-Object {
                    (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) -and
                    ($_.Name -imatch '^campus(-(activity|worker|startup|auth|tray|install))?\.log(\.(1|\d{8}))?$') -and
                    (Test-CampusLogFileOwned -FilePath $_.FullName)
                })
                foreach ($lf in $oldLogFiles) {
                    $dstLog = Join-Path $normRoot $lf.Name
                    $existedLog = [IO.File]::Exists($dstLog)
                    $logSrcHash = Get-CampusSha256HexFromFile -FilePath $lf.FullName
                    Copy-CampusFileWithRetry -SourcePath $lf.FullName -DestinationPath $dstLog -RelativeLabel $lf.Name
                    if ($existedLog) { $overwrittenRelatives.Add($lf.Name) } else { $newlyCreatedRelatives.Add($lf.Name) }
                    $logDstHash = Get-CampusSha256HexFromFile -FilePath $dstLog
                    if (-not [string]::Equals($logSrcHash, $logDstHash, [StringComparison]::OrdinalIgnoreCase)) {
                        throw (New-CampusInstallException -Code 'INSTALL_FAILED' -Message ('迁移日志文件哈希核验不一致（' + $lf.Name + '），已自动中止并回滚。'))
                    }
                    $migratedLogNames.Add($lf.Name)
                }

                # Ensure no stale command.json or stale worker-state exists in target root
                foreach ($staleRel in @('command.json', 'worker-state.json', 'worker-state.json.heartbeat.json')) {
                    $staleTarget = Join-Path $normRoot $staleRel
                    if ([IO.File]::Exists($staleTarget)) {
                        Remove-Item -LiteralPath $staleTarget -Force -Confirm:$false -ErrorAction SilentlyContinue
                    }
                }
            }

            $configPath = Join-Path $normRoot 'config.json'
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
    "uiRefreshIntervalSeconds": 5,
    "themeMode": "system"
  },
  "logging": { "retentionDays": 14, "maxFileSizeMb": 5 }
}
'@, [Text.UTF8Encoding]::new($false))
                $createdNewConfig = $true
                [void]$verifiedTargetUserDataSet.Add('config.json')
            }

            Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 80 -StageMessage '正在更新快捷方式、系统入口与应用管理注册信息...' -AllowCancel $true

            # --- Phase 4: Switch Verified System Entries with Full Undo Journal ---
            if ($CreateDesktopShortcut) {
                $deskRes = Set-CampusAppShortcut -Directory $resolvedDesktopDir -RootPath $normRoot -AlsoOwnedRootPath $normOldRoot
                $desktopShortcutStatus = $deskRes.Status
                $desktopShortcutPath = $deskRes.Path
                if ($deskRes.Status -in @('Created', 'Updated')) { $shortcutRollbacks.Add($deskRes) }
                elseif ($deskRes.Status -eq 'SkippedUnowned') {
                    $preservedNotices.Add(('桌面同名快捷方式不属于本安装或已被外部修改，已保留原文件：' + $deskRes.Path))
                }
            } elseif (($isMigration -or $SyncSystemEntries) -and -not [string]::IsNullOrWhiteSpace($migrateCheckDeskDir) -and [IO.Directory]::Exists($migrateCheckDeskDir)) {
                $checkDeskRoot = if ($isMigration) { $normOldRoot } else { $normRoot }
                $oldDeskLnk = Join-Path $migrateCheckDeskDir (Get-CampusAppShortcutName)
                $oldDeskInfo = Test-CampusAppShortcutFileOwned -ShortcutPath $oldDeskLnk -RootPath $checkDeskRoot
                if ($oldDeskInfo.Exists -and $oldDeskInfo.Owned) {
                    $oldDeskBytes = [IO.File]::ReadAllBytes($oldDeskLnk)
                    Remove-Item -LiteralPath $oldDeskLnk -Force -Confirm:$false
                    $shortcutRollbacks.Add([pscustomobject]@{ Status = 'RemovedOld'; Kind = 'AppShortcut'; Path = $oldDeskLnk; BackupBytes = $oldDeskBytes; CreatedDirectory = $null })
                    $desktopShortcutStatus = 'RemovedOwned'
                }
            }

            if ($CreateStartMenuShortcut) {
                $startRes = Set-CampusAppShortcut -Directory $resolvedStartMenuDir -RootPath $normRoot -AlsoOwnedRootPath $normOldRoot
                $startMenuShortcutStatus = $startRes.Status
                $startMenuShortcutPath = $startRes.Path
                if ($startRes.Status -in @('Created', 'Updated')) { $shortcutRollbacks.Add($startRes) }
                elseif ($startRes.Status -eq 'SkippedUnowned') {
                    $preservedNotices.Add(('开始菜单同名快捷方式不属于本安装或已被外部修改，已保留原文件：' + $startRes.Path))
                }
            } elseif (($isMigration -or $SyncSystemEntries) -and -not [string]::IsNullOrWhiteSpace($migrateCheckStartDir) -and [IO.Directory]::Exists($migrateCheckStartDir)) {
                $checkStartRoot = if ($isMigration) { $normOldRoot } else { $normRoot }
                $oldStartLnk = Join-Path $migrateCheckStartDir (Get-CampusAppShortcutName)
                $oldStartInfo = Test-CampusAppShortcutFileOwned -ShortcutPath $oldStartLnk -RootPath $checkStartRoot
                if ($oldStartInfo.Exists -and $oldStartInfo.Owned) {
                    $oldStartBytes = [IO.File]::ReadAllBytes($oldStartLnk)
                    Remove-Item -LiteralPath $oldStartLnk -Force -Confirm:$false
                    $shortcutRollbacks.Add([pscustomobject]@{ Status = 'RemovedOld'; Kind = 'AppShortcut'; Path = $oldStartLnk; BackupBytes = $oldStartBytes; CreatedDirectory = $null })
                }
            }

            $wantStartMenuUninstall = if ($PSBoundParameters.ContainsKey('CreateStartMenuUninstallShortcut')) {
                [bool]$CreateStartMenuUninstallShortcut
            } elseif ($CreateStartMenuShortcut) {
                ([IO.File]::Exists((Join-Path $normRoot 'CampusSetup.exe'))) -or ([IO.File]::Exists((Join-Path $normRoot 'Uninstall-Release.ps1')))
            } else {
                $false
            }
            if ($wantStartMenuUninstall) {
                $startUninstRes = Set-CampusUninstallShortcut -Directory $resolvedStartMenuDir -RootPath $normRoot -AlsoOwnedRootPath $normOldRoot
                $startMenuUninstallShortcutStatus = $startUninstRes.Status
                $startMenuUninstallShortcutPath = $startUninstRes.Path
                if ($startUninstRes.Status -in @('Created', 'Updated')) { $shortcutRollbacks.Add($startUninstRes) }
                elseif ($startUninstRes.Status -eq 'SkippedUnowned') {
                    $preservedNotices.Add(('开始菜单卸载快捷方式无法确认归属，已保留原文件：' + $startUninstRes.Path))
                }
            } elseif (($isMigration -or $SyncSystemEntries) -and -not [string]::IsNullOrWhiteSpace($migrateCheckStartDir) -and [IO.Directory]::Exists($migrateCheckStartDir)) {
                $checkStartRoot = if ($isMigration) { $normOldRoot } else { $normRoot }
                $oldUninstLnk = Join-Path $migrateCheckStartDir (Get-CampusUninstallShortcutName)
                $oldUninstInfo = Test-CampusUninstallShortcutFileOwned -ShortcutPath $oldUninstLnk -RootPath $checkStartRoot
                if ($oldUninstInfo.Exists -and $oldUninstInfo.Owned) {
                    $oldUninstBytes = [IO.File]::ReadAllBytes($oldUninstLnk)
                    Remove-Item -LiteralPath $oldUninstLnk -Force -Confirm:$false
                    $shortcutRollbacks.Add([pscustomobject]@{ Status = 'RemovedOld'; Kind = 'UninstallShortcut'; Path = $oldUninstLnk; BackupBytes = $oldUninstBytes; CreatedDirectory = $null })
                }
            }

            # Retire legacy Startup folder CampusAutoLogin.lnk if owned by $normRoot or $normOldRoot
            $oldShortcut = Get-CampusStartupShortcutPath
            if (-not [string]::IsNullOrWhiteSpace($oldShortcut) -and [IO.File]::Exists($oldShortcut)) {
                $shell = New-Object -ComObject WScript.Shell
                try {
                    $shortcut = $shell.CreateShortcut($oldShortcut)
                    $startupOwned = (Test-CampusShortcutOwned $shortcut $normRoot) -or ($isMigration -and (Test-CampusShortcutOwned $shortcut $normOldRoot))
                    if ($startupOwned) {
                        $oldShortcutBackupBytes = [IO.File]::ReadAllBytes($oldShortcut)
                        if (-not [string]::IsNullOrEmpty($backup) -and [IO.Directory]::Exists($backup)) {
                            [IO.File]::WriteAllBytes((Join-Path $backup 'startup.lnk'), $oldShortcutBackupBytes)
                        }
                        Remove-Item -LiteralPath $oldShortcut -Force -Confirm:$false
                        $removedOldStartupLnk = $true
                    }
                } finally {
                    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
                }
            }

            $faultHook = $script:CampusTestHooks['AfterCopyFaultHook']
            if ($null -ne $faultHook) {
                & $faultHook $normRoot
            }
            $envFaultStage = [Environment]::GetEnvironmentVariable('CAMPUS_INSTALL_MOCK_FAULT_STAGE')
            if ([string]::Equals($envFaultStage, 'AfterCopy', [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'INSTALL_FAILED' -Message '模拟文件暂存后故障注入（AfterCopy），触发无损回滚。')
            }

            if ($RegisterTask) {
                Set-CampusLoginTask -RootPath $normRoot -TaskName $TaskName -TaskPath '\' -AlsoOwnedRootPath $normOldRoot
                $registeredTaskThisRun = $true
                if ($separateOldTask -and $oldTaskExisted -and $oldTaskOwned) {
                    $liveOldNow = Test-CampusTaskOwned -TaskName $effOldTaskName -ExpectedRoot $normOldRoot -TaskPath '\'
                    if ($liveOldNow.Exists -and $liveOldNow.Owned) {
                        Invoke-CampusTaskUnregister -TaskName $effOldTaskName -TaskPath '\' -IgnoreErrors
                        $unregisteredOldTaskThisRun = $true
                    }
                }
            } elseif ($isMigration -or $SyncSystemEntries) {
                if ($taskExisted -and ($taskOwnedByOld -or ($SyncSystemEntries -and $taskOwnedByTarget))) {
                    $liveTargetNow = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath '\'
                    $liveOldMatch = ($isMigration -and (Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normOldRoot -TaskPath '\').Owned)
                    if ($liveTargetNow.Exists -and (($SyncSystemEntries -and $liveTargetNow.Owned) -or $liveOldMatch)) {
                        Invoke-CampusTaskUnregister -TaskName $TaskName -TaskPath '\' -IgnoreErrors
                        $unregisteredTargetTaskThisRun = $true
                    }
                }
                if ($separateOldTask -and $oldTaskExisted -and $oldTaskOwned) {
                    $liveSepOldNow = Test-CampusTaskOwned -TaskName $effOldTaskName -ExpectedRoot $normOldRoot -TaskPath '\'
                    if ($liveSepOldNow.Exists -and $liveSepOldNow.Owned) {
                        Invoke-CampusTaskUnregister -TaskName $effOldTaskName -TaskPath '\' -IgnoreErrors
                        $unregisteredOldTaskThisRun = $true
                    }
                }
            }

            if ($StartWithWindows) {
                $curCheck = Invoke-CampusRunValueGet -RunValueName $RunValueName
                $curRunOk = (-not $curCheck.Exists) -or (Test-CampusRunValueOwned $curCheck.Value $normRoot) -or ($isMigration -and (Test-CampusRunValueOwned $curCheck.Value $normOldRoot))
                if (-not $curRunOk) {
                    throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('Windows 登录自启动项“' + $RunValueName + '”已被其他路径占用，为保护现有系统配置已拒绝覆盖。'))
                }
                Invoke-CampusRunValueSet -RunValueName $RunValueName -Value ('"' + (Join-Path $normRoot 'Tray\CampusTray.exe') + '"')
                $modifiedRunThisRun = $true
                if ($separateOldRun -and $oldRunOwned) {
                    $liveSepRun = Invoke-CampusRunValueGet -RunValueName $effOldRunName
                    if ($liveSepRun.Exists -and (Test-CampusRunValueOwned $liveSepRun.Value $normOldRoot)) {
                        Invoke-CampusRunValueRemove -RunValueName $effOldRunName
                        $removedOldRunThisRun = $true
                    }
                }
            } elseif ($isMigration -or $SyncSystemEntries) {
                if ($runExisted -and ($runOwnedByOld -or ($SyncSystemEntries -and $runOwnedByTarget))) {
                    $liveCurRun = Invoke-CampusRunValueGet -RunValueName $RunValueName
                    if ($liveCurRun.Exists -and (($SyncSystemEntries -and (Test-CampusRunValueOwned $liveCurRun.Value $normRoot)) -or ($isMigration -and (Test-CampusRunValueOwned $liveCurRun.Value $normOldRoot)))) {
                        Invoke-CampusRunValueRemove -RunValueName $RunValueName
                        $modifiedRunThisRun = $true
                    }
                }
                if ($separateOldRun -and $oldRunOwned) {
                    $liveSepRun2 = Invoke-CampusRunValueGet -RunValueName $effOldRunName
                    if ($liveSepRun2.Exists -and (Test-CampusRunValueOwned $liveSepRun2.Value $normOldRoot)) {
                        Invoke-CampusRunValueRemove -RunValueName $effOldRunName
                        $removedOldRunThisRun = $true
                    }
                }
            }

            $effManifestVer = if (-not [string]::IsNullOrWhiteSpace($AppVersion)) { $AppVersion.Trim() } else { Get-CampusAppVersion -RootPath $normSource }
            if ($shouldWriteUninstallReg) {
                $uRegRes = Set-CampusUninstallRegistryEntry -RootPath $normRoot -KeyName $UninstallKeyName -AppVersion $effManifestVer -AlsoOwnedRootPath $normOldRoot
                $uninstallRegistryStatus = $uRegRes.Status
                if ($uRegRes.Status -in @('Created', 'Updated')) {
                    $modifiedUninstallRegThisRun = $true
                } elseif ($uRegRes.Status -eq 'SkippedUnowned') {
                    $preservedNotices.Add(('Windows 已安装应用注册项“' + $UninstallKeyName + '”无法确认归属，已保留原注册项未覆盖。'))
                }
            }

            $verifiedUserArr = [string[]]@($verifiedTargetUserDataSet)
            $null = Write-CampusInstallManifest -RootPath $normRoot -AppVersion $effManifestVer `
                -TaskName $TaskName -TaskRegistered ([bool]$RegisterTask) `
                -RunValueName $RunValueName -RunRegistered ([bool]$StartWithWindows) `
                -UninstallKeyName $UninstallKeyName -UninstallRegistered ($uninstallRegistryStatus -in @('Created', 'Updated')) `
                -DesktopRequested ([bool]$CreateDesktopShortcut) -DesktopStatus $desktopShortcutStatus `
                -StartMenuRequested ([bool]$CreateStartMenuShortcut) -StartMenuStatus $startMenuShortcutStatus `
                -StartMenuUninstallRequested $wantStartMenuUninstall -StartMenuUninstallStatus $startMenuUninstallShortcutStatus `
                -MigratedFromRoot $normOldRoot -VerifiedUserDataFiles $verifiedUserArr
            $wroteManifestThisRun = $true

            if ([string]::Equals($envFaultStage, 'AfterSystemEntries', [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'INSTALL_FAILED' -Message '模拟系统入口切换后故障注入（AfterSystemEntries），触发全链路回滚。')
            }

            # --- Phase 5 (Migration Post-Commit): Strictly clean ONLY confirmed Campus-owned files in $normOldRoot, never recursive wipe ---
            if ($isMigration -and [IO.Directory]::Exists($normOldRoot)) {
                Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 94 -StageMessage ('正在按确认归属清理旧安装目录：' + $normOldRoot) -AllowCancel $false
                $oldManReadPost = Read-CampusInstallManifest -RootPath $normOldRoot
                $migratedStateSet = $migratedVerifiedStateSet
                foreach ($knownRel in @(Get-CampusAllowedManagedRelativeFiles)) {
                    $oldCandidate = Join-Path $normOldRoot $knownRel
                    if ([IO.File]::Exists($oldCandidate) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $oldCandidate))) {
                        $canRemoveOld = $migratedStateSet.Contains($knownRel) -or
                            (Test-CampusManagedRelativeFileOwned -NormalizedRoot $normOldRoot -RelativePath $knownRel -ManifestRead $oldManReadPost)
                        if ($canRemoveOld) {
                            try {
                                Remove-Item -LiteralPath $oldCandidate -Force -Confirm:$false -ErrorAction SilentlyContinue
                            } catch { }
                        }
                    }
                }
                foreach ($mLog in $migratedLogNames) {
                    $oldLogPath = Join-Path $normOldRoot $mLog
                    $newLogPath = Join-Path $normRoot $mLog
                    if ([IO.File]::Exists($oldLogPath) -and [IO.File]::Exists($newLogPath)) {
                        try { Remove-Item -LiteralPath $oldLogPath -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                }
                $null = Invoke-CampusVerifiedBackupsCleanup -NormalizedRoot $normOldRoot -PreservedNotices $preservedNotices
                $null = Invoke-CampusVerifiedCacheCleanup -NormalizedRoot $normOldRoot -PreservedNotices $preservedNotices
                foreach ($oldSub in @('Tray', 'bin\x86', 'bin\x64', 'bin\arm64', 'bin', 'cache')) {
                    $oldSubPath = Join-Path $normOldRoot $oldSub
                    if ([IO.Directory]::Exists($oldSubPath) -and @(Get-ChildItem -LiteralPath $oldSubPath -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                        try { Remove-Item -LiteralPath $oldSubPath -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                }
                $remainingOldItems = @(Get-ChildItem -LiteralPath $normOldRoot -Force -ErrorAction SilentlyContinue)
                if ($remainingOldItems.Count -eq 0) {
                    try { Remove-Item -LiteralPath $normOldRoot -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    $oldRootCleanupStatus = 'RemovedEmptyOldRoot'
                } else {
                    $oldRootCleanupStatus = 'CleanedOwnedFilesPreservedPersonal'
                    $preservedNotices.Add(('旧安装目录中检测到非本程序的个人文件，已仅清理本程序组件并安全保留您的个人文件：' + $normOldRoot))
                }
            }

            Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 100 -StageMessage '安装已完成。' -AllowCancel $false

            return [pscustomobject]@{
                Installed = $true
                RootPath = $normRoot
                MigratedFrom = $normOldRoot
                IsMigration = $isMigration
                OldRootCleanupStatus = $oldRootCleanupStatus
                BackupPath = $backup
                RolledBack = $false
                AppVersion = $effManifestVer
                TaskName = $TaskName
                RunValueName = $RunValueName
                UninstallKeyName = $UninstallKeyName
                UninstallRegistryStatus = $uninstallRegistryStatus
                DesktopShortcutStatus = $desktopShortcutStatus
                DesktopShortcutPath = $desktopShortcutPath
                StartMenuShortcutStatus = $startMenuShortcutStatus
                StartMenuShortcutPath = $startMenuShortcutPath
                StartMenuUninstallShortcutStatus = $startMenuUninstallShortcutStatus
                StartMenuUninstallShortcutPath = $startMenuUninstallShortcutPath
                PreservedNotices = $preservedNotices.ToArray()
                HadTrayRunning = ($hadTrayRunning -or $oldHadTrayRunning)
                HadWorkerRunning = ($hadWorkerRunning -or $oldHadWorkerRunning)
            }
        } catch {
            # 1. Rollback Uninstall registry entry (re-verifying live ownership first)
            if ($modifiedUninstallRegThisRun) {
                try {
                    $curUReg = Invoke-CampusUninstallEntryGet -KeyName $UninstallKeyName
                    $curURegStillOurs = (-not $curUReg.Exists) -or
                        (Test-CampusUninstallRegistryOwned -Entry $curUReg.Properties -RootPath $normRoot) -or
                        ($isMigration -and (Test-CampusUninstallRegistryOwned -Entry $curUReg.Properties -RootPath $normOldRoot))
                    if ($curURegStillOurs) {
                        if ($uninstRegExisted -and $null -ne $uninstRegPriorProps) {
                            Invoke-CampusUninstallEntrySet -KeyName $UninstallKeyName -Properties $uninstRegPriorProps
                        } elseif ($curUReg.Exists) {
                            Invoke-CampusUninstallEntryRemove -KeyName $UninstallKeyName
                        }
                    }
                } catch { }
            }

            # 2. Rollback Desktop, StartMenu & StartMenu Uninstall shortcuts in reverse order (re-verifying live ownership & reparse safety)
            for ($idx = $shortcutRollbacks.Count - 1; $idx -ge 0; $idx--) {
                $rec = $shortcutRollbacks[$idx]
                try {
                    if ($rec.Status -eq 'Created') {
                        $ownedNow = if ($rec.Kind -eq 'UninstallShortcut') {
                            (Test-CampusUninstallShortcutFileOwned -ShortcutPath $rec.Path -RootPath $normRoot).Owned
                        } else {
                            (Test-CampusAppShortcutFileOwned -ShortcutPath $rec.Path -RootPath $normRoot).Owned
                        }
                        if ($ownedNow) {
                            Remove-Item -LiteralPath $rec.Path -Force -Confirm:$false -ErrorAction SilentlyContinue
                        }
                        if (-not [string]::IsNullOrWhiteSpace($rec.CreatedDirectory) -and
                            [IO.Directory]::Exists($rec.CreatedDirectory) -and
                            (-not (Test-CampusItemIsReparsePoint -LiteralPath $rec.CreatedDirectory)) -and
                            @(Get-ChildItem -LiteralPath $rec.CreatedDirectory -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                            Remove-Item -LiteralPath $rec.CreatedDirectory -Force -Confirm:$false -ErrorAction SilentlyContinue
                        }
                    } elseif ($rec.Status -in @('Updated', 'RemovedOld') -and $null -ne $rec.BackupBytes) {
                        $canRestoreLnk = (-not [IO.File]::Exists($rec.Path))
                        if (-not $canRestoreLnk -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $rec.Path))) {
                            $canRestoreLnk = if ($rec.Kind -eq 'UninstallShortcut') {
                                (Test-CampusUninstallShortcutFileOwned -ShortcutPath $rec.Path -RootPath $normRoot).Owned -or
                                ($isMigration -and (Test-CampusUninstallShortcutFileOwned -ShortcutPath $rec.Path -RootPath $normOldRoot).Owned)
                            } else {
                                (Test-CampusAppShortcutFileOwned -ShortcutPath $rec.Path -RootPath $normRoot).Owned -or
                                ($isMigration -and (Test-CampusAppShortcutFileOwned -ShortcutPath $rec.Path -RootPath $normOldRoot).Owned)
                            }
                        }
                        if ($canRestoreLnk) {
                            $recParent = Split-Path -Parent $rec.Path
                            if (-not [IO.Directory]::Exists($recParent)) { New-Item -ItemType Directory -Path $recParent -Force | Out-Null }
                            if (-not (Test-CampusItemIsReparsePoint -LiteralPath $recParent)) {
                                [IO.File]::WriteAllBytes($rec.Path, $rec.BackupBytes)
                            }
                        }
                    }
                } catch { }
            }

            # 3. Non-destructive targeted file rollback in $normRoot (NEVER recursive wipe!)
            if ($wroteManifestThisRun) {
                $manPath = Join-Path $normRoot 'install-manifest.json'
                if (-not $manifestExistedBefore) {
                    if ([IO.File]::Exists($manPath) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $manPath))) {
                        try { Remove-Item -LiteralPath $manPath -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                } elseif ($null -ne $backupInfo -and $backupInfo.FileMap.ContainsKey('install-manifest.json')) {
                    $manBakSrc = $backupInfo.FileMap['install-manifest.json']
                    if ([IO.File]::Exists($manBakSrc) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $manPath))) {
                        try { [IO.File]::Copy($manBakSrc, $manPath, $true) } catch { }
                    }
                } elseif (-not [string]::IsNullOrEmpty($backup) -and [IO.File]::Exists((Join-Path $backup 'install-manifest.json'))) {
                    if (-not (Test-CampusItemIsReparsePoint -LiteralPath $manPath)) {
                        try { [IO.File]::Copy((Join-Path $backup 'install-manifest.json'), $manPath, $true) } catch { }
                    }
                }
            }

            if ($hadRoot) {
                foreach ($newRel in $newlyCreatedRelatives) {
                    $newTarget = Join-Path $normRoot $newRel
                    if ([IO.File]::Exists($newTarget) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $newTarget))) {
                        try { Remove-Item -LiteralPath $newTarget -Force -Confirm:$false -ErrorAction Stop } catch { }
                    }
                }
                if (-not [string]::IsNullOrEmpty($backup) -and [IO.Directory]::Exists($backup)) {
                    foreach ($ovRel in $overwrittenRelatives) {
                        $bakSrc = if ($null -ne $backupInfo -and $backupInfo.FileMap.ContainsKey($ovRel)) {
                            $backupInfo.FileMap[$ovRel]
                        } else {
                            Join-Path $backup $ovRel
                        }
                        $bakDst = Join-Path $normRoot $ovRel
                        if ([IO.File]::Exists($bakSrc) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $bakDst))) {
                            try { [IO.File]::Copy($bakSrc, $bakDst, $true) } catch { }
                        }
                    }
                }
                if ($createdNewConfig) {
                    $cfgRoll = Join-Path $normRoot 'config.json'
                    if ([IO.File]::Exists($cfgRoll) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $cfgRoll))) {
                        try { Remove-Item -LiteralPath $cfgRoll -Force -Confirm:$false -ErrorAction Stop } catch { }
                    }
                }
                foreach ($subdir in @('Tray', 'bin\x86', 'bin\x64', 'bin\arm64', 'bin', 'cache')) {
                    $subPath = Join-Path $normRoot $subdir
                    if ([IO.Directory]::Exists($subPath) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $subPath)) -and
                        @(Get-ChildItem -LiteralPath $subPath -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                        $hadBackedUpInSub = $false
                        if ($null -ne $backupInfo) {
                            $subPrefix = ($subdir.TrimEnd('\') + '\')
                            foreach ($bkKey in $backupInfo.FileMap.Keys) {
                                if ($bkKey.StartsWith($subPrefix, [StringComparison]::OrdinalIgnoreCase)) { $hadBackedUpInSub = $true; break }
                            }
                        }
                        if (-not $hadBackedUpInSub) {
                            try { Remove-Item -LiteralPath $subPath -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                        }
                    }
                }
            } else {
                foreach ($newRel in $newlyCreatedRelatives) {
                    $partial = Join-Path $normRoot $newRel
                    if ([IO.File]::Exists($partial)) {
                        try { Remove-Item -LiteralPath $partial -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                }
                if ($createdNewConfig) {
                    $partialConfig = Join-Path $normRoot 'config.json'
                    if ([IO.File]::Exists($partialConfig)) {
                        try { Remove-Item -LiteralPath $partialConfig -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                }
                foreach ($subdir in @('Tray', 'bin\x86', 'bin\x64', 'bin\arm64', 'bin', 'cache')) {
                    $subPath = Join-Path $normRoot $subdir
                    if ([IO.Directory]::Exists($subPath) -and @(Get-ChildItem -LiteralPath $subPath -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                        try { Remove-Item -LiteralPath $subPath -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                }
                # Only remove empty directories that we created during this run (never user's pre-existing parent!)
                for ($di = $createdDirsChain.Count - 1; $di -ge 0; $di--) {
                    $cDir = $createdDirsChain[$di]
                    if ([IO.Directory]::Exists($cDir) -and @(Get-ChildItem -LiteralPath $cDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                        try { Remove-Item -LiteralPath $cDir -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                    }
                }
            }

            if ($removedOldStartupLnk -and $null -ne $oldShortcutBackupBytes -and -not [string]::IsNullOrWhiteSpace($oldShortcut)) {
                try {
                    $stParent = Split-Path -Parent $oldShortcut
                    if (-not [IO.Directory]::Exists($stParent)) { New-Item -ItemType Directory -Path $stParent -Force | Out-Null }
                    [IO.File]::WriteAllBytes($oldShortcut, $oldShortcutBackupBytes)
                } catch { }
            }

            # 4. Rollback target & migration-source Run registry entries (re-verifying live ownership)
            if ($modifiedRunThisRun) {
                try {
                    $curRun = Invoke-CampusRunValueGet -RunValueName $RunValueName
                    $curRunStillOurs = (-not $curRun.Exists) -or (Test-CampusRunValueOwned $curRun.Value $normRoot) -or ($isMigration -and (Test-CampusRunValueOwned $curRun.Value $normOldRoot))
                    if ($curRunStillOurs) {
                        if ($runExisted) {
                            Invoke-CampusRunValueSet -RunValueName $RunValueName -Value $runValue
                        } elseif ($curRun.Exists) {
                            Invoke-CampusRunValueRemove -RunValueName $RunValueName
                        }
                    }
                } catch { }
            }
            if ($removedOldRunThisRun -and $oldRunExisted) {
                try {
                    $curOldRun = Invoke-CampusRunValueGet -RunValueName $effOldRunName
                    if ((-not $curOldRun.Exists) -or (Test-CampusRunValueOwned $curOldRun.Value $normOldRoot)) {
                        Invoke-CampusRunValueSet -RunValueName $effOldRunName -Value $oldRunValue
                    }
                } catch { }
            }

            # 5. Rollback target & migration-source Scheduled Tasks (re-verifying live ownership first)
            try {
                $liveRollTask = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath '\'
                $liveRollStillOurs = (-not $liveRollTask.Exists) -or $liveRollTask.Owned -or ($isMigration -and (Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normOldRoot -TaskPath '\').Owned)
                if ($liveRollStillOurs) {
                    if (-not $taskExisted) {
                        if ($registeredTaskThisRun -and $liveRollTask.Exists) {
                            Invoke-CampusTaskUnregister -TaskName $TaskName -TaskPath '\' -IgnoreErrors
                        }
                    } elseif ($taskOwnedByTarget -or $taskOwnedByOld) {
                        if (($registeredTaskThisRun -or $unregisteredTargetTaskThisRun) -and -not [string]::IsNullOrEmpty($taskXmlBackup)) {
                            Invoke-CampusTaskUnregister -TaskName $TaskName -TaskPath '\' -IgnoreErrors
                            Invoke-CampusTaskRegisterXml -TaskName $TaskName -TaskPath '\' -Xml $taskXmlBackup
                        }
                        if ($taskWasEnabled) {
                            if ($taskDisabledByUs -or $registeredTaskThisRun -or $unregisteredTargetTaskThisRun) {
                                Invoke-CampusTaskEnable -TaskName $TaskName -TaskPath '\'
                            }
                        } else {
                            if ($registeredTaskThisRun -or $unregisteredTargetTaskThisRun) {
                                Invoke-CampusTaskDisable -TaskName $TaskName -TaskPath '\'
                            }
                        }
                    }
                }
            } catch { }

            if ($separateOldTask -and $oldTaskExisted -and $oldTaskOwned) {
                try {
                    $liveRollOldTask = Test-CampusTaskOwned -TaskName $effOldTaskName -ExpectedRoot $normOldRoot -TaskPath '\'
                    if ((-not $liveRollOldTask.Exists) -or $liveRollOldTask.Owned) {
                        if ($unregisteredOldTaskThisRun -and -not [string]::IsNullOrEmpty($oldTaskXmlBackup)) {
                            Invoke-CampusTaskUnregister -TaskName $effOldTaskName -TaskPath '\' -IgnoreErrors
                            Invoke-CampusTaskRegisterXml -TaskName $effOldTaskName -TaskPath '\' -Xml $oldTaskXmlBackup
                        }
                        if ($oldTaskWasEnabled) {
                            if ($oldTaskDisabledByUs -or $unregisteredOldTaskThisRun) {
                                Invoke-CampusTaskEnable -TaskName $effOldTaskName -TaskPath '\'
                            }
                        } else {
                            if ($unregisteredOldTaskThisRun) {
                                Invoke-CampusTaskDisable -TaskName $effOldTaskName -TaskPath '\'
                            }
                        }
                    }
                } catch { }
            }

            # 6. Restore prior running processes in $normOldRoot and/or $normRoot ONLY if they were running prior to this run
            if ($RestoreRunningOnFailure) {
                if ($isMigration -and $stoppedOldProcsThisRun -and [IO.Directory]::Exists($normOldRoot)) {
                    Restore-CampusPriorRunningState -NormalizedRoot $normOldRoot -RestoreWorker $oldHadWorkerRunning -RestoreTray $oldHadTrayRunning
                }
                if ($hadRoot -and $stoppedTargetProcsThisRun -and [IO.Directory]::Exists($normRoot)) {
                    Restore-CampusPriorRunningState -NormalizedRoot $normRoot -RestoreWorker $hadWorkerRunning -RestoreTray $hadTrayRunning
                }
            }
            throw
        }
    } finally {
        for ($mi = $acquiredMutexes.Count - 1; $mi -ge 0; $mi--) {
            try { $acquiredMutexes[$mi].ReleaseMutex() } catch { }
        }
        foreach ($mDisp in $allMutexObjects) {
            try { $mDisp.Dispose() } catch { }
        }
    }
}

function Get-CampusVerifiedBackupFilesForDirectory {
    param(
        [Parameter(Mandatory)][string]$BackupDirectory,
        [switch]$CheckActiveHandles
    )
    $bakCheck = Test-CampusBackupDirectoryOwned -DirectoryPath $BackupDirectory
    if (-not $bakCheck.Owned) {
        return [pscustomobject]@{ Owned = $false; Kind = $bakCheck.Kind; Files = @(); HasPersonalOrReplaced = $false }
    }
    $null = Get-CampusChildItemsStrict -LiteralPath $BackupDirectory
    $idxInfo = if ($null -ne $bakCheck.PSObject.Properties['IndexInfo']) { $bakCheck.IndexInfo } else { $null }
    $isSealed = ($null -ne $idxInfo -and [bool]$idxInfo.Sealed)
    $files = [Collections.Generic.List[string]]::new()
    $hasPersonalOrReplaced = $false

    if ($bakCheck.Kind -eq 'Standard') {
        $candidates = @(Get-CampusAllowedManagedRelativeFiles) + @('task.xml', 'startup.lnk')
        foreach ($rel in $candidates) {
            $cleanRel = ($rel -replace '/', '\').Trim().TrimStart('\')
            $segments = $cleanRel -split '\\'
            $cur = $BackupDirectory.TrimEnd('\', '/')
            $blockedByReparse = $false
            for ($si = 0; $si -lt $segments.Count; $si++) {
                $cur = Join-Path $cur $segments[$si]
                if ([IO.File]::Exists($cur) -or [IO.Directory]::Exists($cur)) {
                    if (Test-CampusItemIsReparsePoint -LiteralPath $cur) {
                        $blockedByReparse = $true
                        break
                    }
                }
            }
            if ($blockedByReparse -or (-not [IO.File]::Exists($cur))) { continue }
            if ($CheckActiveHandles) { Assert-CampusFileNotActivelyOpen -FilePath $cur }

            $unreadableLocked = $false
            try {
                $ps = [IO.File]::Open($cur, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                $ps.Dispose()
            } catch {
                $unreadableLocked = $true
            }
            if ($unreadableLocked) {
                $files.Add($cur)
                continue
            }

            if ($isSealed) {
                if (-not $idxInfo.HashBySlot.ContainsKey($cleanRel)) {
                    $hasPersonalOrReplaced = $true
                    continue
                }
                $curSha = Get-CampusSha256HexFromFile -FilePath $cur
                if (-not [string]::Equals($curSha, $idxInfo.HashBySlot[$cleanRel], [StringComparison]::OrdinalIgnoreCase)) {
                    $hasPersonalOrReplaced = $true
                    continue
                }
                if (-not (Test-CampusManagedFileContentByPath -FilePath $cur -RelativePath $cleanRel -AllowLegacyManifestVerifiedCredential)) {
                    $hasPersonalOrReplaced = $true
                    continue
                }
                $files.Add($cur)
            } else {
                if (Test-CampusManagedFileContentByPath -FilePath $cur -RelativePath $cleanRel) {
                    $files.Add($cur)
                } else {
                    $hasPersonalOrReplaced = $true
                }
            }
        }
        $idxFileStd = Join-Path $BackupDirectory 'index.json'
        if ([IO.File]::Exists($idxFileStd) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $idxFileStd)) -and
            $null -ne $idxInfo -and $idxInfo.Valid -and $isSealed -and (-not $hasPersonalOrReplaced)) {
            $files.Add($idxFileStd)
        }
    } elseif ($bakCheck.Kind -eq 'Compact') {
        $anyRejectedSlot = $false
        $anyMissingSlot = $false
        $verifiedSlotCount = 0
        if ($null -ne $idxInfo -and $idxInfo.Exists -and $idxInfo.Valid) {
            foreach ($rec in @($idxInfo.Records)) {
                $slotName = [string]$rec.slot
                $relName  = [string]$rec.relativePath
                $slotFile = Join-Path $BackupDirectory $slotName
                if (-not [IO.File]::Exists($slotFile)) {
                    $anyMissingSlot = $true
                    continue
                }
                if (Test-CampusItemIsReparsePoint -LiteralPath $slotFile) {
                    $anyRejectedSlot = $true
                    continue
                }
                if ($CheckActiveHandles) { Assert-CampusFileNotActivelyOpen -FilePath $slotFile }

                $unreadableSlot = $false
                try {
                    $ss = [IO.File]::Open($slotFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                    $ss.Dispose()
                } catch {
                    $unreadableSlot = $true
                }
                if ($unreadableSlot) {
                    if (-not $files.Contains($slotFile)) { $files.Add($slotFile) }
                    $verifiedSlotCount++
                    continue
                }

                if ($isSealed -and $idxInfo.HashBySlot.ContainsKey($slotName)) {
                    $curSlotSha = Get-CampusSha256HexFromFile -FilePath $slotFile
                    if (-not [string]::Equals($curSlotSha, $idxInfo.HashBySlot[$slotName], [StringComparison]::OrdinalIgnoreCase)) {
                        $anyRejectedSlot = $true
                        continue
                    }
                }
                if (Test-CampusManagedFileContentByPath -FilePath $slotFile -RelativePath $relName -AllowLegacyManifestVerifiedCredential:$isSealed) {
                    if (-not $files.Contains($slotFile)) { $files.Add($slotFile) }
                    $verifiedSlotCount++
                } else {
                    $anyRejectedSlot = $true
                }
            }
            $idxFileCmp = Join-Path $BackupDirectory 'index.json'
            $canRemoveCompactIndex = ((-not $anyRejectedSlot) -and ($isSealed -or ((-not $anyMissingSlot) -and $verifiedSlotCount -gt 0)))
            if ($canRemoveCompactIndex -and [IO.File]::Exists($idxFileCmp) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $idxFileCmp))) {
                if (-not $files.Contains($idxFileCmp)) { $files.Add($idxFileCmp) }
            }
        }
        foreach ($extraCmp in @('task.xml', 'startup.lnk')) {
            $efPath = Join-Path $BackupDirectory $extraCmp
            if ([IO.File]::Exists($efPath) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $efPath)) -and (-not $files.Contains($efPath))) {
                if (Test-CampusManagedFileContentByPath -FilePath $efPath -RelativePath $extraCmp) {
                    $files.Add($efPath)
                }
            }
        }
        if ($anyRejectedSlot -or ((-not $isSealed) -and $anyMissingSlot)) { $hasPersonalOrReplaced = $true }
    }

    return [pscustomobject]@{
        Owned = $true
        Kind = $bakCheck.Kind
        Files = $files.ToArray()
        HasPersonalOrReplaced = $hasPersonalOrReplaced
    }
}

function Get-CampusNonReparseFilesRecursive {
    param([Parameter(Mandatory)][string]$DirectoryPath)
    return (Get-CampusNonReparseFilesRecursiveStrict -DirectoryPath $DirectoryPath)
}

function Remove-CampusEmptyAndReparseSubcontainers {
    param(
        [Parameter(Mandatory)][string]$ContainerPath,
        [bool]$UnlinkChildReparseDirs = $true,
        [switch]$ThrowOnDeleteFailure
    )
    if ([string]::IsNullOrWhiteSpace($ContainerPath) -or -not [IO.Directory]::Exists($ContainerPath)) { return $true }
    if (Test-CampusItemIsReparsePoint -LiteralPath $ContainerPath) { return $false }

    foreach ($child in @(Get-CampusChildItemsStrict -LiteralPath $ContainerPath)) {
        $isReparse = (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($child.PSIsContainer) {
            if ($isReparse) {
                if ($UnlinkChildReparseDirs) {
                    try {
                        [IO.Directory]::Delete($child.FullName, $false)
                    } catch {
                        if ($ThrowOnDeleteFailure) {
                            $exJ = $_.Exception
                            if ($exJ -is [Management.Automation.MethodInvocationException] -and $null -ne $exJ.InnerException) { $exJ = $exJ.InnerException }
                            if ($exJ -is [UnauthorizedAccessException]) {
                                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('解绑子目录联接时权限不足：' + $child.FullName) -InnerException $exJ)
                            }
                            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('解绑子目录联接时目录正被占用：' + $child.FullName) -InnerException $exJ)
                        }
                    }
                }
            } else {
                $null = Remove-CampusEmptyAndReparseSubcontainers -ContainerPath $child.FullName -UnlinkChildReparseDirs $UnlinkChildReparseDirs -ThrowOnDeleteFailure:$ThrowOnDeleteFailure
            }
        }
    }
    $rem = @(Get-CampusChildItemsStrict -LiteralPath $ContainerPath)
    if ($rem.Count -eq 0) {
        try {
            [IO.Directory]::Delete($ContainerPath, $false)
        } catch {
            if ($ThrowOnDeleteFailure) {
                $exD = $_.Exception
                if ($exD -is [Management.Automation.MethodInvocationException] -and $null -ne $exD.InnerException) { $exD = $exD.InnerException }
                if ($exD -is [UnauthorizedAccessException]) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('移除空目录时权限不足：' + $ContainerPath) -InnerException $exD)
                }
                throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('移除空目录时目录正被占用：' + $ContainerPath) -InnerException $exD)
            }
        }
    }
    return (-not [IO.Directory]::Exists($ContainerPath))
}

function Invoke-CampusVerifiedBackupsCleanup {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [string]$CanonicalRoot = '',
        [System.Collections.Generic.List[string]]$PreservedNotices = $null,
        [System.Collections.Generic.Dictionary[string, object]]$FileIdentitySnapshots = $null,
        [System.Collections.Generic.HashSet[string]]$UnownedSameNamePaths = $null
    )
    $cleanedCount = 0
    if (-not [IO.Directory]::Exists($NormalizedRoot)) { return 0 }
    $effCanon = if (-not [string]::IsNullOrWhiteSpace($CanonicalRoot)) { $CanonicalRoot } else { $NormalizedRoot }
    foreach ($candDir in @(Get-CampusChildItemsStrict -LiteralPath $NormalizedRoot -Directory -Filter 'campus-backup-*')) {
        if (($candDir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            if ($null -ne $PreservedNotices) {
                $PreservedNotices.Add(('备份目录路径为符号链接或目录联接，为防止误删外部数据已跳过并保留：' + $candDir.FullName))
            }
            continue
        }
        $plan = Get-CampusVerifiedBackupFilesForDirectory -BackupDirectory $candDir.FullName -CheckActiveHandles
        if (-not $plan.Owned) {
            if ($null -ne $PreservedNotices) {
                $PreservedNotices.Add(('目录“' + $candDir.FullName + '”名称或结构非本程序生成的备份目录，已作为个人目录安全保留。'))
            }
            continue
        }
        $deletedInThisBak = 0
        foreach ($bf in @($plan.Files)) {
            if (-not [IO.File]::Exists($bf)) { continue }
            if ($null -ne $UnownedSameNamePaths -and $UnownedSameNamePaths.Contains($bf)) { continue }
            if ($null -ne $FileIdentitySnapshots) {
                if (-not $FileIdentitySnapshots.ContainsKey($bf)) { continue }
                $bDel = Remove-CampusVerifiedFileBound -FilePath $bf -ExpectedCanonicalRoot $effCanon -Snapshot $FileIdentitySnapshots[$bf]
                if ($bDel.Deleted) { $deletedInThisBak++ }
                elseif ($bDel.Status -eq 'IdentityOrContentChanged' -and $null -ne $UnownedSameNamePaths) {
                    [void]$UnownedSameNamePaths.Add($bf)
                }
            } else {
                $inlineSnap = Get-CampusFileIdentitySnapshot -FilePath $bf -ExpectedCanonicalRoot $effCanon
                if ($null -ne $inlineSnap) {
                    $bDel = Remove-CampusVerifiedFileBound -FilePath $bf -ExpectedCanonicalRoot $effCanon -Snapshot $inlineSnap
                    if ($bDel.Deleted) { $deletedInThisBak++ }
                }
            }
        }
        $canUnlinkReparse = ($deletedInThisBak -gt 0 -or @($plan.Files).Count -gt 0 -or @(Get-CampusChildItemsStrict -LiteralPath $candDir.FullName).Count -eq 0)
        $removedWhole = Remove-CampusEmptyAndReparseSubcontainers -ContainerPath $candDir.FullName -UnlinkChildReparseDirs $canUnlinkReparse -ThrowOnDeleteFailure
        if ($deletedInThisBak -gt 0 -or $removedWhole) { $cleanedCount++ }
        if (-not $removedWhole -and $null -ne $PreservedNotices) {
            $PreservedNotices.Add(('升级备份目录“' + $candDir.FullName + '”中存在非本程序或已替换的个人文件，已仅清除经确认归属的备份副本并安全保留其余文件。'))
        }
    }
    return $cleanedCount
}

function Remove-CampusOwnedEbWebViewEmptySubdirs {
    param(
        [Parameter(Mandatory)][string]$CurrentDir,
        [Parameter(Mandatory)][string]$EbWebViewRoot,
        [switch]$ThrowOnDeleteFailure
    )
    if ([string]::IsNullOrWhiteSpace($CurrentDir) -or -not [IO.Directory]::Exists($CurrentDir)) { return $true }
    if (Test-CampusItemIsReparsePoint -LiteralPath $CurrentDir) { return $false }

    $normCur = Resolve-CampusNormalizedPath $CurrentDir
    $normEb = Resolve-CampusNormalizedPath $EbWebViewRoot
    if ([string]::IsNullOrWhiteSpace($normCur) -or [string]::IsNullOrWhiteSpace($normEb)) { return $false }

    $ebPrefix = $normEb.TrimEnd('\', '/') + '\'
    $dirSegs = [string[]]@()
    if (-not [string]::Equals($normCur.TrimEnd('\', '/'), $normEb.TrimEnd('\', '/'), [StringComparison]::OrdinalIgnoreCase)) {
        if (-not $normCur.StartsWith($ebPrefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        $relDir = (($normCur.Substring($ebPrefix.Length) -replace '/', '\').Trim('\'))
        if (-not [string]::IsNullOrWhiteSpace($relDir)) {
            $dirSegs = [string[]]@($relDir -split '\\')
        }
    }
    if (-not (Test-CampusWebView2DirectorySegmentsOwned -DirSegments $dirSegs)) {
        return $false
    }

    foreach ($sub in @(Get-CampusChildItemsStrict -LiteralPath $CurrentDir)) {
        $isRep = (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($sub.PSIsContainer -and (-not $isRep)) {
            $null = Remove-CampusOwnedEbWebViewEmptySubdirs -CurrentDir $sub.FullName -EbWebViewRoot $EbWebViewRoot -ThrowOnDeleteFailure:$ThrowOnDeleteFailure
        }
    }

    if (@(Get-CampusChildItemsStrict -LiteralPath $CurrentDir).Count -eq 0) {
        try {
            [IO.Directory]::Delete($CurrentDir, $false)
        } catch {
            if ($ThrowOnDeleteFailure) {
                $exD = $_.Exception
                if ($exD -is [Management.Automation.MethodInvocationException] -and $null -ne $exD.InnerException) { $exD = $exD.InnerException }
                if ($exD -is [UnauthorizedAccessException]) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('移除缓存空目录时权限不足：' + $CurrentDir) -InnerException $exD)
                }
                throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('移除缓存空目录时目录正被占用：' + $CurrentDir) -InnerException $exD)
            }
        }
    }
    return (-not [IO.Directory]::Exists($CurrentDir))
}

function Invoke-CampusVerifiedCacheCleanup {
    param(
        [Parameter(Mandatory)][string]$NormalizedRoot,
        [string]$CanonicalRoot = '',
        [System.Collections.Generic.List[string]]$PreservedNotices = $null,
        [System.Collections.Generic.Dictionary[string, object]]$FileIdentitySnapshots = $null,
        [System.Collections.Generic.HashSet[string]]$UnownedSameNamePaths = $null
    )
    $cacheDir = Join-Path $NormalizedRoot 'cache'
    if (-not [IO.Directory]::Exists($cacheDir)) { return $false }
    if (Test-CampusItemIsReparsePoint -LiteralPath $cacheDir) {
        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('缓存目录被替换为符号链接或目录联接，为防止误删外部数据已中止卸载：' + $cacheDir))
    }
    $effCanon = if (-not [string]::IsNullOrWhiteSpace($CanonicalRoot)) { $CanonicalRoot } else { $NormalizedRoot }
    foreach ($child in @(Get-CampusChildItemsStrict -LiteralPath $cacheDir)) {
        $isReparse = (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($child.PSIsContainer -and (-not $isReparse)) {
            $wvPlan = Get-CampusWebView2ProfileCleanupPlan -ProfileDirectoryPath $child.FullName -CheckActiveHandles
            if ($wvPlan.Owned) {
                $deferredMarkerPath = ''
                foreach ($wvf in @($wvPlan.Files)) {
                    if (-not [IO.File]::Exists($wvf)) { continue }
                    if ([string]::Equals([IO.Path]::GetFileName($wvf), '.campus-webview2-session.json', [StringComparison]::OrdinalIgnoreCase)) {
                        $deferredMarkerPath = $wvf
                        continue
                    }
                    if ($null -ne $UnownedSameNamePaths -and $UnownedSameNamePaths.Contains($wvf)) { continue }
                    if ($null -ne $FileIdentitySnapshots) {
                        if (-not $FileIdentitySnapshots.ContainsKey($wvf)) { continue }
                        $cDel = Remove-CampusVerifiedFileBound -FilePath $wvf -ExpectedCanonicalRoot $effCanon -Snapshot $FileIdentitySnapshots[$wvf]
                        if ($cDel.Status -eq 'IdentityOrContentChanged' -and $null -ne $UnownedSameNamePaths) {
                            [void]$UnownedSameNamePaths.Add($wvf)
                        }
                    } else {
                        $inlineWvSnap = Get-CampusFileIdentitySnapshot -FilePath $wvf -ExpectedCanonicalRoot $effCanon
                        if ($null -ne $inlineWvSnap) {
                            $null = Remove-CampusVerifiedFileBound -FilePath $wvf -ExpectedCanonicalRoot $effCanon -Snapshot $inlineWvSnap
                        }
                    }
                }
                $ebChildDir = Join-Path $child.FullName 'EBWebView'
                if ([IO.Directory]::Exists($ebChildDir) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $ebChildDir))) {
                    $null = Remove-CampusOwnedEbWebViewEmptySubdirs -CurrentDir $ebChildDir -EbWebViewRoot $ebChildDir -ThrowOnDeleteFailure
                }
                if (-not [string]::IsNullOrEmpty($deferredMarkerPath) -and [IO.File]::Exists($deferredMarkerPath)) {
                    if ($null -eq $UnownedSameNamePaths -or (-not $UnownedSameNamePaths.Contains($deferredMarkerPath))) {
                        if ($null -ne $FileIdentitySnapshots) {
                            if ($FileIdentitySnapshots.ContainsKey($deferredMarkerPath)) {
                                $mDel = Remove-CampusVerifiedFileBound -FilePath $deferredMarkerPath -ExpectedCanonicalRoot $effCanon -Snapshot $FileIdentitySnapshots[$deferredMarkerPath]
                                if ($mDel.Status -eq 'IdentityOrContentChanged' -and $null -ne $UnownedSameNamePaths) {
                                    [void]$UnownedSameNamePaths.Add($deferredMarkerPath)
                                }
                            }
                        } else {
                            $inlineMkSnap = Get-CampusFileIdentitySnapshot -FilePath $deferredMarkerPath -ExpectedCanonicalRoot $effCanon
                            if ($null -ne $inlineMkSnap) {
                                $null = Remove-CampusVerifiedFileBound -FilePath $deferredMarkerPath -ExpectedCanonicalRoot $effCanon -Snapshot $inlineMkSnap
                            }
                        }
                    }
                }
                if ([IO.Directory]::Exists($child.FullName) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $child.FullName)) -and
                    (@(Get-CampusChildItemsStrict -LiteralPath $child.FullName).Count -eq 0)) {
                    try {
                        [IO.Directory]::Delete($child.FullName, $false)
                    } catch {
                        $exP = $_.Exception
                        if ($exP -is [Management.Automation.MethodInvocationException] -and $null -ne $exP.InnerException) { $exP = $exP.InnerException }
                        if ($exP -is [UnauthorizedAccessException]) {
                            throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('移除会话缓存目录时权限不足：' + $child.FullName) -InnerException $exP)
                        }
                        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('移除会话缓存目录时目录正被占用：' + $child.FullName) -InnerException $exP)
                    }
                }
            }
        }
    }
    $removedAll = $false
    if (@(Get-CampusChildItemsStrict -LiteralPath $cacheDir).Count -eq 0) {
        try {
            [IO.Directory]::Delete($cacheDir, $false)
            $removedAll = (-not [IO.Directory]::Exists($cacheDir))
        } catch {
            $exC = $_.Exception
            if ($exC -is [Management.Automation.MethodInvocationException] -and $null -ne $exC.InnerException) { $exC = $exC.InnerException }
            if ($exC -is [UnauthorizedAccessException]) {
                throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('移除缓存根目录时权限不足：' + $cacheDir) -InnerException $exC)
            }
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('移除缓存根目录时目录正被占用：' + $cacheDir) -InnerException $exC)
        }
    }
    if (-not $removedAll -and $null -ne $PreservedNotices) {
        $PreservedNotices.Add(('缓存目录“' + $cacheDir + '”中存在非本程序 WebView2 结构的其他文件，已仅清理本程序认证缓存并保留无关文件。'))
    }
    return $true
}

function Test-CampusUninstallFilesDeletable {
    param(
        [string[]]$FilePaths,
        [int]$TimeoutMs = 3000
    )
    if ($null -eq $FilePaths -or $FilePaths.Count -eq 0) { return }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $budgetMs = [Math]::Max(0, $TimeoutMs)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($fp in $FilePaths) {
        if ([string]::IsNullOrWhiteSpace($fp)) { continue }
        if (-not $seen.Add($fp)) { continue }
        if ([IO.Directory]::Exists($fp)) {
            throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('待清理文件路径被同名文件夹占用，为防止误删已中止卸载：' + $fp + '。请检查并移除冲突项后重试（卸载入口保持完整可用）。'))
        }
        if (-not [IO.File]::Exists($fp)) { continue }

        while ($true) {
            $retryDelayMs = 0
            try {
                if (Test-CampusItemIsReparsePoint -LiteralPath $fp) {
                    throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('待清理文件包含不受支持的符号链接或重解析点，为防止误删外部文件已中止卸载：' + $fp))
                }
                $attr = [IO.File]::GetAttributes($fp)
                if (($attr -band [IO.FileAttributes]::ReadOnly) -ne 0) {
                    [IO.File]::SetAttributes($fp, ($attr -band (-bnot [IO.FileAttributes]::ReadOnly)))
                }
                $stream = [IO.File]::Open($fp, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $stream.Dispose()
                break
            } catch {
                $ex = $_.Exception
                if ($ex -is [Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) {
                    $ex = $ex.InnerException
                }
                if (-not [string]::IsNullOrWhiteSpace((Get-CampusInstallErrorCode $ex))) {
                    throw $ex
                }
                if ($ex -is [UnauthorizedAccessException]) {
                    if ($watch.ElapsedMilliseconds -lt [Math]::Min($budgetMs, 300)) {
                        $retryDelayMs = 75
                    } else {
                        throw (New-CampusInstallException -Code 'ACCESS_DENIED_OR_ELEVATED' -Message ('卸载预检发现文件权限不足或被高权限保护，未删除任何文件：' + $fp + '。请确认无管理员身份运行的进程占用且当前用户拥有该文件修改/删除权限，然后重试卸载（Windows 应用管理、开始菜单及安装目录卸载入口均保持可用）。') -InnerException $ex)
                    }
                } elseif ($ex -is [IO.IOException]) {
                    if ($watch.ElapsedMilliseconds -lt $budgetMs) {
                        $retryDelayMs = 100
                    } else {
                        throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('卸载预检发现文件正被其他程序打开或锁定，为避免删一半或破坏卸载入口已中止操作（尚未删除任何文件）：' + $fp + '。请关闭占用该文件或目录的资源管理器预览、终端、编辑器或安全软件扫描后重试卸载。') -InnerException $ex)
                    }
                } else {
                    throw
                }
            }
            if ($retryDelayMs -gt 0) {
                Start-Sleep -Milliseconds $retryDelayMs
            }
        }
    }
}

function Get-CampusUninstallInspection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string]$TaskName = '',
        [string]$RunValueName = '',
        [string]$UninstallKeyName = 'AHUCampusHelper',
        [string]$DesktopDirectory = '',
        [string]$StartMenuDirectory = ''
    )
    $syntax = Test-CampusRawPathSyntaxSafe -RawPath $RootPath
    if (-not $syntax.Safe) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'INVALID_PARAMETER_OR_CONFLICT'; BlockReason = ('卸载目录路径无效：' + $syntax.Reason)
            NormalizedRoot = ''; DirectoryExists = $false; RootConfirmed = $false; OwnershipBasis = 'InvalidPath'; ManifestStatus = 'N/A'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $false; TaskForeign = $false; RunOwned = $false; RunForeign = $false; UninstallRegOwned = $false; UninstallRegForeign = $false
            DesktopShortcutOwned = $false; DesktopShortcutForeign = $false; StartMenuShortcutOwned = $false; StartMenuShortcutForeign = $false
            StartMenuUninstallOwned = $false; StartMenuUninstallForeign = $false
        }
    }

    $normRoot = Resolve-CampusNormalizedPath $syntax.Expanded
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'INVALID_PARAMETER_OR_CONFLICT'; BlockReason = ('无法解析规范卸载路径：' + $RootPath)
            NormalizedRoot = ''; DirectoryExists = $false; RootConfirmed = $false; OwnershipBasis = 'InvalidPath'; ManifestStatus = 'N/A'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $false; TaskForeign = $false; RunOwned = $false; RunForeign = $false; UninstallRegOwned = $false; UninstallRegForeign = $false
            DesktopShortcutOwned = $false; DesktopShortcutForeign = $false; StartMenuShortcutOwned = $false; StartMenuShortcutForeign = $false
            StartMenuUninstallOwned = $false; StartMenuUninstallForeign = $false
        }
    }

    $prot = Test-CampusProtectedLocation -NormalizedPath $normRoot
    if ($prot.Protected) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'INVALID_PARAMETER_OR_CONFLICT'; BlockReason = ('拒绝卸载受保护的系统或用户主目录：' + $prot.Reason)
            NormalizedRoot = $normRoot; DirectoryExists = [IO.Directory]::Exists($normRoot); RootConfirmed = $false; OwnershipBasis = 'ProtectedLocation'; ManifestStatus = 'N/A'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $false; TaskForeign = $false; RunOwned = $false; RunForeign = $false; UninstallRegOwned = $false; UninstallRegForeign = $false
            DesktopShortcutOwned = $false; DesktopShortcutForeign = $false; StartMenuShortcutOwned = $false; StartMenuShortcutForeign = $false
            StartMenuUninstallOwned = $false; StartMenuUninstallForeign = $false
        }
    }

    if ([IO.File]::Exists($normRoot)) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'OWNERSHIP_CONFLICT'; BlockReason = ('卸载目标路径是文件而非安装目录：' + $normRoot)
            NormalizedRoot = $normRoot; DirectoryExists = $false; RootConfirmed = $false; OwnershipBasis = 'FileCollision'; ManifestStatus = 'N/A'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $false; TaskForeign = $false; RunOwned = $false; RunForeign = $false; UninstallRegOwned = $false; UninstallRegForeign = $false
            DesktopShortcutOwned = $false; DesktopShortcutForeign = $false; StartMenuShortcutOwned = $false; StartMenuShortcutForeign = $false
            StartMenuUninstallOwned = $false; StartMenuUninstallForeign = $false
        }
    }

    $rep = Test-CampusPathHasReparsePoint -TargetPath $normRoot
    if ($rep.HasReparsePoint) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'ACCESS_DENIED_OR_ELEVATED'
            BlockReason = ('卸载目录或其受管子项包含不受支持的符号链接或目录联接（重解析点：' + $rep.Path + '），为防止越界删除目录外数据已中止卸载。')
            NormalizedRoot = $normRoot; DirectoryExists = [IO.Directory]::Exists($normRoot); RootConfirmed = $false; OwnershipBasis = 'ReparsePoint'; ManifestStatus = 'ReparsePoint'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $false; TaskForeign = $false; RunOwned = $false; RunForeign = $false; UninstallRegOwned = $false; UninstallRegForeign = $false
            DesktopShortcutOwned = $false; DesktopShortcutForeign = $false; StartMenuShortcutOwned = $false; StartMenuShortcutForeign = $false
            StartMenuUninstallOwned = $false; StartMenuUninstallForeign = $false
        }
    }

    $dirExists = [IO.Directory]::Exists($normRoot)
    $budget = Get-CampusInstallPathLengthBudget
    if ($normRoot.Length -gt $budget.MaxMigrateSourceRootLength) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'INVALID_PARAMETER_OR_CONFLICT'
            BlockReason = ('卸载目标目录路径过长（' + $normRoot.Length + ' 字符，超过 Windows 260 字符路径上限允许的安全操作长度 ' + $budget.MaxMigrateSourceRootLength + ' 字符），为防止半途删除失败且不修改系统长路径策略已中止卸载。')
            NormalizedRoot = $normRoot; DirectoryExists = $dirExists; RootConfirmed = $false; OwnershipBasis = 'PathTooLong'; ManifestStatus = 'N/A'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $false; TaskForeign = $false; RunOwned = $false; RunForeign = $false; UninstallRegOwned = $false; UninstallRegForeign = $false
            DesktopShortcutOwned = $false; DesktopShortcutForeign = $false; StartMenuShortcutOwned = $false; StartMenuShortcutForeign = $false
            StartMenuUninstallOwned = $false; StartMenuUninstallForeign = $false
        }
    }

    $leaf = Split-Path -Leaf $normRoot
    $effTask = if (-not [string]::IsNullOrWhiteSpace($TaskName)) { $TaskName.Trim() } elseif ($leaf -ieq 'CampusAutoLogin') { 'CampusAutoLogin' } else { 'AHUCampusHelper' }
    $effRun = if (-not [string]::IsNullOrWhiteSpace($RunValueName)) { $RunValueName.Trim() } elseif ($leaf -ieq 'CampusAutoLogin') { 'CampusAutoLoginTray' } else { 'AHUCampusHelperTray' }
    $effDesk = if (-not [string]::IsNullOrWhiteSpace($DesktopDirectory)) { Resolve-CampusNormalizedPath $DesktopDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind Desktop }
    $effStart = if (-not [string]::IsNullOrWhiteSpace($StartMenuDirectory)) { Resolve-CampusNormalizedPath $StartMenuDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind StartMenu }

    $taskChk = Test-CampusTaskOwned -TaskName $effTask -ExpectedRoot $normRoot -TaskPath '\'
    $taskOwned = [bool]$taskChk.Owned
    $taskForeign = [bool]($taskChk.Exists -and -not $taskChk.Owned)

    $runSnap = Invoke-CampusRunValueGet -RunValueName $effRun
    $runOwned = [bool]($runSnap.Exists -and (Test-CampusRunValueOwned $runSnap.Value $normRoot))
    $runForeign = [bool]($runSnap.Exists -and -not $runOwned)

    $uSnap = Invoke-CampusUninstallEntryGet -KeyName $UninstallKeyName
    $uOwned = [bool]($uSnap.Exists -and (Test-CampusUninstallRegistryOwned -Entry $uSnap.Properties -RootPath $normRoot))
    $uForeign = [bool]($uSnap.Exists -and -not $uOwned)

    $deskOwned = $false; $deskForeign = $false
    if (-not [string]::IsNullOrWhiteSpace($effDesk) -and [IO.Directory]::Exists($effDesk)) {
        $dChk = Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $effDesk (Get-CampusAppShortcutName)) -RootPath $normRoot
        $deskOwned = [bool]$dChk.Owned
        $deskForeign = [bool]($dChk.Exists -and -not $dChk.Owned)
    }
    $startOwned = $false; $startForeign = $false; $startUninstOwned = $false; $startUninstForeign = $false
    if (-not [string]::IsNullOrWhiteSpace($effStart) -and [IO.Directory]::Exists($effStart)) {
        $sChk = Test-CampusAppShortcutFileOwned -ShortcutPath (Join-Path $effStart (Get-CampusAppShortcutName)) -RootPath $normRoot
        $startOwned = [bool]$sChk.Owned
        $startForeign = [bool]($sChk.Exists -and -not $sChk.Owned)
        $suChk = Test-CampusUninstallShortcutFileOwned -ShortcutPath (Join-Path $effStart (Get-CampusUninstallShortcutName)) -RootPath $normRoot
        $startUninstOwned = [bool]$suChk.Owned
        $startUninstForeign = [bool]($suChk.Exists -and -not $suChk.Owned)
    }
    $hasOwnedSystemEntry = ($taskOwned -or $runOwned -or $uOwned -or $deskOwned -or $startOwned -or $startUninstOwned)

    if (-not $dirExists) {
        return [pscustomobject]@{
            CanUninstall = $true; BlockCode = ''; BlockReason = ''
            NormalizedRoot = $normRoot; DirectoryExists = $false; RootConfirmed = $true; OwnershipBasis = 'AlreadyRemoved'; ManifestStatus = 'Missing'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskName = $effTask; RunValueName = $effRun
            TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
            UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
            DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
            StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
            StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
        }
    }

    $eval = $null
    try {
        $eval = Get-CampusRootOwnershipEvaluation -NormalizedRoot $normRoot -HasOwnedSystemEntry $hasOwnedSystemEntry -AllowEmptyDedicatedRoot
    } catch {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'ACCESS_DENIED_OR_ELEVATED'
            BlockReason = ('无法访问卸载目标目录（拒绝访问）：' + $normRoot + '。请确认当前用户对该目录拥有读取与修改权限后重试。')
            NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = $false; OwnershipBasis = 'AccessDenied'; ManifestStatus = 'N/A'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
            UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
            DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
            StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
            StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
        }
    }

    $manRead = $eval.ManifestRead
    $topEntries = @($eval.TopEntries)
    if ($eval.Status -eq 'ForeignOwner') {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'OWNERSHIP_CONFLICT'
            BlockReason = ('目标目录（' + $normRoot + '）由本机其他 Windows 用户安装所有，为保护其他账户数据安全已拒绝卸载。')
            NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = $false; OwnershipBasis = 'ForeignOwner'; ManifestStatus = 'OwnerSidMismatch'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
            UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
            DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
            StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
            StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
        }
    }
    if ($eval.Status -eq 'ReparsePoint') {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'ACCESS_DENIED_OR_ELEVATED'
            BlockReason = ('目标目录归属清单文件为符号链接或重解析点，已拒绝卸载：' + (Join-Path $normRoot 'install-manifest.json'))
            NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = $false; OwnershipBasis = 'ReparsePoint'; ManifestStatus = 'ReparsePoint'
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
            UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
            DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
            StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
            StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
        }
    }

    $manStatus = if (-not $manRead.Exists) { 'Missing' } elseif ($manRead.Valid) { 'Valid' } else { ('Anomalous:' + $manRead.Reason) }
    $appVer = if ($manRead.Valid -and $null -ne $manRead.Manifest) { [string]$manRead.Manifest.appVersion } else { Get-CampusAppVersion }

    $credPath = Join-Path $normRoot 'credential.xml'
    $hasCred = [bool]$eval.HasCred
    $acctCount = 0
    $defUser = ''
    if ($hasCred) {
        try {
            $cObj = Import-Clixml -LiteralPath $credPath -ErrorAction Stop
            $acctCount = 1
            $defUser = ([string]$cObj.UserName).Trim()
            if ($null -ne $cObj.PSObject.Properties['CampusAccounts'] -and -not [string]::IsNullOrWhiteSpace([string]$cObj.CampusAccounts)) {
                $extra = ([string]$cObj.CampusAccounts) | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ($null -ne $extra -and $null -ne $extra.PSObject.Properties['entries'] -and $extra.entries -is [array]) {
                    $acctCount += @($extra.entries).Count
                }
            }
        } catch { }
    }
    $dot1xCredPath = Join-Path $normRoot 'dot1x-credential.xml'
    if (Test-CampusManagedRelativeFileOwned -NormalizedRoot $normRoot -RelativePath 'dot1x-credential.xml' -ManifestRead $manRead) {
        try {
            $dObj = Import-Clixml -LiteralPath $dot1xCredPath -ErrorAction Stop
            $acctCount += 1
            if ($null -ne $dObj.PSObject.Properties['CampusAccounts'] -and -not [string]::IsNullOrWhiteSpace([string]$dObj.CampusAccounts)) {
                $dExtra = ([string]$dObj.CampusAccounts) | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ($null -ne $dExtra -and $null -ne $dExtra.PSObject.Properties['entries'] -and $dExtra.entries -is [array]) {
                    $acctCount += @($dExtra.entries).Count
                }
            }
        } catch { }
    }
    $hasWifi = [bool]$eval.HasWifi
    $hasCfg = [bool]$eval.HasConfig
    $ownedLogs = @($eval.OwnedLogs)
    $ownedBackups = @()
    $hasOwnedCache = $false
    try {
        foreach ($subCheck in @(Get-CampusAllowedManagedSubdirectories)) {
            $subFull = Join-Path $normRoot $subCheck
            if ([IO.Directory]::Exists($subFull) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $subFull))) {
                $null = Get-CampusChildItemsStrict -LiteralPath $subFull
            }
        }
        $ownedBackups = @(Get-CampusChildItemsStrict -LiteralPath $normRoot -Directory -Filter 'campus-backup-*' | Where-Object {
            (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) -and (Test-CampusBackupDirectoryOwned -DirectoryPath $_.FullName).Owned
        })
        foreach ($ob in $ownedBackups) {
            $null = Get-CampusVerifiedBackupFilesForDirectory -BackupDirectory $ob.FullName
        }
        $cacheDir = Join-Path $normRoot 'cache'
        if ([IO.Directory]::Exists($cacheDir) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $cacheDir))) {
            $wvProfileDirs = @(Get-CampusChildItemsStrict -LiteralPath $cacheDir -Directory)
            $matchedWvCount = 0
            foreach ($wvd in $wvProfileDirs) {
                if (($wvd.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                    if (Test-CampusWebView2ProfileDirectoryOwned -ProfileDirectoryPath $wvd.FullName) {
                        $matchedWvCount++
                    }
                }
            }
            $hasOwnedCache = ($matchedWvCount -gt 0)
        }
    } catch {
        $subCode = Get-CampusInstallErrorCode $_
        if ([string]::IsNullOrWhiteSpace($subCode)) { $subCode = 'ACCESS_DENIED_OR_ELEVATED' }
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = $subCode; BlockReason = $_.Exception.Message
            NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = [bool]$eval.Confirmed; OwnershipBasis = [string]$eval.Basis; ManifestStatus = $manStatus
            AppVersion = $appVer; HasSavedCredential = $hasCred; AccountCount = $acctCount; DefaultUserName = $defUser
            HasWifiTarget = $hasWifi; HasConfig = $hasCfg; LogFileCount = $ownedLogs.Count; BackupDirectoryCount = 0
            HasCache = $false; RunningProcessCount = 0
            TaskName = $effTask; RunValueName = $effRun
            TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
            UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
            DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
            StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
            StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
        }
    }

    $rootConfirmed = [bool]$eval.Confirmed
    $basis = [string]$eval.Basis

    if (-not $rootConfirmed -and $topEntries.Count -gt 0) {
        return [pscustomobject]@{
            CanUninstall = $false; BlockCode = 'OWNERSHIP_CONFLICT'
            BlockReason = ('目标目录“' + $normRoot + '”无法确认为 AHU 校园网助手的安装目录（未检测到有效的归属清单、经核验的程序特征或系统入口登记），为防止误删无关文件已拒绝卸载。')
            NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = $false; OwnershipBasis = 'UnownedConflict'; ManifestStatus = $manStatus
            AppVersion = ''; HasSavedCredential = $false; AccountCount = 0; DefaultUserName = ''; HasWifiTarget = $false; HasConfig = $false
            LogFileCount = 0; BackupDirectoryCount = 0; HasCache = $false; RunningProcessCount = 0
            TaskName = $effTask; RunValueName = $effRun
            TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
            UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
            DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
            StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
            StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
        }
    }

    $runningCount = 0
    if ($rootConfirmed) {
        try {
            $pscan = Get-CampusOwnedProcesses -RootPath $normRoot
            $wvCnt = if ($null -ne $pscan.PSObject.Properties['WebView2Count']) { [int]$pscan.WebView2Count } else { 0 }
            $runningCount = [int]$pscan.TotalCount + $wvCnt
        } catch {
            $pCode = Get-CampusInstallErrorCode $_
            if ([string]::IsNullOrWhiteSpace($pCode)) { $pCode = 'ACCESS_DENIED_OR_ELEVATED' }
            return [pscustomobject]@{
                CanUninstall = $false; BlockCode = $pCode; BlockReason = $_.Exception.Message
                NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = $rootConfirmed; OwnershipBasis = $basis; ManifestStatus = $manStatus
                AppVersion = $appVer; HasSavedCredential = $hasCred; AccountCount = $acctCount; DefaultUserName = $defUser
                HasWifiTarget = $hasWifi; HasConfig = $hasCfg; LogFileCount = $ownedLogs.Count; BackupDirectoryCount = $ownedBackups.Count
                HasCache = $hasOwnedCache; RunningProcessCount = 0
                TaskName = $effTask; RunValueName = $effRun
                TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
                UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
                DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
                StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
                StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
            }
        }
    }

    return [pscustomobject]@{
        CanUninstall = $true; BlockCode = ''; BlockReason = ''
        NormalizedRoot = $normRoot; DirectoryExists = $true; RootConfirmed = $rootConfirmed; OwnershipBasis = $basis; ManifestStatus = $manStatus
        AppVersion = $appVer; HasSavedCredential = $hasCred; AccountCount = $acctCount; DefaultUserName = $defUser
        HasWifiTarget = $hasWifi; HasConfig = $hasCfg; LogFileCount = $ownedLogs.Count; BackupDirectoryCount = $ownedBackups.Count
        HasCache = $hasOwnedCache; RunningProcessCount = $runningCount
        TaskName = $effTask; RunValueName = $effRun
        TaskOwned = $taskOwned; TaskForeign = $taskForeign; RunOwned = $runOwned; RunForeign = $runForeign
        UninstallRegOwned = $uOwned; UninstallRegForeign = $uForeign
        DesktopShortcutOwned = $deskOwned; DesktopShortcutForeign = $deskForeign
        StartMenuShortcutOwned = $startOwned; StartMenuShortcutForeign = $startForeign
        StartMenuUninstallOwned = $startUninstOwned; StartMenuUninstallForeign = $startUninstForeign
    }
}

function Uninstall-CampusAutoLogin {
    [CmdletBinding()]
    param(
        [string]$RootPath = (Join-Path $env:LOCALAPPDATA 'CampusAutoLogin'),
        [string]$TaskName = 'CampusAutoLogin',
        [string]$RunValueName = 'CampusAutoLoginTray',
        [string]$UninstallKeyName = 'AHUCampusHelper',
        [string]$DesktopDirectory = '',
        [string]$StartMenuDirectory = '',
        [switch]$NoShortcuts,
        [switch]$RemoveLogs,
        [switch]$KeepLogs,
        [switch]$KeepAccountAndSettings,
        [switch]$Complete,
        [Alias('RemoveTask')][switch]$RegisterTask,
        [switch]$RemoveUninstallEntry,
        [switch]$NoUninstallEntry,
        [switch]$PreserveUnownedSystemEntries,
        [switch]$SkipUninstallCmd,
        [switch]$SkipCampusSetupExe,
        [switch]$PassThru,
        [int]$FileLockTimeoutMs = 3000,
        [int]$InstallMutexWaitMs = 3000,
        [scriptblock]$ProgressCallback = $null
    )

    if ($RemoveUninstallEntry -and $NoUninstallEntry) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message '不能同时指定 -RemoveUninstallEntry 与 -NoUninstallEntry。')
    }
    if ($Complete -and $KeepAccountAndSettings) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message '不能同时指定 -Complete（完整彻底卸载）与 -KeepAccountAndSettings（保留账号与设置）。')
    }
    if ($Complete -and $KeepLogs) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message '不能同时指定 -Complete（完整彻底卸载）与 -KeepLogs（保留日志）。')
    }
    if ($RemoveLogs -and $KeepLogs) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message '不能同时指定 -RemoveLogs 与 -KeepLogs。')
    }

    $effectiveRemoveLogs = ([bool]$RemoveLogs -or [bool]$Complete) -and (-not [bool]$KeepLogs)
    $effectiveKeepAccountAndSettings = [bool]$KeepAccountAndSettings

    $syntaxCheck = Test-CampusRawPathSyntaxSafe -RawPath $RootPath
    if (-not $syntaxCheck.Safe) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('卸载目录路径无效：' + $syntaxCheck.Reason))
    }
    $normRoot = Resolve-CampusNormalizedPath $syntaxCheck.Expanded
    if ([string]::IsNullOrWhiteSpace($normRoot)) {
        throw (New-CampusInstallException -Code 'INVALID_PARAMETER_OR_CONFLICT' -Message ('卸载目录路径无效：' + $RootPath))
    }

    $installMutexName = Get-CampusUserRootScopedKernelName -Component 'Install' -NormalizedRoot $normRoot
    $installMutex = New-CampusCurrentUserMutex -Name $installMutexName
    $mutexLocked = $false
    try {
        try { $mutexLocked = $installMutex.WaitOne([Math]::Max(0, $InstallMutexWaitMs)) }
        catch [Threading.AbandonedMutexException] { $mutexLocked = $true }
        if (-not $mutexLocked) {
            throw (New-CampusInstallException -Code 'INSTALL_CONCURRENT_BUSY' -Message ('检测到当前安装目录（' + $normRoot + '）正在执行另一项安装、升级或卸载操作。请等待其完成后再重试。'))
        }

        Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 10 -StageMessage ('正在执行只读安全预检与归属核验：' + $normRoot) -AllowCancel $true

        $preservedEntries = [Collections.Generic.List[string]]::new()
        $residualItems = [Collections.Generic.List[object]]::new()
        $taskStatus = 'NotRequested'
        $runStatus = 'Missing'
        $uninstallRegStatus = 'NotRequested'
        $deskStatus = 'Skipped'
        $startAppStatus = 'Skipped'
        $startUninstStatus = 'Skipped'

        # --- Phase 1: Complete Read-Only Pre-Flight BEFORE stopping processes or removing anything ---
        $inspectParams = @{
            RootPath = $normRoot
            TaskName = $TaskName
            RunValueName = $RunValueName
            UninstallKeyName = $UninstallKeyName
        }
        if ($PSBoundParameters.ContainsKey('DesktopDirectory')) { $inspectParams['DesktopDirectory'] = $DesktopDirectory }
        if ($PSBoundParameters.ContainsKey('StartMenuDirectory')) { $inspectParams['StartMenuDirectory'] = $StartMenuDirectory }
        $inspection = Get-CampusUninstallInspection @inspectParams
        if (-not $inspection.CanUninstall) {
            throw (New-CampusInstallException -Code $inspection.BlockCode -Message $inspection.BlockReason)
        }

        $ownership = $null
        if ($RegisterTask) {
            $ownership = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath '\'
            if ($ownership.Exists -and -not $ownership.Owned) {
                if (-not $PreserveUnownedSystemEntries) {
                    throw (New-CampusInstallException -Code 'OWNERSHIP_CONFLICT' -Message ('计划任务“' + $TaskName + '”已存在，但其所属用户、任务路径、解释器或参数不属于当前安装目录（' + $normRoot + '），为防止半途误改系统任务已中止卸载。'))
                }
                $taskStatus = 'PreservedUnowned'
                $preservedEntries.Add(('计划任务“\' + $TaskName + '”不属于当前安装目录（' + $normRoot + '）或无法确认归属，已安全保留。'))
            }
        }

        if ($inspection.ManifestStatus -like 'Anomalous:*') {
            $preservedEntries.Add(('检测到归属清单异常（' + $inspection.ManifestStatus + '），已自动拒绝信任该清单条目，仅按本程序内置受控白名单与独立归属证据执行安全清理。'))
        }

        # --- Phase 2: Ordered Process Stop & WebView2 Child Process Drain ---
        $dirExistsNow = [IO.Directory]::Exists($normRoot)
        if ($dirExistsNow -and $inspection.RootConfirmed) {
            Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 28 -StageMessage '正在有序停止托盘、后台服务与认证辅助子进程...' -AllowCancel $true
            $null = Stop-CampusOwnedProcesses -RootPath $normRoot
        }

        # --- Phase 3: Build Exact Verified Deletion Plan, Record Handle-Bound Identity Snapshots & Pre-Check Locks/Permissions ---
        $primaryDeleteFiles = [Collections.Generic.List[string]]::new()
        $deferredUninstallerFiles = [Collections.Generic.List[string]]::new()
        $unownedSameNamePaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $verifiedDirSnapshots = [Collections.Generic.List[object]]::new()
        $fileIdentitySnapshots = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        $canonicalRoot = $normRoot

        $targetDesk = ''
        $targetStart = ''
        if (-not $NoShortcuts) {
            $explicitDirs = $PSBoundParameters.ContainsKey('DesktopDirectory') -or $PSBoundParameters.ContainsKey('StartMenuDirectory')
            $targetDesk = if ($explicitDirs) { $DesktopDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind Desktop }
            $targetStart = if ($explicitDirs) { $StartMenuDirectory } else { Resolve-CampusDefaultShortcutDirectory -Kind StartMenu }
        }
        $oldShortcut = Get-CampusStartupShortcutPath

        $retainedRelSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($effectiveKeepAccountAndSettings) {
            foreach ($kr in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json')) { [void]$retainedRelSet.Add($kr) }
        }
        $deferredOrder = @('CampusSetup.exe', '卸载.cmd', 'Runtime.ps1', 'CampusInstall.psm1', 'Uninstall-Release.ps1', 'install-manifest.json')
        $deferredRelSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($dr in $deferredOrder) { [void]$deferredRelSet.Add($dr) }
        $deferredMatchedMap = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)

        if ($dirExistsNow -and $inspection.RootConfirmed) {
            Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 45 -StageMessage '正在逐文件核验内容归属、对象身份、占用句柄与删除权限...' -AllowCancel $true
            $rootDirSnap = Get-CampusDirectoryIdentitySnapshot -DirectoryPath $normRoot
            if ($null -ne $rootDirSnap) {
                $canonicalRoot = [string]$rootDirSnap.CanonicalPath
                $verifiedDirSnapshots.Add($rootDirSnap)
            }
            foreach ($mSub in @(Get-CampusAllowedManagedSubdirectories)) {
                $mSubFull = Join-Path $normRoot $mSub
                if ([IO.Directory]::Exists($mSubFull)) {
                    $subSnap = Get-CampusDirectoryIdentitySnapshot -DirectoryPath $mSubFull
                    if ($null -ne $subSnap) { $verifiedDirSnapshots.Add($subSnap) }
                }
            }

            $manReadPhase3 = Read-CampusInstallManifest -RootPath $normRoot

            foreach ($relative in @(Get-CampusAllowedManagedRelativeFiles)) {
                if ($SkipUninstallCmd -and $relative -eq '卸载.cmd') { continue }
                if ($SkipCampusSetupExe -and [string]::Equals($relative, 'CampusSetup.exe', [StringComparison]::OrdinalIgnoreCase)) { continue }
                $fullTarget = Assert-CampusRelativeTargetNoReparseOrEscape -NormalizedRoot $normRoot -RelativePath $relative
                if ([IO.Directory]::Exists($fullTarget)) {
                    throw (New-CampusInstallException -Code 'PROCESS_OR_FILE_IN_USE' -Message ('受管程序文件路径被同名文件夹占用，为避免误删已中止卸载：' + $fullTarget))
                }
                if ([IO.File]::Exists($fullTarget)) {
                    $unreadableByLockOrAcl = $false
                    if (-not (Test-CampusItemIsReparsePoint -LiteralPath $fullTarget)) {
                        try {
                            $probeStream = [IO.File]::Open($fullTarget, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                            $probeStream.Dispose()
                        } catch {
                            $unreadableByLockOrAcl = $true
                        }
                    }
                    if (-not $unreadableByLockOrAcl) {
                        $fileVerifiedOwned = Test-CampusManagedRelativeFileOwned -NormalizedRoot $normRoot -RelativePath $relative -ManifestRead $manReadPhase3
                        if (-not $fileVerifiedOwned) {
                            [void]$unownedSameNamePaths.Add($fullTarget)
                            continue
                        }
                        if ($retainedRelSet.Contains($relative)) { continue }
                        $fSnap = Get-CampusFileIdentitySnapshot -FilePath $fullTarget -ExpectedCanonicalRoot $canonicalRoot
                        if ($null -ne $fSnap) { $fileIdentitySnapshots[$fullTarget] = $fSnap }
                    } else {
                        if ($retainedRelSet.Contains($relative)) {
                            [void]$unownedSameNamePaths.Add($fullTarget)
                            continue
                        }
                    }
                    if ($deferredRelSet.Contains($relative)) {
                        $deferredMatchedMap[$relative] = $fullTarget
                    } else {
                        $primaryDeleteFiles.Add($fullTarget)
                    }
                }
            }
            foreach ($dRel in $deferredOrder) {
                if ($deferredMatchedMap.ContainsKey($dRel)) {
                    $deferredUninstallerFiles.Add($deferredMatchedMap[$dRel])
                }
            }

            # Confirmed owned temp files in $normRoot and managed subdirs
            $tempScanDirs = @($normRoot) + @(@(Get-CampusAllowedManagedSubdirectories) | Where-Object { $_ -ne 'cache' } | ForEach-Object { Join-Path $normRoot $_ })
            foreach ($td in $tempScanDirs) {
                if (-not [IO.Directory]::Exists($td) -or (Test-CampusItemIsReparsePoint -LiteralPath $td)) { continue }
                foreach ($candF in @(Get-CampusChildItemsStrict -LiteralPath $td -File)) {
                    if (Test-CampusTempFileOwned -FilePath $candF.FullName -IncludeSensitiveDataTemps $true) {
                        if (-not $primaryDeleteFiles.Contains($candF.FullName)) {
                            $primaryDeleteFiles.Add($candF.FullName)
                            $tSnap = Get-CampusFileIdentitySnapshot -FilePath $candF.FullName -ExpectedCanonicalRoot $canonicalRoot
                            if ($null -ne $tSnap) { $fileIdentitySnapshots[$candF.FullName] = $tSnap }
                        }
                    }
                }
            }

            # Confirmed owned Campus log files
            if ($effectiveRemoveLogs) {
                foreach ($candLog in @(Get-CampusChildItemsStrict -LiteralPath $normRoot -File)) {
                    $logLockedOrAcl = $false
                    if ($candLog.Name -imatch '^campus(-(?:worker|startup|auth|tray|install|activity))?\.log(?:\.1|\.20\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))?$' -and
                        (-not (Test-CampusItemIsReparsePoint -LiteralPath $candLog.FullName))) {
                        try {
                            $lStream = [IO.File]::Open($candLog.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                            $lStream.Dispose()
                        } catch {
                            $logLockedOrAcl = $true
                        }
                    }
                    if ($logLockedOrAcl -or (Test-CampusLogFileOwned -FilePath $candLog.FullName)) {
                        if (-not $primaryDeleteFiles.Contains($candLog.FullName)) {
                            $primaryDeleteFiles.Add($candLog.FullName)
                            if (-not $logLockedOrAcl) {
                                $lSnap = Get-CampusFileIdentitySnapshot -FilePath $candLog.FullName -ExpectedCanonicalRoot $canonicalRoot
                                if ($null -ne $lSnap) { $fileIdentitySnapshots[$candLog.FullName] = $lSnap }
                            }
                        }
                    }
                }
            }

            # Confirmed owned files inside verified campus-backup-* directories
            foreach ($candBak in @(Get-CampusChildItemsStrict -LiteralPath $normRoot -Directory -Filter 'campus-backup-*')) {
                if (($candBak.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                $bakPlan = Get-CampusVerifiedBackupFilesForDirectory -BackupDirectory $candBak.FullName
                if ($bakPlan.Owned) {
                    $bSnap = Get-CampusDirectoryIdentitySnapshot -DirectoryPath $candBak.FullName
                    if ($null -ne $bSnap) { $verifiedDirSnapshots.Add($bSnap) }
                    foreach ($bf in @($bakPlan.Files)) {
                        if (-not $primaryDeleteFiles.Contains($bf)) {
                            $primaryDeleteFiles.Add($bf)
                            $bfSnap = Get-CampusFileIdentitySnapshot -FilePath $bf -ExpectedCanonicalRoot $canonicalRoot
                            if ($null -ne $bfSnap) { $fileIdentitySnapshots[$bf] = $bfSnap }
                        }
                    }
                }
            }

            # Confirmed WebView2 user-data files inside verified cache\w-* and cache\AHU-Web-* profiles
            # Keep cache file deletions in Invoke-CampusVerifiedCacheCleanup so .campus-webview2-session.json stays on disk until EBWebView is cleaned!
            $cachePrecheckFiles = [Collections.Generic.List[string]]::new()
            $cacheDirCheck = Join-Path $normRoot 'cache'
            if ([IO.Directory]::Exists($cacheDirCheck) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $cacheDirCheck))) {
                foreach ($wvDir in @(Get-CampusChildItemsStrict -LiteralPath $cacheDirCheck -Directory)) {
                    if (($wvDir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $wvPlanP3 = Get-CampusWebView2ProfileCleanupPlan -ProfileDirectoryPath $wvDir.FullName
                    if ($wvPlanP3.Owned) {
                        $wvDirSnap = Get-CampusDirectoryIdentitySnapshot -DirectoryPath $wvDir.FullName
                        if ($null -ne $wvDirSnap) { $verifiedDirSnapshots.Add($wvDirSnap) }
                        foreach ($wvf in @($wvPlanP3.Files)) {
                            if (-not $cachePrecheckFiles.Contains($wvf)) {
                                $cachePrecheckFiles.Add($wvf)
                                $wvfSnap = Get-CampusFileIdentitySnapshot -FilePath $wvf -ExpectedCanonicalRoot $canonicalRoot
                                if ($null -ne $wvfSnap) { $fileIdentitySnapshots[$wvf] = $wvfSnap }
                            }
                        }
                    }
                }
            }

            $allLockCheckFiles = [Collections.Generic.List[string]]::new()
            foreach ($pf in $primaryDeleteFiles) { $allLockCheckFiles.Add($pf) }
            foreach ($cf in $cachePrecheckFiles) { $allLockCheckFiles.Add($cf) }
            foreach ($df in $deferredUninstallerFiles) { $allLockCheckFiles.Add($df) }

            # Also pre-check owned shortcuts before deleting anything!
            if (-not [string]::IsNullOrWhiteSpace($oldShortcut) -and [IO.File]::Exists($oldShortcut) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $oldShortcut))) {
                $shellPre = New-Object -ComObject WScript.Shell
                try {
                    $scPre = $shellPre.CreateShortcut($oldShortcut)
                    if (Test-CampusShortcutOwned $scPre $normRoot) { $allLockCheckFiles.Add($oldShortcut) }
                } catch { } finally {
                    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shellPre)
                }
            }
            if (-not $NoShortcuts) {
                if (-not [string]::IsNullOrWhiteSpace($targetDesk)) {
                    $dLnkPre = Join-Path $targetDesk (Get-CampusAppShortcutName)
                    if ((Test-CampusAppShortcutFileOwned -ShortcutPath $dLnkPre -RootPath $normRoot).Owned) {
                        $allLockCheckFiles.Add($dLnkPre)
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($targetStart)) {
                    $sLnkPre = Join-Path $targetStart (Get-CampusAppShortcutName)
                    if ((Test-CampusAppShortcutFileOwned -ShortcutPath $sLnkPre -RootPath $normRoot).Owned) {
                        $allLockCheckFiles.Add($sLnkPre)
                    }
                    $suLnkPre = Join-Path $targetStart (Get-CampusUninstallShortcutName)
                    if ((Test-CampusUninstallShortcutFileOwned -ShortcutPath $suLnkPre -RootPath $normRoot).Owned) {
                        $allLockCheckFiles.Add($suLnkPre)
                    }
                }
            }

            Test-CampusUninstallFilesDeletable -FilePaths $allLockCheckFiles.ToArray() -TimeoutMs $FileLockTimeoutMs
        }

        # --- Phase 4A: Handle-Bound Verified Cleanup of Primary Payload, Cache & Backups ---
        $deletedFileCount = 0
        $cleanedBackupCount = 0
        $cleanedCache = $false

        if ($dirExistsNow -and $inspection.RootConfirmed) {
            Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 65 -StageMessage '正在清理已确认归属的程序组件、缓存、备份与运行数据...' -AllowCancel $false

            # Re-verify entire recorded directory tree identity immediately after callback before deleting a single file!
            Assert-CampusDirectorySnapshotsUnchanged -ExpectedCanonicalRoot $canonicalRoot -DirectorySnapshots $verifiedDirSnapshots.ToArray()

            foreach ($pf in $primaryDeleteFiles) {
                $pfSnap = if ($fileIdentitySnapshots.ContainsKey($pf)) { $fileIdentitySnapshots[$pf] } else { $null }
                $delRes = Remove-CampusVerifiedFileBound -FilePath $pf -ExpectedCanonicalRoot $canonicalRoot -Snapshot $pfSnap
                if ($delRes.Deleted) {
                    $deletedFileCount++
                } elseif ($delRes.Status -eq 'IdentityOrContentChanged') {
                    [void]$unownedSameNamePaths.Add($pf)
                }
            }

            $cleanedCache = Invoke-CampusVerifiedCacheCleanup -NormalizedRoot $normRoot -CanonicalRoot $canonicalRoot -PreservedNotices $preservedEntries -FileIdentitySnapshots $fileIdentitySnapshots -UnownedSameNamePaths $unownedSameNamePaths
            $cleanedBackupCount = Invoke-CampusVerifiedBackupsCleanup -NormalizedRoot $normRoot -CanonicalRoot $canonicalRoot -PreservedNotices $preservedEntries -FileIdentitySnapshots $fileIdentitySnapshots -UnownedSameNamePaths $unownedSameNamePaths

            $uFaultHook = $script:CampusTestHooks['UninstallFaultHook']
            if ($null -ne $uFaultHook) {
                & $uFaultHook $normRoot
            }
            $envUFault = [Environment]::GetEnvironmentVariable('CAMPUS_UNINSTALL_MOCK_FAULT_STAGE')
            if ([string]::Equals($envUFault, 'MidUninstall', [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-CampusInstallException -Code 'UNINSTALL_FAILED' -Message '模拟卸载中途故障（MidUninstall）：卸载脚本与系统卸载入口均已保留，可直接重新运行卸载完成清理。')
            }
        }

        # --- Phase 4B: Live-Verified Removal of Task, Run & App Shortcuts BEFORE Deleting Deferred Uninstaller Entrypoints! ---
        Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 84 -StageMessage '正在核验并移除当前实例的系统任务、自启项、快捷方式与应用注册...' -AllowCancel $false

        if ($RegisterTask -and $null -ne $ownership) {
            $liveTaskOwn = Test-CampusTaskOwned -TaskName $TaskName -ExpectedRoot $normRoot -TaskPath '\'
            if (-not $liveTaskOwn.Exists) {
                $taskStatus = 'Missing'
            } elseif ($liveTaskOwn.Owned) {
                Invoke-CampusTaskUnregister -TaskName $TaskName -TaskPath '\'
                $taskStatus = 'Removed'
            } else {
                $taskStatus = 'PreservedUnowned'
                $preservedEntries.Add(('计划任务“\' + $TaskName + '”在卸载期间已被修改为其他目标或无法确认归属，已按零误删原则安全保留。'))
            }
        }

        $curRun = Invoke-CampusRunValueGet -RunValueName $RunValueName
        if ($curRun.Exists) {
            if (Test-CampusRunValueOwned $curRun.Value $normRoot) {
                Invoke-CampusRunValueRemove -RunValueName $RunValueName
                $runStatus = 'Removed'
            } else {
                $runStatus = 'PreservedUnowned'
                $preservedEntries.Add(('Windows 登录自启动项“' + $RunValueName + '”指向其他路径或无法确认归属，已安全保留。'))
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($oldShortcut) -and [IO.File]::Exists($oldShortcut) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $oldShortcut))) {
            $startupOwnedNow = $false
            $shell = New-Object -ComObject WScript.Shell
            try {
                $shortcut = $shell.CreateShortcut($oldShortcut)
                $startupOwnedNow = [bool](Test-CampusShortcutOwned $shortcut $normRoot)
            } finally {
                [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
            }
            if ($startupOwnedNow) {
                $null = Remove-CampusVerifiedFileStrict -FilePath $oldShortcut
            }
        }

        if (-not $NoShortcuts) {
            if (-not [string]::IsNullOrWhiteSpace($targetDesk)) {
                $deskStatus = Remove-CampusAppShortcutIfOwned -Directory $targetDesk -RootPath $normRoot
                if ($deskStatus -eq 'PreservedUnowned') {
                    $preservedEntries.Add(('桌面快捷方式“' + (Join-Path $targetDesk (Get-CampusAppShortcutName)) + '”不属于当前安装目录或已被外部修改，已安全保留。'))
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($targetStart)) {
                $startAppStatus = Remove-CampusAppShortcutIfOwned -Directory $targetStart -RootPath $normRoot
                if ($startAppStatus -eq 'PreservedUnowned') {
                    $preservedEntries.Add(('开始菜单快捷方式“' + (Join-Path $targetStart (Get-CampusAppShortcutName)) + '”不属于当前安装目录或已被外部修改，已安全保留。'))
                }
            }
        }

        # --- Phase 4C: Atomic Final Self-Commit of Deferred Uninstaller Files, StartMenu Uninstall Shortcut & Uninstall Registry ---
        $effectiveRemoveUninstall = $false
        if (-not $NoUninstallEntry) {
            if ($RemoveUninstallEntry -or $Complete) {
                $effectiveRemoveUninstall = $true
            } elseif ((-not [string]::IsNullOrWhiteSpace((Get-CampusMockStateDir))) -or
                      ($null -ne $script:CampusTestHooks['UninstallRegistryProvider']) -or
                      (-not $PSBoundParameters.ContainsKey('DesktopDirectory') -and -not $PSBoundParameters.ContainsKey('StartMenuDirectory') -and -not $NoShortcuts)) {
                $effectiveRemoveUninstall = $true
            }
        }

        $finalLockTargets = [Collections.Generic.List[string]]::new()
        if ($dirExistsNow -and $inspection.RootConfirmed) {
            foreach ($df in $deferredUninstallerFiles) { $finalLockTargets.Add($df) }
        }
        $startUninstLnkPath = ''
        $startUninstBackupBytes = $null
        if (-not $NoShortcuts -and -not [string]::IsNullOrWhiteSpace($targetStart)) {
            $candSuLnk = Join-Path $targetStart (Get-CampusUninstallShortcutName)
            $suInfo = Test-CampusUninstallShortcutFileOwned -ShortcutPath $candSuLnk -RootPath $normRoot
            if ($suInfo.Exists) {
                if ($suInfo.Owned) {
                    $startUninstLnkPath = $candSuLnk
                    $finalLockTargets.Add($candSuLnk)
                } else {
                    $startUninstStatus = 'PreservedUnowned'
                    $preservedEntries.Add(('开始菜单卸载入口“' + $candSuLnk + '”不属于当前安装目录或无法确认归属，已安全保留。'))
                }
            } else {
                $startUninstStatus = 'Missing'
            }
        }

        if ($finalLockTargets.Count -gt 0) {
            Test-CampusUninstallFilesDeletable -FilePaths $finalLockTargets.ToArray() -TimeoutMs ([Math]::Min(500, [Math]::Max(150, $FileLockTimeoutMs)))
        }
        if ($dirExistsNow -and $inspection.RootConfirmed -and $verifiedDirSnapshots.Count -gt 0) {
            Assert-CampusDirectorySnapshotsUnchanged -ExpectedCanonicalRoot $canonicalRoot -DirectorySnapshots @($verifiedDirSnapshots[0])
        }

        $deferredSnapshots = [Collections.Generic.List[object]]::new()
        if ($dirExistsNow -and $inspection.RootConfirmed) {
            foreach ($dfPath in $deferredUninstallerFiles) {
                if ([IO.File]::Exists($dfPath) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $dfPath))) {
                    $dfIdSnap = if ($fileIdentitySnapshots.ContainsKey($dfPath)) { $fileIdentitySnapshots[$dfPath] } else { $null }
                    $deferredSnapshots.Add([pscustomobject]@{
                        Path = $dfPath
                        Snapshot = $dfIdSnap
                        Bytes = [IO.File]::ReadAllBytes($dfPath)
                    })
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($startUninstLnkPath) -and [IO.File]::Exists($startUninstLnkPath)) {
            $startUninstBackupBytes = [IO.File]::ReadAllBytes($startUninstLnkPath)
        }
        $priorUninstRegSnap = if ($effectiveRemoveUninstall) { Invoke-CampusUninstallEntryGet -KeyName $UninstallKeyName } else { $null }
        $removedStartUninstLnk = $false
        $removedUninstReg = $false
        $deletedDeferred = [Collections.Generic.List[object]]::new()

        try {
            if (-not [string]::IsNullOrWhiteSpace($startUninstLnkPath)) {
                $startUninstStatus = Remove-CampusUninstallShortcutIfOwned -Directory $targetStart -RootPath $normRoot
                if ($startUninstStatus -eq 'Removed') {
                    $removedStartUninstLnk = $true
                } elseif ($startUninstStatus -eq 'PreservedUnowned') {
                    $preservedEntries.Add(('开始菜单卸载入口“' + $startUninstLnkPath + '”不属于当前安装目录或无法确认归属，已安全保留。'))
                }
            }

            foreach ($snap in $deferredSnapshots) {
                $dfDelRes = Remove-CampusVerifiedFileBound -FilePath $snap.Path -ExpectedCanonicalRoot $canonicalRoot -Snapshot $snap.Snapshot
                if ($dfDelRes.Deleted) {
                    $deletedDeferred.Add($snap)
                    $deletedFileCount++
                } elseif ($dfDelRes.Status -eq 'IdentityOrContentChanged') {
                    [void]$unownedSameNamePaths.Add($snap.Path)
                }
            }

            if ($effectiveRemoveUninstall) {
                $uninstallRegStatus = Remove-CampusUninstallRegistryIfOwned -RootPath $normRoot -KeyName $UninstallKeyName
                if ($uninstallRegStatus -eq 'Removed') {
                    $removedUninstReg = $true
                } elseif ($uninstallRegStatus -eq 'PreservedUnowned') {
                    $preservedEntries.Add(('Windows 已安装应用注册项“' + $UninstallKeyName + '”指向其他安装位置或无法确认归属，已安全保留。'))
                }
            }
        } catch {
            if ($removedUninstReg -and $null -ne $priorUninstRegSnap -and $priorUninstRegSnap.Exists -and $null -ne $priorUninstRegSnap.Properties) {
                try { Invoke-CampusUninstallEntrySet -KeyName $UninstallKeyName -Properties $priorUninstRegSnap.Properties } catch { }
            }
            if ($removedStartUninstLnk -and $null -ne $startUninstBackupBytes -and (-not [string]::IsNullOrWhiteSpace($startUninstLnkPath))) {
                try {
                    if (-not [IO.File]::Exists($startUninstLnkPath) -and (-not [IO.Directory]::Exists($startUninstLnkPath))) {
                        [IO.File]::WriteAllBytes($startUninstLnkPath, $startUninstBackupBytes)
                    }
                } catch { }
            }
            for ($ri = $deletedDeferred.Count - 1; $ri -ge 0; $ri--) {
                $restObj = $deletedDeferred[$ri]
                try {
                    if (-not [IO.File]::Exists($restObj.Path) -and (-not [IO.Directory]::Exists($restObj.Path))) {
                        [IO.File]::WriteAllBytes($restObj.Path, $restObj.Bytes)
                    }
                } catch { }
            }
            throw
        }
        if ($dirExistsNow -and $inspection.RootConfirmed) {
            foreach ($subdir in @(Get-CampusAllowedManagedSubdirectories)) {
                $subPath = Join-Path $normRoot $subdir
                if ([IO.Directory]::Exists($subPath) -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $subPath))) {
                    if (@(Get-CampusChildItemsStrict -LiteralPath $subPath).Count -eq 0) {
                        try { [IO.Directory]::Delete($subPath, $false) } catch { }
                    }
                }
            }
        }

        $removedRootDir = $false
        if ([IO.Directory]::Exists($normRoot)) {
            if (-not $inspection.RootConfirmed) {
                $preservedEntries.Add(('目录“' + $normRoot + '”无本程序归属记录，已保持原状未删除。'))
                $residualItems.Add([pscustomobject]@{
                    Path = $normRoot
                    Name = (Split-Path -Leaf $normRoot)
                    Category = 'UnconfirmedRoot'
                    Reason = '空目录无本程序安装归属记录，按零误删原则保留。'
                })
            } else {
                $remainingNow = @(Get-CampusChildItemsStrict -LiteralPath $normRoot)
                $onlySkippedWrappers = ($remainingNow.Count -gt 0)
                foreach ($riChk in $remainingNow) {
                    $isSkCmd = ($SkipUninstallCmd -and [string]::Equals($riChk.Name, '卸载.cmd', [StringComparison]::OrdinalIgnoreCase))
                    $isSkExe = ($SkipCampusSetupExe -and [string]::Equals($riChk.Name, 'CampusSetup.exe', [StringComparison]::OrdinalIgnoreCase))
                    if (-not ($isSkCmd -or $isSkExe)) { $onlySkippedWrappers = $false; break }
                }

                # Record DPAPI-sealed retention provenance on $normRoot NTFS stream when owned Campus files were intentionally retained
                $retainedOwnedNames = [Collections.Generic.List[string]]::new()
                foreach ($remCand in $remainingNow) {
                    if ($remCand.PSIsContainer -or $unownedSameNamePaths.Contains($remCand.FullName)) { continue }
                    if ($effectiveKeepAccountAndSettings -and ($remCand.Name -in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json'))) {
                        $retainedOwnedNames.Add($remCand.Name)
                    } elseif ((-not $effectiveRemoveLogs) -and (Test-CampusLogFileOwned -FilePath $remCand.FullName)) {
                        $retainedOwnedNames.Add($remCand.Name)
                    }
                }
                if ($retainedOwnedNames.Count -gt 0) {
                    $null = Write-CampusRetainedRootProvenance -NormalizedRoot $normRoot -RetainedFileNames $retainedOwnedNames.ToArray()
                }

                if (-not $SkipUninstallCmd -and -not $SkipCampusSetupExe -and $remainingNow.Count -eq 0) {
                    $protCheck = Test-CampusProtectedLocation -NormalizedPath $normRoot
                    if (-not $protCheck.Protected -and (-not (Test-CampusItemIsReparsePoint -LiteralPath $normRoot))) {
                        try {
                            [IO.Directory]::Delete($normRoot, $false)
                            $removedRootDir = (-not [IO.Directory]::Exists($normRoot))
                        } catch { }
                    }
                } elseif (-not $onlySkippedWrappers) {
                    foreach ($remItem in $remainingNow) {
                        if ($SkipUninstallCmd -and [string]::Equals($remItem.Name, '卸载.cmd', [StringComparison]::OrdinalIgnoreCase)) { continue }
                        if ($SkipCampusSetupExe -and [string]::Equals($remItem.Name, 'CampusSetup.exe', [StringComparison]::OrdinalIgnoreCase)) { continue }
                        $cat = 'UnownedPersonal'
                        $reason = '非本程序的个人文件或未知子目录，按归属保护原则安全保留。'
                        if (-not $remItem.PSIsContainer) {
                            if ($unownedSameNamePaths.Contains($remItem.FullName)) {
                                $cat = 'UnownedSameNameOrReplaced'
                                $reason = '同名文件内容或签名与本程序不一致（属于用户无关文件或已被外部替换），已按零误删原则安全保留。'
                                $preservedEntries.Add(('目录内检测到同名非本程序或已被替换的文件，已安全保留：' + $remItem.FullName))
                            } elseif ($effectiveKeepAccountAndSettings -and ($remItem.Name -in @('credential.xml', 'dot1x-credential.xml', 'wifi-target.bin', 'config.json'))) {
                                $cat = 'RetainedAccountOrConfig'
                                $reason = '按用户选择保留的账号凭据、加密 Wi-Fi 配置或个性化设置，供日后重装直接沿用。'
                            } elseif ((-not $effectiveRemoveLogs) -and (Test-CampusLogFileOwned -FilePath $remItem.FullName)) {
                                $cat = 'RetainedLog'
                                $reason = '按保留日志选项保留的运行与连接记录日志。'
                            } elseif ($remItem.Name -like '*.log*') {
                                $cat = 'UnownedDisguisedLog'
                                $reason = '文件名或内容不符合本程序日志规范，已作为用户无关文件安全保留。'
                                $preservedEntries.Add(('目录内检测到非本程序生成的日志文件，已安全保留：' + $remItem.FullName))
                            } else {
                                $preservedEntries.Add(('目录内检测到用户个人或未知文件，已安全保留：' + $remItem.FullName))
                            }
                        } else {
                            if ($remItem.Name -like 'campus-backup-*') {
                                $cat = 'PreservedBackupDir'
                                $reason = '名称非本程序备份目录或备份内混有用户个人文件（备份内敏感凭据已清除），已安全保留其余内容。'
                            } elseif ([string]::Equals($remItem.Name, 'cache', [StringComparison]::OrdinalIgnoreCase)) {
                                $cat = 'PreservedCacheDir'
                                $reason = '缓存目录内包含非本程序 WebView2 结构的其他文件，已安全保留。'
                            } elseif ($remItem.Name -in @('Tray', 'bin')) {
                                $cat = 'PreservedSubdirWithUnownedFile'
                                $reason = '子目录内存在同名非本程序、已被外部替换或用户放入的文件，已安全保留。'
                                $preservedEntries.Add(('子目录内检测到非本程序或已被外部替换的文件，已安全保留：' + $remItem.FullName))
                            } else {
                                $preservedEntries.Add(('目录内检测到非本程序的子文件夹，已安全保留：' + $remItem.FullName))
                            }
                        }
                        $residualItems.Add([pscustomobject]@{
                            Path = $remItem.FullName
                            Name = $remItem.Name
                            Category = $cat
                            Reason = $reason
                        })
                    }
                }
            }
        }

        Invoke-CampusInstallProgress -Callback $ProgressCallback -Percent 100 -StageMessage '安全卸载已完成。' -AllowCancel $false

        if ($PassThru) {
            return [pscustomobject]@{
                Uninstalled = $true
                RootPath = $normRoot
                AlreadyRemoved = (-not $dirExistsNow)
                OwnershipBasis = $inspection.OwnershipBasis
                ManifestStatus = $inspection.ManifestStatus
                KeptAccountAndSettings = $effectiveKeepAccountAndSettings
                KeptLogs = (-not $effectiveRemoveLogs)
                DeletedFileCount = $deletedFileCount
                CleanedBackupCount = $cleanedBackupCount
                CleanedCache = $cleanedCache
                RemovedEmptyRootDirectory = $removedRootDir
                TaskStatus = $taskStatus
                RunStatus = $runStatus
                UninstallRegistryStatus = $uninstallRegStatus
                DesktopShortcutStatus = $deskStatus
                StartMenuShortcutStatus = $startAppStatus
                StartMenuUninstallShortcutStatus = $startUninstStatus
                PreservedEntries = $preservedEntries.ToArray()
                ResidualItems = $residualItems.ToArray()
            }
        }
    } finally {
        if ($mutexLocked) {
            try { $installMutex.ReleaseMutex() } catch { }
        }
        $installMutex.Dispose()
    }
}

Export-ModuleMember -Function Install-CampusAutoLogin,Uninstall-CampusAutoLogin,Get-CampusUninstallInspection,Get-CampusUpgradeTargetPlan,Test-CampusManagedRelativeFileOwned,Test-CampusWebView2ProfileDirectoryOwned,Test-CampusConfigContentOwned,Test-CampusCredentialContentOwned,Test-CampusWifiTargetContentOwned,Test-CampusLogFileOwned,Test-CampusBackupDirectoryOwned,Set-CampusLoginTask,Test-CampusTaskOwned,Test-CampusTaskDefinition,Test-CampusTaskPrincipalOwned,Test-CampusTaskActionOwned,Test-CampusRunValueOwned,Test-CampusShortcutOwned,Get-CampusAppShortcutName,Test-CampusAppShortcutOwned,Test-CampusAppShortcutFileOwned,Set-CampusAppShortcut,Remove-CampusAppShortcutIfOwned,Get-CampusUninstallShortcutName,Get-CampusUninstallCommandSpec,Test-CampusUninstallShortcutOwned,Test-CampusUninstallShortcutFileOwned,Set-CampusUninstallShortcut,Remove-CampusUninstallShortcutIfOwned,Test-CampusUninstallRegistryOwned,Set-CampusUninstallRegistryEntry,Remove-CampusUninstallRegistryIfOwned,Get-CampusAppVersion,Get-CampusDedicatedFolderName,Get-CampusAllowedManagedRelativeFiles,Get-CampusAllowedManagedSubdirectories,Get-CampusInstallPathLengthBudget,Resolve-CampusInstallTargetPath,Test-CampusPathOverlap,Test-CampusPathHasReparsePoint,Test-CampusProtectedLocation,Test-CampusExistingRootOwned,Test-CampusDiskSpaceSufficient,Test-CampusInstallPathSafety,Test-CampusInstallManifest,Read-CampusInstallManifest,Write-CampusInstallManifest,Find-CampusExistingInstallations,Test-CampusPrerequisites,Get-CampusOwnedProcesses,Stop-CampusOwnedProcesses,Test-CampusTargetFilesWritable,Get-CampusPowerShellEntryScript,Split-CampusWindowsCommandLine,Set-CampusDirectoryAcl,Test-CampusDirectoryAclCompliant,Get-CampusInstallErrorCode,Set-CampusInstallTestHooks,Reset-CampusInstallTestHooks
