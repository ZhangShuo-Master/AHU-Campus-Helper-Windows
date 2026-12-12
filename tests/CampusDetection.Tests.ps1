[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CampusDetectionTests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$script:checks = 0
$script:failures = 0
$server = $null

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    $script:checks++
    $expectedText = if ($null -eq $Expected) { '<null>' } else { [string]$Expected }
    $actualText = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
    if ($expectedText -cne $actualText) {
        $script:failures++
        Write-Output ("FAIL {0}: expected [{1}], actual [{2}]" -f $Name, $expectedText, $actualText)
    }
}

function New-TestRoute {
    param(
        [string]$SourceIPv4 = '127.0.0.1',
        [uint32]$InterfaceIndex = 12,
        [string]$InterfaceName = 'campus-test',
        [int]$OperationalStatus = 1,
        [bool]$IsPhysicalAdapter = $true
    )
    return [pscustomobject]@{
        InterfaceIndex = $InterfaceIndex
        InterfaceName = $InterfaceName
        InterfaceDescription = 'synthetic campus adapter'
        InterfaceType = [uint32]6
        OperationalStatus = $OperationalStatus
        SourceIPv4 = $SourceIPv4
        IsPhysicalAdapter = $IsPhysicalAdapter
    }
}

function New-Provider {
    param([object[]]$Routes)
    $snapshots = @()
    foreach ($route in $Routes) {
        $snapshot = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
        $snapshot.InterfaceIndex = $route.InterfaceIndex
        $snapshot.InterfaceName = $route.InterfaceName
        $snapshot.InterfaceDescription = $route.InterfaceDescription
        $snapshot.InterfaceType = $route.InterfaceType
        $snapshot.OperationalStatus = $route.OperationalStatus
        $snapshot.SourceIPv4 = $route.SourceIPv4
        $snapshot.IsPhysicalAdapter = $route.IsPhysicalAdapter
        $snapshots += $snapshot
    }
    return [AHU.CampusNetwork.Tests.LoopbackRouteProvider]::new([AHU.CampusNetwork.CampusRouteSnapshot[]]$snapshots)
}

