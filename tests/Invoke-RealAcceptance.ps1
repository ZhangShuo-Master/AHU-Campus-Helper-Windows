[CmdletBinding()]
param(
    [Parameter(Mandatory)][switch]$AllowReadOnlyNetworkProbe,
    [string]$OutputPath = (Join-Path $env:LOCALAPPDATA 'CampusAutoLogin\acceptance-readonly.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $AllowReadOnlyNetworkProbe) { throw 'Explicit -AllowReadOnlyNetworkProbe consent is required. No credentials are read and no login is submitted.' }
$root = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
Import-Module (Join-Path $root 'src\CampusDetection.psm1') -Force
$result = Get-CampusNetworkDetection -RouteProvider ([AHU.CampusNetwork.WindowsCampusRouteProvider]::new()) `
    -HttpClient ([AHU.CampusNetwork.CampusHttpClient]::new()) -SkipInternetWhenOnline
$parent = Split-Path -Parent $OutputPath
if (-not [IO.Directory]::Exists($parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
$result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
$result | Format-List
