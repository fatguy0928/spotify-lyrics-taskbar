# Windows PowerShell 5.1, Windows 10 version 1809 or newer.
# Dot-source once per runspace. Keep polling and commands off the UI thread.
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$script:SbMediaManagerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType=WindowsRuntime]
$script:SbMediaPropertiesType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType=WindowsRuntime]
$script:SbCoverStreamType = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType=WindowsRuntime]
$script:SbAsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1
# Reflection preserves WinRT interface projection for COM streams under PowerShell 5.1.
$script:SbAsStream = [System.IO.WindowsRuntimeStreamExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsStream' -and $_.GetParameters().Length -eq 1
}
$script:SbMediaManager = $null
$script:SbCoverKey = $null
$script:SbCoverBytes = $null
$script:SbCoverAttempt = [datetime]::MinValue

function Wait-SpotifyWinRT($Operation, [type]$ResultType) {
    $task = $script:SbAsTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait(1800)) {
        throw [TimeoutException]::new('Windows media session timed out.')
    }
    return $task.GetAwaiter().GetResult()
}

function Find-SpotifyMediaSession {
    if ($null -eq $script:SbMediaManager) {
        $script:SbMediaManager = Wait-SpotifyWinRT ($script:SbMediaManagerType::RequestAsync()) $script:SbMediaManagerType
    }
    $first = $null
    foreach ($session in $script:SbMediaManager.GetSessions()) {
        if ($session.SourceAppUserModelId -notmatch '^(?:(?:.*[\\/])?Spotify(?:\.exe)?|SpotifyAB\.SpotifyMusic_[\w]+!Spotify)$') {
            continue
        }
        if ($null -eq $first) { $first = $session }
        if ($session.GetPlaybackInfo().PlaybackStatus -eq 'Playing') { return $session }
    }
    return $first
}

function Read-SpotifyCover($Thumbnail) {
    if ($null -eq $Thumbnail) { return }
    $randomStream = Wait-SpotifyWinRT ($Thumbnail.OpenReadAsync()) $script:SbCoverStreamType
    $stream = $script:SbAsStream.Invoke($null, @($randomStream.PSObject.BaseObject))
    try {
        $size = $stream.Length
        if ($size -le 0 -or $size -gt 4MB) { return }
        $bytes = New-Object byte[] ([int]$size)
        $offset = 0
        while ($offset -lt $bytes.Length) {
            $count = $stream.Read($bytes, $offset, $bytes.Length - $offset)
            if ($count -le 0) { return }
            $offset += $count
        }
        return ,$bytes
    } finally {
        $stream.Dispose()
    }
}

function Get-SpotifyMedia {
    try {
        $session = Find-SpotifyMediaSession
        if ($null -eq $session) { return }
        $properties = Wait-SpotifyWinRT ($session.TryGetMediaPropertiesAsync()) $script:SbMediaPropertiesType
        $playback = $session.GetPlaybackInfo()
        $playing = $playback.PlaybackStatus -eq 'Playing'
        $timeline = $session.GetTimelineProperties()
        $duration = [Math]::Max(0.0, ($timeline.EndTime - $timeline.StartTime).TotalMilliseconds)
        $position = [Math]::Max(0.0, ($timeline.Position - $timeline.StartTime).TotalMilliseconds)
        if ($playing -and $duration -gt 0 -and $timeline.LastUpdatedTime.Year -gt 2000) {
            $rate = $playback.PlaybackRate
            if ($null -eq $rate) { $rate = 1.0 }
            $elapsed = ([DateTimeOffset]::UtcNow - $timeline.LastUpdatedTime).TotalMilliseconds
            $position += [Math]::Max(0.0, $elapsed) * $rate
        }
        if ($duration -gt 0) { $position = [Math]::Min($duration, $position) }

        $key = @($properties.Title, $properties.Artist, $properties.AlbumTitle, $duration) -join ([char]0)
        if ($key -cne $script:SbCoverKey -or
            ($null -eq $script:SbCoverBytes -and ([datetime]::UtcNow - $script:SbCoverAttempt).TotalSeconds -gt 15)) {
            $script:SbCoverKey = $key
            $script:SbCoverAttempt = [datetime]::UtcNow
            try { $script:SbCoverBytes = Read-SpotifyCover $properties.Thumbnail }
            catch { $script:SbCoverBytes = $null }
        }
        [pscustomobject]@{
            Title = [string]$properties.Title
            Artist = [string]$properties.Artist
            Album = [string]$properties.AlbumTitle
            IsPlaying = $playing
            PositionMs = [long]$position
            DurationMs = [long]$duration
            CoverBytes = $script:SbCoverBytes
            CanPrevious = [bool]$playback.Controls.IsPreviousEnabled
            CanNext = [bool]$playback.Controls.IsNextEnabled
            CanSeek = [bool]$playback.Controls.IsPlaybackPositionEnabled
            CanToggle = [bool]($playback.Controls.IsPlayPauseToggleEnabled -or
                ($playing -and $playback.Controls.IsPauseEnabled) -or
                (-not $playing -and $playback.Controls.IsPlayEnabled))
        }
    } catch {
        $script:SbMediaManager = $null
        Write-Verbose $_.Exception.GetBaseException().Message
    }
}

function Invoke-SpotifyMediaCommand {
    param([Parameter(Mandatory)][ValidateSet('previous', 'toggle', 'next', 'seek')][string]$Command, [long]$PositionMs)
    try {
        $session = Find-SpotifyMediaSession
        if ($null -eq $session) { return $false }
        $playback = $session.GetPlaybackInfo()
        $controls = $playback.Controls
        switch ($Command) {
            'seek' {
                if (-not $controls.IsPlaybackPositionEnabled) { return $false }
                $operation = $session.TryChangePlaybackPositionAsync([long]($PositionMs * 10000))
            }
            'previous' {
                if (-not $controls.IsPreviousEnabled) { return $false }
                $operation = $session.TrySkipPreviousAsync()
            }
            'next' {
                if (-not $controls.IsNextEnabled) { return $false }
                $operation = $session.TrySkipNextAsync()
            }
            'toggle' {
                if ($controls.IsPlayPauseToggleEnabled) { $operation = $session.TryTogglePlayPauseAsync() }
                elseif ($playback.PlaybackStatus -eq 'Playing' -and $controls.IsPauseEnabled) { $operation = $session.TryPauseAsync() }
                elseif ($playback.PlaybackStatus -ne 'Playing' -and $controls.IsPlayEnabled) { $operation = $session.TryPlayAsync() }
                else { return $false }
            }
        }
        return (Wait-SpotifyWinRT $operation ([bool]))
    } catch {
        $script:SbMediaManager = $null
        Write-Verbose $_.Exception.GetBaseException().Message
        return $false
    }
}