try {
    $isolatedSrc = Join-Path $testRoot 'src'
    New-Item -ItemType Directory -Path $isolatedSrc | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\CampusNetwork.psm1') -Destination $isolatedSrc
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\CampusDetection.psm1') -Destination $isolatedSrc
    $buildOutput = & (Join-Path $repoRoot 'src\build\Build-CampusCore.ps1') -OutputDirectory (Join-Path $isolatedSrc 'bin')
    Write-Output ('Build: ' + $buildOutput)
    $corePath = Join-Path $isolatedSrc 'bin\CampusNetwork.Core.dll'
    Import-Module $corePath -Force
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $compiler)) {
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
    }
    $fixturePath = Join-Path $testRoot 'CampusDetection.Fixtures.dll'
    & $compiler /nologo /target:library /platform:anycpu /out:$fixturePath /r:$corePath /r:System.Net.Http.dll (Join-Path $repoRoot 'tests\fixtures\CampusDetection.Fixtures.cs')
    if ($LASTEXITCODE -ne 0) { throw "Fixture compilation failed with exit code $LASTEXITCODE." }
    Import-Module $fixturePath -Force
    Import-Module (Join-Path $isolatedSrc 'CampusDetection.psm1') -Force

    $route = New-TestRoute
    $server = [AHU.CampusNetwork.Tests.LoopbackServer]::new()
    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $provider = New-Provider @($route)

    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"","ss5":"127.0.0.1","ss4":"001122334455"}')
    $server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $detection = Get-CampusNetworkDetection -RouteProvider $provider -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'offline external failure kind' 'CandidateForRecheck' $detection.Kind
    Assert-Equal 'offline external failure state' 'Offline' $detection.State
    Assert-Equal 'offline external failure connectivity' $false $detection.ExternalConnectivity
    Assert-Equal 'offline client IPv4' '127.0.0.1' $detection.ClientIPv4
    Assert-Equal 'offline source IPv4' '127.0.0.1' $detection.SourceIPv4
    Assert-Equal 'offline interface index' 12 $detection.InterfaceIndex
    Assert-Equal 'offline interface name' 'campus-test' $detection.InterfaceName
    Assert-Equal 'offline HTTP requests' 2 $client.RequestCount
    Assert-Equal 'offline bound source' '127.0.0.1' $client.BoundSource
    Assert-Equal 'only loopback remote endpoint' ('127.0.0.1:' + $server.Port) $client.BoundRemoteEndPoint

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1","ss4":"001122334455"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'online external failure kind' 'OnlineExternalFailure' $detection.Kind
    Assert-Equal 'online external failure state' 'Online' $detection.State
    Assert-Equal 'online external failure connectivity' $false $detection.ExternalConnectivity

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1"}')
    $server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Microsoft Connect Test')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'offline external ready kind' 'InternetAvailable' $detection.Kind
    Assert-Equal 'offline external ready connectivity' $true $detection.ExternalConnectivity

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":1,"v46ip":"127.0.0.1"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'online external ready kind' 'AlreadyOnline' $detection.Kind
    Assert-Equal 'online external ready connectivity' $true $detection.ExternalConnectivity

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500 -SkipInternetWhenOnline
    Assert-Equal 'online skip kind' 'AlreadyOnline' $detection.Kind
    Assert-Equal 'online skip connectivity' $null $detection.ExternalConnectivity
    Assert-Equal 'online skip no external probe' 1 $client.RequestCount

    $server.StatusRedirect = $true
    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'status redirect kind' 'Unknown' $detection.Kind
    Assert-Equal 'status redirect reason' 'StatusProbeFailed' $detection.Reason
    Assert-Equal 'status redirect not followed' 1 $client.RequestCount
    $server.StatusRedirect = $false

    $server.InternetRedirect = $true
    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'external redirect kind' 'CandidateForRecheck' $detection.Kind
    Assert-Equal 'external redirect is failure' $false $detection.ExternalConnectivity
    Assert-Equal 'external redirect not followed' 2 $client.RequestCount
    $server.InternetRedirect = $false

    $server.StatusDelayMilliseconds = 1200
    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 200 -InternetTimeoutMs 200
    Assert-Equal 'status timeout kind' 'Unknown' $detection.Kind
    Assert-Equal 'status timeout reason' 'StatusProbeFailed' $detection.Reason
    Assert-Equal 'status timeout no external probe' 1 $client.RequestCount
    $server.StatusDelayMilliseconds = 0
    $server.InternetDelayMilliseconds = 1200
    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 200
    Assert-Equal 'external timeout kind' 'CandidateForRecheck' $detection.Kind
    Assert-Equal 'external timeout connectivity' $false $detection.ExternalConnectivity
    Assert-Equal 'external timeout requests' 2 $client.RequestCount
    $server.InternetDelayMilliseconds = 0

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $changed = New-TestRoute -SourceIPv4 '192.0.2.11' -InterfaceIndex 13 -InterfaceName 'other-test'
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route, $changed)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'route switch during status kind' 'RouteChanged' $detection.Kind
    Assert-Equal 'route switch during status no external probe' 1 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route, $route, $changed)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'route switch during external kind' 'RouteChanged' $detection.Kind
    Assert-Equal 'route switch during external reason' 'RouteChangedDuringInternetProbe' $detection.Reason
    Assert-Equal 'route switch during external requests' 2 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $down = New-TestRoute -OperationalStatus 0
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($down)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'non-target interface kind' 'NoUsableRoute' $detection.Kind
    Assert-Equal 'non-target interface no HTTP' 0 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $invalid = New-TestRoute -SourceIPv4 '0.0.0.0'
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($invalid)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'invalid source kind' 'NoUsableRoute' $detection.Kind
    Assert-Equal 'invalid source reason' 'RouteSourceInvalid' $detection.Reason
    Assert-Equal 'invalid source no HTTP' 0 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $virtual = New-TestRoute -IsPhysicalAdapter $false
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($virtual)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'unverified physical interface kind' 'NoUsableRoute' $detection.Kind
    Assert-Equal 'unverified physical interface no HTTP' 0 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $client.ThrowSourceBinding = $true
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'source binding failure kind' 'Unknown' $detection.Kind
    Assert-Equal 'source binding failure reason' 'SourceBindingFailed' $detection.Reason

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $client.ThrowSourceBindingAfter = 1
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'external source binding failure kind' 'Unknown' $detection.Kind
    Assert-Equal 'external source binding failure reason' 'SourceBindingFailed' $detection.Reason

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"192.0.2.99"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'client mismatch kind' 'NetworkMismatch' $detection.Kind
    Assert-Equal 'client mismatch no external probe' 1 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"invalid"}')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'invalid client kind' 'Unknown' $detection.Kind
    Assert-Equal 'invalid client reason' 'ClientAddressInvalid' $detection.Reason
    Assert-Equal 'invalid client no external probe' 1 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('<html>Authentication portal</html>')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'HTML status kind' 'Unknown' $detection.Kind
    Assert-Equal 'HTML status reason' 'StatusUnknown' $detection.Reason
    Assert-Equal 'HTML status no external probe' 1 $client.RequestCount

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $gb2312 = [Text.Encoding]::GetEncoding(936)
    $server.StatusBody = $gb2312.GetBytes('campusCheck({"result":0,"v46ip":"127.0.0.1","ss4":"001122334455","备注":"合成样例"});')
    $server.InternetBody = [Text.Encoding]::ASCII.GetBytes('unavailable')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal '936 JSONP detection kind' 'CandidateForRecheck' $detection.Kind
    Assert-Equal '936 JSONP detection state' 'Offline' $detection.State
    Assert-Equal '936 JSONP client match' '127.0.0.1' $detection.ClientIPv4

    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($server.Port)
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0,"v46ip":"127.0.0.1"}')
    $server.InternetBody = [Text.Encoding]::ASCII.GetBytes('Wrong external body')
    $detection = Get-CampusNetworkDetection -RouteProvider (New-Provider @($route)) -HttpClient $client -StatusTimeoutMs 1000 -InternetTimeoutMs 500
    Assert-Equal 'wrong external body kind' 'CandidateForRecheck' $detection.Kind
    Assert-Equal 'wrong external body is failure' $false $detection.ExternalConnectivity

    $entry = Get-Command (Join-Path $repoRoot 'src\Get-CampusNetworkStatus.ps1')
    Assert-Equal 'entry cannot replace destination' $false ($entry.Parameters.ContainsKey('Uri') -or $entry.Parameters.ContainsKey('PortalUri'))
    Assert-Equal 'entry only read-only result' $true ($entry.Parameters.ContainsKey('StatusTimeoutMs'))

    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    if ($null -ne $server) { $server.Dispose() }
    # Windows keeps the loaded .NET Framework assembly locked until this process exits.
    Get-ChildItem -LiteralPath $testRoot -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue }
    Write-Output ('Loaded test assembly retained until process exit: ' + $testRoot)
}
