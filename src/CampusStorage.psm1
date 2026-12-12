Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-CampusText {
    param([string]$Path)
    for ($attempt = 0; $attempt -lt 12; $attempt++) {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
                try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
            } finally { $stream.Dispose() }
        } catch [IO.IOException] {
            if ($attempt -eq 11) { throw }
            Start-Sleep -Milliseconds (10 * ($attempt + 1))
        }
    }
}

function Read-CampusJson {
    param([string]$Path)
    return (Read-CampusText $Path | ConvertFrom-Json -ErrorAction Stop)
}

function Write-CampusAtomicJson {
    param([string]$Path, $Value)

    $directory = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($directory)) { throw 'Target directory unavailable.' }
    $json = $Value | ConvertTo-Json -Depth 12
    for ($attempt = 0; $attempt -lt 12; $attempt++) {
        $temporary = Join-Path $directory ('.campus-' + [Guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try {
                $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush($true)
            } finally { $stream.Dispose() }
            if ([IO.File]::Exists($Path)) {
                [IO.File]::Replace($temporary, $Path, [NullString]::Value)
            } else {
                [IO.File]::Move($temporary, $Path)
            }
            return
        } catch [IO.IOException] {
            if ($attempt -eq 11) { throw }
            Start-Sleep -Milliseconds (5 * ($attempt + 1))
        } finally {
            if ([IO.File]::Exists($temporary)) {
                try { [IO.File]::Delete($temporary) } catch [IO.IOException] { }
            }
        }
    }
}

function Get-CampusFileHash {
    param([string]$Path)
    for ($attempt = 0; $attempt -lt 12; $attempt++) {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $sha = [Security.Cryptography.SHA256]::Create()
                try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
                finally { $sha.Dispose() }
            } finally { $stream.Dispose() }
        } catch [IO.IOException] {
            if ($attempt -eq 11) { throw }
            Start-Sleep -Milliseconds (10 * ($attempt + 1))
        }
    }
}

Export-ModuleMember -Function Read-CampusText,Read-CampusJson,Write-CampusAtomicJson,Get-CampusFileHash
