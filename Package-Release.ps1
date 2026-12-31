[CmdletBinding()]
param(
    [ValidatePattern('\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z')]
    [string]$Version = '1.0.23',
    [string]$OutputDirectory = '',
    [Security.Cryptography.X509Certificates.X509Certificate2]$SigningCertificate
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $repoRoot 'dist' }

# 1. Cleanly rebuild Core DLL & WPF Tray EXE using Windows PowerShell 5.1 / csc.exe
$ps51 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$buildOptions = @('-ReleaseVersion', $Version)
if ($PSBoundParameters.ContainsKey('SigningCertificate')) {
    if (!$SigningCertificate -or !$SigningCertificate.HasPrivateKey) { throw 'An RSA signing certificate with its private key is required.' }
    $pub = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($SigningCertificate)
    try {
        if (!$pub -or $pub.KeySize -lt 2048 -or $pub.KeySize -gt 8192) { throw 'Expected a 2048 to 8192 bit RSA key.' }
    } finally { if ($pub) { $pub.Dispose() } }
    $buildOptions += @('-PublisherCertificate', [Convert]::ToBase64String($SigningCertificate.RawData))
}
& $ps51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'Build-All.ps1') @buildOptions
if ($LASTEXITCODE -ne 0) { throw "Build-All.ps1 failed with exit code $LASTEXITCODE." }

if (-not [IO.Directory]::Exists($OutputDirectory)) {
    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
}

$packageName = 'AHU-Campus-Helper-Windows-v' + $Version
$zipPath = Join-Path $OutputDirectory ($packageName + '.zip')
$shaPath = $zipPath + '.sha256'
$sigPath = $shaPath + '.sig'
$setupExePath = Join-Path $OutputDirectory ($packageName + '-Setup.exe')
$setupShaPath = $setupExePath + '.sha256'
$setupSigPath = $setupShaPath + '.sig'
if ([IO.File]::Exists($sigPath) -or [IO.File]::Exists($setupSigPath)) { throw 'A signature already exists. Use a fresh -OutputDirectory to avoid stale release files.' }
$stageBase = Join-Path ([IO.Path]::GetTempPath()) ('AHU-ReleaseStage-' + [Guid]::NewGuid().ToString('N'))
$stageRoot = Join-Path $stageBase $packageName

