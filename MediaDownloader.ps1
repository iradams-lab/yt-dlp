#requires -Version 5.1
<#
Portable Media Downloader
Run this script from the USB drive. All paths are relative to this script.
The script creates missing input files/output folders and downloads missing tools.
#>

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# ------------------------------ Configuration ------------------------------
$Root       = $PSScriptRoot
$ToolsDir   = Join-Path $Root 'tools'
$YtDlp      = Join-Path $ToolsDir 'yt-dlp.exe'
$FFmpeg     = Join-Path $ToolsDir 'ffmpeg.exe'
$FFprobe    = Join-Path $ToolsDir 'ffprobe.exe'
$LinksFile  = Join-Path $Root 'links.txt'
$PlaylistFile = Join-Path $Root 'playlist.txt'
$MusicFile  = Join-Path $Root 'music.txt'
$LinksDir   = Join-Path $Root 'Links'
$PlaylistDir= Join-Path $Root 'Playlist'
$MusicDir   = Join-Path $Root 'Music'
$TempDir    = Join-Path $Root '_temp'
$LogDir     = Join-Path $Root 'Logs'
$LogFile    = Join-Path $LogDir ("MediaDownloader_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

$script:Counts = @{
    VideosDownloaded = 0
    PlaylistsProcessed = 0
    MusicDownloaded = 0
    Skipped = 0
    Failed = 0
}
$script:CurrentStage = ''

# ------------------------------ Console / logging ---------------------------
function Write-Info {
    param([string]$Message)
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Message
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
}
function Write-OK    { param([string]$Message) Write-Host "      [OK] $Message" -ForegroundColor Green; Write-Info $Message }
function Write-Warn  { param([string]$Message) Write-Host "      [NOTICE] $Message" -ForegroundColor Yellow; Write-Info "NOTICE: $Message" }
function Write-Fail  { param([string]$Message) Write-Host "      [ERROR] $Message" -ForegroundColor Red; Write-Info "ERROR: $Message" }
function Write-Step  { param([string]$Message) Write-Host "`n$Message" -ForegroundColor Cyan; Write-Info $Message }
function Pause-Exit  { Write-Host ''; [void](Read-Host 'Press Enter to close this window') }

function Ensure-Folder {
    param([string]$Path, [string]$Description)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
        Write-OK "Created $Description"
    } else { Write-OK "$Description found" }
}
function Ensure-TextFile {
    param([string]$Path, [string]$Description, [string]$Example)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Set-Content -LiteralPath $Path -Value $Example -Encoding UTF8
        Write-OK "Created $Description"
    } else { Write-OK "$Description found" }
}
function Get-Urls {
    param([string]$Path)
    $items = @()
    foreach ($line in (Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)) {
        $value = $line.Trim()
        if ($value -and -not $value.StartsWith('#')) { $items += $value }
    }
    return ,$items
}

# ------------------------------ Tool bootstrap ------------------------------
function Download-File {
    param([string]$Url, [string]$Destination)
    Write-Info "Downloading: $Url"
    try {
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -MaximumRedirection 10
    } catch {
        throw "Download failed from $Url. $($_.Exception.Message)"
    }
    if (-not (Test-Path -LiteralPath $Destination) -or (Get-Item -LiteralPath $Destination).Length -lt 100000) {
        throw "Downloaded file is missing or unexpectedly small: $Destination"
    }
}
function Ensure-Tools {
    Ensure-Folder $ToolsDir 'tools folder'
    if (-not (Test-Path -LiteralPath $YtDlp -PathType Leaf)) {
        Write-Warn 'yt-dlp.exe is missing. Downloading the official Windows executable...'
        Download-File 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe' $YtDlp
    } else { Write-OK 'yt-dlp.exe found' }

    if (-not (Test-Path -LiteralPath $FFmpeg -PathType Leaf)) {
        Write-Warn 'ffmpeg.exe is missing. Downloading a Windows FFmpeg essentials build...'
        $zip = Join-Path $TempDir 'ffmpeg-essentials.zip'
        $extract = Join-Path $TempDir 'ffmpeg-extract'
        Ensure-Folder $TempDir 'temporary working folder'
        Download-File 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip' $zip
        if (Test-Path -LiteralPath $extract) { Remove-Item -LiteralPath $extract -Recurse -Force }
        Expand-Archive -LiteralPath $zip -DestinationPath $extract -Force
        $found = Get-ChildItem -LiteralPath $extract -Filter 'ffmpeg.exe' -Recurse -File | Select-Object -First 1
        if (-not $found) { throw 'FFmpeg archive downloaded, but ffmpeg.exe was not found inside it.' }
        Copy-Item -LiteralPath $found.FullName -Destination $FFmpeg -Force
        $probe = Get-ChildItem -LiteralPath $extract -Filter 'ffprobe.exe' -Recurse -File | Select-Object -First 1
        if ($probe) { Copy-Item -LiteralPath $probe.FullName -Destination $FFprobe -Force }
        Write-OK 'FFmpeg executable installed in tools folder'
    } else { Write-OK 'ffmpeg.exe found' }

    # ffprobe is optional but useful for file inspection and is normally paired with FFmpeg.
    if (-not (Test-Path -LiteralPath $FFprobe)) {
        Write-Warn 'ffprobe.exe was not found. Continuing; FFmpeg and yt-dlp can still handle downloads.'
    } else { Write-OK 'ffprobe.exe found' }

    foreach ($exe in @($YtDlp, $FFmpeg)) {
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Required executable is missing: $exe" }
        if ((Get-Item -LiteralPath $exe).Length -lt 100000) { throw "Executable looks incomplete: $exe" }
    }
    Write-OK 'Required download tools passed basic file checks'
}

