[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CampusHttpClientTests-' + [Guid]::NewGuid().ToString('N'))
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

function Assert-Throws {
    param([string]$Name, [type]$Type, [scriptblock]$Action)
    $caught = $null
    try { & $Action | Out-Null } catch { $caught = $_ }
    $script:checks++
    if ($null -eq $caught -or -not ($caught.Exception.GetBaseException() -is $Type)) {
        $script:failures++
        $actualType = if ($null -eq $caught) { '<no exception>' } else { $caught.Exception.GetBaseException().GetType().FullName }
        Write-Output ("FAIL {0}: expected exception {1}, actual {2}" -f $Name, $Type.FullName, $actualType)
    }
}

function Assert-ThrowsAny {
    param([string]$Name, [type[]]$Types, [scriptblock]$Action)
    $caught = $null
    try { & $Action | Out-Null } catch { $caught = $_ }
    $script:checks++
    $matched = $false
    if ($null -ne $caught) {
        foreach ($type in $Types) {
            if ($caught.Exception.GetBaseException() -is $type) { $matched = $true }
        }
    }
    if (-not $matched) {
        $script:failures++
        $actualType = if ($null -eq $caught) { '<no exception>' } else { $caught.Exception.GetBaseException().GetType().FullName }
        Write-Output ("FAIL {0}: expected one of [{1}], actual {2}" -f $Name, ($Types.FullName -join ', '), $actualType)
    }
}

try {
    $buildOutput = & (Join-Path $repoRoot 'src\build\Build-CampusCore.ps1') -OutputDirectory $testRoot
    $corePath = [string]$buildOutput
    Import-Module $corePath -Force
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $compiler)) {
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
    }
    $fixturePath = Join-Path $testRoot 'CampusDetection.Fixtures.dll'
    & $compiler /nologo /target:library /platform:anycpu /out:$fixturePath /r:$corePath /r:System.Net.Http.dll /r:System.Management.dll (Join-Path $repoRoot 'tests\fixtures\CampusDetection.Fixtures.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Fixture compilation failed.' }
    Import-Module $fixturePath -Force

    $server = [AHU.CampusNetwork.Tests.LoopbackServer]::new()
    $server.StatusBody = [Text.Encoding]::ASCII.GetBytes('{"result":0}')
    $uri = [uri]('http://127.0.0.1:' + $server.Port + '/drcom/chkstatus?callback=campusCheck')
    $client = [AHU.CampusNetwork.CampusHttpClient]::CreateForLoopbackTest()
    $sharedPoint = [Net.ServicePointManager]::FindServicePoint([uri]'http://172.16.253.3/drcom/chkstatus?callback=campusCheck')
    Assert-Equal 'shared delegate initially absent' $null $sharedPoint.BindIPEndPointDelegate

    $body = $client.GetBytes($uri, [TimeSpan]::FromSeconds(2), [Net.IPAddress]::Loopback)
    Assert-Equal 'production client response' '{"result":0}' ([Text.Encoding]::ASCII.GetString($body))
    Assert-Equal 'production client one request' 1 $server.RequestCount
    Assert-Equal 'server observed loopback source' $true (@($server.remoteEndPoints.ToArray()) -contains '127.0.0.1:' + $server.Port)
    Assert-Equal 'shared delegate still absent' $null $sharedPoint.BindIPEndPointDelegate

    $server.StatusRedirect = $true
    $before = $server.RequestCount
    Assert-Throws 'production client rejects redirect' ([IO.InvalidDataException]) {
        $client.GetBytes($uri, [TimeSpan]::FromSeconds(2), [Net.IPAddress]::Loopback)
    }
    Assert-Equal 'production redirect not followed' ($before + 1) $server.RequestCount
    $server.StatusRedirect = $false

    $server.StatusDelayMilliseconds = 1200
    $before = $server.RequestCount
    $timeoutClock = [Diagnostics.Stopwatch]::StartNew()
    Assert-ThrowsAny 'production client timeout' @([IO.IOException], [Net.Sockets.SocketException]) {
        $client.GetBytes($uri, [TimeSpan]::FromMilliseconds(200), [Net.IPAddress]::Loopback)
    }
    $timeoutClock.Stop()
    Assert-Equal 'production timeout is bounded' $true ($timeoutClock.ElapsedMilliseconds -lt 2000)
    Assert-Equal 'production timeout one request' ($before + 1) $server.RequestCount
    $server.StatusDelayMilliseconds = 0

    $server.OversizedBody = $true
    $before = $server.RequestCount
    Assert-Throws 'production client bounded body' ([IO.InvalidDataException]) {
        $client.GetBytes($uri, [TimeSpan]::FromSeconds(2), [Net.IPAddress]::Loopback)
    }
    Assert-Equal 'oversized response one request' ($before + 1) $server.RequestCount
    $server.OversizedBody = $false

    $production = [AHU.CampusNetwork.CampusHttpClient]::new()
    $before = $server.RequestCount
    Assert-Throws 'production client rejects test destination' ([ArgumentException]) {
        $production.GetBytes($uri, [TimeSpan]::FromSeconds(2), [Net.IPAddress]::Loopback)
    }
    Assert-Equal 'disallowed destination no request' $before $server.RequestCount

    Assert-Throws 'production client reports source bind failure' ([AHU.CampusNetwork.CampusSourceBindingException]) {
        $client.GetBytes($uri, [TimeSpan]::FromSeconds(2), [Net.IPAddress]::Parse('192.0.2.123'))
    }
    Assert-Equal 'failed bind no request' $before $server.RequestCount

    Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
    if ($script:failures -gt 0) { exit 1 }
    exit 0
} finally {
    if ($null -ne $server) { $server.Dispose() }
    Get-ChildItem -LiteralPath $testRoot -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue }
    Write-Output ('Loaded test assembly retained until process exit: ' + $testRoot)
}
