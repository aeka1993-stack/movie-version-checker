# Movie Version Checker 🎬

A lightweight, free, native **macOS** app (SwiftUI, Apple Silicon & Intel) that compares up to **10 versions of the same movie** and tells you which one to keep — then moves the others to the Trash after an explicit confirmation.

تطبيق macOS خفيف ومجاني يقارن حتى 10 نسخ من نفس الفيلم ويخبرك أيها تحتفظ به، ثم ينقل الباقي إلى سلة المهملات بعد تأكيد صريح. (الواجهة تدعم الإنجليزية والعربية RTL)

> ⚠️ The ranking is a **heuristic estimate** from file metadata and sampled checks — not a perceptual quality verdict. Always review the winner before deleting anything.

## Features

- **Drag & drop** up to 10 files or a whole folder (recursive). MKV, MP4, M4V, MOV, AVI, **TS, M2TS**, WMV, WEBM, MPG, VOB, FLV and more.
- **Detailed comparison matrix**: columns that **differ** between files are shown on the **left**, columns that are **identical** on the **right** (dimmed). Best value in green, weakest in orange, points shown under every value.
- **Scoring (0–100, file size is *not* used)**: resolution, bitrate-per-pixel (codec-adjusted and capped — higher bitrate alone doesn't win), x264/x265 CRF or untouched source, 10-bit, HDR10 / HDR10+ / HLG / **Dolby Vision (profile-aware)**, audio (TrueHD / DTS-HD / Atmos / DTS:X / channels / bitrate), frame rate & interlacing, source tag from file name (Remux / BluRay / WEB-DL … and CAM/Telesync penalty), subtitles & chapters.
- **Adjustable weights** and presets (Balanced / Picture first / Audio first / HDR-Cinema); saved between launches.
- **Playback target**: penalizes versions that would need transcoding, remuxing or subtitle burn-in on Apple TV / Infuse, Mac (QuickTime), Plex / Jellyfin web clients, or a USB smart TV.
- **Deep analysis** (needs `ffmpeg`):
  - letterbox detection (real picture area, baked-in black bars)
  - integrity scan (quick sampled, or full decode) to catch corrupt / truncated files
  - visual comparison vs. the best-by-specs version (**VMAF** if available, else **SSIM**)
  - *real detail* check to flag likely upscales / very soft pictures
  - audio health: loudness (LUFS), loudness range, true-peak clipping, audio/video offset
  - blur / blockiness metrics (ffmpeg 7+)
- **Edition detection** (Extended, Theatrical, Director's Cut, IMAX …) and runtime-difference warnings.
- **Export** to CSV or an HTML report (print to PDF from the browser).
- **Safe cleanup**: *Keep Best & Delete Others* shows exactly which files are kept and which go to the **Trash** (never permanent deletion). The winner is never modified or renamed. Files that couldn't be analyzed are never touched.
- **English / العربية** UI.

## Requirements

- macOS 13 or later
- Swift toolchain (Xcode or Command Line Tools: `xcode-select --install`)
- Recommended (free, via Homebrew):
  ```bash
  brew install mediainfo ffmpeg
  ```
  - `mediainfo` → accurate analysis of every format (MKV, TS, M2TS, AVI …). Without it the app falls back to `ffprobe`, then AVFoundation (weak with MKV/TS/AVI).
  - `ffmpeg` → deep analysis features.

## Build

```bash
git clone <this-repo-url>
cd movie-version-checker
chmod +x build.command
./build.command
```

The app is created at `dist/Movie Version Checker.app`. The build script offers to install MediaInfo / ffmpeg with Homebrew, generates the icon from `AppIcon.png`, and ad-hoc signs the app. If macOS blocks it on first launch: right-click → **Open**.

Sharing the app with other Macs without Gatekeeper warnings requires an Apple Developer account: `DEV_ID="Developer ID Application: …" ./build.command` then `./notarize.command <notarytool-profile>`.

## Permissions

macOS may ask for access to Documents / Downloads / Desktop / removable or network volumes — choose **Allow**. For external or network drives you can also add the app under *System Settings → Privacy & Security → Full Disk Access*. If a file can't be read, the app tells you and offers to open the settings.

## How the score works (summary)

| Category | Max |
|---|---|
| Resolution (active picture) | 25 |
| Bitrate efficiency (bits/pixel/frame, codec-adjusted, capped) | 14 |
| Encode quality (CRF / untouched source) | 8 |
| 10-bit | 6 |
| HDR / Dolby Vision | 12 |
| Audio | 20 |
| Frame rate & scan type | 2 |
| Source tag (file name) | 6 |
| Extras (subtitles, chapters, extra audio) | 4 |
| Visual match (after deep analysis) | 10 |
| Real detail (after deep analysis) | 4 |
| Audio health | 3 |
| Playback compatibility (if a target is chosen) | 10 |
| Integrity | 2 (heavy penalty for errors / truncation) |

Each category is multiplied by its weight and the total is normalized to 0–100.

## Limitations

- Metadata can't prove visual quality. A high-bitrate re-encode of a poor source can look worse than a lower-bitrate untouched encode.
- *Visual match* compares sampled clips against the best version **by specs**; it shows which versions look different from it, not that it is the best. HDR vs SDR and misaligned cuts are skipped.
- *Real detail*, *playback* and *source-from-filename* checks are heuristics and can produce false positives.
- Not affiliated with MediaInfo or FFmpeg; they are separate tools you install yourself and are used under their own licenses.

## Project layout

| File | Purpose |
|---|---|
| `App.swift` | SwiftUI app, view model, windows |
| `Matrix.swift` | Comparison matrix (differences left / identical right) |
| `Analyzer.swift` | MediaInfo / ffprobe / AVFoundation metadata readers |
| `DeepAnalyzer.swift` | ffmpeg-based deep checks |
| `Scoring.swift`, `Playback.swift` | Scoring and device-compatibility rules |
| `Models.swift`, `Report.swift`, `Localization.swift` | Data model, CSV/HTML export, EN/AR strings |

## License

MIT — see [LICENSE](LICENSE).