$utf8Bom = [Text.UTF8Encoding]::new($true)
function Copy-ScriptWithBom {
    param([string]$Source, [string]$Destination)
    $parent = Split-Path -Parent $Destination
    if (-not [IO.Directory]::Exists($parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $content = [IO.File]::ReadAllText($Source, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($Destination, $content, $utf8Bom)
}

try {
    New-Item -ItemType Directory -Path (Join-Path $stageRoot 'scripts') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $stageRoot 'payload\bin') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $stageRoot 'payload\Tray') -Force | Out-Null

    # Copy top-level user entrypoints and WPF graphical setup wizard
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\安装.cmd') -Destination (Join-Path $stageRoot '安装.cmd') -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\卸载.cmd') -Destination (Join-Path $stageRoot '卸载.cmd') -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\使用说明.txt') -Destination (Join-Path $stageRoot '使用说明.txt') -Force
    Copy-Item -LiteralPath (Join-Path $repoRoot 'release\启动托盘.cmd') -Destination (Join-Path $stageRoot 'scripts\启动托盘.cmd') -Force
    $setupExeSrc = Join-Path $repoRoot 'src\bin\CampusSetup.exe'
    if (-not [IO.File]::Exists($setupExeSrc)) { throw ('Missing required setup wizard binary: ' + $setupExeSrc) }
    Copy-Item -LiteralPath $setupExeSrc -Destination (Join-Path $stageRoot 'scripts\CampusSetup.exe') -Force
    # Write PS1 installer/uninstaller with UTF-8 BOM so Windows PowerShell 5.1 renders Chinese text cleanly.
    Copy-ScriptWithBom -Source (Join-Path $repoRoot 'release\scripts\Install-Release.ps1') -Destination (Join-Path $stageRoot 'scripts\Install-Release.ps1')
    Copy-ScriptWithBom -Source (Join-Path $repoRoot 'release\scripts\Uninstall-Release.ps1') -Destination (Join-Path $stageRoot 'scripts\Uninstall-Release.ps1')

    # Strict whitelist of clean payload files
    $payloadFiles = @(
        'CampusNetwork.psm1', 'CampusStorage.psm1', 'CampusConfig.psm1', 'CampusDetection.psm1',
        'CampusAuthentication.psm1', 'CampusCommands.psm1', 'CampusWorker.psm1', 'CampusDiagnostics.psm1',
        'CampusInstall.psm1', 'Login.ps1', 'Worker.ps1', 'Invoke-CampusAuthentication.ps1',
        'Runtime.ps1', 'Set-CampusCredential.ps1',
        'bin\CampusPortal.exe', 'bin\Microsoft.Web.WebView2.Core.dll', 'bin\WebView2-LICENSE.txt',
        'bin\x86\WebView2Loader.dll', 'bin\x64\WebView2Loader.dll', 'bin\arm64\WebView2Loader.dll',
        'bin\CampusNetwork.Core.dll', 'Tray\CampusTray.exe', 'Tray\CampusNetwork.Core.dll'
    )
    $srcRoot = Join-Path $repoRoot 'src'
    foreach ($rel in $payloadFiles) {
        $src = Join-Path $srcRoot $rel
        if (-not [IO.File]::Exists($src)) { throw ('Missing required release payload file: ' + $rel) }
        $dst = Join-Path (Join-Path $stageRoot 'payload') $rel
        $dstDir = Split-Path -Parent $dst
        if (-not [IO.Directory]::Exists($dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
        if ($rel -match '\.(ps1|psm1)$') {
            Copy-ScriptWithBom -Source $src -Destination $dst
        } else {
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
    }

    # Privacy & cleanliness gate: forbid credentials, ledgers, states, commands, manifests, logs, shortcuts, or backups in release package
    $forbiddenPattern = '(^|\\)((dot1x-)?credential\.xml|wifi-target\.bin.*|auth-record\.json|release-check\.json|worker-state\.json(\.heartbeat\.json)?|command\.json|install-manifest\.json|.*\.log(\..*)?|.*\.lnk|tray-runtime.*\.json|campus-backup-.*)$'
    $stagedFiles = @(Get-ChildItem -LiteralPath $stageRoot -Recurse -File)
    foreach ($file in $stagedFiles) {
        $relPath = $file.FullName.Substring($stageRoot.Length).TrimStart('\')
        if ($relPath -imatch $forbiddenPattern) {
            throw ('Forbidden private/runtime artifact detected in release staging: ' + $relPath)
        }
    }

    if ([IO.File]::Exists($zipPath)) { [IO.File]::Delete($zipPath) }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stageRoot, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $true)

    $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText($shaPath, ($hash + '  ' + [IO.Path]::GetFileName($zipPath) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))

    # Build standalone single-file Windows installer EXE embedding the exact verified release ZIP
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not [IO.File]::Exists($csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not [IO.File]::Exists($csc)) { throw '.NET Framework C# compiler was not found for single-file Setup.exe build.' }

    $bootstrapperSrc = Join-Path $repoRoot 'src\Setup\SetupBootstrapper.cs'
    $iconPath = Join-Path $repoRoot 'src\Tray\CampusTray.ico'
    $manifestPath = Join-Path $repoRoot 'src\build\App.asInvoker.manifest'
    if (-not [IO.File]::Exists($bootstrapperSrc)) { throw ('Missing SetupBootstrapper.cs: ' + $bootstrapperSrc) }

    $assemblyVer = '1.0.22.0'
    $vParts = $Version.Split('.')
    if ($vParts.Length -eq 3 -and ([int]$vParts[0] -le 65535) -and ([int]$vParts[1] -le 65535) -and ([int]$vParts[2] -le 65535)) {
        $assemblyVer = $Version + '.0'
    }
    $metaCsPath = Join-Path $stageBase 'BootstrapperMeta.g.cs'
    $metaLines = @(
        '[assembly: System.Reflection.AssemblyTitle("AHU 校园网助手 安装程序")]',
        '[assembly: System.Reflection.AssemblyDescription("AHU 校园网助手 (Windows) 官方单文件安装程序")]',
        '[assembly: System.Reflection.AssemblyProduct("AHU 校园网助手")]',
        '[assembly: System.Reflection.AssemblyCompany("AHU Campus Helper Project")]',
        ('[assembly: System.Reflection.AssemblyVersion("' + $assemblyVer + '")]'),
        ('[assembly: System.Reflection.AssemblyFileVersion("' + $assemblyVer + '")]'),
        ('[assembly: System.Reflection.AssemblyInformationalVersion("' + $Version + '")]'),
        ('[assembly: System.Reflection.AssemblyMetadata("AHU.ReleaseVersion", "' + $Version + '")]'),
        ('[assembly: System.Reflection.AssemblyMetadata("AHU.EmbeddedPackageFolder", "' + $packageName + '")]'),
        ('[assembly: System.Reflection.AssemblyMetadata("AHU.EmbeddedPackageSha256", "' + $hash + '")]')
    ) -join [Environment]::NewLine
    [IO.File]::WriteAllText($metaCsPath, $metaLines, $utf8Bom)

    if ([IO.File]::Exists($setupExePath)) { [IO.File]::Delete($setupExePath) }
    $cscArgs = @(
        '/nologo',
        '/target:winexe',
        '/platform:anycpu',
        '/optimize+',
        '/warn:4',
        '/warnaserror+',
        ('/out:' + $setupExePath),
        '/main:AHU.CampusNetwork.SetupBootstrapper.Program',
        ('/win32icon:' + $iconPath),
        ('/resource:' + $zipPath + ',AHU.CampusHelper.ReleasePackage.zip'),
        '/r:System.IO.Compression.dll',
        '/r:System.Windows.Forms.dll',
        '/r:System.Web.Extensions.dll'
    )
    if ([IO.File]::Exists($manifestPath)) {
        $cscArgs += ('/win32manifest:' + $manifestPath)
    }
    $cscArgs += @($metaCsPath, $bootstrapperSrc)
    & $csc @cscArgs
    if ($LASTEXITCODE -ne 0 -or (-not [IO.File]::Exists($setupExePath))) {
        throw "Single-file Setup.exe compilation failed with exit code $LASTEXITCODE."
    }

    $setupHash = (Get-FileHash -LiteralPath $setupExePath -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText($setupShaPath, ($setupHash + '  ' + [IO.Path]::GetFileName($setupExePath) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))

    if ($SigningCertificate) {
        $key = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($SigningCertificate)
        try {
            $signature = $key.SignData([IO.File]::ReadAllBytes($shaPath), [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            [IO.File]::WriteAllBytes($sigPath, $signature)
            $setupSignature = $key.SignData([IO.File]::ReadAllBytes($setupShaPath), [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            [IO.File]::WriteAllBytes($setupSigPath, $setupSignature)
        } finally { if ($key) { $key.Dispose() } }
    }
    $zipInfo = New-Object IO.FileInfo($zipPath)
    $setupExeInfo = New-Object IO.FileInfo($setupExePath)
    $output = [pscustomobject]@{
        Version = $Version
        FileName = $zipInfo.Name
        ZipPath = $zipInfo.FullName
        Sha256Path = $shaPath
        SignaturePath = $(if ($SigningCertificate) { $sigPath } else { $null })
        Sha256 = $hash
        SizeBytes = $zipInfo.Length
        FileCount = $stagedFiles.Count
        SetupExeFileName = $setupExeInfo.Name
        SetupExePath = $setupExeInfo.FullName
        SetupExeSha256Path = $setupShaPath
        SetupExeSignaturePath = $(if ($SigningCertificate) { $setupSigPath } else { $null })
        SetupExeSha256 = $setupHash
        SetupExeSizeBytes = $setupExeInfo.Length
    }
    Write-Output ("PACKAGED:     {0} ({1} bytes, {2} files)" -f $output.ZipPath, $output.SizeBytes, $output.FileCount)
    Write-Output ("SHA256:       {0}" -f $output.Sha256)
    Write-Output ("SETUP_EXE:    {0} ({1} bytes)" -f $output.SetupExePath, $output.SetupExeSizeBytes)
    Write-Output ("SETUP_SHA256: {0}" -f $output.SetupExeSha256)
    return $output
} finally {
    Remove-Item -LiteralPath $stageBase -Recurse -Force -ErrorAction SilentlyContinue
}
