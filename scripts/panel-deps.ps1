param($Build,$Compiler,$Source)
$ErrorActionPreference = 'Stop'
$sdk = Join-Path $Build 'WebView2-1.0.2903.40'
$package = "$sdk.zip"
$hash = 'EF128016DD1E51C59178C827ED5B8AA3322C57AFA8675D930F8109505542AD74'
if (!(Test-Path -LiteralPath $package)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri 'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.2903.40/microsoft.web.webview2.1.0.2903.40.nupkg' -OutFile "$package.part"
    Move-Item -LiteralPath "$package.part" -Destination $package
}
if ((Get-FileHash $package).Hash -ne $hash) { throw 'WebView2 SDK 校验失败。' }
if (!(Test-Path "$sdk/complete")) {
    Expand-Archive -LiteralPath $package -DestinationPath $sdk -Force
    New-Item -Path "$sdk/complete" -ItemType File | Out-Null
}
$framework = Split-Path $Compiler
$wpf = Join-Path $framework 'WPF'
$references = @('WindowsBase','PresentationCore','PresentationFramework') | ForEach-Object { "/reference:$wpf\$_.dll" }
$files = @{}
foreach ($item in 'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.Wpf.dll') {
    $files[$item] = Join-Path $sdk "lib/net462/$item"
    $references += '/reference:' + $files[$item]
}
foreach ($arch in 'x64','x86','arm64') {
    $files["WebView2Loader.$arch.dll"] = Join-Path $sdk "runtimes/win-$arch/native/WebView2Loader.dll"
}
$files['WebView2-LICENSE.txt'] = Join-Path $sdk 'LICENSE.txt'
$files['WebView2-NOTICE.txt'] = Join-Path $sdk 'NOTICE.txt'
$files['PanelHost.dll'] = Join-Path $Build 'PanelHost.dll'
& $Compiler /nologo /target:library /optimize+ /codepage:65001 /reference:System.Xaml.dll @references "/out:$($files['PanelHost.dll'])" (Join-Path $Source 'PanelHost.cs')
if ($LASTEXITCODE -ne 0) { throw '面板编译失败。' }
return $files
