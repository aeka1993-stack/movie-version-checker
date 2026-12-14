import Foundation

enum PlaybackTarget: String, CaseIterable, Codable {
    case none, appleTV, mac, plex, tv

    static let storageKey = "MVC.playbackTarget"
    static func load() -> PlaybackTarget {
        if let raw = UserDefaults.standard.string(forKey: storageKey), let t = PlaybackTarget(rawValue: raw) { return t }
        return .none
    }
    func save() { UserDefaults.standard.set(rawValue, forKey: PlaybackTarget.storageKey) }

    var title: String {
        switch self {
        case .none: return L.t("No target (ignore)")
        case .appleTV: return L.t("Apple TV 4K / Infuse")
        case .mac: return L.t("Mac native (QuickTime)")
        case .plex: return L.t("Plex / Jellyfin (web clients)")
        case .tv: return L.t("Smart TV (USB)")
        }
    }
    var shortTitle: String {
        switch self {
        case .none: return ""
        case .appleTV: return "Apple TV"
        case .mac: return "Mac"
        case .plex: return "Plex"
        case .tv: return "TV"
        }
    }
}

// How likely a file is to play directly (no transcoding / remuxing / burn-in) on the chosen device.
// Heuristic rules based on typical device capabilities; real support depends on the exact model and app.
enum Playback {
    static func evaluate(_ v: VideoInfo, target: PlaybackTarget) -> (points: Double, issues: [String]) {
        guard target != .none else { return (10, []) }
        var penalty = 0.0
        var issues: [String] = []
        func hit(_ p: Double, _ message: String) { penalty += p; issues.append(L.t(message)) }

        let codec = v.codec.lowercased()
        let ext = v.url.pathExtension.lowercased()
        let key = v.audioKey
        let isH264 = codec.contains("avc") || codec.contains("h.264")
        let isHEVC = codec.contains("hevc") || codec.contains("h.265")
        let isAV1 = codec.contains("av1")
        let isVP9 = codec.contains("vp9")
        let isMPEG2 = codec.contains("mpeg-2") || codec.contains("mpeg video")
        let isVC1 = codec.contains("vc-1")
        let isMPEG4 = codec.contains("mpeg-4") || codec.contains("mp4v")
        let tenBit = v.bitDepth >= 10
        let hasAudio = v.audioTrackCount > 0
        let isTrueHD = key.contains("truehd") || key.contains("mlp")
        let isDTS = key.contains("dts")
        let isDTSHD = isDTS && (key.contains("master") || key.contains("xll") || key.contains("hd"))
        let isOpusVorbis = key.contains("opus") || key.contains("vorbis")
        let isFLAC = key.contains("flac")
        let hasPGS = v.subtitleFormats.contains("PGS")
        let hasVobSub = v.subtitleFormats.contains("VobSub")
        let hasASS = v.subtitleFormats.contains("ASS")
        let isHDR = v.hdrFormat != "SDR"
        let oldContainer = ["avi", "wmv", "flv", "asf", "rm", "rmvb", "vob", "divx", "mpg", "mpeg"].contains(ext)

        switch target {
        case .none:
            break

        case .appleTV:
            if oldContainer { hit(1, "Old container may need remux") }
            if isAV1 { hit(4, "AV1 video not supported") }
            if isVP9 { hit(4, "VP9 video not supported") }
            if isMPEG4 || isVC1 { hit(2, "Old video codec (VC-1 / MPEG-4)") }
            if isH264 && tenBit { hit(5, "10-bit H.264 is not hardware-decoded") }
            if v.dolbyVision && v.dvProfile == 7 { hit(1, "Dolby Vision profile 7 (FEL) falls back to base layer") }
            if hasAudio && isOpusVorbis { hit(2, "Opus / Vorbis audio not supported") }
            if hasASS { hit(1, "ASS/SSA subtitles may force burn-in") }
            if v.interlaced { hit(1, "Interlaced video") }

        case .mac:
            if !["mp4", "m4v", "mov"].contains(ext) { hit(4, "Container not supported by QuickTime (needs remux)") }
            if isVC1 { hit(5, "VC-1 video not supported") }
            if isMPEG2 { hit(3, "MPEG-2 video not supported") }
            if isVP9 { hit(3, "VP9 video not supported") }
            if isAV1 { hit(2, "AV1 needs a recent Mac (M3 or later)") }
            if isH264 && tenBit { hit(2, "10-bit H.264 is software-decoded") }
            if hasAudio && (isTrueHD || isDTS) { hit(4, "TrueHD / DTS audio not supported") }
            if hasAudio && isOpusVorbis { hit(2, "Opus / Vorbis audio not supported") }
            if hasPGS || hasVobSub { hit(2, "Image subtitles not shown by QuickTime") }
            if hasASS { hit(2, "ASS/SSA subtitles not supported") }

        case .plex:
            if oldContainer { hit(2, "Old container may need remux") }
            if isAV1 { hit(3, "AV1 video may need transcoding") }
            if isVP9 { hit(1, "VP9 video may need transcoding") }
            if isHEVC { hit(1, "HEVC may need transcoding on older clients") }
            if isMPEG4 || isVC1 || isMPEG2 { hit(2, "Old video codec (VC-1 / MPEG-2 / MPEG-4)") }
            if isH264 && tenBit { hit(5, "10-bit H.264 is not hardware-decoded") }
            if isHDR { hit(3, "HDR will be tone-mapped (transcode) on SDR clients") }
            if v.dolbyVision && v.dvProfile == 7 { hit(2, "Dolby Vision profile 7 (FEL) transcodes") }
            if hasAudio && isTrueHD { hit(3, "TrueHD audio may be transcoded") }
            else if hasAudio && isDTSHD { hit(3, "DTS-HD audio may be transcoded") }
            else if hasAudio && isDTS { hit(2, "DTS audio may be transcoded") }
            if hasPGS || hasVobSub { hit(3, "Image subtitles force burn-in (transcode)") }
            if hasASS { hit(2, "ASS/SSA subtitles force burn-in") }
            if v.interlaced { hit(2, "Interlaced video") }

        case .tv:
            if ["wmv", "flv", "asf", "divx", "vob"].contains(ext) { hit(2, "Old container may need remux") }
            else if ["avi", "m2ts", "mpg", "mpeg"].contains(ext) { hit(1, "Old container may need remux") }
            else if ["rm", "rmvb"].contains(ext) { hit(4, "Container not supported by most TVs") }
            if isAV1 { hit(5, "AV1 video not supported") }
            if isVP9 { hit(2, "VP9 video may not be supported") }
            if isMPEG4 { hit(1, "Old video codec (VC-1 / MPEG-4)") }
            if isVC1 { hit(2, "VC-1 video may not be supported") }
            if isH264 && tenBit { hit(5, "10-bit H.264 is not hardware-decoded") }
            if v.dolbyVision && v.dvProfile == 5 { hit(3, "Dolby Vision profile 5 has no HDR10 fallback") }
            if v.dolbyVision && v.dvProfile == 7 { hit(2, "Dolby Vision profile 7 (FEL) falls back to base layer") }
            if hasAudio && isTrueHD { hit(3, "TrueHD audio not supported by most TVs") }
            else if hasAudio && isDTSHD { hit(2, "DTS-HD audio not supported by most TVs") }
            else if hasAudio && isDTS { hit(1.5, "DTS audio may not be supported") }
            if hasAudio && (isOpusVorbis || isFLAC) { hit(1.5, "Opus / Vorbis / FLAC audio may not be supported") }
            if hasASS { hit(1, "ASS/SSA subtitles may not be supported") }
            let mbps = (v.videoBitrate + v.audioBitrate) / 1_000_000
            if mbps > 100 { hit(3, "Very high bitrate for USB playback") }
        }
        return (max(0, 10 - penalty), issues)
    }
}
