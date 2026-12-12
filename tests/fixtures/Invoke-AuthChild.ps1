[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$StateDirectory,
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][int]$ServerPort,
    [Parameter(Mandatory)][string]$ResultName,
    [Parameter(Mandatory)][string]$MutexName,
    [ValidateSet('Auth', 'Crash')][string]$Mode = 'Auth'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
try {
    Import-Module (Join-Path $SourceRoot 'CampusAuthentication.psm1') -Force
    Import-Module (Join-Path $SourceRoot 'CampusDetection.Fixtures.dll') -Force
    if ($Mode -eq 'Crash') {
        $record = & (Get-Module CampusAuthentication) { New-AuthRecord }
        $now = [DateTime]::UtcNow
        $record.attemptId = [Guid]::NewGuid().ToString('N')
        $record.pending = $true
        $record.lastAttemptUtc = $now.ToString('o')
        $record.cooldownUntilUtc = $now.AddSeconds(15).ToString('o')
        $record.outcome = 'Pending'
        $record.lastReason = 'AttemptRecorded'
        & (Get-Module CampusAuthentication) { param($Path, $Record) Write-AuthRecord $Path $Record } (Join-Path $StateDirectory 'auth-record.json') $record
        exit 23
    }
    $route = [AHU.CampusNetwork.CampusRouteSnapshot]::new()
    $route.InterfaceIndex = 12
    $route.InterfaceName = 'synthetic-campus'
    $route.InterfaceDescription = 'synthetic adapter'
    $route.InterfaceType = 6
    $route.OperationalStatus = 1
    $route.SourceIPv4 = '127.0.0.1'
    $route.IsPhysicalAdapter = $true
    $provider = [AHU.CampusNetwork.Tests.LoopbackRouteProvider]::new([AHU.CampusNetwork.CampusRouteSnapshot[]]@($route))
    $client = [AHU.CampusNetwork.Tests.LoopbackHttpClient]::new($ServerPort)
    $result = Invoke-CampusAuthentication -ConfigPath (Join-Path $StateDirectory 'config.json') `
        -CredentialPath (Join-Path $StateDirectory 'credential.xml') -RecordPath (Join-Path $StateDirectory 'auth-record.json') `
        -RouteProvider $provider -HttpClient $client -MutexName $MutexName -StatusTimeoutMs 1000 -InternetTimeoutMs 300
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $StateDirectory ($ResultName + '.json')) -Encoding UTF8
    exit 0
} catch {
    [pscustomobject]@{ Outcome = 'ChildError'; ErrorType = $_.Exception.GetBaseException().GetType().FullName; ErrorMessage = $_.Exception.GetBaseException().Message } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $StateDirectory ($ResultName + '.json')) -Encoding UTF8
    exit 1
}
