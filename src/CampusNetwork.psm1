Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function ConvertFrom-PortalJson {
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSCustomObject])]
    param(
        [AllowEmptyString()]
        [string]$Text
    )

    # Keep parser errors free of response content: Portal replies must never reach logs.
    try {
        $value = $Text.Trim()
        if ($value -match '(?s)^campusCheck\s*\((.*)\)\s*;?\s*$') {
            $value = $Matches[1]
        }
        # A leading space inside JSONP would otherwise hide the root token in PS5.1.
        $value = $value.Trim()
        # PowerShell can unroll a single-element array in the pipeline; reject it by its root token.
        if ($value.StartsWith('[')) {
            throw 'Invalid portal response.'
        }
        $result = $value | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $result -or $result -isnot [System.Management.Automation.PSCustomObject]) {
            throw 'Invalid portal response.'
        }
        # Both status and login replies carry result; ret_code alone is not enough.
        if ($null -eq $result.PSObject.Properties['result']) {
            throw 'Invalid portal response.'
        }
        return $result
    } catch {
        throw [System.ArgumentException]::new('Invalid portal response.')
    }
}

function Get-PortalField {
    param($Object, [string]$Name)

    if ($null -ne $Object.PSObject.Properties[$Name]) {
        $value = $Object.$Name
        if ($null -ne $value -and $value -isnot [System.Array]) {
            return [string]$value
        }
    }
    return ''
}

function Get-PortalStatus {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Text
    )

    $status = [pscustomobject]@{
        State       = 'Unknown'
        Result      = ''
        ClientIPv4  = ''
        ClientMac   = ''
    }

    try {
        $response = ConvertFrom-PortalJson $Text
        $value = Get-PortalField $response 'result'
        if ($value -notin @('0', '1')) { return $status }

        # Both online and offline replies supply the client identity needed for admission checks.
        $status.ClientIPv4 = Get-PortalField $response 'v46ip'
        if (-not $status.ClientIPv4) { $status.ClientIPv4 = Get-PortalField $response 'ss5' }
        $status.ClientMac = Get-PortalField $response 'ss4'
        if ($value -eq '1') {
            $status.State = 'Online'
        } else {
            $status.State = 'Offline'
        }
        $status.Result = $value
    } catch {
        # Missing fields, unknown values, HTML, JSONP failures and malformed JSON are unknown.
    }
    return $status
}

function Get-PortalLoginResult {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()]
        [string]$Text
    )

    $result = [pscustomobject]@{ Classification = 'Unknown'; RetCode = '' }

    try {
        $response = ConvertFrom-PortalJson $Text
        # Do not let a numeric ret_code turn a missing/unknown result into a rejection.
        $resultValue = Get-PortalField $response 'result'
        if ($resultValue -notin @('0', '1', 'ok')) { return $result }

        $serverCode = Get-PortalField $response 'ret_code'
        if ($serverCode -match '^\d{1,4}$') {
            $result.RetCode = $serverCode
            # ret_code=2 means this terminal is already online, not a rejected login.
            if ([int]$serverCode -eq 2) {
                $result.Classification = 'AlreadyOnline'
                return $result
            }
        }
        if ($resultValue -in @('1', 'ok')) {
            $result.Classification = 'Accepted'
        } elseif ($result.RetCode) {
            # A known offline result plus an explicit numeric server code is a rejection.
            $result.Classification = 'Rejected'
        }
    } catch {
        # An unparseable or incomplete login reply cannot confirm either acceptance or rejection.
    }
    return $result
}

function ConvertTo-PortalQuery {
    [CmdletBinding()]
    param([System.Collections.IDictionary]$Fields)

    return (($Fields.GetEnumerator() | ForEach-Object {
        [uri]::EscapeDataString([string]$_.Key) + '=' + [uri]::EscapeDataString([string]$_.Value)
    }) -join '&')
}

Export-ModuleMember -Function ConvertFrom-PortalJson,Get-PortalStatus,Get-PortalLoginResult,ConvertTo-PortalQuery
