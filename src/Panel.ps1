# All presentation state belongs to the WPF dispatcher. Network tasks return plain C# data.
$sources = [ordered]@{ netease='网易云音乐'; qq='QQ 音乐'; kugou='酷狗音乐'; lrclib='LRCLIB' }
$prefs.Order = @($sources.Keys)
$prefs.Enabled = @($sources.Keys)
if (!$prefs.Lyrics) { $prefs.Enabled = @() }
if ($saved.Order.Count -eq 4 -and !(Compare-Object @($sources.Keys) @($saved.Order))) {
    $prefs.Order = @($saved.Order)
}
if ($null -ne $saved.Enabled) { $prefs.Enabled = @($sources.Keys | Where-Object { $_ -in $saved.Enabled }) }
$prefs.Theme = if ($saved.Theme -in 'light','dark','auto') { $saved.Theme } else { 'auto' }
$prefs.Detail = if ($saved.Detail -in 'words','artist','time') { $saved.Detail } else { 'words' }
$prefs.Art = $saved.Art -ne $false
$prefs.Width = [SpotifyBar.TaskbarPlacement]::DefaultWidth
if ($saved.Width -is [int] -or $saved.Width -is [long]) {
    if ($saved.Width -ge [SpotifyBar.TaskbarPlacement]::MinWidth -and $saved.Width -le [SpotifyBar.TaskbarPlacement]::MaxWidth) {
        $prefs.Width = [int]$saved.Width
    }
}
[SpotifyBar.TaskbarPlacement]::PreferredWidth = $prefs.Width
$panelState = @{ Host=$null; Dirty=$true; CoverDirty=$true; Token=''; Search=@{}; Options=@{}; Load=$null; Busy=$false }
$lookups = [Collections.Specialized.OrderedDictionary]::new()
$panelState.OpenOnce = $env:SPOTIFYBAR_OPEN_PANEL -eq '1'

