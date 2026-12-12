[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'bin\CampusNetwork.Core.dll') -Force

$windowsRoute = $null
$routeResult = $null
$errorText = ''
try {
    $provider = [AHU.CampusNetwork.WindowsCampusRouteProvider]::new()
    $routeResult = $provider.GetRoute()
} catch {
    $errorText = $_.Exception.Message
}

# Find-NetRoute performs a local route lookup; this script never sends a Portal HTTP request.
try {
    $windowsRoute = Find-NetRoute -RemoteIPAddress '172.16.253.3' -ErrorAction Stop |
        Where-Object {
            $null -ne $_.PSObject.Properties['DestinationPrefix'] -and
            [string]$_.DestinationPrefix -eq '0.0.0.0/0' -and $null -ne $_.InterfaceIndex
        } | Select-Object -First 1
} catch {
    $errorText = 'Windows route query failed.'
}

if ($null -eq $routeResult) {
    return [pscustomobject]@{
        Result = 'Skipped'
        Reason = $errorText
        WindowsInterfaceIndex = if ($null -ne $windowsRoute) { [int]$windowsRoute.InterfaceIndex } else { $null }
        WindowsInterfaceAlias = if ($null -ne $windowsRoute) { $windowsRoute.InterfaceAlias } else { $null }
        WindowsNextHop = if ($null -ne $windowsRoute) { $windowsRoute.NextHop } else { $null }
        Match = $false
        PortalRequestSent = $false
    }
}

[pscustomobject]@{
    Result = 'Resolved'
    Reason = ''
    InterfaceIndex = [int]$routeResult.InterfaceIndex
    InterfaceName = $routeResult.InterfaceName
    InterfaceDescription = $routeResult.InterfaceDescription
    SourceIPv4 = $routeResult.SourceIPv4
    IsPhysicalAdapter = $routeResult.IsPhysicalAdapter
    WindowsInterfaceIndex = if ($null -ne $windowsRoute) { [int]$windowsRoute.InterfaceIndex } else { $null }
    WindowsInterfaceAlias = if ($null -ne $windowsRoute) { $windowsRoute.InterfaceAlias } else { $null }
    WindowsNextHop = if ($null -ne $windowsRoute) { $windowsRoute.NextHop } else { $null }
    Match = ($null -ne $windowsRoute -and [int]$windowsRoute.InterfaceIndex -eq [int]$routeResult.InterfaceIndex)
    PortalRequestSent = $false
} | Format-List
