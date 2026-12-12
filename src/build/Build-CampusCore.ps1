[CmdletBinding()]
param(
    [string]$OutputDirectory = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scriptPath = $MyInvocation.MyCommand.Path
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path (Split-Path (Split-Path -Parent $scriptPath) -Parent) 'bin'
}
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) {
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
}
if (-not (Test-Path -LiteralPath $compiler)) { throw '.NET Framework C# compiler was not found.' }
if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
}
$nativeRoot = Join-Path (Split-Path (Split-Path -Parent $scriptPath) -Parent) 'native'
$source = Join-Path $nativeRoot 'CampusNetwork.Core.cs'
$eventSource = Join-Path $nativeRoot 'CampusWindowsEvents.cs'
$wlanSource = Join-Path $nativeRoot 'CampusWlan.cs'
$targetSource = Join-Path $nativeRoot 'CampusWifiTarget.cs'
$apiSource = Join-Path $nativeRoot 'CampusWlanApi.cs'
$output = Join-Path $OutputDirectory 'CampusNetwork.Core.dll'
& $compiler /nologo /target:library /platform:anycpu /optimize+ /warn:4 /out:$output /r:System.Net.Http.dll /r:System.Management.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Security.dll $source $eventSource $wlanSource $targetSource $apiSource
if ($LASTEXITCODE -ne 0) { throw "Campus core compilation failed with exit code $LASTEXITCODE." }
Write-Output $output