# ------------------------------ yt-dlp helpers ------------------------------
function Invoke-YtDlp {
    param(
        [string[]]$Arguments,
        [string]$Label = 'yt-dlp task'
    )
    Write-Info "Starting $Label"
    & $YtDlp --ffmpeg-location $ToolsDir @Arguments 2>&1 | ForEach-Object {
        $line = [string]$_
        if ($line -match '\[download\].*?(\d{1,3}(?:\.\d+)?)%.*?(?:at\s+(\S+))?.*?(?:ETA\s+(\S+))?') {
            $pct = $Matches[1]
            $speed = if ($Matches[2]) { $Matches[2] } else { 'speed not reported' }
            $eta = if ($Matches[3]) { $Matches[3] } else { 'ETA not reported' }
            Write-Progress -Activity $Label -Status "$pct% | $speed | $eta" -PercentComplete ([Math]::Min(100,[double]$pct))
        }
        if ($line -match 'has already been downloaded|already exists|Skipping.*already') {
            Write-Host "      [SKIP] $line" -ForegroundColor Yellow
        } elseif ($line -match 'ERROR:') {
            Write-Host "      [yt-dlp] $line" -ForegroundColor Red
        } elseif ($line -match 'Destination:|Merging formats|Writing video subtitles|Writing thumbnail|Embedding|Deleting original file|100%') {
            Write-Host "      $line"
        } elseif ($line -match '^\[download\]') {
            Write-Host "      $line"
        } elseif ($line -match '^\[ExtractAudio\]|\[Metadata\]|\[EmbedSubtitle\]|\[ThumbnailsConvertor\]') {
            Write-Host "      $line"
        }
        try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
    }
    Write-Progress -Activity $Label -Completed
    $code = $LASTEXITCODE
    if ($null -eq $code) { $code = 0 }
    return [int]$code
}

function Get-VideoTitle {
    param([string]$Url)
    try {
        $result = & $YtDlp --no-warnings --no-playlist --get-title $Url 2>$null
        if ($result) { return (($result | Select-Object -First 1).ToString()) }
    } catch {}
    return 'Title unavailable'
}
function Test-VideoExists {
    param([string]$Directory, [string]$Url)
    # Use yt-dlp's own archive-compatible ID extraction, then compare IDs in filenames.
    $id = & $YtDlp --no-warnings --no-playlist --get-id $Url 2>$null | Select-Object -First 1
    if (-not $id) { return $false }
    $safeId = [Regex]::Escape([string]$id)
    $matches = Get-ChildItem -LiteralPath $Directory -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $safeId }
    return ($null -ne $matches -and @($matches).Count -gt 0)
}
function Get-ExistingPlaylistIds {
    param([string]$Directory)
    $ids = @{}
    foreach ($file in (Get-ChildItem -LiteralPath $Directory -File -ErrorAction SilentlyContinue)) {
        if ($file.Name -match '\[([A-Za-z0-9_-]{6,})\]') { $ids[$Matches[1]] = $true }
    }
    return $ids
}

# ------------------------------ Video options -------------------------------
function Get-VideoOptions {
    param([string]$OutputTemplate, [switch]$PlaylistMode)
    $args = @(
        '--no-overwrites',
        '--continue',
        '--windows-filenames',
        '--trim-filenames','180',
        '--format','bv*[height<=1080]+ba/b[height<=1080]',
        '--merge-output-format','mp4',
        '--write-info-json',
        '--write-thumbnail',
        '--convert-thumbnails','jpg',
        '--write-subs',
        '--sub-langs','en,en-US,en-GB',
        '--sub-format','best',
        '--embed-metadata',
        '--embed-thumbnail',
        '--embed-subs',
        '--add-metadata',
        '--newline',
        '--progress',
        '--output',$OutputTemplate
    )
    # Do not request auto-subs. --write-subs only downloads manually supplied subtitles.
    if ($PlaylistMode) {
        $args += @('--yes-playlist','--ignore-errors','--no-abort-on-error')
    } else {
        $args += @('--no-playlist')
    }
    return $args
}

