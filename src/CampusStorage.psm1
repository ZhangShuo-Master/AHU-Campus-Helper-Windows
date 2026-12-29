Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-CampusStorageInnermostIoException {
    param($Exception)
    $cur = $Exception
    while ($null -ne $cur) {
        if ($cur -is [System.IO.IOException] -or $cur -is [System.UnauthorizedAccessException]) {
            return $cur
        }
        $cur = $cur.InnerException
    }
    return $null
}

function Test-CampusTransientStorageException {
    param(
        $Exception,
        [string]$TargetPath = '',
        [int]$Attempt = 0,
        [switch]$ForWrite
    )
    $ioEx = Get-CampusStorageInnermostIoException -Exception $Exception
    if ($null -eq $ioEx) { return $false }
    if ($ioEx -is [System.IO.DirectoryNotFoundException]) { return $false }
    if ($ioEx -is [System.IO.FileNotFoundException]) {
        if ($ForWrite) { return $true }
        if ($Attempt -lt 4) { return $true }
        if (-not [string]::IsNullOrWhiteSpace($TargetPath) -and [System.IO.File]::Exists($TargetPath)) {
            return $true
        }
        return $false
    }
    return $true
}

function Get-CampusStoragePathMutexName {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/').ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($full)
        $hex = [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').Substring(0, 32).ToLowerInvariant()
        return ('Local\AHUCampusStorage_' + $hex)
    } finally {
        $sha.Dispose()
    }
}

function Read-CampusText {
    param([string]$Path)
    for ($attempt = 0; $attempt -lt 32; $attempt++) {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
                try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
            } finally { $stream.Dispose() }
        } catch {
            if ($attempt -ge 31 -or -not (Test-CampusTransientStorageException -Exception $_.Exception -TargetPath $Path -Attempt $attempt)) {
                throw
            }
            Start-Sleep -Milliseconds ((4 * ($attempt + 1)) + (Get-Random -Minimum 0 -Maximum 9))
        }
    }
}

function Read-CampusJson {
    param([string]$Path)
    return (Read-CampusText $Path | ConvertFrom-Json -ErrorAction Stop)
}

function Write-CampusAtomicJson {
    param(
        [string]$Path,
        $Value,
        [int]$MutexWaitMs = 2000,
        [int]$MaxAttempts = 48
    )

    $directory = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($directory)) { throw 'Target directory unavailable.' }
    $json = $Value | ConvertTo-Json -Depth 12
    $mutexName = Get-CampusStoragePathMutexName -Path $Path
    $effAttempts = [Math]::Max(1, $MaxAttempts)
    $effWaitMs = [Math]::Max(1, $MutexWaitMs)
    for ($attempt = 0; $attempt -lt $effAttempts; $attempt++) {
        $temporary = Join-Path $directory ('.campus-' + [Guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try {
                $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush($true)
            } finally { $stream.Dispose() }

            $mutex = $null
            $acquired = $false
            try {
                $mutex = New-Object System.Threading.Mutex($false, $mutexName)
                try {
                    $acquired = $mutex.WaitOne($effWaitMs)
                } catch [System.Threading.AbandonedMutexException] {
                    $acquired = $true
                }
                if (-not $acquired) {
                    throw [System.IO.IOException]::new('Timed out waiting for CampusStorage path mutex: ' + $Path)
                }
                if ([IO.File]::Exists($Path)) {
                    [IO.File]::Replace($temporary, $Path, [NullString]::Value)
                } else {
                    [IO.File]::Move($temporary, $Path)
                }
            } finally {
                if ($acquired -and $null -ne $mutex) {
                    try { $mutex.ReleaseMutex() } catch { }
                }
                if ($null -ne $mutex) {
                    try { $mutex.Dispose() } catch { }
                }
            }
            return
        } catch {
            if ($attempt -ge ($effAttempts - 1) -or -not (Test-CampusTransientStorageException -Exception $_.Exception -TargetPath $Path -Attempt $attempt -ForWrite)) {
                throw
            }
            Start-Sleep -Milliseconds ((4 * ($attempt + 1)) + (Get-Random -Minimum 0 -Maximum 11))
        } finally {
            if ([IO.File]::Exists($temporary)) {
                try { [IO.File]::Delete($temporary) } catch { }
            }
        }
    }
}

function Get-CampusFileHash {
    param([string]$Path)
    for ($attempt = 0; $attempt -lt 32; $attempt++) {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $sha = [Security.Cryptography.SHA256]::Create()
                try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
                finally { $sha.Dispose() }
            } finally { $stream.Dispose() }
        } catch {
            if ($attempt -ge 31 -or -not (Test-CampusTransientStorageException -Exception $_.Exception -TargetPath $Path -Attempt $attempt)) {
                throw
            }
            Start-Sleep -Milliseconds ((4 * ($attempt + 1)) + (Get-Random -Minimum 0 -Maximum 9))
        }
    }
}

Export-ModuleMember -Function Read-CampusText,Read-CampusJson,Write-CampusAtomicJson,Get-CampusFileHash,Get-CampusStoragePathMutexName
