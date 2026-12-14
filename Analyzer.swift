import Foundation
import AVFoundation

enum Analyzer {
    static let videoExtensions: Set<String> = [
        "mkv", "mk3d", "mp4", "m4v", "mov", "avi", "ts", "m2ts", "mts", "wmv", "asf", "webm",
        "mpg", "mpeg", "m2v", "vob", "flv", "f4v", "ogv", "ogm", "divx", "3gp", "mxf", "rmvb", "rm"
    ]

    static func findTool(_ name: String) -> String? {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]
        return dirs.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Entry point

    static func inspect(url: URL, mediaInfo: String?, ffprobe: String?) async -> VideoInfo {
        var info = VideoInfo(url: url)

        // Real read test: also triggers the macOS permission prompt and detects denial.
        do {
            let handle = try FileHandle(forReadingFrom: url)
            _ = try handle.read(upToCount: 1)
            try? handle.close()
        } catch {
            info.failure = "Cannot read file (permission denied?)"
            info.readDenied = true
            return info
        }

        var parsed: VideoInfo?
        if let tool = mediaInfo {
            parsed = viaMediaInfo(url: url, tool: tool)
            parsed?.engine = "MediaInfo"
        }
        if parsed == nil, let tool = ffprobe {
            parsed = viaFFprobe(url: url, tool: tool)
            parsed?.engine = "ffprobe"
        }
        var result: VideoInfo
        if let parsed {
            result = parsed
        } else {
            result = await viaAVFoundation(url: url)
            result.engine = "AVFoundation"
        }

        let sizeValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        result.fileSize = Int64(sizeValues?.fileSize ?? 0)

        if result.width == 0 || result.height == 0 {
            result.failure = result.engine == "AVFoundation"
                ? "Format not readable here — install MediaInfo (brew install mediainfo)"
                : "No video stream found"
            return result
        }
        return result
    }

    // MARK: Helpers

    static func run(_ tool: String, _ args: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    static func str(_ d: [String: Any], _ key: String) -> String {
        if let s = d[key] as? String { return s }
        if let n = d[key] as? NSNumber { return n.stringValue }
        return ""
    }

    static func num(_ d: [String: Any], _ key: String) -> Double {
        if let n = d[key] as? NSNumber { return n.doubleValue }
        if let s = d[key] as? String { return Double(s) ?? 0 }
        return 0
    }

    static func firstMatch(_ text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    static func fraction(_ s: String) -> Double {
        let p = s.split(separator: "/")
        if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), b != 0 { return a / b }
        return Double(s) ?? 0
    }

    static func normalizeSub(_ s: String) -> String {
        let l = s.lowercased()
        if l.contains("pgs") || l.contains("hdmv") { return "PGS" }
        if l.contains("vobsub") || l.contains("dvd_sub") || l.contains("vob") { return "VobSub" }
        if l.contains("ass") || l.contains("ssa") { return "ASS" }
        if l.contains("utf") || l.contains("subrip") || l.contains("srt") || l.contains("mov_text")
            || l.contains("tx3g") || l.contains("text") || l.contains("webvtt") { return "SRT" }
        return "Other"
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let chars: [UInt8] = [
            UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff), UInt8(code & 0xff)
        ]
        return String(bytes: chars, encoding: .macOSRoman) ?? "?"
    }

    // MARK: MediaInfo