# ------------------------------ Individual videos ---------------------------
function Process-VideoList {
    $urls = @(Get-Urls $LinksFile)
    Write-Step "[3/7] Processing individual videos ($($urls.Count) URL(s))..."
    if ($urls.Count -eq 0) { Write-Warn 'links.txt is empty. No individual videos to process.'; return }

    $index = 0
    foreach ($url in $urls) {
        $index++
        Write-Host "`n      Video $index of $($urls.Count)" -ForegroundColor Cyan
        Write-Info "Video $index of $($urls.Count): $url"
        Write-Host "      URL: $url"
        $title = Get-VideoTitle $url
        Write-Host "      Title: $title"
        try {
            Write-Host '      [1/4] Checking whether this video is already present...'
            if (Test-VideoExists $LinksDir $url) {
                Write-Warn 'This video appears to already exist in Links. Leaving the existing file completely untouched.'
                $script:Counts.Skipped++
                continue
            }
            Write-Host '      [2/4] Downloading the best available video quality up to 1080p...'
            Write-Host '      [3/4] Requesting manual English subtitles and thumbnail (if available)...'
            Write-Host '      [4/4] Embedding available metadata, subtitles, and thumbnail where supported...'
            $template = Join-Path $LinksDir '%(title).180B [%(id)s].%(ext)s'
            $args = Get-VideoOptions $template
            $args += $url
            $code = Invoke-YtDlp -Arguments $args -Label "Video $index of $($urls.Count): $title"
            if ($code -eq 0) { $script:Counts.VideosDownloaded++; Write-OK 'Video task completed.' }
            else { $script:Counts.Failed++; Write-Fail "yt-dlp returned exit code $code for this video." }
        } catch { $script:Counts.Failed++; Write-Fail $_.Exception.Message }
    }
}

# ------------------------------ Playlist processing -------------------------
function Process-PlaylistList {
    $urls = @(Get-Urls $PlaylistFile)
    Write-Step "[4/7] Processing playlists ($($urls.Count) URL(s))..."
    if ($urls.Count -eq 0) { Write-Warn 'playlist.txt is empty. No playlists to process.'; return }

    $index = 0
    foreach ($url in $urls) {
        $index++
        Write-Host "`n      Playlist $index of $($urls.Count)" -ForegroundColor Cyan
        Write-Host "      URL: $url"
        Write-Info "Playlist $index of $($urls.Count): $url"
        try {
            Write-Host '      [1/4] Reading playlist information and title...'
            $name = & $YtDlp --no-warnings --flat-playlist --playlist-items 1 --print '%(playlist_title)s' $url 2>$null | Select-Object -First 1
            if (-not $name) { $name = "Playlist $index" }
            $safeName = [Regex]::Replace([string]$name, '[<>:"/\\|?*]', '_').Trim().TrimEnd('.')
            if (-not $safeName) { $safeName = "Playlist $index" }
            $folder = Join-Path $PlaylistDir $safeName
            Ensure-Folder $folder "playlist folder '$safeName'"

            Write-Host "      Playlist name: $name"
            Write-Host '      [2/4] Preserving playlist order and checking existing video IDs...'
            Write-Host '      [3/4] Downloading missing videos, numbered in playlist order...'
            Write-Host '      [4/4] Requesting manual English subtitles, thumbnails, and supported embedded metadata...'

            # %(playlist_index)03d keeps the original playlist position, even when prior items already exist.
            $template = Join-Path $folder '%(playlist_index)03d - %(title).160B [%(id)s].%(ext)s'
            $args = Get-VideoOptions $template -PlaylistMode
            $args += $url
            $code = Invoke-YtDlp -Arguments $args -Label "Playlist $index of $($urls.Count): $name"
            if ($code -eq 0) { $script:Counts.PlaylistsProcessed++; Write-OK "Playlist task completed: $name" }
            else { $script:Counts.Failed++; Write-Fail "Playlist '$name' returned exit code $code." }
        } catch { $script:Counts.Failed++; Write-Fail $_.Exception.Message }
    }
}

