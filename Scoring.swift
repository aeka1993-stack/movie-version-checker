import Foundation

// Transparent heuristic. Every category is multiplied by a user weight; the final score is
// normalized to 0–100 against the weighted maximum. File size is deliberately NOT used.
enum Scoring {

    // MARK: Audio

    static func audioQuality(key: String, channels: Int, lossless: Bool, object: Bool,
                             bitrate: Double, bitDepth: Int) -> Double {
        var base: Double
        let family: String
        if lossless { base = 10; family = "lossless" }
        else if key.contains("e-ac-3") || key.contains("eac3") || key.contains("ec-3") || key.contains("digital plus") { base = 6.5; family = "eac3" }
        else if key.contains("dts") { base = 6; family = "dts" }
        else if key.contains("ac-3") || key.contains("ac3") || key.contains("dolby digital") { base = 5; family = "ac3" }
        else if key.contains("opus") { base = 5; family = "opus" }
        else if key.contains("aac") || key.contains("mp4a") { base = 4.5; family = "aac" }
        else if key.contains("vorbis") { base = 4; family = "vorbis" }
        else if key.contains("mp3") || key.contains("mpeg audio") { base = 2.5; family = "mp3" }
        else { base = 3; family = "other" }
        if object { base += 3 }

        let channelPoints = Double(min(max(channels, 0), 8)) / 8.0 * 5.0

        var extra = 1.0
        if lossless {
            extra = bitDepth >= 24 ? 1.5 : 0.5
        } else if bitrate > 0 {
            let surround = channels >= 6
            let target: Double
            switch family {
            case "ac3": target = surround ? 448_000 : 192_000
            case "eac3": target = surround ? 640_000 : 192_000
            case "dts": target = surround ? 1_000_000 : 384_000
            case "opus": target = surround ? 384_000 : 128_000
            case "mp3": target = 192_000
            default: target = surround ? 384_000 : 192_000
            }
            extra = min(bitrate / target, 1.0) * 2
        }
        return min(base + channelPoints + extra, 20)
    }

    // MARK: Source tag from file name

