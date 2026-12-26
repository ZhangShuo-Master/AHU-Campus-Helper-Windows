Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$moduleRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $moduleRoot 'CampusNetwork.psm1') -Force
$corePath = Join-Path $moduleRoot 'bin\CampusNetwork.Core.dll'
if (-not (Test-Path -LiteralPath $corePath)) {
    throw 'Campus core is not built; run src\build\Build-CampusCore.ps1 first.'
}
Import-Module $corePath -Force

function Test-DetectionRoute {
    param($Route, $Source)

    if ($null -eq $Route -or $Route.InterfaceIndex -eq 0 -or
        [string]::IsNullOrWhiteSpace($Route.InterfaceName) -or $Route.OperationalStatus -ne 1 -or
        -not $Route.IsPhysicalAdapter) {
        return $false
    }
    if ($null -eq $Source -or $Source.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or
        $Source.Equals([Net.IPAddress]::Any)) {
        return $false
    }
    return $true
}

function Get-CampusLocalRoute {
    [CmdletBinding()]
    param(
        [AHU.CampusNetwork.ICampusRouteProvider]$RouteProvider
    )

    try {
        $initialRoute = $RouteProvider.GetRoute()
        $source = $null
        if (-not [Net.IPAddress]::TryParse([string]$initialRoute.SourceIPv4, [ref]$source) -or
            $source.Equals([Net.IPAddress]::Any)) {
            return [pscustomobject]@{
                HasRoute = $false; RouteKey = 'NONE'; Reason = 'RouteSourceInvalid'
                SourceIPv4 = ''; InterfaceIndex = 0; InterfaceType = 0; InterfaceName = ''
            }
        }
        if (-not (Test-DetectionRoute $initialRoute $source)) {
            return [pscustomobject]@{
                HasRoute = $false; RouteKey = 'NONE'; Reason = 'RouteInterfaceUnavailable'
                SourceIPv4 = ''; InterfaceIndex = 0; InterfaceType = 0; InterfaceName = ''
            }
        }
        $sourceText = $source.ToString()
        $routeKey = ('{0}|{1}|{2}|{3}' -f $initialRoute.InterfaceIndex, $sourceText, $initialRoute.InterfaceType, $initialRoute.InterfaceName)
        return [pscustomobject]@{
            HasRoute = $true; RouteKey = $routeKey; Reason = ''
            SourceIPv4 = $sourceText
            InterfaceIndex = $initialRoute.InterfaceIndex
            InterfaceType = $initialRoute.InterfaceType
            InterfaceName = $initialRoute.InterfaceName
        }
    } catch {
        return [pscustomobject]@{
            HasRoute = $false; RouteKey = 'NONE'; Reason = 'RouteQueryFailed'
            SourceIPv4 = ''; InterfaceIndex = 0; InterfaceType = 0; InterfaceName = ''
        }
    }
}

