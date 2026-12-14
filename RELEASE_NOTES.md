## Movie Version Checker v1.0.0

First public release.

- Compare up to 10 versions of a movie; drag & drop files or folders (MKV, MP4, TS, M2TS, AVI, MOV, WMV, WEBM …)
- Comparison matrix: differences on the left, identical columns on the right
- 0–100 score with adjustable weights (file size is not used)
- Dolby Vision / HDR10+ / HLG aware, audio-aware (TrueHD, DTS-HD, Atmos), codec-adjusted bitrate
- Playback-target profiles (Apple TV, Mac, Plex, Smart TV)
- Deep analysis with ffmpeg: letterbox, integrity, VMAF/SSIM, real-detail (upscale) check, audio health
- CSV / HTML export, English + Arabic UI
- Safe cleanup: only moves non-winning files to the Trash after confirmation

Build from source: `./build.command` (macOS 13+). Recommended: `brew install mediainfo ffmpeg`.
