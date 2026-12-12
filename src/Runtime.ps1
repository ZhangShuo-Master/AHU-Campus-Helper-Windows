Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 can inherit PowerShell 7 or Microsoft Store WindowsApps PS7
# module trees when spawned from pwsh or a polluted shell. Importing Microsoft.PowerShell.Security
# before purging those paths triggers duplicate ObjectSecurity TypeData errors.
if ($PSVersionTable.PSVersion.Major -le 5) {
    $env:PSModulePath = [string]::Join([IO.Path]::PathSeparator, [string[]]@(
        [IO.Path]::Combine([Environment]::GetFolderPath('MyDocuments'), 'WindowsPowerShell\Modules'),
        [IO.Path]::Combine($env:ProgramFiles, 'WindowsPowerShell\Modules'),
        [IO.Path]::Combine($PSHOME, 'Modules')
    ))
    foreach ($name in @('Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Security')) {
        if (-not (Get-Module -Name $name)) {
            Import-Module ([IO.Path]::Combine($PSHOME, 'Modules', $name, ($name + '.psd1'))) -ErrorAction Stop
        }
    }
} else {
    foreach ($name in @('Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Security')) {
        if (-not (Get-Module -Name $name)) {
            Import-Module -Name $name -ErrorAction Stop
        }
    }
}
