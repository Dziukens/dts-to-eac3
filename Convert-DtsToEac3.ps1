<#
.SYNOPSIS
    Extracts a DTS / DTS-HD MA track from a video file and converts it to E-AC3 (Dolby Digital Plus).
    Wyciąga ścieżkę DTS / DTS-HD MA z pliku wideo i konwertuje ją do E-AC3 (Dolby Digital Plus).

.DESCRIPTION
    Step 1: lists the audio tracks (ffprobe).
    Step 2: extracts the selected track unchanged (mkvextract for MKV, ffmpeg otherwise) -> .dts
    Step 3: decodes DTS-HD MA (lossless) and encodes it to E-AC3 -> .eac3
    Step 4: remuxes a copy of the movie (mkvmerge) -> <movie>.eac3.mkv next to the original:
            video, E-AC3 as the default audio track right before the original track, the original
            audio and all subtitles. The track delay is applied automatically. The intermediate
            .dts/.eac3 files are then deleted (-KeepIntermediate keeps them, -NoRemux skips step 4).

    Works in Windows PowerShell 5.1 and PowerShell 7+. Missing tools (ffmpeg, MKVToolNix)
    are installed automatically via winget (Setup.ps1).

    Console language: -Language en|pl, otherwise the DTS_TO_EAC3_LANG environment variable,
    otherwise the Windows display language (see Messages.ps1).

.EXAMPLE
    .\Convert-DtsToEac3.ps1 "D:\Movies\movie.mkv" -ListTracks
.EXAMPLE
    .\Convert-DtsToEac3.ps1 "D:\Movies\a.mkv" "D:\Movies\b.mkv" -Language en
.EXAMPLE
    .\Convert-DtsToEac3.ps1 -InputFile "D:\Movies\movie.mkv" -TrackIndex 2 -Bitrate 1536k -OutDir "D:\Movies\out"
.EXAMPLE
    .\Convert-DtsToEac3.ps1 "D:\Movies\movie.mkv" -NoRemux    # only the .eac3 (and .dts) files, no movie
