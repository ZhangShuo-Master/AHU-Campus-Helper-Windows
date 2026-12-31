[CmdletBinding()]
param([string]$ReleaseVersion = '')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$binDir = Join-Path $sourceRoot 'bin'
if (-not [IO.Directory]::Exists($binDir)) {
    New-Item -ItemType Directory -Path $binDir -Force | Out-Null
}
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) {
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
}
$output = Join-Path $binDir 'CampusSetup.exe'
$icon = Join-Path $sourceRoot 'Tray\CampusTray.ico'
$manifest = Join-Path $sourceRoot 'build\App.asInvoker.manifest'
$gac = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL'

if ($ReleaseVersion -and $ReleaseVersion -cnotmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z') {
    throw 'Expected release version X.Y.Z.'
}
$infoVer = if ($ReleaseVersion) { $ReleaseVersion } else { '1.0.22' }
$assemblyVer = '1.0.22.0'
if ($ReleaseVersion) {
    $vParts = $ReleaseVersion.Split('.')
    if ($vParts.Length -eq 3 -and ([int]$vParts[0] -le 65535) -and ([int]$vParts[1] -le 65535) -and ([int]$vParts[2] -le 65535)) {
        $assemblyVer = $ReleaseVersion + '.0'
    }
}
$versionSource = Join-Path $binDir 'SetupVersion.g.cs'
$versionMeta = @(
    '[assembly: System.Reflection.AssemblyTitle("AHU 校园网助手 安装与卸载向导")]',
    '[assembly: System.Reflection.AssemblyDescription("AHU 校园网助手 (Windows) 图形化安装、升级与安全卸载向导")]',
    '[assembly: System.Reflection.AssemblyProduct("AHU 校园网助手")]',
    '[assembly: System.Reflection.AssemblyCompany("AHU Campus Helper Project")]',
    ('[assembly: System.Reflection.AssemblyVersion("' + $assemblyVer + '")]'),
    ('[assembly: System.Reflection.AssemblyFileVersion("' + $assemblyVer + '")]'),
    ('[assembly: System.Reflection.AssemblyInformationalVersion("' + $infoVer + '")]')
) -join [Environment]::NewLine
[IO.File]::WriteAllText($versionSource, $versionMeta, [Text.UTF8Encoding]::new($true))

function Resolve-GacAssembly {
    param([string]$Name)
    $package = Get-ChildItem -LiteralPath $gac -Directory | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    $directory = if ($null -ne $package) {
        Get-ChildItem -LiteralPath $package.FullName -Directory | Where-Object { $_.Name -match '^v(3|4)\.0' } | Select-Object -First 1
    } else { $null }
    if ($null -eq $directory) {
        foreach ($archGac in @('GAC_64', 'GAC_32')) {
            $gacArchPath = Join-Path $env:WINDIR ('Microsoft.NET\assembly\' + $archGac)
            if (-not [IO.Directory]::Exists($gacArchPath)) { continue }
            $pkgArch = Get-ChildItem -LiteralPath $gacArchPath -Directory | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
            $directory = if ($null -ne $pkgArch) {
                Get-ChildItem -LiteralPath $pkgArch.FullName -Directory | Where-Object { $_.Name -match '^v(3|4)\.0' } | Select-Object -First 1
            } else { $null }
            if ($null -ne $directory) { break }
        }
    }
    if ($null -eq $directory) { throw ("Reference assembly not found: " + $Name) }
    $file = Join-Path $directory.FullName ($Name + '.dll')
    if (-not [IO.File]::Exists($file)) { throw ("Reference assembly not found: " + $Name) }
    return $file
}

$references = @(
    'WindowsBase',
    'PresentationCore',
    'PresentationFramework',
    'System.Xaml',
    'System.Management.Automation'
) | ForEach-Object { '/r:' + (Resolve-GacAssembly $_) }
$references += @('/r:System.Windows.Forms.dll', '/r:System.Drawing.dll', '/r:System.Web.Extensions.dll')

$manifestArgs = @()
if ([IO.File]::Exists($manifest)) {
    $manifestArgs = @('/win32manifest:' + $manifest)
}

& $compiler /nologo /target:winexe /platform:anycpu /optimize+ /warn:4 /warnaserror+ /out:$output /main:AHU.CampusNetwork.Setup.Program `
    /win32icon:$icon @manifestArgs @references $versionSource (Join-Path $sourceRoot 'Setup\CampusSetup.cs')
if ($LASTEXITCODE -ne 0) {
    throw "Setup wizard compilation failed with exit code $LASTEXITCODE."
}
Write-Output $output
