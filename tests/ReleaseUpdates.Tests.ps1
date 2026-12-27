[CmdletBinding()]
param([switch]$Live)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -gt 5) {
    $options = @()
    if ($Live) { $options += '-Live' }
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath @options
    exit $LASTEXITCODE
}

$src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
$dir = Join-Path ([IO.Path]::GetTempPath()) ('AHU-ReleaseTest-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)
try {
    $compiler = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
    $core = Join-Path $src 'bin\CampusNetwork.Core.dll'
    Copy-Item -LiteralPath $core -Destination $dir
    $refs = @('WindowsBase','PresentationCore','PresentationFramework','System.Xaml','System.Management.Automation') |
        ForEach-Object { '/r:' + ([Reflection.Assembly]::LoadWithPartialName($_)).Location }
    $sources = @('CampusTray.cs','ActivityWindow.cs','ReleaseUpdates.cs','ReleasePackage.cs') | ForEach-Object { Join-Path $src ('Tray\' + $_) }
    $sources += Join-Path $PSScriptRoot 'fixtures\ReleaseUpdatesTests.cs'
    $sources += Join-Path $PSScriptRoot 'fixtures\ReleaseDownloadsTests.cs'
    $exe = Join-Path $dir 'Tests.exe'
    & $compiler /nologo /target:exe /main:ReleaseUpdatesTests /out:$exe @refs /r:$core /r:System.Net.Http.dll /r:System.IO.Compression.dll @sources
    if ($LASTEXITCODE) { throw 'Release test compilation failed.' }
    & $exe $dir ([string]$Live.IsPresent)
    if ($LASTEXITCODE) { throw 'Release tests failed.' }
    if ($Live -and [IO.DriveInfo]::new([IO.Path]::GetPathRoot($dir)).DriveFormat -eq 'NTFS') {
        $zip = Get-ChildItem -LiteralPath $dir -File -Filter 'AHU-Campus-Helper-Windows-v*.zip' | Select-Object -First 1
        $mark = Get-Content -LiteralPath $zip.FullName -Stream Zone.Identifier -Raw
        if ($mark -notmatch 'ZoneId=3') { throw 'Missing Internet zone mark.' }
        Write-Output 'Internet zone mark verified.'
    }
} finally {
    if ([IO.Path]::GetDirectoryName($dir).TrimEnd('\') -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($dir) -match '^AHU-ReleaseTest-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
