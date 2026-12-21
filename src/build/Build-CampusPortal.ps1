[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$src=Split-Path -Parent $PSScriptRoot
$bin=Join-Path $src 'bin'
$version='1.0.2903.40'
$expected='EF128016DD1E51C59178C827ED5B8AA3322C57AFA8675D930F8109505542AD74'
$cache=Join-Path (Split-Path -Parent $src) 'dist\wv-build'
[void][IO.Directory]::CreateDirectory($cache)
$package=Join-Path $cache 'wv.nupkg'
if(!(Test-Path -LiteralPath $package) -or (Get-FileHash $package).Hash -ne $expected){
    $url="https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$version/microsoft.web.webview2.$version.nupkg"
    & "$env:SystemRoot\System32\curl.exe" -q --fail --silent --show-error --max-time 90 --output $package $url
    if($LASTEXITCODE -or (Get-FileHash $package).Hash -ne $expected){throw 'WebView2 SDK verification failed.'}
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip=[IO.Compression.ZipFile]::OpenRead($package)
try {
    $assets=@{'lib/net462/Microsoft.Web.WebView2.Core.dll'='Microsoft.Web.WebView2.Core.dll'; 'LICENSE.txt'='WebView2-LICENSE.txt'}
    foreach($arch in 'x86','x64','arm64'){$assets["build/native/$arch/WebView2Loader.dll"]="$arch\WebView2Loader.dll"}
    foreach($item in $assets.GetEnumerator()){
        $dest=Join-Path $bin $item.Value
        [void][IO.Directory]::CreateDirectory((Split-Path $dest -Parent))
        [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry($item.Key),$dest,$true)
    }
} finally {$zip.Dispose()}
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path $csc)){$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'}
& $csc /nologo /target:exe /platform:anycpu /optimize+ /out:$bin\CampusPortal.exe /r:$bin\CampusNetwork.Core.dll /r:$bin\Microsoft.Web.WebView2.Core.dll /r:System.Windows.Forms.dll /r:System.Web.Extensions.dll /r:System.Drawing.dll (Join-Path $src 'native\CampusPortal.cs')
if($LASTEXITCODE){throw 'Portal build failed.'}
