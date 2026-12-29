[CmdletBinding()]
param([switch]$IncludePowerShell7)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($IncludePowerShell7 -and $PSVersionTable.PSVersion.Major -lt 6) {
    & pwsh.exe -NoProfile -NonInteractive -File $PSCommandPath -IncludePowerShell7
    exit $LASTEXITCODE
}
$tests = @('PortalProtocol.Tests.ps1', 'CampusDetection.Tests.ps1', 'CampusHttpClient.Tests.ps1',
    'CampusAuthentication.Tests.ps1', 'CampusWifiTarget.Tests.ps1', 'CampusWorker.Tests.ps1', 'ReleaseUpdates.Tests.ps1', 'ReleaseSigning.Tests.ps1', 'ReleaseUpgrade.Tests.ps1', 'CampusDelivery.Tests.ps1')
& (Join-Path $root 'Build-All.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
foreach ($test in $tests) {
    Write-Output ('=== PS5.1 ' + $test + ' ===')
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $root ('tests\' + $test))
    if ($LASTEXITCODE -ne 0) { throw ($test + ' failed under PS5.1') }
}
if ($IncludePowerShell7) {
    foreach ($test in $tests) {
        Write-Output ('=== PS7 ' + $test + ' ===')
        & pwsh.exe -NoProfile -NonInteractive -File (Join-Path $root ('tests\' + $test))
        if ($LASTEXITCODE -ne 0) { throw ($test + ' failed under PowerShell 7') }
    }
}
$tray = Start-Process -FilePath (Join-Path $root 'src\Tray\CampusTray.exe') -ArgumentList '-SelfTest' -Wait -PassThru
if ($tray.ExitCode -ne 0) { throw 'Tray self-test failed.' }
Write-Output 'All requested tests passed.'
