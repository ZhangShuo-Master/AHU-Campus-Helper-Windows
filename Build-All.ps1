[CmdletBinding()]
param([string]$ReleaseVersion = '', [string]$PublisherCertificate = '')

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
& (Join-Path $root 'src\build\Build-CampusCore.ps1')
& (Join-Path $root 'src\build\Build-CampusPortal.ps1')
& (Join-Path $root 'src\build\Build-CampusTray.ps1') -ReleaseVersion $ReleaseVersion -PublisherCertificate $PublisherCertificate
& (Join-Path $root 'src\build\Build-CampusSetup.ps1') -ReleaseVersion $ReleaseVersion