    static func viaMediaInfo(url: URL, tool: String) -> VideoInfo? {
        guard let data = run(tool, ["--Output=JSON", url.path]),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let media = root["media"] as? [String: Any],
              let tracks = media["track"] as? [[String: Any]] else { return nil }

        func kind(_ t: [String: Any]) -> String { (t["@type"] as? String) ?? "" }
        let general = tracks.first { kind($0) == "General" } ?? [:]
        guard let v = tracks.first(where: { kind($0) == "Video" }) else { return nil }
        let audios = tracks.filter { kind($0) == "Audio" }

        var info = VideoInfo(url: url)
        info.width = Int(num(v, "Width"))
        info.height = Int(num(v, "Height"))
        info.fps = num(v, "FrameRate")
        info.variableFrameRate = str(v, "FrameRate_Mode").uppercased() == "VFR"
        let depth = Int(num(v, "BitDepth"))
        info.bitDepth = depth > 0 ? depth : 8
        info.chroma = str(v, "ChromaSubsampling")
        info.codecProfile = str(v, "Format_Profile")
        let scan = str(v, "ScanType").lowercased()
        info.interlaced = scan.contains("interlaced") || scan == "mbaff"
        info.truncated = str(general, "IsTruncated").lowercased() == "yes"
        info.duration = num(general, "Duration")
        if info.duration <= 0 { info.duration = num(v, "Duration") }
        let textTracks = tracks.filter { kind($0) == "Text" }
        info.subtitleCount = textTracks.count
        info.subtitleFormats = textTracks.map { normalizeSub(str($0, "Format") + " " + str($0, "CodecID")) }
        info.hasChapters = tracks.contains { kind($0) == "Menu" }

        let fmt = str(v, "Format")
        switch fmt {
        case "AVC": info.codec = "H.264 / AVC"
        case "HEVC": info.codec = "HEVC / H.265"
        case "MPEG Video": info.codec = "MPEG-2"
        case "": info.codec = "Unknown"
        default: info.codec = fmt
        }

        // Encoder info (x264/x265 CRF is a strong quality signal)
        var encoder = str(v, "Encoded_Library_Name")
        if encoder.isEmpty { encoder = str(v, "Encoded_Library") }
        info.encoder = encoder
        let settings = str(v, "Encoded_Library_Settings")
        if let crf = firstMatch(settings, pattern: "crf=([0-9]+(?:\\.[0-9]+)?)"), let value = Double(crf) {
            info.crf = value
        }

        // HDR / Dolby Vision
        let hdrKeys = ["HDR_Format", "HDR_Format_Version", "HDR_Format_Profile", "HDR_Format_Level",
                       "HDR_Format_Compatibility", "HDR_Format_Commercial"]
        let hdrText = hdrKeys.map { str(v, $0) }.joined(separator: " ").lowercased()
        let transfer = str(v, "transfer_characteristics").lowercased()
        let dv = hdrText.contains("dolby vision")
        let hdr10Plus = hdrText.contains("hdr10+") || hdrText.contains("2094")
        let hdr10 = hdrText.contains("hdr10") || hdrText.contains("2086") || transfer.contains("pq") || transfer.contains("2084")
        let hlg = hdrText.contains("hlg") || transfer.contains("hlg") || transfer.contains("arib")
        info.dolbyVision = dv
        if dv {
            var profile = 0
            if let p = firstMatch(hdrText, pattern: "(?:dvhe|dvh1|dvav|dva1|dav1)\\.(\\d{2})"), let n = Int(p) { profile = n }
            else if let p = firstMatch(hdrText, pattern: "profile (\\d)"), let n = Int(p) { profile = n }
            info.dvProfile = profile
            var label = "Dolby Vision"
            if profile > 0 { label += " P\(profile)" }
            if hdr10 { label += " / HDR10" }
            info.hdrFormat = label
        } else if hdr10Plus { info.hdrFormat = "HDR10+" }
        else if hdr10 { info.hdrFormat = "HDR10" }
        else if hlg { info.hdrFormat = "HLG" }

        // Audio: keep the best track
        info.audioTrackCount = audios.count
        var bestPoints = -1.0
        var audioTotal = 0.0
        for a in audios {
            let bitrate = num(a, "BitRate")
            audioTotal += bitrate
            let commercial = str(a, "Format_Commercial_IfAny")
            let format = str(a, "Format")
            let features = str(a, "Format_AdditionalFeatures")
            let profile = str(a, "Format_Profile")
            let key = [format, commercial, features, profile].joined(separator: " ").lowercased()
            let channels = Int(num(a, "Channels"))
            let bitDepth = Int(num(a, "BitDepth"))
            let losslessWords = ["truehd", "mlp", "master audio", "xll", "flac", "pcm", "alac"]
            let lossless = str(a, "Compression_Mode").lowercased() == "lossless" || losslessWords.contains { key.contains($0) }
            let objectWords = ["atmos", "joc", "dts:x", "xll x"]
            let object = objectWords.contains { key.contains($0) }
            let points = Scoring.audioQuality(key: key, channels: channels, lossless: lossless,
                                              object: object, bitrate: bitrate, bitDepth: bitDepth)
            if points > bestPoints {
                bestPoints = points
                info.audioName = commercial.isEmpty ? format : commercial
                info.audioKey = key
                info.audioChannels = channels
                info.audioLossless = lossless
                info.audioObject = object
                info.audioBitrate = bitrate
                info.audioBitDepth = bitDepth
                let delay = str(a, "Video_Delay")
                if !delay.isEmpty, let d = Double(delay) { info.avOffsetMs = d * 1000 }
            }
        }

        // Video bitrate (MKV often has no per-track value)
        info.videoBitrate = num(v, "BitRate")
        if info.videoBitrate <= 0 { info.videoBitrate = num(v, "BitRate_Nominal") }
        if info.videoBitrate <= 0 {
            var overall = num(general, "OverallBitRate")
            if overall <= 0 {
                let size = num(general, "FileSize")
                if info.duration > 0 && size > 0 { overall = size * 8 / info.duration }
            }
            info.videoBitrate = max(0, overall - audioTotal)
        }
        return info
    }

    // MARK: ffprobe (fallback for formats AVFoundation can't read)

