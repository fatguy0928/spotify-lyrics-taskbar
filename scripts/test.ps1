#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$tests = Join-Path $root 'tests'
$build = Join-Path $root 'build'
$run = Join-Path $build ('tests-' + [guid]::NewGuid().ToString('N'))
$compiler = & (Join-Path $PSScriptRoot 'find-compiler.ps1')
$shell = Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe'
[void][IO.Directory]::CreateDirectory($run)

# 编译后的文件在测试中只用于读取内嵌资源，避免启动实际的桌面栏。
& (Join-Path $PSScriptRoot 'build.ps1')
$assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $build 'SpotifyBar.exe')))
$names = 'Bar.xaml', 'Lyrics.cs', 'Media.ps1', 'Placement.ps1', 'SpotifyBar.ps1', 'Panel.html', 'Panel.ps1'
$dependencies = 'PanelHost.dll','Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.Wpf.dll','WebView2-LICENSE.txt','WebView2-NOTICE.txt','WebView2Loader.x64.dll','WebView2Loader.x86.dll','WebView2Loader.arm64.dll'
if (Compare-Object ($assembly.GetManifestResourceNames() | Sort-Object) (($names + $dependencies) | Sort-Object)) {
    throw '打包的资源清单与源码不符。'
}
foreach ($name in $names) {
    $stream = $assembly.GetManifestResourceStream($name)
    try {
        $embedded = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash
        $source = (Get-FileHash -LiteralPath (Join-Path $root "src/$name") -Algorithm SHA256).Hash
        if ($embedded -ne $source) { throw "打包的 $name 与源码不符。" }
    } finally { $stream.Dispose() }
}

& $shell -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $tests 'CheckWidget.ps1') -RunDirectory $run
if ($LASTEXITCODE -ne 0) { throw '播放按钮或歌词测试失败。' }
& $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tests 'CheckStartupPlacement.ps1')
if ($LASTEXITCODE -ne 0) { throw '冷启动定位测试失败。' }

foreach ($name in 'CheckFollow', 'CheckWindowFollow') {
    $exe = Join-Path $run "$name.exe"
    & $compiler /nologo /codepage:65001 /target:exe "/main:$name" /reference:System.Windows.Forms.dll "/out:$exe" (Join-Path $root 'launcher/Launcher.cs') (Join-Path $tests "$name.cs")
    if ($LASTEXITCODE -ne 0) { throw "无法编译 $name。" }
    & $exe (Join-Path $run $name)
    if ($LASTEXITCODE -ne 0) { throw "窗口联动测试 $name 失败。" }
}
Write-Output '全部通过：程序资源、播放按钮、歌词、冷启动定位和窗口联动。'
