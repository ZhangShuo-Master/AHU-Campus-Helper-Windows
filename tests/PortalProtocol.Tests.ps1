[CmdletBinding()]
param(
    [string]$ModulePath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $ModulePath) {
    $ModulePath = Join-Path (Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent) 'src\CampusNetwork.psm1'
}
Import-Module $ModulePath -Force

$script:checks = 0
$script:failures = 0

function Assert-Equal {
    param(
        [string]$Name,
        $Expected,
        $Actual
    )
    $script:checks++
    $expectedText = if ($null -eq $Expected) { '<null>' } else { [string]$Expected }
    $actualText = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
    if ($expectedText -cne $actualText) {
        $script:failures++
        Write-Output ("FAIL {0}: expected [{1}], actual [{2}]" -f $Name, $expectedText, $actualText)
    }
}

function Assert-UnknownStatus {
    param([string]$Name, [string]$Text)
    $actual = Get-PortalStatus -Text $Text
    Assert-Equal ($Name + ': state') 'Unknown' $actual.State
    Assert-Equal ($Name + ': result') '' $actual.Result
}

function Assert-UnknownLogin {
    param([string]$Name, [string]$Text)
    $actual = Get-PortalLoginResult -Text $Text
    Assert-Equal ($Name + ': classification') 'Unknown' $actual.Classification
    Assert-Equal ($Name + ': ret_code') '' $actual.RetCode
}

$statusCases = @(
    @{ Name = 'ordinary JSON online'; Text = '{"result":1,"v46ip":"10.10.10.10","ss4":"001122334455","extra":"ignored"}'; State = 'Online'; Result = '1' },
    @{ Name = 'ordinary JSON offline'; Text = '{"result":0,"v46ip":"0.0.0.0"}'; State = 'Offline'; Result = '0' },
    @{ Name = 'numeric zero and one'; Text = '{"result":1}'; State = 'Online'; Result = '1' },
    @{ Name = 'unknown status value'; Text = '{"result":9}'; State = 'Unknown'; Result = '' },
    @{ Name = 'non-numeric status value'; Text = '{"result":"unknown"}'; State = 'Unknown'; Result = '' },
    @{ Name = 'case-sensitive status value'; Text = '{"result":"OK"}'; State = 'Unknown'; Result = '' },
    @{ Name = 'null status value'; Text = '{"result":null}'; State = 'Unknown'; Result = '' },
    @{ Name = 'array status value'; Text = '{"result":[1]}'; State = 'Unknown'; Result = '' },
    @{ Name = 'missing result'; Text = '{"v46ip":"10.10.10.10"}'; State = 'Unknown'; Result = '' }
)
foreach ($case in $statusCases) {
    $actual = Get-PortalStatus -Text $case.Text
    Assert-Equal ($case.Name + ': state') $case.State $actual.State
    Assert-Equal ($case.Name + ': result') $case.Result $actual.Result
}

$online = Get-PortalStatus -Text $statusCases[0].Text
Assert-Equal 'online client IPv4' '10.10.10.10' $online.ClientIPv4
Assert-Equal 'online client MAC' '001122334455' $online.ClientMac

$offline = Get-PortalStatus -Text '{"result":0,"ss5":"192.0.2.7","ss4":"AABBCCDDEEFF"}'
Assert-Equal 'offline client IPv4 fallback' '192.0.2.7' $offline.ClientIPv4
Assert-Equal 'offline client MAC' 'AABBCCDDEEFF' $offline.ClientMac

$offlinePreferred = Get-PortalStatus -Text '{"result":0,"v46ip":"198.51.100.8","ss5":"192.0.2.7","ss4":"001122334455"}'
Assert-Equal 'offline client IPv4 priority' '198.51.100.8' $offlinePreferred.ClientIPv4
Assert-Equal 'offline preferred client MAC' '001122334455' $offlinePreferred.ClientMac

$onlineFallback = Get-PortalStatus -Text '{"result":1,"v46ip":"","ss5":"192.0.2.9","ss4":"AABBCCDDEEFF"}'
Assert-Equal 'online empty v46ip fallback' '192.0.2.9' $onlineFallback.ClientIPv4
Assert-Equal 'online fallback client MAC' 'AABBCCDDEEFF' $onlineFallback.ClientMac

$onlineMissingFallback = Get-PortalStatus -Text '{"result":1,"ss5":"192.0.2.10","ss4":"001122334455"}'
Assert-Equal 'online missing v46ip fallback' '192.0.2.10' $onlineMissingFallback.ClientIPv4

$gb2312 = [Text.Encoding]::GetEncoding(936)
$jsonpOffline = 'campusCheck({"result":0,"v46ip":"0.0.0.0","备注":"合成样例"});'
$jsonpOfflineText = $gb2312.GetString($gb2312.GetBytes($jsonpOffline))
$jsonpOfflineStatus = Get-PortalStatus -Text $jsonpOfflineText
Assert-Equal '936 JSONP offline state' 'Offline' $jsonpOfflineStatus.State
Assert-Equal '936 JSONP offline result' '0' $jsonpOfflineStatus.Result
Assert-Equal '936 JSONP offline client IPv4' '0.0.0.0' $jsonpOfflineStatus.ClientIPv4

