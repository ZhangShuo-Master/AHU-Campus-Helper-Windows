[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
# Exercise the real build in a private source copy. Never put the short-lived test pin in the normal tray.
$dir = Join-Path ([IO.Path]::GetTempPath()) ('AHU-SignTest-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)
$key = [Security.Cryptography.RSACng]::new(2048)
$cert = $null
try {
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=AHU test only', $key,
        [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $cert = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-1), [DateTimeOffset]::UtcNow.AddHours(1))
    $files = @('Build-All.ps1','Package-Release.ps1','dist\wv-build\wv.nupkg')
    foreach ($subdir in 'src','release') {
        $files += @(Get-ChildItem -LiteralPath (Join-Path $root $subdir) -Recurse -File |
            Where-Object { $_.Extension -in '.cs','.ps1','.psm1','.cmd','.ico','.txt' -and $_.FullName -notlike '*\src\bin\*' } |
            ForEach-Object { $_.FullName.Substring($root.Length + 1) })
    }
    foreach ($relative in $files) {
        $target = Join-Path $dir $relative
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath (Join-Path $root $relative) -Destination $target
    }
    $build = Join-Path $dir 'Package-Release.ps1'
    $output = & $build -Version '1.2.10' -SigningCertificate $cert | Select-Object -Last 1
    $manifest = [IO.File]::ReadAllBytes($output.Sha256Path)
    $signature = [IO.File]::ReadAllBytes($output.SignaturePath)
    if (!$key.VerifyData($manifest, $signature, [Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.RSASignaturePadding]::Pkcs1)) { throw 'Signature did not verify' }
    $expected = (Get-FileHash -LiteralPath $output.ZipPath -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $output.FileName
    if ([Text.Encoding]::ASCII.GetString($manifest).TrimEnd() -cne $expected) { throw 'Wrong signed manifest' }
    $assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $dir 'src\Tray\CampusTray.exe')))
    $type = $assembly.GetType('AHU.CampusNetwork.Tray.ReleasePackage', $true)
    $pin = $type.GetMethod('PublisherCertificate', [Reflection.BindingFlags]'Static,NonPublic').Invoke($null, $null)
    if ([Convert]::ToBase64String($pin) -cne [Convert]::ToBase64String($cert.RawData)) { throw 'Wrong certificate pin' }
    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$pin)
    try { if ($public.HasPrivateKey) { throw 'Public certificate expected' } } finally { $public.Dispose() }
    Write-Output 'Signed ZIP, manifest, signature and embedded public certificate verified.'
} finally {
    if ($cert) { $cert.Dispose() }
    $key.Dispose()
    if ([IO.Path]::GetDirectoryName($dir).TrimEnd('\') -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($dir) -match '^AHU-SignTest-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
