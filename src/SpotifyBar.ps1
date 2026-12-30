param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$created = $false
$instance = [Threading.Mutex]::new($true, 'Local\SpotifyBar.Widget.1', [ref]$created)
if (-not $created) { $instance.Dispose(); return }
$stateDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'SpotifyBar'
$prefsFile = Join-Path $stateDir 'preferences.json'
$followStop = $null
try {
    if ($env:SPOTIFYBAR_STOP_EVENT) {
        $followStop = [Threading.EventWaitHandle]::OpenExisting($env:SPOTIFYBAR_STOP_EVENT)
    }
    . (Join-Path $PSScriptRoot 'Placement.ps1')
    $lyricsSource = Get-Content (Join-Path $PSScriptRoot 'Lyrics.cs') -Encoding UTF8 -Raw
    Add-Type -TypeDefinition $lyricsSource -ReferencedAssemblies 'System.dll','System.Core.dll','System.Net.Http.dll','System.Web.Extensions.dll'
    $view = [xml](Get-Content (Join-Path $PSScriptRoot 'Bar.xaml') -Raw -Encoding UTF8)
    $window = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($view))
    $ui = @{}
    foreach ($name in 'Shell','TextArea','TitleLine','LyricLine','Cover','CoverFrame','PlayGlyph','Previous','Next','Toggle') {
        $ui[$name] = $window.FindName($name)
    }
    $prefs = @{ Lyrics = $true; Anchor = 'Auto' }
    if (Test-Path -LiteralPath $prefsFile) {
        try {
            $saved = Get-Content -Raw -LiteralPath $prefsFile -Encoding UTF8 | ConvertFrom-Json
            if ($saved.Lyrics -is [bool]) { $prefs.Lyrics = $saved.Lyrics }
            if ($saved.Anchor -in 'Auto','Right','Above') { $prefs.Anchor = $saved.Anchor }
        } catch {}
    }
    function Save-Preferences {
        [IO.Directory]::CreateDirectory($stateDir) | Out-Null
        Write-BarFile $prefsFile ($prefs | ConvertTo-Json -Compress)
    }

    $shared = [hashtable]::Synchronized(@{
        Run = $true; Sample = $null; Notice = $null; Commands = [Collections.Concurrent.ConcurrentQueue[object]]::new()
    })
    # WinRT media queries run independently of WPF's dispatcher.
    $worker = [PowerShell]::Create()
    [void]$worker.AddScript({
        param($folder,$shared)
        $ErrorActionPreference = 'Stop'
        try {
            . (Join-Path $folder 'Media.ps1')
            $refreshAt = [datetime]::MinValue
            while ($shared.Run) {
                $item = $null
                if ($shared.Commands.TryDequeue([ref]$item)) {
                    if (([datetime]::UtcNow - $item.Created).TotalSeconds -lt 4) {
                        $fresh = Get-SpotifyMedia
                        if ($fresh -and $item.Title -ceq $fresh.Title -and $item.Artist -ceq $fresh.Artist) {
                            $accepted = if ($item.Name -eq 'seek') {
                                Invoke-SpotifyMediaCommand -Command seek -PositionMs $item.Position
                            } else { Invoke-SpotifyMediaCommand -Command $item.Name }
                            if (!$accepted) {
                                $shared.Notice = @('Spotify 未接受操作', [datetime]::UtcNow.AddSeconds(2))
                            }
                        }
                        $refreshAt = [datetime]::MinValue
                    }
                }
                if ([datetime]::UtcNow -ge $refreshAt) {
                    $song = Get-SpotifyMedia
                    $readAt = [datetime]::UtcNow
                    if ($song -and $song.Title) {
                        $key = @($song.Title,$song.Artist,$song.Album,$song.DurationMs) -join [char]0
                        $shared.Sample = @{ Song=$song; Key=$key; Time=$readAt }
                    } else { $shared.Sample = $null }
                    $refreshAt = [datetime]::UtcNow.AddMilliseconds(750)
                }
                Start-Sleep -Milliseconds 75
            }
        } catch {
            $shared.Fault = $_.Exception.Message
        }
    }).AddArgument($PSScriptRoot).AddArgument($shared)
    $job = $worker.BeginInvoke()

    $play = [Windows.Media.Geometry]::Parse('M1,1 Q1,0 2,0.6 L12,7 Q13,7.5 12,8 L2,14.4 Q1,15 1,14 Z')
    $pause = [Windows.Media.Geometry]::Parse('M0,1 Q0,0 1,0 H4 Q5,0 5,1 V13 Q5,14 4,14 H1 Q0,14 0,13 Z M8,1 Q8,0 9,0 H12 Q13,0 13,1 V13 Q13,14 12,14 H9 Q8,14 8,13 Z')
    $lastClick = @{}
    foreach ($id in 'Previous','Toggle','Next') {
        $ui[$id].Tag = $id.ToLowerInvariant()
        $ui[$id].Add_Click({
            param($sender,$evt)
            $now = [datetime]::UtcNow
            $cmd = [string]$sender.Tag
            $sample = $shared.Sample
            if (-not $sample) { return }
            if ($lastClick.ContainsKey($cmd) -and ($now - $lastClick[$cmd]).TotalMilliseconds -lt 350) { return }
            $lastClick[$cmd] = $now
            $shared.Commands.Enqueue(@{Name=$cmd; Title=$sample.Song.Title; Artist=$sample.Song.Artist; Created=$now})
        })
        $ui[$id].IsEnabled = $false
        [Windows.Controls.ToolTipService]::SetShowOnDisabled($ui[$id],$true)
    }
    . (Join-Path $PSScriptRoot 'Panel.ps1')

    function Set-PanelTheme {
        $light = (Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name SystemUsesLightTheme -ErrorAction SilentlyContinue) -ne 0
        if ($prefs.Theme -ne 'auto') { $light = $prefs.Theme -eq 'light' }
        if ($null -ne $display.Light -and $light -eq $display.Light) { return }
        $display.Light = $light
        $panelState.Dirty = $true
        $colors = if ($light) {
            '#F2EDE7','#DDD6CC','#36332F','#655F58','#DCD6CD','#CFC7BC'
        } else {
            '#282828','#444441','#F3F0EA','#CAC6C0','#43433F','#54544F'
        }
        $i = 0
        foreach ($resource in 'PanelBrush','EdgeBrush','InkBrush','MutedBrush','PlayBrush','HoverBrush') {
            $window.Resources[$resource] = [Windows.Media.BrushConverter]::new().ConvertFromString($colors[$i++])
        }
    }
    function Set-Cover($bytes) {
        $ui.Cover.Background = $null
        if (-not $bytes) { return }
        $stream = [IO.MemoryStream]::new([byte[]]$bytes)
        try {
            $image = [Windows.Media.Imaging.BitmapImage]::new()
            $image.BeginInit()
            $image.CacheOption = 'OnLoad'
            $image.DecodePixelWidth = 96
            $image.StreamSource = $stream
            $image.EndInit()
            $image.Freeze()
            $brush = [Windows.Media.ImageBrush]::new($image)
            $brush.Stretch = 'UniformToFill'
            $ui.Cover.Background = $brush
        } catch {} finally { $stream.Dispose() }
    }
    function Get-LocalLyricPath([string]$key) {
        $hash = [Security.Cryptography.SHA256]::Create()
        try {
            $hex = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($key))).Replace('-','')
            return Join-Path $stateDir ('lyrics\' + $hex + '.lrc')
        } finally { $hash.Dispose() }
    }
    $display = @{ Key=''; Cover=$null; LocalSheet=$null; DockAt=[datetime]::MinValue; ThemeAt=[datetime]::MinValue; Light=$null }
    function Refresh-Bar {
        if ($followStop -and $followStop.WaitOne(0)) {
            $window.Close()
            return
        }
        $now = [datetime]::UtcNow
        if ($now -ge $display.ThemeAt) { Set-PanelTheme; $display.ThemeAt = $now.AddSeconds(5) }
        if ($now -ge $display.DockAt) {
            Update-SpotifyBarPlacement -Window $window -Anchor $prefs.Anchor
            $display.DockAt = if ($window.Opacity -eq 0) { $now } else { $now.AddMilliseconds(700) }
        }
        $sample = $shared.Sample
        $song = if ($sample) { $sample.Song }
        $ui.Previous.IsEnabled = $song -and $song.CanPrevious
        $ui.Next.IsEnabled = $song -and $song.CanNext
        $ui.Toggle.IsEnabled = $song -and $song.CanToggle
        $trackKey = if ($sample) { $sample.Key } else { '' }
        if ($trackKey -cne $display.Key) { Reset-BarTrack $sample }
        Read-PanelActions $sample
        if (!$shared.Run) { return }
        $ui.PlayGlyph.Data = if ($song -and $song.IsPlaying) { $pause } else { $play }
        $ui.Toggle.ToolTip = if ($song -and $song.IsPlaying) { '暂停' } else { '播放' }
        if (-not $song) {
            $display.Key = ''
            $display.Cover = $null
            $ui.Cover.Background = $null
            $ui.TitleLine.Text = 'Spotify'
            $ui.LyricLine.Text = if ($shared.Fault) { '连接失败 · 查看提示' } else { '在 Spotify 播放一首歌' }
            $ui.TextArea.ToolTip = if ($shared.Fault) { $shared.Fault } else { '等待 Spotify 桌面客户端' }
            Send-BarFrame $null 0
            return
        }
        if (-not [object]::ReferenceEquals($song.CoverBytes,$display.Cover)) {
            Set-Cover $song.CoverBytes
            $display.Cover = $song.CoverBytes
            $panelState.CoverDirty = $true
        }
        $ui.TitleLine.Text = $song.Title
        $line = $song.Artist
        Update-BarMatches $sample
        $sheet = $display.Sheet
        $pos = [long]$song.PositionMs
        if ($song.IsPlaying) { $pos += [long][math]::Max(0,($now - $sample.Time).TotalMilliseconds) }
        if ($song.DurationMs -gt 0) { $pos = [math]::Min([long]$song.DurationMs,$pos) }
        if ($sheet -and $sheet.Lines.Length -gt 0) {
            $words = $sheet.At($pos-$display.Offset)
            if ($words) { $line = $words }
        } elseif ($prefs.Lyrics) { $line = $display.Message }
        if ($prefs.Detail -eq 'artist') { $line=$song.Artist }
        if ($prefs.Detail -eq 'time') {
            $line = '{0}:{1:00} / {2}:{3:00}' -f [math]::Floor($pos/60000),[math]::Floor($pos/1000%60),[math]::Floor($song.DurationMs/60000),[math]::Floor($song.DurationMs/1000%60)
        }
        $tooltip = @($song.Title, $song.Artist, $line, '右键打开详细面板') | Where-Object { $_ } | Select-Object -Unique
        $ui.TextArea.ToolTip = $tooltip -join [Environment]::NewLine
        $notice = $shared.Notice
        if ($notice -and $notice[1] -gt $now) { $line = $notice[0] }
        $ui.LyricLine.Text = $line
        Send-BarFrame $sample $pos
    }
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [timespan]::FromMilliseconds(200)
    $timer.Add_Tick({ Refresh-Bar })
    # Fullscreen changes are independent of media and taskbar layout refreshes.
    $visibilityTimer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Input)
    $visibilityTimer.Interval = [timespan]::FromMilliseconds(40)
    $visibilityTimer.Add_Tick({
        if ($panelState.Host.PendingWidth -or $panelState.SaveWidthAt) { Read-BarWidth }
        Update-SpotifyBarPlacement -Window $window -Anchor $prefs.Anchor -VisibilityOnly
        if ($panelState.Host.Visible -and [SpotifyBar.TaskbarPlacement]::Suppressed) { $panelState.Host.Hide() }
    })
    $window.Add_Loaded({
        Set-SpotifyBarVisibilityWatch $window
        $timer.Start()
        $visibilityTimer.Start()
        Refresh-Bar
    })
    $window.Add_Closed({
        Read-BarWidth -Flush
        Set-SpotifyBarVisibilityWatch $window -Stop
        $visibilityTimer.Stop()
        $timer.Stop()
        $shared.Run = $false
        if ($panelState.Host) { $panelState.Host.Dispose() }
    })
    $app = [Windows.Application]::new()
    [void]$app.Run($window)
} catch {
    [void][Windows.MessageBox]::Show($_.Exception.GetBaseException().Message, 'Spotify 桌面栏 · 启动失败')
} finally {
    if ($null -ne $followStop) { $followStop.Dispose() }
    if ($shared) { $shared.Run = $false }
    if ($worker) { $worker.Dispose() }
    $instance.ReleaseMutex()
    $instance.Dispose()
}
if ($shared -and $shared.Dismissed) { exit 42 }
