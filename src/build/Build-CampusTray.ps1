[CmdletBinding()]
param([string]$ReleaseVersion = '', [string]$PublisherCertificate = '')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$core = Join-Path $sourceRoot 'bin\CampusNetwork.Core.dll'
if (-not [IO.File]::Exists($core)) { & (Join-Path $sourceRoot 'build\Build-CampusCore.ps1') | Out-Null }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
$output = Join-Path $sourceRoot 'Tray\CampusTray.exe'
$icon = Join-Path $sourceRoot 'Tray\CampusTray.ico'
$gac = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL'
function Resolve-GacAssembly {
    param([string]$Name)
    $package = Get-ChildItem -LiteralPath $gac -Directory | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    $directory = if ($null -ne $package) {
        Get-ChildItem -LiteralPath $package.FullName -Directory | Where-Object { $_.Name -match '^v(3|4)\.0' } | Select-Object -First 1
    } else { $null }
    if ($null -eq $directory) {
        $gac32 = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_32'
        $package32 = Get-ChildItem -LiteralPath $gac32 -Directory | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
        $directory = if ($null -ne $package32) {
            Get-ChildItem -LiteralPath $package32.FullName -Directory | Where-Object { $_.Name -match '^v(3|4)\.0' } | Select-Object -First 1
        } else { $null }
    }
    if ($null -eq $directory) { throw ("Reference assembly not found: " + $Name) }
    $file = Join-Path $directory.FullName ($Name + '.dll')
    if (-not [IO.File]::Exists($file)) { throw ("Reference assembly not found: " + $Name) }
    return $file
}
$references = @('WindowsBase', 'PresentationCore', 'PresentationFramework', 'System.Xaml',
    'System.Management.Automation') |
    ForEach-Object { '/r:' + (Resolve-GacAssembly $_) }
# Only release builds have a comparable version. Keep development builds offline by default.
$versionSource = Join-Path $sourceRoot 'bin\TrayVersion.g.cs'
if ($ReleaseVersion -and $ReleaseVersion -cnotmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z') {
    throw 'Expected release version X.Y.Z.'
}
$metadata = '[assembly: System.Reflection.AssemblyInformationalVersion("' + $ReleaseVersion + '")]'
if ($PublisherCertificate) {
    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($PublisherCertificate))
    try {
        if ($public.HasPrivateKey) { throw 'Use a public certificate only.' }
        $metadata += [Environment]::NewLine + '[assembly: System.Reflection.AssemblyMetadata("AHU.PublisherCertificate","' + [Convert]::ToBase64String($public.RawData) + '")]'
    } finally { $public.Dispose() }
}
[IO.File]::WriteAllText($versionSource, $metadata)
& $compiler /nologo /target:winexe /platform:anycpu /optimize+ /warn:4 /out:$output /main:AHU.CampusNetwork.Tray.Program `
    /win32icon:$icon @references /r:$core /r:System.Net.Http.dll /r:System.IO.Compression.dll $versionSource (Join-Path $sourceRoot 'Tray\ThemeSystem.cs') (Join-Path $sourceRoot 'Tray\TrayFlyout.cs') (Join-Path $sourceRoot 'Tray\AppPages.cs') (Join-Path $sourceRoot 'Tray\ReleasePackage.cs') (Join-Path $sourceRoot 'Tray\ReleaseUpdates.cs') (Join-Path $sourceRoot 'Tray\CampusTray.cs') (Join-Path $sourceRoot 'Tray\ActivityWindow.cs')
if ($LASTEXITCODE -ne 0) { throw "Tray compilation failed with exit code $LASTEXITCODE." }
Copy-Item -LiteralPath $core -Destination (Join-Path $sourceRoot 'Tray\CampusNetwork.Core.dll') -Force
Write-Output $output