$jsonpOnline = Get-PortalStatus -Text '  campusCheck ( {"result":1} ) ;  '
Assert-Equal 'JSONP online with whitespace' 'Online' $jsonpOnline.State

Assert-UnknownStatus 'HTML' '<html><body>Authentication required</body></html>'
Assert-UnknownStatus 'HTML containing JSON' '<html>{"result":1}</html>'
Assert-UnknownStatus 'malformed JSON' '{"result":1'
Assert-UnknownStatus 'empty response' ''
Assert-UnknownStatus 'JSON null' 'null'
Assert-UnknownStatus 'JSON array' '[{"result":1}]'
Assert-UnknownStatus 'JSONP array without leading space' 'campusCheck([{"result":1}]);'
Assert-UnknownStatus 'JSONP array with leading space' 'campusCheck(   [{"result":1}] );'
Assert-UnknownStatus 'JSON array with leading space' '   [{"result":1}]'
Assert-UnknownStatus 'JSON string' '"result=1"'
Assert-UnknownStatus 'JSONP trailing content' 'campusCheck({"result":1}) extra'
Assert-UnknownStatus 'unrecognized callback' 'otherCallback({"result":1})'

$loginCases = @(
    @{ Name = 'accepted result one'; Text = '{"result":1,"ret_code":0}'; Classification = 'Accepted'; RetCode = '0' },
    @{ Name = 'accepted result ok'; Text = '{"result":"ok","ret_code":0}'; Classification = 'Accepted'; RetCode = '0' },
    @{ Name = 'already online'; Text = '{"result":0,"ret_code":2}'; Classification = 'AlreadyOnline'; RetCode = '2' },
    @{ Name = 'numeric already online in JSONP'; Text = 'campusCheck({"result":1,"ret_code":2});'; Classification = 'AlreadyOnline'; RetCode = '2' },
    @{ Name = 'rejected'; Text = '{"result":0,"ret_code":1}'; Classification = 'Rejected'; RetCode = '1' },
    @{ Name = 'explicit large rejection code'; Text = '{"result":0,"ret_code":1234}'; Classification = 'Rejected'; RetCode = '1234' }
)
foreach ($case in $loginCases) {
    $actual = Get-PortalLoginResult -Text $case.Text
    Assert-Equal ($case.Name + ': classification') $case.Classification $actual.Classification
    Assert-Equal ($case.Name + ': ret_code') $case.RetCode $actual.RetCode
}

Assert-UnknownLogin 'missing result' '{"ret_code":2}'
Assert-UnknownLogin 'ret_code alone' '{"ret_code":1}'
Assert-UnknownLogin 'unknown result without server code' '{"result":9}'
Assert-UnknownLogin 'unknown server code' '{"result":0,"ret_code":"unknown"}'
Assert-UnknownLogin 'null result with numeric code' '{"result":null,"ret_code":9}'
Assert-UnknownLogin 'unknown result with numeric code' '{"result":9,"ret_code":9}'
Assert-UnknownLogin 'unknown string result with numeric code' '{"result":"fail","ret_code":9}'
Assert-UnknownLogin 'array result with numeric code' '{"result":[0],"ret_code":9}'
Assert-UnknownLogin 'null result with already-online code' '{"result":null,"ret_code":2}'
Assert-UnknownLogin 'unknown result with already-online code' '{"result":9,"ret_code":2}'
Assert-UnknownLogin 'array result with already-online code' '{"result":[0],"ret_code":2}'
Assert-UnknownLogin 'known result without server code' '{"result":0}'
Assert-UnknownLogin 'JSONP array login' 'campusCheck(  [{"result":1,"ret_code":0}] );'
Assert-UnknownLogin 'server code with unknown prefix' '{"result":0,"ret_code":"error 1"}'
Assert-UnknownLogin 'server code array' '{"result":0,"ret_code":[1]}'
Assert-UnknownLogin 'login HTML' '<html>Login failed</html>'
Assert-UnknownLogin 'login malformed JSON' '{"result":1,'
Assert-UnknownLogin 'login empty' ''

$parserThrew = $false
try {
    $null = ConvertFrom-PortalJson -Text '<html>synthetic-marker</html>'
} catch {
    $parserThrew = $true
    Assert-Equal 'parser error is sanitized' 'Invalid portal response.' $_.Exception.Message
}
Assert-Equal 'parser rejects HTML' $true $parserThrew

foreach ($arrayText in @('   [{"result":1}]', 'campusCheck(   [{"result":1}] );')) {
    $parserThrew = $false
    try {
        $null = ConvertFrom-PortalJson -Text $arrayText
    } catch {
        $parserThrew = $true
        Assert-Equal 'array parser error is sanitized' 'Invalid portal response.' $_.Exception.Message
    }
    Assert-Equal 'parser rejects array root with whitespace' $true $parserThrew
}

Write-Output ("Checks: {0}; failures: {1}" -f $script:checks, $script:failures)
if ($script:failures -gt 0) { exit 1 }
exit 0
