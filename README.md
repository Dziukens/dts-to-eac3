# dts-to-eac3

**English** | [Polski](README.pl.md)

Converts a movie's **DTS / DTS-HD Master Audio** track to **E-AC3 (Dolby Digital Plus)**.

Many TVs can't decode DTS, so a movie played from a USB drive, a hard disk or over DLNA has no sound.
Virtually every modern TV supports E-AC3. This tool converts the audio to E-AC3 and saves a copy
of the movie with the new track added, without re-encoding the video. The original file is not modified.

- Creates a ready-to-play movie: E-AC3 as the default audio track, the original DTS-HD MA kept
  as the second one, all subtitles included.
- Decodes full DTS-HD MA (including the lossless layer), not just the DTS core.
- Drag and drop, including several movies at once.
- Installs missing tools (ffmpeg, MKVToolNix) automatically via `winget`.
- Works on a clean Windows install: no PowerShell 7 and no execution policy changes needed.
- Console messages in English or Polish ([see Language](#language)).

## How it works

1. **Analysis:** `ffprobe` reads the audio tracks and picks the first DTS track.
2. **Extraction:** `mkvextract` (for MKV) or `ffmpeg` (for other containers) saves the track unchanged to `.dts`.
3. **Conversion:** `ffmpeg` decodes the DTS-HD MA and encodes it to E-AC3 5.1, 48 kHz.
4. **Remux:** `mkvmerge` creates `movie.eac3.mkv` with the new track placed right before the original one.
   Any track delay is applied automatically.
5. **Check and clean-up:** the script checks the tracks and duration of the new movie, then deletes the intermediate files.

## Requirements

- Windows 10 (1809 or later) or Windows 11
- `winget`: [App Installer](https://apps.microsoft.com/detail/9NBLGGH4NWNX) from the Microsoft Store, included in Windows 11 by default

## Quick start

1. Download the ZIP from the latest release on the
   [**Releases**](https://github.com/Dziukens/dts-to-eac3/releases/latest) page and extract it
   (or use `git clone`).
   > Before extracting, right-click the ZIP → **Properties** → check **Unblock**.
   > Otherwise Windows will show a warning every time you run a script.
2. *(Optional)* Run **`setup.cmd`** to install ffmpeg and MKVToolNix up front.
   You can skip this step: `convert.cmd` installs any missing tools on its first run.
   The MKVToolNix installer may ask for administrator rights.
3. **Drag a movie file onto `convert.cmd`** (several at once work too).
   You can also double-click it and paste the path to the movie.

Example: for a 2 h 53 min, 82 GB movie, the whole process took about 5 minutes.

### Output

A new file **`movie.eac3.mkv`** appears next to the original movie (`movie.mkv`), with:

| # | Track | Default |
|---|---|---|
| | video | unchanged |
| 1 | **E-AC3 5.1**, 48 kHz, 1024 kb/s (same language as the original track) | yes |
| 2 | the original DTS-HD MA | no |
| | other audio tracks and all subtitles | unchanged, original order |

The original file is left as it is. Once you've checked the new movie on your TV, you can delete it.

While working, the script keeps intermediate files (`.dts`, `.eac3`) in an `eac3_out\` folder next to the movie
and deletes them after a successful remux. If the remux fails, they are kept so nothing has to be converted again.

- `-KeepIntermediate` keeps the intermediate files.
- `-NoRemux` stops after the conversion and leaves only `eac3_out\movie.<index>.<lang>.eac3` (and `.dts`),
  for a [manual remux](#manual-remux). `<index>` is the track number and `<lang>` its language code.

## Advanced usage (PowerShell)

```powershell
# list the audio tracks in a file
.\Convert-DtsToEac3.ps1 "D:\Movies\movie.mkv" -ListTracks

# several files at once
.\Convert-DtsToEac3.ps1 "D:\Movies\a.mkv" "D:\Movies\b.mkv"

# a specific track (Index from the list), a different bitrate and output folder
.\Convert-DtsToEac3.ps1 "D:\Movies\movie.mkv" -TrackIndex 2 -Bitrate 1536k -OutDir "D:\Movies\out"
```

The same options also work with `convert.cmd`, e.g. `convert.cmd "D:\Movies\movie.mkv" -Bitrate 1536k`.

| Parameter | Default | Description |
|---|---|---|
| `-InputFile` | asks for a path | one or more movie files (MKV, M2TS, MP4…); the parameter name can be omitted |
| `-TrackIndex` | first DTS track | track index from `-ListTracks`; can also be a track in another format (e.g. TrueHD, FLAC) |
| `-Bitrate` | `1024k` | `640k` (streaming quality), `1024k` (very good), `1536k` (like DD+ on Blu-ray) |
| `-OutDir` | next to the movie | folder for the new movie (and the intermediate files) |
| `-ListTracks` | | only lists the audio tracks |
| `-NoRemux` | | only creates the `.eac3` (and `.dts`) file, no movie |
| `-KeepIntermediate` | | keeps the `.dts` and `.eac3` files after the remux |
| `-SkipExtract` | | encodes straight from the movie without saving the `.dts` |
| `-Language` | `auto` | console language: `en`, `pl` or `auto` |

## Language

Console messages are available in **English** and **Polish**. The language is chosen in this order:

1. The `-Language en` / `-Language pl` parameter, e.g. `convert.cmd movie.mkv -Language en`
   or `setup.cmd -Language en`.
2. The `DTS_TO_EAC3_LANG` environment variable. To set it permanently (open a new window afterwards):
   ```bat
   setx DTS_TO_EAC3_LANG en
   ```
3. The Windows display language: Polish → `pl`, any other → `en`.

To add a language, add a section to [`Messages.ps1`](Messages.ps1). Any missing text falls back to English.

## Manual remux

Only needed with `-NoRemux`, or if you want a different track layout.
Example: E-AC3 as the first (default) audio track, the original DTS-HD MA as the second.
The video and all subtitles are kept.

```powershell
& "C:\Program Files\MKVToolNix\mkvmerge.exe" -o "D:\Movies\movie.eac3.mkv" `
  --default-track-flag 1:no "D:\Movies\movie.mkv" `
  --language 0:eng --track-name "0:E-AC3 5.1" --default-track-flag 0:yes "D:\Movies\eac3_out\movie.1.eng.eac3" `
  --track-order "0:0,1:0,0:1"
```

Options placed before a file apply to that file. `0:`, `1:` are track numbers inside the file,
and in `--track-order`, `1:0` means "second file, track 0".

- The `1` in `--default-track-flag 1:no` is the DTS track's number in the movie (Index from `-ListTracks`). Adjust it to your file.
- Set `--language 0:eng` to the track's language (the same code as in the `.eac3` file name).
- Tracks not listed in `--track-order` (e.g. subtitles) go at the end in their original order.
- To drop the original DTS (a file several GB smaller), add `-A` before the movie file and leave out `--track-order`.
- If the script reported a track delay, add `--sync 0:<ms>` before the `.eac3` file.
- Prefer a GUI? Use **MKVToolNix GUI** (Start menu).

## Limitations

- ffmpeg's E-AC3 encoder supports up to **5.1**. A 7.1 source is downmixed to 5.1
  (the back channels are mixed into the side channels at -3 dB; the front is unchanged).
- E-AC3 supports up to 48 kHz, so a 96 kHz source is resampled to 48 kHz.
- The encoding is lossy. The original track stays in the new movie (and the original file is untouched),
  so you can redo the conversion at a different bitrate.
- The new movie is always an MKV, also for MP4 or M2TS sources.
- Windows only.

## Troubleshooting

| Problem | Solution |
|---|---|
| "Windows protected your PC" or a security warning when running a `.cmd` | The ZIP wasn't unblocked before extracting. Click **More info → Run anyway**, or unblock the ZIP and extract it again. |
| `winget was not found` | Install [App Installer](https://apps.microsoft.com/detail/9NBLGGH4NWNX), or install [ffmpeg](https://www.gyan.dev/ffmpeg/builds/) (add its `bin` folder to PATH) and [MKVToolNix](https://mkvtoolnix.download/downloads.html#windows) manually. |
| PowerShell blocks the `.ps1` when run directly | `powershell -ExecutionPolicy Bypass -File .\Convert-DtsToEac3.ps1 -InputFile "..."` |
| `No DTS track found` | The file has no DTS track. Check `-ListTracks` and pick a track with `-TrackIndex`. |
| `Creating the movie failed` | The `.eac3` file is kept in `eac3_out\`. Check the mkvmerge message above it, or do a [manual remux](#manual-remux). |
| `ffmpeg` doesn't work in a terminal right after installation | Open a new terminal to refresh PATH. The script itself finds ffmpeg either way. |

## For developers

| File | Role |
|---|---|
| `convert.cmd`, `setup.cmd` | launchers: run the `.ps1` scripts with `-ExecutionPolicy Bypass` |
| `Convert-DtsToEac3.ps1` | main script (Windows PowerShell 5.1+ and PowerShell 7) |
| `Setup.ps1` | installs ffmpeg and MKVToolNix via winget |
| `Messages.ps1` | console messages for each language and language selection |
| `CHANGELOG.md` | change history, used for the release notes |
| `build-release.ps1` | builds the release package |
| `tests\Test-Convert.ps1` | end-to-end tests on a generated sample movie (PS 5.1 and, if installed, PS 7) |

`.ps1` files must be saved as UTF-8 **with BOM** (otherwise PowerShell 5.1 garbles Polish characters),
and `.cmd` files as plain ASCII. All user-facing text belongs in `Messages.ps1`, not in the `.cmd` files. `.gitattributes` enforces CRLF line endings.

**New release:**

1. Run the tests: `.\tests\Test-Convert.ps1` (every case should print `PASS`).
2. Add a `## vX.Y.Z` section to `CHANGELOG.md` and commit.
3. `.\build-release.ps1 -Version X.Y.Z` creates `dist\dts-to-eac3-vX.Y.Z.zip` and `dist\release-notes-vX.Y.Z.md`.
   It stops if there are uncommitted changes, because the ZIP is built from the last commit.
4. `git tag vX.Y.Z` and `git push origin vX.Y.Z`.
5. On GitHub: **Releases → Draft a new release**, pick the tag, paste the notes and attach the ZIP.