    static func viaFFprobe(url: URL, tool: String) -> VideoInfo? {
        let args = ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", url.path]
        guard let data = run(tool, args),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]] else { return nil }
        let format = (root["format"] as? [String: Any]) ?? [:]
        let chapters = (root["chapters"] as? [[String: Any]]) ?? []

        func isCover(_ s: [String: Any]) -> Bool {
            let d = s["disposition"] as? [String: Any]
            return (d?["attached_pic"] as? NSNumber)?.intValue == 1
        }
        guard let v = streams.first(where: { str($0, "codec_type") == "video" && !isCover($0) }) else { return nil }
        let audios = streams.filter { str($0, "codec_type") == "audio" }

        var info = VideoInfo(url: url)
        info.width = Int(num(v, "width"))
        info.height = Int(num(v, "height"))
        var fps = fraction(str(v, "avg_frame_rate"))
        let rfps = fraction(str(v, "r_frame_rate"))
        if fps <= 0 { fps = rfps }
        info.fps = fps
        if fps > 0 && rfps > 0 && abs(fps - rfps) / rfps > 0.02 { info.variableFrameRate = true }
        info.codecProfile = str(v, "profile")
        info.duration = num(format, "duration")
        let subStreams = streams.filter { str($0, "codec_type") == "subtitle" }
        info.subtitleCount = subStreams.count
        info.subtitleFormats = subStreams.map { normalizeSub(str($0, "codec_name")) }
        info.hasChapters = !chapters.isEmpty

        let name = str(v, "codec_name")
        let names = ["h264": "H.264 / AVC", "hevc": "HEVC / H.265", "av1": "AV1", "vp9": "VP9",
                     "mpeg2video": "MPEG-2", "vc1": "VC-1", "mpeg4": "MPEG-4 Visual"]
        info.codec = names[name] ?? (name.isEmpty ? "Unknown" : name.uppercased())

        let pix = str(v, "pix_fmt").lowercased()
        var depth = Int(num(v, "bits_per_raw_sample"))
        if depth == 0 {
            if pix.contains("12") { depth = 12 } else if pix.contains("10") { depth = 10 } else { depth = 8 }
        }
        info.bitDepth = depth
        if pix.contains("444") { info.chroma = "4:4:4" }
        else if pix.contains("422") { info.chroma = "4:2:2" }
        else if pix.contains("420") { info.chroma = "4:2:0" }

        let field = str(v, "field_order").lowercased()
        info.interlaced = !(field.isEmpty || field == "progressive" || field == "unknown")

        // HDR
        let transfer = str(v, "color_transfer").lowercased()
        var hdr10Plus = false
        var dvProfile = 0
        var dv = false
        for side in (v["side_data_list"] as? [[String: Any]]) ?? [] {
            let t = str(side, "side_data_type").lowercased()
            if t.contains("dovi") || t.contains("dolby vision") {
                dv = true
                dvProfile = Int(num(side, "dv_profile"))
            }
            if t.contains("2094-40") || t.contains("hdr10+") { hdr10Plus = true }
        }
        info.dolbyVision = dv
        info.dvProfile = dvProfile
        let hdr10 = transfer.contains("2084")
        if dv {
            var label = "Dolby Vision"
            if dvProfile > 0 { label += " P\(dvProfile)" }
            if hdr10 { label += " / HDR10" }
            info.hdrFormat = label
        } else if hdr10Plus { info.hdrFormat = "HDR10+" }
        else if hdr10 { info.hdrFormat = "HDR10" }
        else if transfer.contains("b67") { info.hdrFormat = "HLG" }

        // Audio
        info.audioTrackCount = audios.count
        var bestPoints = -1.0
        var audioTotal = 0.0
        for a in audios {
            let codec = str(a, "codec_name")
            let profile = str(a, "profile")
            let key = (codec + " " + profile).lowercased()
            let channels = Int(num(a, "channels"))
            let bitrate = num(a, "bit_rate")
            audioTotal += bitrate
            var bitDepth = Int(num(a, "bits_per_raw_sample"))
            if bitDepth == 0 { bitDepth = Int(num(a, "bits_per_sample")) }
            let lossless = ["truehd", "mlp", "flac", "alac", "pcm", "dts-hd ma", "hd ma"].contains { key.contains($0) }
            let object = key.contains("atmos") || key.contains("dts:x")
            var display: String
            switch codec {
            case "truehd": display = "Dolby TrueHD"
            case "eac3": display = "Dolby Digital Plus"
            case "ac3": display = "Dolby Digital"
            case "dts": display = profile.isEmpty ? "DTS" : profile
            case "aac": display = "AAC"
            default: display = codec.uppercased()
            }
            if key.contains("atmos") && !display.lowercased().contains("atmos") { display += " Atmos" }
            let points = Scoring.audioQuality(key: key, channels: channels, lossless: lossless,
                                              object: object, bitrate: bitrate, bitDepth: bitDepth)
            if points > bestPoints {
                bestPoints = points
                info.audioName = display
                info.audioKey = key
                info.audioChannels = channels
                info.audioLossless = lossless
                info.audioObject = object
                info.audioBitrate = bitrate
                info.audioBitDepth = bitDepth
                let aStart = str(a, "start_time")
                let vStart = str(v, "start_time")
                if let at = Double(aStart), let vt = Double(vStart) { info.avOffsetMs = (at - vt) * 1000 }
            }
        }

        info.videoBitrate = num(v, "bit_rate")
        if info.videoBitrate <= 0 {
            let overall = num(format, "bit_rate")
            info.videoBitrate = max(0, overall - audioTotal)
        }
        return info
    }

    // MARK: AVFoundation (last resort; weak with MKV/TS/AVI)

    static func viaAVFoundation(url: URL) async -> VideoInfo {
        var info = VideoInfo(url: url)
        let asset = AVURLAsset(url: url)
        do {
            if let d = try? await asset.load(.duration), d.seconds.isFinite { info.duration = d.seconds }
            let tracks = try await asset.load(.tracks)
            info.subtitleCount = tracks.filter { $0.mediaType == .subtitle || $0.mediaType == .closedCaption }.count

            if let video = tracks.first(where: { $0.mediaType == .video }) {
                let size = try await video.load(.naturalSize)
                let transform = try await video.load(.preferredTransform)
                let rect = CGRect(origin: .zero, size: size).applying(transform)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
                info.fps = Double(try await video.load(.nominalFrameRate))
                info.videoBitrate = Double(try await video.load(.estimatedDataRate))

                if let descriptions = try? await video.load(.formatDescriptions), let desc = descriptions.first {
                    info.codec = videoCodecName(CMFormatDescriptionGetMediaSubType(desc))
                    if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                        let depth = ext[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int
                        info.bitDepth = depth ?? 8
                        let transfer = "\(ext[kCMFormatDescriptionExtension_TransferFunction as String] ?? "")".lowercased()
                        if let atoms = ext["SampleDescriptionExtensionAtoms"] as? [String: Any],
                           atoms.keys.contains("dvcC") || atoms.keys.contains("dvvC") {
                            info.dolbyVision = true
                            info.hdrFormat = "Dolby Vision"
                        } else if transfer.contains("2084") || transfer.contains("pq") {
                            info.hdrFormat = "HDR10"
                        } else if transfer.contains("hlg") || transfer.contains("arib") {
                            info.hdrFormat = "HLG"
                        }
                    }
                }
            }

            let audioTracks = tracks.filter { $0.mediaType == .audio }
            info.audioTrackCount = audioTracks.count
            var bestPoints = -1.0
            for audio in audioTracks {
                guard let descriptions = try? await audio.load(.formatDescriptions),
                      let desc = descriptions.first else { continue }
                let tag = fourCC(CMFormatDescriptionGetMediaSubType(desc))
                let name = audioCodecName(tag)
                var channels = 0
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    channels = Int(asbd.mChannelsPerFrame)
                }
                let bitrate = Double((try? await audio.load(.estimatedDataRate)) ?? 0)
                let key = (name + " " + tag).lowercased()
                let lossless = ["alac", "flac", "lpcm", "ipcm", "sowt", "twos"].contains { key.contains($0) }
                let points = Scoring.audioQuality(key: key, channels: channels, lossless: lossless,
                                                  object: false, bitrate: bitrate, bitDepth: 0)
                if points > bestPoints {
                    bestPoints = points
                    info.audioName = name
                    info.audioKey = key
                    info.audioChannels = channels
                    info.audioLossless = lossless
                    info.audioBitrate = bitrate
                }
            }
        } catch {
            // Unsupported containers expose incomplete metadata through AVFoundation.
        }
        return info
    }

    static func videoCodecName(_ code: FourCharCode) -> String {
        let tag = fourCC(code)
        let known = ["avc1": "H.264 / AVC", "avc3": "H.264 / AVC", "hvc1": "HEVC / H.265", "hev1": "HEVC / H.265",
                     "dvh1": "HEVC / H.265", "dvhe": "HEVC / H.265", "apcn": "Apple ProRes", "apch": "Apple ProRes",
                     "av01": "AV1", "mp4v": "MPEG-4", "vp09": "VP9"]
        return known[tag] ?? tag
    }

    static func audioCodecName(_ tag: String) -> String {
        let known = ["ac-3": "Dolby Digital", "ec-3": "Dolby Digital Plus", "mp4a": "AAC", "alac": "Apple Lossless",
                     "fLaC": "FLAC", "lpcm": "PCM", "ipcm": "PCM", "sowt": "PCM", ".mp3": "MP3", "Opus": "Opus"]
        return known[tag] ?? tag
    }
}
