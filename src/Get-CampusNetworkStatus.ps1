[CmdletBinding()]
param(
    [ValidateRange(1, 60000)][int]$StatusTimeoutMs = 8000,
    [ValidateRange(1, 60000)][int]$InternetTimeoutMs = 5000,
    [switch]$SkipInternetWhenOnline
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'CampusDetection.psm1') -Force
Get-CampusNetworkDetection -RouteProvider ([AHU.CampusNetwork.WindowsCampusRouteProvider]::new()) `
    -HttpClient ([AHU.CampusNetwork.CampusHttpClient]::new()) `
    -StatusTimeoutMs $StatusTimeoutMs -InternetTimeoutMs $InternetTimeoutMs -SkipInternetWhenOnline:$SkipInternetWhenOnline