function Get-CampusNetworkDetection {
    [CmdletBinding()]
    param(
        [AHU.CampusNetwork.ICampusRouteProvider]$RouteProvider,
        [AHU.CampusNetwork.ICampusHttpClient]$HttpClient,
        [ValidateRange(1, 60000)][int]$StatusTimeoutMs = 8000,
        [ValidateRange(1, 60000)][int]$InternetTimeoutMs = 5000,
        [switch]$SkipInternetWhenOnline,
        [switch]$AssumeInternetAvailable,
        [switch]$PortalOnly
    )

    $result = [pscustomobject]@{
        Kind                 = 'Unknown'
        State                = 'Unknown'
        ExternalConnectivity = $null
        ClientIPv4           = ''
        ClientMac            = ''
        SourceIPv4           = ''
        InterfaceIndex       = 0
        InterfaceType        = 0
        InterfaceName        = ''
        Reason               = ''
    }

    $portalUri = [uri]'http://172.16.253.3/drcom/chkstatus?callback=campusCheck'
    $internetUri = [uri]'http://www.msftconnecttest.com/connecttest.txt'
    $encoding = [Text.Encoding]::GetEncoding(936)

    try {
        $initialRoute = $RouteProvider.GetRoute()
        $source = $null
        if (-not [Net.IPAddress]::TryParse([string]$initialRoute.SourceIPv4, [ref]$source) -or
            $source.Equals([Net.IPAddress]::Any)) {
            $result.Kind = 'NoUsableRoute'
            $result.Reason = 'RouteSourceInvalid'
            return $result
        }
        if (-not (Test-DetectionRoute $initialRoute $source)) {
            $result.Kind = 'NoUsableRoute'
            $result.Reason = 'RouteInterfaceUnavailable'
            return $result
        }
        $result.SourceIPv4 = $source.ToString()
        $result.InterfaceIndex = $initialRoute.InterfaceIndex
        $result.InterfaceType = $initialRoute.InterfaceType
        $result.InterfaceName = $initialRoute.InterfaceName
    } catch {
        $result.Kind = 'NoUsableRoute'
        $result.Reason = 'RouteQueryFailed'
        return $result
    }

    try {
        $bytes = $HttpClient.GetBytes($portalUri, [TimeSpan]::FromMilliseconds($StatusTimeoutMs), $source)
        $status = Get-PortalStatus -Text ($encoding.GetString($bytes))
    } catch [AHU.CampusNetwork.CampusSourceBindingException] {
        $result.Kind = 'Unknown'
        $result.Reason = 'SourceBindingFailed'
        return $result
    } catch {
        $result.Kind = 'Unknown'
        $result.Reason = 'StatusProbeFailed'
        return $result
    }
    if ($status.State -eq 'Unknown') {
        $result.Reason = 'StatusUnknown'
        return $result
    }
    $result.State = $status.State
    $result.ClientIPv4 = $status.ClientIPv4
    $result.ClientMac = $status.ClientMac

    $client = $null
    if (-not [Net.IPAddress]::TryParse($status.ClientIPv4, [ref]$client) -or
        $client.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or $client.Equals([Net.IPAddress]::Any)) {
        $result.Kind = 'Unknown'
        $result.Reason = 'ClientAddressInvalid'
        return $result
    }
    if (-not $client.Equals($source)) {
        $result.Kind = 'NetworkMismatch'
        $result.Reason = 'ClientAddressMismatch'
        return $result
    }

    try {
        $currentRoute = $RouteProvider.GetRoute()
        $currentSource = $null
        if (-not [Net.IPAddress]::TryParse([string]$currentRoute.SourceIPv4, [ref]$currentSource) -or
            -not (Test-DetectionRoute $currentRoute $currentSource) -or
            $currentRoute.InterfaceIndex -ne $initialRoute.InterfaceIndex -or
            $currentRoute.InterfaceName -ne $initialRoute.InterfaceName -or
            $currentRoute.InterfaceType -ne $initialRoute.InterfaceType -or
            $currentRoute.OperationalStatus -ne $initialRoute.OperationalStatus -or
            -not $currentSource.Equals($source)) {
            $result.Kind = 'RouteChanged'
            $result.Reason = 'RouteChangedDuringStatusProbe'
            return $result
        }
    } catch {
        $result.Kind = 'RouteChanged'
        $result.Reason = 'RouteQueryFailedAfterStatusProbe'
        return $result
    }

    if ($PortalOnly -and $status.State -eq 'Offline') {
        $result.Kind = 'PortalOffline'
        $result.Reason = 'ManualPortalOffline'
        return $result
    }
    if (($PortalOnly -or $SkipInternetWhenOnline) -and $status.State -eq 'Online') {
        $result.Kind = 'AlreadyOnline'
        $result.Reason = 'OnlineExternalProbeSkipped'
        return $result
    }
    if ($AssumeInternetAvailable -and $status.State -eq 'Offline') {
        $result.Kind = 'InternetAvailable'
        $result.ExternalConnectivity = $true
        $result.Reason = 'OfflineExternalProbeCached'
        return $result
    }

    try {
        $internetBytes = $HttpClient.GetBytes($internetUri, [TimeSpan]::FromMilliseconds($InternetTimeoutMs), $source)
        $internetText = $encoding.GetString($internetBytes)
        $result.ExternalConnectivity = ($internetText.Trim() -ceq 'Microsoft Connect Test')
    } catch [AHU.CampusNetwork.CampusSourceBindingException] {
        $result.Kind = 'Unknown'
        $result.Reason = 'SourceBindingFailed'
        return $result
    } catch {
        $result.ExternalConnectivity = $false
    }

    try {
        $finalRoute = $RouteProvider.GetRoute()
        $finalSource = $null
        if (-not [Net.IPAddress]::TryParse([string]$finalRoute.SourceIPv4, [ref]$finalSource) -or
            -not (Test-DetectionRoute $finalRoute $finalSource) -or
            $finalRoute.InterfaceIndex -ne $initialRoute.InterfaceIndex -or
            $finalRoute.InterfaceName -ne $initialRoute.InterfaceName -or
            $finalRoute.InterfaceType -ne $initialRoute.InterfaceType -or
            $finalRoute.OperationalStatus -ne $initialRoute.OperationalStatus -or
            -not $finalSource.Equals($source)) {
            $result.Kind = 'RouteChanged'
            $result.Reason = 'RouteChangedDuringInternetProbe'
            return $result
        }
    } catch {
        $result.Kind = 'RouteChanged'
        $result.Reason = 'RouteQueryFailedAfterInternetProbe'
        return $result
    }

    if ($status.State -eq 'Online') {
        if ($result.ExternalConnectivity) {
            $result.Kind = 'AlreadyOnline'
            $result.Reason = 'OnlineAndExternalReady'
        } else {
            $result.Kind = 'OnlineExternalFailure'
            $result.Reason = 'OnlineExternalUnavailable'
        }
    } elseif ($result.ExternalConnectivity) {
        $result.Kind = 'InternetAvailable'
        $result.Reason = 'OfflineButExternalReady'
    } else {
        # Admission still requires the caller's lock, cooldown and credential checks.
        $result.Kind = 'CandidateForRecheck'
        $result.Reason = 'OfflineAndExternalUnavailable'
    }
    return $result
}

