[CmdletBinding()]
param(
    [switch]$SelfTest,
    [string]$MutexName = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Runtime.ps1')
$root = $PSScriptRoot
Import-Module (Join-Path $root 'CampusWorker.psm1') -Force
if (-not $MutexName) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $norm = [IO.Path]::GetFullPath($root).TrimEnd('\').ToLowerInvariant()
        $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($norm))).Replace('-', '').Substring(0, 16)
        $MutexName = 'Local\AHUCampusHelper-Worker-' + $hash
    } finally { $sha.Dispose() }
}
if ($SelfTest) {
    [pscustomobject]@{
        RootPath = $root
        ConfigPath = (Join-Path $root 'config.json')
        StatePath = (Join-Path $root 'worker-state.json')
        CommandPath = (Join-Path $root 'command.json')
        MutexName = $MutexName
    } | ConvertTo-Json
    exit 0
}
$configPath = Join-Path $root 'config.json'
$commandPath = Join-Path $root 'command.json'
$events = [AHU.CampusNetwork.CampusWindowsEventSource]::new($commandPath, $configPath)
try {
    Start-CampusWorker -ConfigPath $configPath `
        -CredentialPath (Join-Path $root 'credential.xml') -RecordPath (Join-Path $root 'auth-record.json') `
        -StatePath (Join-Path $root 'worker-state.json') -CommandPath $commandPath -EventSource $events `
        -MutexName $MutexName `
        -RouteProvider ([AHU.CampusNetwork.WindowsCampusRouteProvider]::new()) `
        -HttpClient ([AHU.CampusNetwork.CampusHttpClient]::new())
} finally {
    $events.Dispose()
}
