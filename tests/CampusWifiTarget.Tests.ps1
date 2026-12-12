[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$test = Join-Path ([IO.Path]::GetTempPath()) ('CampusWifiTarget-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $test
$dll = Join-Path $test 'FakeWlan.dll'
$file = Join-Path $test 'wifi-target.bin'
$script:checks = 0
function Assert-WifiCondition([bool]$Condition, [string]$Label) {
    $script:checks++
    if (-not $Condition) { throw $Label }
}

try {
    $compiler = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (!(Test-Path $compiler)) { $compiler = Join-Path $env:windir 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    & $compiler /nologo /target:library /out:$dll /r:System.Security.dll (Join-Path $root 'src\native\CampusWlan.cs') `
        (Join-Path $root 'src\native\CampusWifiTarget.cs') (Join-Path $PSScriptRoot 'fixtures\FakeWlanApi.cs')
    if ($LASTEXITCODE) { throw 'WLAN test build failed' }
    $null = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dll))
    $type = [AHU.CampusNetwork.NativeCampusWlanReconnector]
    $name = $type::ProfileName
    $open = '<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>Example-Campus</name><SSIDConfig><SSID><name>Test SSID</name></SSID></SSIDConfig><connectionType>ESS</connectionType><MSM><security><authEncryption><authentication>open</authentication><encryption>none</encryption></authEncryption></security></MSM></WLANProfile>'
    $type::ProfileXml = $open
    $native = $type::new($test)
    Assert-WifiCondition ($native.RememberTarget($name) -eq 'Saved') 'capture selected profile'
    Assert-WifiCondition ($native.RememberTarget($name) -eq 'Current') 'skip redundant writes'
    Assert-WifiCondition (![IO.File]::ReadAllText($file).Contains('Test SSID')) 'DPAPI envelope'
    Assert-WifiCondition ($native.TryConnectDetailed($name).Accepted -and $type::Mode -eq 0) 'saved profile takes priority'
    $type::Saved = $false
    $native = $type::new($test)
    Assert-WifiCondition ($native.RememberTarget($name) -eq 'Retained') 'survives forget and restart'
    Assert-WifiCondition (!$native.HasRememberedTarget('example-campus')) 'exact target only'
    $calls = $type::Calls
    Assert-WifiCondition (!$native.TryConnectDetailed('Other').Accepted -and $type::Calls -eq $calls) 'no unrelated fallback'
    $type::RadioOn = $false
    $probe = $native.ProbeRadioStateForProfile($name)
    Assert-WifiCondition ($probe.TargetProfileFound -and $probe.TargetProfileChecked) 'radio policy sees target after forget'
    Assert-WifiCondition (!$native.TryConnectDetailed($name).Accepted -and $type::Calls -eq $calls) 'no connect while radio off'
    if ([AHU.CampusNetwork.CampusAirplaneModeDetector]::Probe() -ne 'On') {
        Assert-WifiCondition ($native.TryEnableSoftwareRadio($name).Accepted) 'radio enable after forget'
    }
    $type::RadioOn = $true
    $attempt = $native.TryConnectDetailed($name)
    Assert-WifiCondition ($attempt.Accepted -and $attempt.UsedTemporaryProfile -and $type::Mode -eq 1) 'temporary connection'
    Assert-WifiCondition ($type::LastArgument -ceq $open -and !$type::Saved) 'exact XML, no persistent profile'
    $type::Denied = $true
    Assert-WifiCondition (!$native.TryConnectDetailed($name).UsedTemporaryProfile) 'profile lookup denial is not a forgotten network'
    $type::Denied = $false
    [IO.File]::WriteAllText($file, 'corrupt')
    $calls = $type::Calls
    Assert-WifiCondition (!$native.TryConnectDetailed($name).Accepted -and $type::Calls -eq $calls) 'no guessing open network after damage'
    $type::Saved = $true
    $type::ProfileXml = $open.Replace('</security>', '<sharedKey><protected>false</protected><keyMaterial>fake</keyMaterial></sharedKey></security>')
    Assert-WifiCondition ($native.RememberTarget($name) -eq 'Unavailable') 'reject plaintext key'
    $type::ProfileXml = $type::ProfileXml.Replace('false','true').Replace('>open<','>WPA2PSK<').Replace('>none<','>AES<')
    Assert-WifiCondition ($native.RememberTarget($name) -eq 'Saved') 'preserve protected profile'
    $type::Saved = $false
    Assert-WifiCondition ($native.TryConnectDetailed($name).Accepted -and $type::LastArgument.Contains('WPA2PSK')) 'no authentication downgrade'
    Assert-WifiCondition ($native.RememberTarget('') -eq 'Cleared' -and !(Test-Path -LiteralPath $file)) 'clear selection'
    Assert-WifiCondition (!$native.TryConnectDetailed($name).Accepted) 'cleared copy cannot reconnect'
    Write-Output "Checks: $script:checks; failures: 0"
} finally {
    foreach ($artifact in @($dll, $file)) { if ([IO.File]::Exists($artifact)) { [IO.File]::Delete($artifact) } }
    [IO.Directory]::Delete($test, $false)
}
