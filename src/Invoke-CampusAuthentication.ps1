[CmdletBinding()]
param(
    [switch]$SelfTest,
    [ValidateRange(0, 120)][int]$LockWaitSeconds = 0,
    [ValidateRange(1, 60000)][int]$StatusTimeoutMs = 8000,
    [ValidateRange(1, 60000)][int]$InternetTimeoutMs = 5000
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Runtime.ps1')
$root = $PSScriptRoot
Import-Module (Join-Path $root 'CampusAuthentication.psm1') -Force
if ($SelfTest) {
    [pscustomobject]@{ RootPath = $root; ConfigPath = (Join-Path $root 'config.json'); CredentialPath = (Join-Path $root 'credential.xml'); RecordPath = (Join-Path $root 'auth-record.json') } | ConvertTo-Json
    exit 0
}
Import-Module (Join-Path $root 'CampusDiagnostics.psm1') -Force
Import-Module (Join-Path $root 'CampusConfig.psm1') -Force
$configPath = Join-Path $root 'config.json'
$journal = New-CampusActivity $configPath (Get-CampusConfig $configPath).Logging.maxFileSizeMb
Write-CampusActivity $journal Command Authenticate Manual
$result = Invoke-CampusAuthentication -EntryPoint Manual -ConfigPath $configPath `
    -CredentialPath (Join-Path $root 'credential.xml') -RecordPath (Join-Path $root 'auth-record.json') `
    -RouteProvider ([AHU.CampusNetwork.WindowsCampusRouteProvider]::new()) `
    -HttpClient ([AHU.CampusNetwork.CampusHttpClient]::new()) `
    -LockWaitSeconds $LockWaitSeconds -StatusTimeoutMs $StatusTimeoutMs -InternetTimeoutMs $InternetTimeoutMs
Write-CampusLoginActivity $journal $result Manual
$result
