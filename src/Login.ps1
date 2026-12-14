[CmdletBinding()]
param([switch]$SelfTest)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Runtime.ps1')
$root = $PSScriptRoot
Import-Module (Join-Path $root 'CampusWorker.psm1') -Force
Import-Module (Join-Path $root 'CampusDiagnostics.psm1') -Force
Import-Module (Join-Path $root 'CampusConfig.psm1') -Force
if ($SelfTest) {
    [pscustomobject]@{ RootPath = $root; ConfigPath = (Join-Path $root 'config.json'); CredentialPath = (Join-Path $root 'credential.xml'); StatePath = (Join-Path $root 'worker-state.json') } | ConvertTo-Json
    exit 0
}
$code = 5
try {
    $config = Get-CampusConfig (Join-Path $root 'config.json')
    if ($config.Reliable -and -not $config.App.loginScriptEnabled) {
        Write-CampusActivity (New-CampusActivity (Join-Path $root 'campus.log') $config.Logging.maxFileSizeMb) Service Disabled Startup
        Write-CampusLog -Path (Join-Path $root 'campus.log') -Component Startup -Event 'LoginSkipped' -Fields @{ status = 'StartupDisabled' }
        [pscustomobject]@{ Outcome = 'StartupDisabled'; Submissions = 0; Reason = 'LoginScriptDisabled' }
        exit 0
    }
    $result = Invoke-CampusStartupLogin -ConfigPath (Join-Path $root 'config.json') `
        -CredentialPath (Join-Path $root 'credential.xml') -RecordPath (Join-Path $root 'auth-record.json') `
        -RouteProvider ([AHU.CampusNetwork.WindowsCampusRouteProvider]::new()) `
        -HttpClient ([AHU.CampusNetwork.CampusHttpClient]::new())
    $code = switch ($result.Outcome) {
        { $_ -in @('Accepted', 'AlreadyOnline', 'ConfirmedOnline', 'InternetAvailable', 'InternetRestored', 'Cooldown', 'Paused') } { 0 }
        'Rejected' { 1 }
        { $_ -in @('CredentialUnavailable', 'CredentialChanged') } { 2 }
        { $_ -in @('NetworkReadyTimeout', 'DetectionSkipped', 'BudgetExhausted') } { 3 }
        { $_ -in @('ConfigInvalid', 'ConfigUnreadable', 'ConfigUnreliable') } { 4 }
        default { 5 }
    }
    Write-CampusLog -Path (Join-Path $root 'campus.log') -Component Startup -Event 'LoginCompleted' -Fields @{ status = $result.Outcome; result = $result.Reason; submissions = $result.Submissions }
    $result
} catch {
    $code = 5
    $errorType = $_.Exception.GetBaseException().GetType().FullName
    try { Write-CampusLog -Path (Join-Path $root 'campus.log') -Component Startup -Level Error -Event 'LoginFailed' -Fields @{ errorType = $errorType } } catch { }
    [pscustomobject]@{ Outcome = 'LocalError'; Submissions = 0; Reason = 'StartupLocalError'; ErrorType = $errorType }
} finally {
    exit $code
}
