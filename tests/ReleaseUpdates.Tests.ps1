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
$dir = Join-Path ([IO.Path]::GetTempPath()) ('AHU-RT-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($dir)
try {
    $compiler = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
    $core = Join-Path $src 'bin\CampusNetwork.Core.dll'
    Copy-Item -LiteralPath $core -Destination $dir
    $refs = @('WindowsBase','PresentationCore','PresentationFramework','System.Xaml','System.Management.Automation') |
        ForEach-Object { '/r:' + ([Reflection.Assembly]::LoadWithPartialName($_)).Location }
    $sources = @('ThemeSystem.cs','TrayFlyout.cs','AppPages.cs','CampusTray.cs','ActivityWindow.cs','ReleaseUpdates.cs','ReleasePackage.cs') | ForEach-Object { Join-Path $src ('Tray\' + $_) }
    $sources += Join-Path $PSScriptRoot 'fixtures\ReleaseUpdatesTests.cs'
    $sources += Join-Path $PSScriptRoot 'fixtures\ReleaseDownloadsTests.cs'
    $exe = Join-Path $dir 'Tests.exe'
    & $compiler /nologo /target:exe /main:ReleaseUpdatesTests /out:$exe @refs /r:$core /r:System.Net.Http.dll /r:System.IO.Compression.dll @sources
    if ($LASTEXITCODE) { throw 'Release test compilation failed.' }

    # Compile minimal genuine .NET PE stubs for read-only binary version / anti-downgrade staging tests.
    $stubsDir = Join-Path $dir 'pe-stubs'
    [void][IO.Directory]::CreateDirectory($stubsDir)
    foreach ($stubSpec in @(
        @{ Name = 'tray-1.2.10.exe'; Ver = '1.2.10' },
        @{ Name = 'tray-1.2.9.exe'; Ver = '1.2.9' },
        @{ Name = 'tray-1.2.11.exe'; Ver = '1.2.11' },
        @{ Name = 'tray-dev.exe'; Ver = '' },
        @{ Name = 'setup-stub.exe'; Ver = '' }
    )) {
        $stubCs = Join-Path $stubsDir ($stubSpec.Name + '.cs')
        $stubOut = Join-Path $stubsDir $stubSpec.Name
        $attr = if ($stubSpec.Ver) { '[assembly: System.Reflection.AssemblyInformationalVersion("' + $stubSpec.Ver + '")]' } else { '[assembly: System.Reflection.AssemblyInformationalVersion("")]' }
        [IO.File]::WriteAllText($stubCs, ($attr + [Environment]::NewLine + 'class Stub { static void Main() {} }'))
        & $compiler /nologo /target:exe /out:$stubOut $stubCs
        if ($LASTEXITCODE) { throw ('PE stub compilation failed: ' + $stubSpec.Name) }
    }

    & $exe $dir ([string]$Live.IsPresent)
    if ($LASTEXITCODE) { throw 'Release tests failed.' }
    if ($Live -and [IO.DriveInfo]::new([IO.Path]::GetPathRoot($dir)).DriveFormat -eq 'NTFS') {
        $downloaded = @(Get-ChildItem -LiteralPath $dir -File | Where-Object {
            $_.Name -like 'AHU-Campus-Helper-Windows-v*-Setup.exe' -or $_.Name -like 'AHU-Campus-Helper-Windows-v*.zip'
        })
        if ($downloaded.Count -eq 0) { throw 'No live downloaded release asset found.' }
        foreach ($assetFile in $downloaded) {
            $mark = Get-Content -LiteralPath $assetFile.FullName -Stream Zone.Identifier -Raw
            if ($mark -notmatch 'ZoneId=3') { throw ('Missing Internet zone mark on ' + $assetFile.Name) }
        }
        Write-Output ('Internet zone mark verified (' + ($downloaded.Name -join ', ') + ').')
    }
} finally {
    if ([IO.Path]::GetDirectoryName($dir).TrimEnd('\') -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($dir) -match '^AHU-RT-[a-f0-9]{8}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
