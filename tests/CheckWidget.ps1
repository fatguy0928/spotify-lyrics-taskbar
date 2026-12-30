param([Parameter(Mandatory)][string]$RunDirectory)
$ErrorActionPreference='Stop'
$src = (Resolve-Path "$PSScriptRoot/../src").Path
$base = Join-Path $RunDirectory 'widget'
[void][IO.Directory]::CreateDirectory($base)
Copy-Item -LiteralPath "$src/Bar.xaml","$src/Lyrics.cs","$src/Panel.ps1" -Destination $base
$utf8=[Text.UTF8Encoding]::new($true)
function Write-Fixture($name,$text) { [IO.File]::WriteAllText((Join-Path $base $name), $text,$utf8) }
Write-Fixture 'Placement.ps1' @'
Add-Type 'namespace SpotifyBar {public static class TaskbarPlacement {public const int MinWidth=220,MaxWidth=640,DefaultWidth=301;public static int PreferredWidth;}}'
function Update-SpotifyBarPlacement($Window,$Anchor) {}
function Set-SpotifyBarVisibilityWatch($Window,[switch]$Stop) {}
'@
Write-Fixture 'Media.ps1' @'
$script:fixtureSong = [pscustomobject]@{Title='Fixture';Artist='Artist';Album='Album';DurationMs=120000;PositionMs=12000;CoverBytes=$null;IsPlaying=$false;CanPrevious=$true;CanNext=$true;CanToggle=$true}
function Get-SpotifyMedia { $script:fixtureSong }
function Invoke-SpotifyMediaCommand($Command) {
    $shared.History.Enqueue($Command)
    if ($Command -eq 'toggle') { $script:fixtureSong.IsPlaying = -not $script:fixtureSong.IsPlaying }
    return $true
}
'@
$original=[IO.File]::ReadAllText("$src/SpotifyBar.ps1")
$viewXml=[xml][IO.File]::ReadAllText("$src/Bar.xaml")
$buttons=@($viewXml.SelectNodes("//*[local-name()='Button']") | ForEach-Object {
    $_.GetAttribute('Name','http://schemas.microsoft.com/winfx/2006/xaml')
})
if (($buttons -join ',') -cne 'Previous,Toggle,Next') { throw "Unexpected visible buttons: $buttons" }
$original=$original.Replace('Local\SpotifyBar.Widget.1','Local\SpotifyBar.Test.' + [guid]::NewGuid().ToString('N'))
$original=$original.Replace("Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'SpotifyBar'",'$PSScriptRoot')
$original=$original.Replace('Lyrics = $true; Anchor','Lyrics = $false; Anchor')
$test=@'
    $stop = [datetime]::UtcNow.AddSeconds(10)
    while (-not $shared.Sample -and [datetime]::UtcNow -lt $stop) {
        Start-Sleep -Milliseconds 100
        if ($shared.Fault) { throw $shared.Fault }
    }
    if (-not $shared.Sample) { throw 'Media polling failed' }
    $lrc = Get-LocalLyricPath $shared.Sample.Key
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($lrc))
    [IO.File]::WriteAllText($lrc,"[00:00.00]intro`n[00:10.00]line two")
    Refresh-Bar
    if ($ui.TitleLine.Text -cne 'Fixture' -or $ui.LyricLine.Text -cne 'line two') { throw 'Title/clock binding failed' }
    if ($ui.PlayGlyph.Data -ne $play) { throw 'Initial paused state is incorrect' }
    $shared.History = [Collections.Concurrent.ConcurrentQueue[string]]::new()
    foreach ($id in 'Previous','Toggle','Next') {
        $ui[$id].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    }
    $deadline = [datetime]::UtcNow.AddSeconds(5)
    do {
        Start-Sleep -Milliseconds 100
        if ($shared.Fault) { throw $shared.Fault }
        $history = $shared.History.ToArray() -join ','
    } until (($history -eq 'previous,toggle,next' -and $shared.Sample.Song.IsPlaying) -or [datetime]::UtcNow -ge $deadline)
    Refresh-Bar
    if ($history -ne 'previous,toggle,next') { throw "Wrong routing: $history" }
    if ($ui.PlayGlyph.Data -ne $pause) { throw 'Playing feedback failed' }
    Start-Sleep -Milliseconds 400
    $ui.Toggle.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    $deadline = [datetime]::UtcNow.AddSeconds(5)
    while ($shared.Sample.Song.IsPlaying -and [datetime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 100
        if ($shared.Fault) { throw $shared.Fault }
    }
    Refresh-Bar
    if ($ui.PlayGlyph.Data -ne $play) { throw 'Paused feedback failed' }
    if ($prefs.Width -ne 301) { throw 'Wrong default width' }
    $panelState.Host = @{PendingWidth=480}
    Read-BarWidth
    if ([SpotifyBar.TaskbarPlacement]::PreferredWidth -ne 480 -or (Test-Path $prefsFile)) {throw 'Width preview or debounce failed'}
    $panelState.Host.PendingWidth = 700
    Read-BarWidth -Flush
    if ((Get-Content $prefsFile -Raw | ConvertFrom-Json).Width -ne 480) {throw 'Width validation or save failed'}
    $panelState.Host = $null
    '通过：默认宽度、拖动预览、越界保护与保存。'
    '通过：三个播放按钮、指令分发、播放状态和本地同步歌词。'
'@
$original=$original.Replace('[void]$app.Run($window)',$test)
$original=$original -replace '(?m)^    \[void\]\[Windows.MessageBox\]::Show\(\$_\.Exception.GetBaseException\(\).Message,.*$','    throw'
Write-Fixture 'SpotifyBar.ps1' $original
& (Join-Path $base 'SpotifyBar.ps1')