#>
[CmdletBinding()]
param(
    # One or more movie files. Without it, the script asks for a path.
    [Parameter(Position = 0, ValueFromRemainingArguments)][string[]]$InputFile,
    # Stream index (from -ListTracks). Default: the first DTS track in the file.
    [int]$TrackIndex = -1,
    # E-AC3 bitrate. 640k = streaming quality, 1024k = very good, 1536k = like DD+ on Blu-ray.
    [ValidatePattern('^\d+k$')][string]$Bitrate = '1024k',
    # Folder for the finished movie (and intermediate files). Default: next to the movie.
    [string]$OutDir,
    [switch]$ListTracks,
    # Skips saving the .dts and encodes E-AC3 straight from the source file.
    [switch]$SkipExtract,
    # Only creates the .eac3 (and .dts) files, without remuxing a finished movie.
    [switch]$NoRemux,
    # Keeps the intermediate .dts/.eac3 files after a successful remux.
    [switch]$KeepIntermediate,
    # Console language: auto (DTS_TO_EAC3_LANG / Windows language), en, pl.
    [ValidateSet('auto', 'en', 'pl')][string]$Language = 'auto'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Messages.ps1')
Set-Language (Resolve-Language $Language)

$inv = [Globalization.CultureInfo]::InvariantCulture

# --- Tools --------------------------------------------------------------------
function Find-Tool([string]$Name, [string[]]$Fallbacks) {
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($p in $Fallbacks) {
        $hit = Get-ChildItem -Path $p -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Get-Tools {
    $wingetPkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages\Gyan.FFmpeg*\*\bin'
    # ProgramW6432 = the 64-bit Program Files, also when running in 32-bit PowerShell.
    $mkvDirs = @($env:ProgramW6432, $env:ProgramFiles) | Where-Object { $_ } |
        ForEach-Object { Join-Path $_ 'MKVToolNix' }
    @{
        ffmpeg     = Find-Tool 'ffmpeg'     @("$wingetPkgs\ffmpeg.exe")
        ffprobe    = Find-Tool 'ffprobe'    @("$wingetPkgs\ffprobe.exe")
        mkvextract = Find-Tool 'mkvextract' @($mkvDirs | ForEach-Object { "$_\mkvextract.exe" })
        mkvmerge   = Find-Tool 'mkvmerge'   @($mkvDirs | ForEach-Object { "$_\mkvmerge.exe" })
    }
}

# Runs an external program. ffmpeg/mkvextract write progress to stderr; in Windows PowerShell 5.1
# redirected stderr (e.g. '*> log.txt') would otherwise stop the script under 'Stop'.
# Success is decided by the exit code only.
function Invoke-Native([scriptblock]$Command) {
    $ErrorActionPreference = 'Continue'
    & $Command
}

function Get-Probe([string]$Path) {
    $json = Invoke-Native { & $ffprobe -v error -show_streams -show_format -of json -i $Path }
    if ($LASTEXITCODE -ne 0) { throw (T 'ProbeFailed' $Path) }
    (@($json) -join "`n") | ConvertFrom-Json
}

# Splits text typed or dropped into the console into file paths:
# a single path (with or without quotes) or several paths in quotes.
function Split-PathList([string]$Text) {
    $Text = "$Text".Trim([char[]](0xFEFF, 32, 9, 13, 10))   # BOM + whitespace
    if (-not $Text) { return @() }
    $whole = $Text.Trim('"')
    try { if (Test-Path -LiteralPath $whole -PathType Leaf) { return @($whole) } } catch { }
    @([regex]::Matches($Text, '"([^"]+)"|(\S+)') | ForEach-Object {
        if ($_.Groups[1].Success) { $_.Groups[1].Value } else { $_.Groups[2].Value }
    })
}

# --- Converting one file ------------------------------------------------------
function Convert-One([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (T 'FileNotFound' $Path) }
    $Path     = (Resolve-Path -LiteralPath $Path).Path
    $baseName = [IO.Path]::GetFileNameWithoutExtension($Path)
    $remux    = -not $NoRemux
    # Intermediate files: -OutDir, or 'eac3_out' next to the movie (removed again after a remux).
    $workDir  = if ($OutDir) { $OutDir } else { Join-Path (Split-Path $Path) 'eac3_out' }
    # Finished movie: -OutDir, or next to the original.
    $movieDir = if ($OutDir) { $OutDir } else { Split-Path $Path }
    $steps    = if ($remux) { 3 } else { 2 }

    # Step 1: track analysis
    $probe = Get-Probe $Path
    $audio = @($probe.streams | Where-Object { $_.codec_type -eq 'audio' })
    if (-not $audio) { throw (T 'NoAudio') }

    Write-Host ("`n" + (T 'AudioTracksIn' $Path)) -ForegroundColor Cyan
    $audio | ForEach-Object {
        $row = [ordered]@{}
        $row['Index']             = $_.index
        $row[(T 'ColCodec')]      = $_.codec_name
        $row[(T 'ColProfile')]    = $_.profile
        $row[(T 'ColChannels')]   = $_.channels
        $row[(T 'ColLayout')]     = $_.channel_layout
        $row['Hz']                = $_.sample_rate
        $row[(T 'ColLanguage')]   = $_.tags.language
        $row[(T 'ColTitle')]      = $_.tags.title
        $row['Start_s']           = $_.start_time
        [pscustomobject]$row
    } | Format-Table -AutoSize | Out-String -Width 300 | Write-Host   # Write-Host: also goes into '*>' logs

    if ($ListTracks) { return }

    if ($TrackIndex -ge 0) {
        $track = $audio | Where-Object { $_.index -eq $TrackIndex } | Select-Object -First 1
        if (-not $track) { throw (T 'TrackNotFound' $TrackIndex) }
    } else {
        $track = $audio | Where-Object { $_.codec_name -eq 'dts' } | Select-Object -First 1
        if (-not $track) { throw (T 'NoDts') }
    }
    $idx   = [int]$track.index
    $lang  = if ($track.tags.language) { $track.tags.language } else { 'und' }
    $codec = ("{0} {1}" -f $track.codec_name, $track.profile).Trim()
    Write-Host (T 'Selected' $idx $codec $track.channels $track.channel_layout $track.sample_rate $lang) -ForegroundColor Green

    # Track delay: raw .dts/.eac3 files don't store it, so it is applied again in the remux.
    # Measured from the earliest stream in the file (that is where the container timeline starts).
    $starts = @($probe.streams | Where-Object { $_.start_time } | ForEach-Object { [double]::Parse($_.start_time, $inv) })
    $delayMs = 0
    if ($track.start_time -and $starts) {
        $delayMs = [int][math]::Round(([double]::Parse($track.start_time, $inv) - ($starts | Measure-Object -Minimum).Minimum) * 1000)
    }
    if ($delayMs -ne 0) {
        if ($remux) { Write-Host (T 'DelayApplied' $delayMs) -ForegroundColor Yellow }
        else        { Write-Warn (T 'Delay' $delayMs) }
    }

    New-Item -ItemType Directory -Force -Path $workDir | Out-Null
    $intermediate = @()

    # Step 2: extract the track unchanged
    $source = $Path
    $mapArg = "0:$idx"
    if (-not $SkipExtract -and $track.codec_name -eq 'dts') {
        $dtsFile = Join-Path $workDir "$baseName.$idx.$lang.dts"
        Write-Host ("`n" + (T 'Extracting' "1/$steps" $dtsFile)) -ForegroundColor Cyan
        if (@('.mkv', '.mka', '.webm') -contains [IO.Path]::GetExtension($Path).ToLower()) {
            # In MKV, the mkvmerge/mkvextract track ID equals the ffprobe stream index.
            Invoke-Native { & $mkvextract --ui-language $script:Lang $Path tracks "${idx}:$dtsFile" }
            $ok = $LASTEXITCODE -le 1   # MKVToolNix: 0 = OK, 1 = warnings, 2 = error
        } else {
            Invoke-Native { & $ffmpeg -hide_banner -loglevel error -stats -y -i $Path -map $mapArg -c:a copy -f dts $dtsFile }
            $ok = $LASTEXITCODE -eq 0
        }
        if (-not $ok) { throw (T 'ExtractFailed' $LASTEXITCODE) }
        $intermediate += $dtsFile
        $source = $dtsFile
        $mapArg = '0:a:0'
    } elseif (-not $SkipExtract) {
        Write-Host ("`n" + (T 'NotDts' "1/$steps")) -ForegroundColor Yellow
    }

    # Step 3: convert to E-AC3 (the ffmpeg encoder supports up to 5.1 and 32/44.1/48 kHz)
    $filters = @()
    $channels = [int]$track.channels
    if ($channels -gt 6) {
        if ($track.channel_layout -like '7.1*') {
            # 7.1 -> 5.1: back channels mixed into the sides (-3 dB), front unchanged.
            $filters += 'pan=5.1(side)|FL=FL|FR=FR|FC=FC|LFE=LFE|SL=0.707*SL+0.707*BL|SR=0.707*SR+0.707*BR'
        } else {
            $filters += 'aresample=ochl=5.1(side)'
        }
        Write-Warn (T 'Downmix' $channels $track.channel_layout)
    }
    $filters += if ($hasSoxr) { 'aresample=48000:resampler=soxr:precision=28' } else { 'aresample=48000' }

    $eac3File = Join-Path $workDir "$baseName.$idx.$lang.eac3"
    Write-Host ("`n" + (T 'Converting' "2/$steps" $Bitrate $eac3File)) -ForegroundColor Cyan
    Invoke-Native {
        & $ffmpeg -hide_banner -loglevel error -stats -y -i $source -map $mapArg -vn -sn -dn `
            -af ($filters -join ',') -c:a eac3 -b:a $Bitrate -f eac3 $eac3File
    }
    if ($LASTEXITCODE -ne 0) { throw (T 'ConvertFailed' $LASTEXITCODE) }
    $intermediate += $eac3File

    # Verification of the E-AC3 track
    $out = Get-Probe $eac3File
    $s = $out.streams[0]
    $srcDurStr = if ($track.duration) { $track.duration } else { $probe.format.duration }
    $srcDur = if ($srcDurStr) { [double]::Parse($srcDurStr, $inv) } else { 0 }
    $outDur = [double]::Parse($out.format.duration, $inv)
    Write-Host ("`n" + (T 'Done' $s.codec_name $s.channels $s.channel_layout $s.sample_rate ([double]$out.format.bit_rate / 1000) $outDur $srcDur)) -ForegroundColor Green
    if ($srcDur -gt 0 -and [math]::Abs($srcDur - $outDur) -gt 1) { Write-Warn (T 'DurationMismatch') }

    if (-not $remux) {
        Write-Host (T 'OutputFile' $eac3File)
        return
    }

    # Step 3: remux a copy of the movie with the new track
    $movieFile = Join-Path $movieDir "$baseName.eac3.mkv"
    Write-Host ("`n" + (T 'Remuxing' "3/$steps" $movieFile)) -ForegroundColor Cyan

    # mkvmerge numbers tracks itself; match the selected track by its position among the audio tracks.
    $srcInfo  = (@(Invoke-Native { & $mkvmerge -J $Path }) -join "`n") | ConvertFrom-Json
    $mkvAudio = @($srcInfo.tracks | Where-Object { $_.type -eq 'audio' })
    $ordinal  = [array]::IndexOf(@($audio | ForEach-Object { $_.index }), $track.index)
    $selected = if ($ordinal -ge 0 -and $ordinal -lt $mkvAudio.Count) { $mkvAudio[$ordinal] }
    if (-not $selected -or ($track.codec_name -eq 'dts' -and $selected.codec -notmatch 'DTS')) {
        throw (T 'TrackMatchFailed' $workDir)
    }

    $layoutName = switch ([int]$s.channels) { 6 { '5.1' } 2 { '2.0' } 1 { '1.0' } default { "$_ ch" } }
    $mkvArgs = @('--ui-language', $script:Lang, '-o', $movieFile)
    # Only the new track is the default audio track.
    foreach ($a in $mkvAudio) { $mkvArgs += @('--default-track-flag', "$($a.id):no") }
    $mkvArgs += $Path
    $mkvArgs += @('--language', "0:$lang", '--track-name', "0:E-AC3 $layoutName", '--default-track-flag', '0:yes')
    if ($delayMs -ne 0) { $mkvArgs += @('--sync', "0:$delayMs") }
    $mkvArgs += $eac3File
    # The new track goes right before the original one; everything else keeps its order.
    $order = foreach ($t in $srcInfo.tracks) { if ($t.id -eq $selected.id) { '1:0' }; "0:$($t.id)" }
    $mkvArgs += @('--track-order', ($order -join ','))

    Invoke-Native { & $mkvmerge @mkvArgs }
    if ($LASTEXITCODE -gt 1) { throw (T 'RemuxFailed' $LASTEXITCODE $workDir) }
    if ($LASTEXITCODE -eq 1) { Write-Warn (T 'RemuxWarnings') }

    # Verification of the movie
    $movieInfo = (@(Invoke-Native { & $mkvmerge -J $movieFile }) -join "`n") | ConvertFrom-Json
    $movieAudio = @($movieInfo.tracks | Where-Object { $_.type -eq 'audio' })
    $srcMovieDur = [double]::Parse($probe.format.duration, $inv)
    $movieDur = [double]$movieInfo.container.properties.duration / 1e9
    if ($movieAudio.Count -ne $mkvAudio.Count + 1) { throw (T 'RemuxCheckFailed' $movieFile $workDir) }
    if ([math]::Abs($srcMovieDur - $movieDur) -gt 1) { Write-Warn (T 'DurationMismatch') }

    if (-not $KeepIntermediate) {
        $intermediate | ForEach-Object { Remove-Item -LiteralPath $_ -Force -ErrorAction SilentlyContinue }
        # Remove the default 'eac3_out' folder again if nothing else is in it.
        if (-not $OutDir -and -not (Get-ChildItem -LiteralPath $workDir -Force -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $workDir -Force -ErrorAction SilentlyContinue
        }
    }

    $n = 0
    $list = foreach ($a in $movieAudio) {
        $n++
        $flag = if ($a.properties.default_track) { ', ' + (T 'DefaultTrack') } else { '' }
        "  $n. $($a.codec) ($($a.properties.language)$flag)"
    }
    Write-Host ("`n" + (T 'MovieDone' $movieFile)) -ForegroundColor Green
    Write-Host (T 'MovieAudio')
    $list | ForEach-Object { Write-Host $_ }
}

# --- Main -----------------------------------------------------------------------
try {
    $tools = Get-Tools
    if ($tools.Values -contains $null) {
        Write-Host (T 'MissingTools') -ForegroundColor Yellow
        & (Join-Path $PSScriptRoot 'Setup.ps1') -Language $script:Lang
        $tools = Get-Tools
        $missing = @($tools.Keys | Where-Object { -not $tools[$_] })
        if ($missing) { throw (T 'StillMissing' ($missing -join ', ')) }
    }
} catch {
    Write-Host ((T 'ErrorPrefix') + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
$ffmpeg, $ffprobe, $mkvextract, $mkvmerge = $tools.ffmpeg, $tools.ffprobe, $tools.mkvextract, $tools.mkvmerge
# Use the higher-quality soxr resampler only if this ffmpeg build has it.
$hasSoxr = (Invoke-Native { & $ffmpeg -hide_banner -buildconf } | Out-String) -match 'enable-libsoxr'

$files = @($InputFile | Where-Object { $_ })
if (-not $files) {
    Write-Host (T 'Prompt')
    $files = Split-PathList (Read-Host (T 'PromptLabel'))
    if (-not $files) { exit 0 }
}

$failed = 0
foreach ($file in $files) {
    if ($files.Count -gt 1) { Write-Host "`n==== $(Split-Path $file -Leaf) ====" -ForegroundColor Magenta }
    try {
        Convert-One $file
    } catch {
        $failed++
        Write-Host ((T 'ErrorPrefix') + $_.Exception.Message) -ForegroundColor Red
    }
}

if (-not $ListTracks -and ($files.Count -gt 1 -or $failed)) {
    Write-Host ''
    if ($failed) { Write-Host (T 'SummaryFailed' $failed $files.Count) -ForegroundColor Red }
    else         { Write-Host (T 'SummaryOk' $files.Count) -ForegroundColor Green }
}
exit $failed