function Test-CampusExternalConnectivity {
    [CmdletBinding()]
    param(
        [AHU.CampusNetwork.ICampusRouteProvider]$RouteProvider,
        [AHU.CampusNetwork.ICampusHttpClient]$HttpClient,
        [string]$ExpectedRouteKey = '',
        [ValidateRange(1, 60000)][int]$InternetTimeoutMs = 5000
    )

    $internetUri = [uri]'http://www.msftconnecttest.com/connecttest.txt'
    $encoding = [Text.Encoding]::GetEncoding(936)
    $before = Get-CampusLocalRoute -RouteProvider $RouteProvider
    if (-not $before.HasRoute) {
        return [pscustomobject]@{ Kind = 'NoUsableRoute'; ExternalConnectivity = $null; RouteKey = 'NONE'; Reason = $before.Reason }
    }
    if ($ExpectedRouteKey -and $before.RouteKey -cne $ExpectedRouteKey) {
        return [pscustomobject]@{ Kind = 'RouteChanged'; ExternalConnectivity = $null; RouteKey = $before.RouteKey; Reason = 'RouteChangedBeforeExternalProbe' }
    }
    $source = [Net.IPAddress]::Parse($before.SourceIPv4)
    $externalOk = $false
    try {
        $internetBytes = $HttpClient.GetBytes($internetUri, [TimeSpan]::FromMilliseconds($InternetTimeoutMs), $source)
        $internetText = $encoding.GetString($internetBytes)
        $externalOk = ($internetText.Trim() -ceq 'Microsoft Connect Test')
    } catch [AHU.CampusNetwork.CampusSourceBindingException] {
        return [pscustomobject]@{ Kind = 'SourceBindingFailed'; ExternalConnectivity = $null; RouteKey = $before.RouteKey; Reason = 'SourceBindingFailed' }
    } catch {
        $externalOk = $false
    }
    $after = Get-CampusLocalRoute -RouteProvider $RouteProvider
    if (-not $after.HasRoute -or $after.RouteKey -cne $before.RouteKey) {
        return [pscustomobject]@{ Kind = 'RouteChanged'; ExternalConnectivity = $null; RouteKey = $after.RouteKey; Reason = 'RouteChangedDuringExternalProbe' }
    }
    return [pscustomobject]@{
        Kind = 'Checked'
        ExternalConnectivity = $externalOk
        RouteKey = $after.RouteKey
        Reason = if ($externalOk) { 'ExternalConnectivityAvailable' } else { 'ExternalConnectivityUnavailable' }
    }
}

Export-ModuleMember -Function Get-CampusNetworkDetection,Get-CampusLocalRoute,Test-CampusExternalConnectivity