# ------------------------------ Music processing ----------------------------
function Process-MusicList {
    $urls = @(Get-Urls $MusicFile)
    Write-Step "[5/7] Processing music/audio ($($urls.Count) URL(s))..."
    if ($urls.Count -eq 0) { Write-Warn 'music.txt is empty. No music to process.'; return }

    $index = 0
    foreach ($url in $urls) {
        $index++
        Write-Host "`n      Audio item $index of $($urls.Count)" -ForegroundColor Cyan
        Write-Host "      URL: $url"
        Write-Info "Audio item $index of $($urls.Count): $url"
        try {
            Write-Host '      [1/3] Checking source information and existing downloads...'
            $id = & $YtDlp --no-warnings --no-playlist --get-id $url 2>$null | Select-Object -First 1
            if ($id) {
                $existing = Get-ChildItem -LiteralPath $MusicDir -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match [Regex]::Escape([string]$id) }
                if ($existing) {
                    Write-Warn 'This audio item appears to already exist. Leaving it untouched.'
                    $script:Counts.Skipped++
                    continue
                }
            }
            Write-Host '      [2/3] Downloading audio only in the best available source format...'
            Write-Host '      [3/3] Embedding available metadata and thumbnail when the format supports it...'
            $template = Join-Path $MusicDir '%(title).180B [%(id)s].%(ext)s'
            $args = @(
                '--no-overwrites','--continue','--no-playlist',
                '--windows-filenames','--trim-filenames','180',
                '--format','bestaudio/best',
                '--write-info-json','--write-thumbnail','--convert-thumbnails','jpg',
                '--embed-metadata','--embed-thumbnail','--add-metadata',
                '--no-post-overwrites','--newline','--progress',
                '--output',$template
            )
            # No --extract-audio or --audio-format: keep the best source audio container/extension.
            $args += $url
            $code = Invoke-YtDlp -Arguments $args -Label "Audio $index of $($urls.Count)"
            if ($code -eq 0) { $script:Counts.MusicDownloaded++; Write-OK 'Audio task completed.' }
            else { $script:Counts.Failed++; Write-Fail "yt-dlp returned exit code $code for this audio item." }
        } catch { $script:Counts.Failed++; Write-Fail $_.Exception.Message }
    }
}

# ------------------------------ Main ----------------------------------------
try {
    Clear-Host
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host '                 PORTABLE MEDIA DOWNLOADER' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host "Running from: $Root"
    Write-Host 'This tool stores its tools, downloads, logs, and temporary files beside this script.'
    Write-Host ''

    Ensure-Folder $LogDir 'Logs folder'
    Write-Step '[1/7] Checking and preparing the folder structure...'
    Ensure-Folder $ToolsDir 'tools folder'
    Ensure-Folder $LinksDir 'Links output folder'
    Ensure-Folder $PlaylistDir 'Playlist output folder'
    Ensure-Folder $MusicDir 'Music output folder'
    Ensure-Folder $TempDir 'temporary working folder'

    Write-Step '[2/7] Checking input lists and required download tools...'
    Ensure-TextFile $LinksFile 'links.txt' '# Add one individual video URL per line.'
    Ensure-TextFile $PlaylistFile 'playlist.txt' '# Add one playlist URL per line.'
    Ensure-TextFile $MusicFile 'music.txt' '# Add one music/audio URL per line.'
    Ensure-Tools

    Write-Host ''
    Write-OK 'Startup checks completed. The URL lists can now be processed.'
    Write-Host 'Note: only manually provided English subtitles are requested; auto-generated subtitles are not requested.'
    Write-Host 'Note: video downloads are capped at 1080p; music is not converted to MP3.'
    Write-Host ''

    Process-VideoList
    Process-PlaylistList
    Process-MusicList

    Write-Step '[6/7] Finalizing log and download results...'
    Write-Info 'All input lists have been processed.'
    Write-Step '[7/7] Finished.'
    Write-Host ''
    Write-Host '========================= SUMMARY =========================' -ForegroundColor Cyan
    Write-Host ("Individual video tasks completed: {0}" -f $script:Counts.VideosDownloaded)
    Write-Host ("Playlist tasks completed:         {0}" -f $script:Counts.PlaylistsProcessed)
    Write-Host ("Music/audio tasks completed:      {0}" -f $script:Counts.MusicDownloaded)
    Write-Host ("Items skipped as already present: {0}" -f $script:Counts.Skipped)
    Write-Host ("Failed tasks:                     {0}" -f $script:Counts.Failed)
    Write-Host "Log file: $LogFile"
    Write-Host '============================================================' -ForegroundColor Cyan
} catch {
    Write-Fail ("The tool stopped during startup or processing: " + $_.Exception.Message)
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
} finally {
    Pause-Exit
}