    static func sourceTag(_ fileName: String) -> (label: String, points: Double, bad: Bool) {
        let base = (fileName as NSString).deletingPathExtension.lowercased()
        let tokens = Set(base.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        func has(_ words: [String]) -> Bool { words.contains { tokens.contains($0) } }

        if has(["cam", "hdcam", "camrip", "telesync", "hdts", "tc", "hdtc", "telecine", "ts", "scr", "screener", "dvdscr", "r5"]) {
            return ("CAM / Telesync", 0, true)
        }
        if has(["remux", "bdremux"]) { return ("Remux", 6, false) }
        if has(["bluray", "blu", "bdrip", "bd"]) { return ("BluRay", 5.5, false) }
        if has(["brrip"]) { return ("BRRip", 4.5, false) }
        if has(["webdl"]) || (tokens.contains("web") && tokens.contains("dl")) { return ("WEB-DL", 5, false) }
        if has(["webrip", "web"]) { return ("WEBRip", 4, false) }
        if has(["hdtv", "pdtv", "dsr", "tvrip"]) { return ("HDTV", 3, false) }
        if has(["dvdrip", "dvd", "dvd5", "dvd9", "dvdr"]) { return ("DVD", 2.5, false) }
        return ("Unknown", 3, false)
    }

    // MARK: Main evaluation

    static func apply(to v: inout VideoInfo, weights wt: Weights, target: PlaybackTarget) {
        var parts: [ScorePart] = []
        var notes: [String] = []

        func add(_ name: String, _ raw: Double, _ maxPts: Double, _ weight: Double, _ detail: String) {
            parts.append(ScorePart(name: name, points: raw * weight, max: maxPts * weight, detail: detail))
        }

        // Use the real picture area when letterbox detection has run.
        let w = v.activeWidth > 0 ? v.activeWidth : v.width
        let h = v.activeHeight > 0 ? v.activeHeight : v.height
        let pixels = Double(w * h)
        let codec = v.codec.lowercased()
        let fps = v.fps > 0 ? v.fps : 24

        if v.activeWidth > 0 && (v.height - v.activeHeight > 24 || v.width - v.activeWidth > 24) {
            notes.append(L.f("Black bars baked in (active picture %@)", "\(v.activeWidth)×\(v.activeHeight)"))
        }

        // 1. Resolution (25)
        var res = 0.0
        if w >= 3600 || h >= 2000 { res = 25 }
        else if w >= 2400 || h >= 1400 { res = 20 }
        else if w >= 1800 || h >= 1000 { res = 17 }
        else if w >= 1200 || h >= 700 { res = 10 }
        else if w > 0 { res = 4 }
        add("Resolution", res, 25, wt.resolution, v.activeWidth > 0 ? L.f("active %@", "\(w)×\(h)") : "\(w)×\(h)")

        // 2. Bitrate efficiency (14): bits per pixel per frame, codec-adjusted and CAPPED.
        var efficiency = 1.0
        if codec.contains("av1") { efficiency = 1.8 }
        else if codec.contains("hevc") || codec.contains("h.265") { efficiency = 1.6 }
        else if codec.contains("vp9") { efficiency = 1.4 }
        else if codec.contains("avc") || codec.contains("h.264") { efficiency = 1.0 }
        else if codec.contains("vc-1") { efficiency = 0.9 }
        else if codec.contains("mpeg-4") || codec.contains("mp4v") { efficiency = 0.6 }
        else if codec.contains("mpeg") { efficiency = 0.5 }
        let bpp = pixels > 0 ? v.videoBitrate / (pixels * fps) : 0
        let bitratePts = min(bpp * efficiency / 0.25, 1.0) * 14
        add("Bitrate efficiency", bitratePts, 14, wt.bitrate,
            String(format: "%.3f " + L.t("bits/px") + " (×%.1f codec)", bpp, efficiency))

        // 3. Encode quality evidence (8)
        let encoderLower = v.encoder.lowercased()
        let isX = encoderLower.contains("x264") || encoderLower.contains("x265")
        let tierBitrate: Double
        if w >= 3600 || h >= 2000 { tierBitrate = 40_000_000 }
        else if w >= 1800 || h >= 1000 { tierBitrate = 18_000_000 }
        else if w >= 1200 || h >= 700 { tierBitrate = 10_000_000 }
        else { tierBitrate = 5_000_000 }
        let untouchedCodec = ["avc", "h.264", "hevc", "h.265", "vc-1", "mpeg-2"].contains { codec.contains($0) }
        let source = sourceTag(v.url.lastPathComponent)
        v.sourceLabel = source.label
        let untouched = v.encoder.isEmpty && untouchedCodec && (source.label == "Remux" || v.videoBitrate >= tierBitrate)

        var evidence = 4.0
        var evidenceDetail = L.t("no encoder info (neutral)")
        if let crf = v.crf, isX {
            let eq = codec.contains("hevc") || codec.contains("h.265") ? crf - 4 : crf
            if eq <= 16 { evidence = 8 }
            else if eq <= 18 { evidence = 7 }
            else if eq <= 20 { evidence = 6 }
            else if eq <= 22 { evidence = 4.5 }
            else if eq <= 24 { evidence = 3 }
            else if eq <= 26 { evidence = 1.5 }
            else { evidence = 0.5 }
            evidenceDetail = String(format: "%@ CRF %.1f", v.encoder, crf)
        } else if untouched {
            evidence = 8
            evidenceDetail = L.t("likely untouched source")
            notes.append(L.t("Likely untouched source (remux-like)"))
        }
        add("Encode quality", evidence, 8, wt.encode, evidenceDetail)

        // 4. Bit depth (6)
        add("Bit depth", v.bitDepth >= 10 ? 6 : 0, 6, wt.bitDepth, "\(v.bitDepth)-bit")

        // 5. HDR / Dolby Vision (12)
        var hdr = 0.0
        if v.dolbyVision {
            switch v.dvProfile {
            case 7: hdr = 12
            case 8: hdr = 11
            case 5: hdr = 7; notes.append(L.t("Dolby Vision profile 5 (no HDR10 fallback)"))
            case 0: hdr = 11
            default: hdr = 10
            }
        } else if v.hdrFormat == "HDR10+" { hdr = 9 }
        else if v.hdrFormat == "HDR10" { hdr = 7.5 }
        else if v.hdrFormat == "HLG" { hdr = 6 }
        add("HDR / Dolby Vision", hdr, 12, wt.hdr, v.hdrFormat)

        // 6. Audio (20)
        var audio = 0.0
        if v.audioTrackCount > 0 {
            audio = audioQuality(key: v.audioKey, channels: v.audioChannels, lossless: v.audioLossless,
                                 object: v.audioObject, bitrate: v.audioBitrate, bitDepth: v.audioBitDepth)
        } else {
            notes.append(L.t("No audio track"))
        }
        add("Audio", audio, 20, wt.audio, v.audioText)

        // 7. Frame rate & scan type (2)
        var frame = min(fps, 60) / 60 * 2
        if v.interlaced { frame -= 5; notes.append(L.t("Interlaced")) }
        if v.variableFrameRate { frame -= 1; notes.append(L.t("Variable frame rate")) }
        add("Frame rate & scan", frame, 2, wt.frame, v.interlaced ? L.t("interlaced") : L.t("progressive"))

        // 8. Source from file name (6; heavy penalty for CAM/Telesync)
        var src = source.points
        if source.bad {
            src = -20
            notes.append(L.t("File name suggests CAM/Telesync source"))
        }
        add("Source (name)", src, 6, wt.source, source.label)

        // 9. Extras (4)
        var extras = 0.0
        if v.subtitleCount >= 3 { extras += 2 } else if v.subtitleCount >= 1 { extras += 1 }
        if v.hasChapters { extras += 1 }
        if v.audioTrackCount >= 2 { extras += 1 }
        add("Extras", extras, 4, wt.extras,
            L.f("%@ subs · %@ audio", "\(v.subtitleCount)", "\(v.audioTrackCount)") + (v.hasChapters ? " · " + L.t("chapters") : ""))

        // 10. Visual match vs reference version (10) — neutral until deep analysis has run
        var visual = 5.0
        var visualDetail = L.t("not run")
        if let n = v.visualNorm {
            let lo = v.visualKind == "VMAF" ? 0.75 : 0.90
            visual = min(max((n - lo) / (1 - lo), 0), 1) * 10
            visualDetail = v.isReference ? L.f("reference (%@)", v.visualKind) : "\(v.visualKind) \(v.visualShown)"
        } else if let skip = v.visualSkip {
            visualDetail = L.t(skip)
        }
        add("Visual match", visual, 10, wt.visual, visualDetail)

        // 11. Real detail (4): round-trip SSIM — detects upscaled / very soft pictures
        var detail = 2.0
        var detailDetail = L.t("not run")
        if let ssim = v.detailSSIM, w >= 1000 {
            if ssim < 0.95 { detail = 4 }
            else if ssim < 0.97 { detail = 3 }
            else if ssim < 0.985 { detail = 1.5 }
            else if ssim < 0.992 {
                detail = 0
                notes.append(L.t("Low fine detail for its resolution (possible upscale, soft or heavy denoise)"))
            } else {
                detail = -2
                notes.append(L.t("Very likely upscaled from a lower resolution"))
            }
            detailDetail = String(format: "SSIM %.3f", ssim)
        }
        add("Real detail", detail, 4, wt.detail, detailDetail)

        // 12. Audio health (3): clipping, flat dynamics, audio/video offset
        var health = v.audioChecked ? 3.0 : 1.5
        var healthDetail = v.audioChecked ? v.audioHealthText : L.t("not run")
        if v.audioChecked {
            if v.audioPeakDB > 0 {
                health -= 3
                notes.append(L.f("Audio clipping (true peak %@ dBTP)", String(format: "%+.1f", v.audioPeakDB)))
            }
            if v.audioLRA > 0 && v.audioLRA < 4 {
                health -= 1
                notes.append(L.f("Flat audio dynamics (LRA %@ LU)", String(format: "%.1f", v.audioLRA)))
            }
        }
        if let off = v.avOffsetMs, abs(off) > 150 {
            health -= 1
            notes.append(L.f("Audio/video offset %@ ms", String(format: "%+.0f", off)))
            healthDetail += " · " + String(format: "%+.0f ms", off)
        }
        add("Audio health", health, 3, wt.audioHealth, healthDetail)

        // 13. Playback compatibility with the chosen device (10)
        if target != .none {
            let result = Playback.evaluate(v, target: target)
            v.playbackIssues = result.issues
            add("Playback", result.points, 10, wt.playback,
                result.issues.isEmpty ? L.t("direct play") : L.f("%@ issue(s)", "\(result.issues.count)"))
            if !result.issues.isEmpty {
                notes.append("\(target.shortTitle): " + result.issues.joined(separator: "; "))
            }
        } else {
            v.playbackIssues = []
        }

        // 14. Integrity (2; unweighted — errors are always penalized)
        var integrity = 1.0
        var integrityDetail = L.t("not checked")
        if v.truncated {
            integrity = -30
            integrityDetail = L.t("truncated")
            notes.append(L.t("File looks truncated / incomplete"))
        } else if v.integrityChecked {
            if v.integrityErrors == 0 {
                integrity = 2
                integrityDetail = L.f("clean (%@)", L.t(v.integrityMode))
            } else {
                integrity = -Double(min(3 + v.integrityErrors, 20))
                integrityDetail = L.f("%@ decode error(s)", "\(v.integrityErrors)")
                notes.append(L.f("Decode errors found (%@)", "\(v.integrityErrors)"))
            }
        }
        add("Integrity", integrity, 2, 1.0, integrityDetail)

        v.breakdown = parts
        v.baseNotes = notes
        v.rawTotal = parts.reduce(0) { $0 + $1.points }
        v.maxTotal = parts.reduce(0) { $0 + $1.max }
        v.score = v.maxTotal > 0 ? v.rawTotal / v.maxTotal * 100 : v.rawTotal
    }
}
