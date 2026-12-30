#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$build = Join-Path $root 'build'
[void][IO.Directory]::CreateDirectory($build)
$compiler = & (Join-Path $PSScriptRoot 'find-compiler.ps1')
$source = Join-Path $root 'src'
$launcher = Join-Path $root 'launcher/Launcher.cs'
$target = Join-Path $build 'SpotifyBar.exe'
$pending = Join-Path $build ('SpotifyBar-' + [guid]::NewGuid().ToString('N') + '.exe')
$options = @('/nologo', '/target:winexe', '/optimize+', '/platform:anycpu', '/codepage:65001',
    '/reference:System.Windows.Forms.dll', "/out:$pending")
$files = & (Join-Path $PSScriptRoot 'panel-deps.ps1') $build $compiler $source
foreach ($name in $files.Keys) {
    $options += ('/resource:"{0}",{1}' -f $files[$name],$name)
}
foreach ($name in 'Bar.xaml', 'Lyrics.cs', 'Media.ps1', 'Placement.ps1', 'SpotifyBar.ps1', 'Panel.html', 'Panel.ps1') {
    $file = (Get-Item -LiteralPath (Join-Path $source $name)).FullName
    $options += ('/resource:"{0}",{1}' -f $file,$name)
}
try {
    & $compiler @options $launcher
    if ($LASTEXITCODE -ne 0) { throw "编译失败，退出码为 $LASTEXITCODE。" }
    if ([IO.File]::Exists($target)) {
        [IO.File]::Replace($pending,$target,[System.Management.Automation.Language.NullString]::Value)
    } else {
        [IO.File]::Move($pending,$target)
    }
    Write-Output "构建成功，程序位于 $target"
} finally {
    if ([IO.File]::Exists($pending)) { [IO.File]::Delete($pending) }
}
