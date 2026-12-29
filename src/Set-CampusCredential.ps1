[CmdletBinding()]
param(
    [string]$UserName,
    [Security.SecureString]$Password,
    [string]$CredentialPath = (Join-Path $PSScriptRoot 'credential.xml'),
    [ValidateSet('Save','List','Read','Add','Edit','Default','Delete')][string]$Operation = 'Save',
    [string]$SelectedUser,
    [string]$ExpectedRevision,
    [switch]$MakeDefault
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Runtime.ps1')
Import-Module (Join-Path $PSScriptRoot 'CampusStorage.psm1') -ErrorAction Stop
$CredentialPath = [IO.Path]::GetFullPath($CredentialPath)
$directory = [IO.Path]::GetDirectoryName($CredentialPath)
$writing = $Operation -notin 'List','Read'
$lock = [Threading.Mutex]::new($false, 'Local\CampusAutoLogin-172-16-253-3')
$owned = $false
$temporary = $null
try {
    if ($writing) {
        try { $owned = $lock.WaitOne(1000) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw 'AccountBusy' }
    }
    $exists = [IO.File]::Exists($CredentialPath)
    $revision = if ($exists) { Get-CampusFileHash $CredentialPath } else { 'missing' }
    if ($ExpectedRevision -and $ExpectedRevision -cne $revision) { throw 'AccountChanged' }

    # The root PSCredential is always the default. Other passwords remain DPAPI
    # ciphertext even while listing accounts or using the default for login.
    $others = [Collections.Generic.List[object]]::new()
    $active = $null
    $version = $revision
    if ($exists) {
        $active = Import-Clixml -LiteralPath $CredentialPath
        if ($active -isnot [pscredential] -or [string]::IsNullOrWhiteSpace($active.UserName) -or !$active.Password.Length) {
            throw 'AccountUnreadable'
        }
        if ($active.PSObject.Properties['DefaultCredentialVersion']) {
            $version = $active.DefaultCredentialVersion
            if ($version -cnotmatch '^[0-9a-f]{64}$') { throw 'AccountUnreadable' }
        }
        if ($active.PSObject.Properties['CampusAccounts']) {
            $extra = $active.CampusAccounts | ConvertFrom-Json
            if ($extra.schema -ne 1 -or $extra.entries -isnot [array]) { throw 'AccountUnreadable' }
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            [void]$seen.Add($active.UserName)
            foreach ($item in $extra.entries) {
                if ($item.user -isnot [string] -or [string]::IsNullOrWhiteSpace($item.user) -or
                    !$seen.Add($item.user) -or $item.cipher -isnot [string] -or $item.cipher -notmatch '^[0-9a-f]+$') {
                    throw 'AccountUnreadable'
                }
                $others.Add($item)
            }
        }
        if ((Get-CampusFileHash $CredentialPath) -ne $revision) { throw 'AccountChanged' }
    }
    if ($Operation -eq 'List') {
        Write-Output $revision
        if ($exists) { Write-Output $active.UserName; foreach ($row in $others) { Write-Output $row.user } }
        return
    }
    $oldName = if ($exists) { $active.UserName } else { '' }
    $selectedDefault = $exists -and $SelectedUser -eq $oldName
    $selectedIndex = -1
    $duplicate = -1
    $UserName = ([string]$UserName).Trim()
    for ($i=0; $i -lt $others.Count; $i++) {
        if ($others[$i].user -eq $SelectedUser) { $selectedIndex = $i }
        if ($others[$i].user -eq $UserName) { $duplicate = $i }
    }
    if ($Operation -in 'Read','Edit','Default','Delete' -and !$selectedDefault -and $selectedIndex -lt 0) { throw 'AccountChanged' }
    if ($Operation -eq 'Read') {
        if ($selectedDefault) { return $active }
        $item = $others[$selectedIndex]
        return [pscredential]::new($item.user, (ConvertTo-SecureString -String $item.cipher))
    }
    $changedDefault = $false
    if ($Operation -eq 'Delete') {
        if ($selectedDefault) {
            if ($others.Count) { throw 'SelectAnotherDefault' }
            [IO.File]::Delete($CredentialPath)
            return 'CredentialDeleted'
        }
        $others.RemoveAt($selectedIndex)
    } elseif ($Operation -eq 'Default') {
        if ($selectedDefault) { return 'CredentialSaved' }
        $item = $others[$selectedIndex]
        $next = [pscredential]::new($item.user, (ConvertTo-SecureString -String $item.cipher))
        $others.RemoveAt($selectedIndex)
        $changedDefault = $true
    } else {
        if (!$UserName -or $UserName -match '[\x00-\x1f]' -or !$Password -or !$Password.Length) { throw 'AccountRequired' }
        if ($Operation -eq 'Save') {
            # Legacy command-line saves upsert the named account and select it.
            $selectedDefault = $exists -and $UserName -eq $oldName
            $selectedIndex = $duplicate
            $MakeDefault = $true
        } elseif (($UserName -eq $oldName -and ($Operation -eq 'Add' -or !$selectedDefault)) -or
            ($duplicate -ge 0 -and ($Operation -eq 'Add' -or $duplicate -ne $selectedIndex))) {
            throw 'AccountDuplicate'
        }
        $changedDefault = !$exists -or $MakeDefault -or ($Operation -eq 'Edit' -and $selectedDefault)
        if ($Operation -ne 'Add' -and $selectedIndex -ge 0) { $others.RemoveAt($selectedIndex) }
        if ($changedDefault) { $next = [pscredential]::new($UserName, $Password) }
        else { $others.Add([pscustomobject]@{ user=$UserName; cipher=(ConvertFrom-SecureString $Password) }) }
    }
    if ($changedDefault) {
        if ($exists -and !$selectedDefault) {
            $others.Add([pscustomobject]@{ user=$oldName; cipher=(ConvertFrom-SecureString $active.Password) })
        }
    } else {
        $next = [pscredential]::new($active.UserName, $active.Password)
        # Adding/editing a secondary account must not lift a prior rejection.
        $next | Add-Member -NotePropertyName DefaultCredentialVersion -NotePropertyValue $version
    }
    if ($others.Count) {
        $data = ConvertTo-Json -InputObject ([ordered]@{schema=1;entries=$others.ToArray()}) -Depth 4 -Compress
        $next | Add-Member -NotePropertyName CampusAccounts -NotePropertyValue $data
    }
    $next | Add-Member -NotePropertyName CampusCredentialApp -NotePropertyValue 'AHU-Campus-Helper-Windows' -Force
    $next | Add-Member -NotePropertyName CampusCredentialSchema -NotePropertyValue 1 -Force
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = [IO.Path]::Combine($directory, '.account-' + [guid]::NewGuid().ToString('N').Substring(0, 12) + '.tmp')
    $next | Export-Clixml -LiteralPath $temporary -Encoding UTF8 -NoClobber
    $check = Import-Clixml -LiteralPath $temporary
    if ($check -isnot [pscredential] -or $check.UserName -cne $next.UserName -or !$check.Password.Length -or
        $check.PSObject.Properties['CampusCredentialApp'].Value -cne 'AHU-Campus-Helper-Windows' -or
        ($others.Count -and $check.CampusAccounts -cne $data)) { throw 'AccountWriteFailed' }
    if ($exists) {
        if ((Get-CampusFileHash $CredentialPath) -ne $revision) { throw 'AccountChanged' }
        [IO.File]::Replace($temporary, $CredentialPath, [NullString]::Value)
    } else {
        [IO.File]::Move($temporary, $CredentialPath)
    }
    'CredentialSaved'
} finally {
    if ($temporary -and [IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    if ($owned) { $lock.ReleaseMutex() }
    $lock.Dispose()
}