function Write-BarFile([string]$path,[string]$content) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $temp = $path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp,$content)
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($temp,$path,[System.Management.Automation.Language.NullString]::Value) }
        else { [IO.File]::Move($temp,$path) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Set-BarArtwork {
    $ui.CoverFrame.Visibility = if ($prefs.Art) { 'Visible' } else { 'Collapsed' }
    $artWidth = if ($prefs.Art) { 29 } else { 0 }
    $ui.Shell.Child.ColumnDefinitions[0].Width = [Windows.GridLength]::new($artWidth)
}

function Read-BarWidth([switch]$Flush) {
    $width = $panelState.Host.PendingWidth
    if ($width) {
        $panelState.Host.PendingWidth = 0
        if ($width -ge [SpotifyBar.TaskbarPlacement]::MinWidth -and $width -le [SpotifyBar.TaskbarPlacement]::MaxWidth -and $width -ne $prefs.Width) {
            $prefs.Width = $width
            [SpotifyBar.TaskbarPlacement]::PreferredWidth = $width
            $panelState.SaveWidthAt = [datetime]::UtcNow.AddMilliseconds(350)
            if (!$Flush) { Update-SpotifyBarPlacement -Window $window -Anchor $prefs.Anchor }
        }
    }
    if ($panelState.SaveWidthAt -and ($Flush -or [datetime]::UtcNow -ge $panelState.SaveWidthAt)) {
        $panelState.SaveWidthAt = $null
        try { Save-Preferences } catch { Show-PanelNotice '宽度未能保存，请检查设置文件权限' }
    }
}

function Open-BarPanel {
    try {
        if (!$panelState.Host) {
            foreach ($lib in 'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.Wpf.dll','PanelHost.dll') {
                [void][Reflection.Assembly]::LoadFrom((Join-Path $PSScriptRoot $lib))
            }
            [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::SetLoaderDllFolderPath($PSScriptRoot)
            $panelState.Host = [SpotifyBar.PanelHost]::new($PSScriptRoot,$stateDir)
        }
        $panelState.Dirty = $panelState.CoverDirty = $true
        $panelState.Host.Open($window)
    } catch {
        [void][Windows.MessageBox]::Show($_.Exception.GetBaseException().Message,'无法打开详细面板')
    }
}
function Send-PanelData($data) {
    if ($panelState.Host.Ready -and $panelState.Host.Visible) {
        $panelState.Host.Send((ConvertTo-Json -InputObject $data -Depth 7 -Compress))
    }
}
function Show-PanelNotice($text,[bool]$showLyrics=$false) {
    Send-PanelData @{kind='notice';text=$text;show=$showLyrics}
}
function Reset-BarTrack($sample) {
    $display.Key = if ($sample) { $sample.Key } else { '' }
    $panelState.Token = if ($sample) { [guid]::NewGuid().ToString('N') } else { '' }
    $panelState.Search = @{}
    $panelState.Options = @{}
    $panelState.Load = $null
    $panelState.Dirty = $panelState.CoverDirty = $true
    $display.LocalSheet = $display.Bound = $display.Sheet = $null
    $display.Offset = 0
    $display.Choice = ''
    $display.Selected = ''
    $display.Matches = @{}
    if (!$sample) { return }
    $display.Path = Get-LocalLyricPath $sample.Key
    $display.Meta = [IO.Path]::ChangeExtension($display.Path,'.json')
    if ([IO.File]::Exists($display.Path)) {
        try { $display.LocalSheet = [SpotifyBar.LyricSheet]::Parse([IO.File]::ReadAllText($display.Path)) } catch {}
    }
    if ([IO.File]::Exists($display.Meta)) {
        try {
            $binding = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($display.Meta))
            $display.Offset = [math]::Max(-15000,[math]::Min(15000,[int]$binding.Offset))
            if ($binding.Choice -in $sources.Keys -and $binding.Raw) {
                $match = [SpotifyBar.MatchResult]::new()
                $match.Source = $binding.Choice
                $match.Title = $binding.Title
                $match.Artist = $binding.Artist
                $match.Raw = $binding.Raw
                $match.Duration = $binding.Duration
                $match.Sheet = [SpotifyBar.LyricSheet]::Parse($binding.Raw)
                if ($match.Sheet.Lines.Count) { $display.Choice = $binding.Choice; $display.Bound=$match }
            }
            if ($binding.Choice -eq 'local' -and $display.LocalSheet) { $display.Choice='local' }
            if ($binding.Choice -eq 'auto') { $display.Choice='auto' }
        } catch {}
    }
}

function Save-BarChoice {
    $m = $display.Bound
    $record = @{Offset=$display.Offset;Choice=$display.Choice;Title=$m.Title;Artist=$m.Artist;Duration=$m.Duration;Raw=$m.Raw}
    Write-BarFile $display.Meta (ConvertTo-Json $record -Compress)
    $panelState.Dirty = $true
}
function Set-BarMatch($match) {
    $display.Bound = $match
    $display.Choice = $match.Source
    $display.Offset = 0
    Save-BarChoice
    Show-PanelNotice '已记住这首歌的歌词版本' $true
}

function Update-BarMatches($sample) {
    $song = $sample.Song
    $now = [datetime]::UtcNow
    $loading = $false
    $errors = 0
    $display.Selected = ''
    $display.Sheet = $null
    if ($display.Bound) {
        $display.Selected = $display.Choice
        $display.Sheet = $display.Bound.Sheet
    } elseif ($display.LocalSheet -and $display.Choice -ne 'auto') {
        $display.Selected = 'local'
        $display.Sheet = $display.LocalSheet
    }
    foreach ($id in $prefs.Order) {
        if ($id -notin $prefs.Enabled) { continue }
        $key = $id + '|' + $sample.Key
        $entry = $lookups[$key]
        if (!$entry -and $display.Choice -ne 'auto' -and ($display.LocalSheet -or $display.Bound) -and !$panelState.Host.Visible) { continue }
        if (!$entry -or ($entry.Result.Retry -and $now -gt $entry.RetryAfter)) {
            if ($entry) { $lookups.Remove($key) }
            if ($lookups.Count -ge 48) { $lookups.RemoveAt(0) }
            $task = [SpotifyBar.Lyrics]::Find($id,$song.Title,$song.Artist,$song.Album,$song.DurationMs,$false)
            $entry = @{ Task=$task; RetryAfter=$now.AddMinutes(2); Result=$null }
            $lookups.Add($key,$entry)
            $panelState.Dirty = $true
        }
        if (!$entry.Result -and $entry.Task.IsCompleted) {
            $entry.Result = $entry.Task.Result
            $panelState.Dirty = $true
        }
        $display.Matches[$id] = $entry.Result
        if (!$entry.Result) { $loading=$true; continue }
        if ($entry.Result.Retry) { $errors++ }
        if (!$display.Sheet -and $entry.Result.Best) {
            $display.Sheet = $entry.Result.Best.Sheet
            $display.Selected = $id
        }
    }
    $display.Message = if (!$prefs.Enabled.Count) { '在线歌词已关闭' }
        elseif ($loading) { '正在查找同步歌词…' }
        elseif ($errors -eq $prefs.Enabled.Count) { '歌词服务暂时无法连接' }
        elseif ($display.Matches.lrclib.Status -eq '纯音乐') { '纯音乐' }
        else { '暂无同步歌词' }
}

function Import-BarLyrics {
    $pick = [Microsoft.Win32.OpenFileDialog]::new()
    $pick.Filter = 'LRC 歌词文件 (*.lrc)|*.lrc'
    $pick.Title = '为当前歌曲选择本地歌词'
    $panelState.Host.Picking = $true
    try {
        if (!$pick.ShowDialog($panelState.Host.Owner)) { return }
        if ($shared.Sample.Key -cne $display.Key) { throw '歌曲已切换，请重新选择。' }
        if ((Get-Item -LiteralPath $pick.FileName).Length -gt 1MB) { throw '歌词文件超过 1 MB。' }
        $raw = [IO.File]::ReadAllText($pick.FileName)
        $sheet = [SpotifyBar.LyricSheet]::Parse($raw)
        if (!$sheet.Lines.Count) { throw '没有找到带时间标签的歌词。' }
        Write-BarFile $display.Path $raw
        $display.LocalSheet = $sheet
        $display.Choice = 'local'
        $display.Bound = $null
        $display.Offset = 0
        Save-BarChoice
        Show-PanelNotice '已导入本地歌词' $true
    } finally { $panelState.Host.Picking = $false }
}

function Update-ManualResults {
    if ($panelState.Load -and $panelState.Load.IsCompleted) {
        $match = $panelState.Load.Result
        $panelState.Load = $null
        if ($match) { Set-BarMatch $match } else { Show-PanelNotice '该版本没有可用的时间轴，请试试其他版本' }
    }
    if (!$panelState.Search.Count) { return }
    $items = @()
    $pending = $false
    foreach ($id in $prefs.Order) {
        $job = $panelState.Search[$id]
        if (!$job) { continue }
        if (!$job.IsCompleted) { $pending = $true; continue }
        foreach ($m in $job.Result.Items) {
            $key = $id + '-' + $m.Id
            $panelState.Options[$key] = $m
            $items += @{ id=$id; key=$key; label=$m.Label; duration=$m.Duration; available=$true }
        }
    }
    if ($items.Count -ne $panelState.ResultCount -or !$pending) {
        $panelState.ResultCount = $items.Count
        $message = if ($pending) { '正在搜索…' } else { '暂无结果，请精简歌名或更换关键词。' }
        Send-PanelData @{kind='results'; items=$items; message=$message}
    }
    if (!$pending) { $panelState.Search = @{} }
}

function Invoke-PanelAction($action,$sample) {
    $v = $action.value
    $song = $sample.Song
    switch ($action.command) {
        'hide' { $shared.Dismissed=$true; $window.Close(); return }
        'disable' {
            if ($env:SPOTIFYBAR_LAUNCHER) {
                Start-Process -FilePath $env:SPOTIFYBAR_LAUNCHER -ArgumentList '/disable-follow' -WindowStyle Hidden
            } else { $window.Close() }
            return
        }
        'theme' { if ($v -in 'auto','dark','light') { $prefs.Theme=$v; Set-PanelTheme } }
        'position' {
            if ($v -in 'auto','right','above') {
                $prefs.Anchor = (Get-Culture).TextInfo.ToTitleCase($v)
                Update-SpotifyBarPlacement -Window $window -Anchor $prefs.Anchor
                $panelState.Host.Align($window)
            }
        }
        'detail' { if ($v -in 'artist','time','words') { $prefs.Detail=$v } }
        'art' { $prefs.Art = !$prefs.Art; Set-BarArtwork }
        'sources' {
            if ($v.order.Count -ne 4 -or (Compare-Object @($sources.Keys) @($v.order))) { return }
            $prefs.Order = @($v.order)
            $prefs.Enabled = @($sources.Keys | Where-Object { $_ -in $v.enabled })
            $prefs.Lyrics = $prefs.Enabled.Count -gt 0
            $panelState.Search=@{}
            $panelState.Options=@{}
        }
        default {
            if (!$sample -or $action.token -cne $panelState.Token -or $display.Key -cne $sample.Key) { return }
            switch ($action.command) {
                { $_ -in 'previous','toggle','next' } {
                    $ui[$action.command].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
                }
                'seek' {
                    if (!$song.CanSeek) { Show-PanelNotice '当前 Spotify 会话不支持调整进度'; return }
                    $ms = [math]::Min([long]$song.DurationMs,[math]::Max([long]0,[long]$v))
                    $shared.Commands.Enqueue(@{Name='seek';Position=$ms;Title=$song.Title;Artist=$song.Artist;Created=[datetime]::UtcNow})
                }
                'import' { $panelState.Load=$null; Import-BarLyrics }
                'auto' {
                    $panelState.Load=$null
                    $display.Choice='auto'
                    $display.Bound=$null
                    $display.Offset=0
                    Save-BarChoice
                }
                'offset' {
                    $display.Offset = if ($v -eq 0) { 0 } else { [math]::Max(-15000,[math]::Min(15000,$display.Offset+[int]$v)) }
                    Save-BarChoice
                }
                'source' {
                    $panelState.Load=$null
                    if ($v -eq 'local' -and $display.LocalSheet) {
                        $display.Choice='local'
                        $display.Bound=$null
                        $display.Offset=0
                        Save-BarChoice
                        Show-PanelNotice '已使用本地歌词' $true
                    } elseif ($v -eq $display.Choice -and $display.Bound) {
                        Show-PanelNotice '正在使用这个版本' $true
                    } elseif ($v -in $prefs.Enabled -and $display.Matches[$v].Best) { Set-BarMatch $display.Matches[$v].Best }
                }
                'search' {
                    if (!$v -or $v.Length -gt 160) { return }
                    $panelState.Options=@{}
                    $panelState.Search=@{}
                    $panelState.ResultCount=-1
                    foreach ($id in $prefs.Enabled) {
                        $panelState.Search[$id]=[SpotifyBar.Lyrics]::Find($id,$v,'','',0,$true)
                    }
                }
                'choose' {
                    if ($panelState.Options[$v]) { $panelState.Load=[SpotifyBar.Lyrics]::Load($panelState.Options[$v]) }
                }
            }
            return
        }
    }
    Save-Preferences
    $panelState.Dirty=$true
}


function Send-BarFrame($sample,[long]$position) {
    $hostWindow = $panelState.Host
    if (!$hostWindow.Ready -or !$hostWindow.Visible) { return }
    $song = $sample.Song
    if ($panelState.CoverDirty) {
        $image = if ($song.CoverBytes) { [Convert]::ToBase64String($song.CoverBytes) } else { '' }
        Send-PanelData @{ kind='cover';image=$image }
        $panelState.CoverDirty = $false
    }
    if ($panelState.Dirty) {
        $rows = @()
        $credit = '暂无同步歌词'
        if ($display.LocalSheet) {
            $rows += @{id='local';key='local';label='逐行同步 · 已导入';chosen=$display.Selected -eq 'local';available=$true}
            if ($display.Selected -eq 'local') { $credit = '本地 LRC · 逐行同步' }
        }
        foreach ($id in $prefs.Order) {
            $match = $display.Matches[$id]
            $best = if ($display.Choice -eq $id) { $display.Bound } elseif ($id -in $prefs.Enabled) { $match.Best }
            $label = if (!$song) { '等待播放' }
                elseif ($best) { '逐行同步 · ' + $best.Label }
                elseif ($id -notin $prefs.Enabled) { '已关闭' }
                elseif (!$match) { '正在匹配…' }
                else { $match.Status }
            if ($id -eq $display.Selected) { $credit = $sources[$id] + ' · 逐行同步' }
            $rows += @{id=$id;key=$id;chosen=$id -eq $display.Selected;available=[bool]$best;label=$label;duration=$best.Duration}
        }
        $artist = if ($song) { (@($song.Artist,$song.Album) | Where-Object { $_ }) -join ' · ' } else { '在 Spotify 播放一首歌' }
        $lines = @()
        if ($display.Sheet) { $lines = $display.Sheet.Lines }
        Send-PanelData @{
            kind='state'; token=$panelState.Token;title=$ui.TitleLine.Text;artist=$artist;order=$prefs.Order
            enabled=$prefs.Enabled;rows=$rows;credit=$credit;offset=[int]$display.Offset;lines=$lines
            message=$ui.LyricLine.Text;theme=$prefs.Theme;light=$display.Light;anchor=$prefs.Anchor
            detail=$prefs.Detail;art=$prefs.Art;pinned=$hostWindow.Pinned
            width=$prefs.Width;minWidth=[SpotifyBar.TaskbarPlacement]::MinWidth;maxWidth=[SpotifyBar.TaskbarPlacement]::MaxWidth
            defaultWidth=[SpotifyBar.TaskbarPlacement]::DefaultWidth
            manual=[bool]($display.Bound -or $display.Selected -eq 'local')
        }
        $panelState.Dirty=$false
    }
    $row = if ($display.Sheet) { $display.Sheet.IndexAt($position-$display.Offset) } else { -1 }
    Send-PanelData @{
        kind='tick';token=$panelState.Token;position=$position;duration=[long]$song.DurationMs
        line=$ui.LyricLine.Text;width=$prefs.Width;appliedWidth=[SpotifyBar.TaskbarPlacement]::AppliedWidth
        playing=[bool]$song.IsPlaying;previous=[bool]$song.CanPrevious;next=[bool]$song.CanNext
        toggle=[bool]$song.CanToggle;seek=[bool]$song.CanSeek;row=$row
    }
}

function Read-PanelActions($sample) {
    if ($panelState.OpenOnce -and $window.Opacity -gt 0 -and ![SpotifyBar.TaskbarPlacement]::Suppressed) {
        $panelState.OpenOnce = $false
        Open-BarPanel
    }
    if (!$panelState.Host) { return }
    if ($panelState.Host.Error) {
        $errorText=$panelState.Host.Error
        $panelState.Host.Dispose()
        $panelState.Host=$null
        [void][Windows.MessageBox]::Show($errorText,'详细面板启动失败')
        return
    }
    if ($panelState.Busy) { return }
    $panelState.Busy=$true
    try {
        while ($message = $panelState.Host.Read()) {
            Invoke-PanelAction (ConvertFrom-Json -InputObject $message) $sample
            if (!$shared.Run) { return }
        }
        if ($sample) { Update-ManualResults }
    } catch { Show-PanelNotice $_.Exception.GetBaseException().Message }
    finally { $panelState.Busy=$false }
}
Set-BarArtwork
$ui.Shell.Add_PreviewMouseRightButtonUp({
    param($sender,$evt)
    $evt.Handled=$true
    Open-BarPanel
})

