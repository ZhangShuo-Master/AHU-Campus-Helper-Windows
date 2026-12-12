[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UserName,
    [Parameter(Mandatory)][Security.SecureString]$Password,
    [string]$CredentialPath = (Join-Path $PSScriptRoot 'credential.xml')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$runtimePath = Join-Path $PSScriptRoot 'Runtime.ps1'
if ([IO.File]::Exists($runtimePath)) { . $runtimePath }
if ([string]::IsNullOrWhiteSpace($UserName) -or $Password.Length -eq 0) { throw 'Username and password are required.' }
$directory = Split-Path -Parent $CredentialPath
if (-not [IO.Directory]::Exists($directory)) { New-Item -ItemType Directory -Path $directory | Out-Null }
$credential = [Management.Automation.PSCredential]::new($UserName.Trim(), $Password)
$credential | Export-Clixml -LiteralPath $CredentialPath
Write-Output 'CredentialSaved'
