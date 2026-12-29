[CmdletBinding()]
param()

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
$gac = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL'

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

& $compiler /nologo /target:winexe /platform:anycpu /optimize+ /warn:4 /warnaserror+ /out:$output /main:AHU.CampusNetwork.Setup.Program `
    /win32icon:$icon @references (Join-Path $sourceRoot 'Setup\CampusSetup.cs')
if ($LASTEXITCODE -ne 0) {
    throw "Setup wizard compilation failed with exit code $LASTEXITCODE."
}
Write-Output $output
