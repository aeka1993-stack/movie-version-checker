import Foundation

struct ScorePart: Identifiable {
    let id = UUID()
    let name: String          // English key (used for lookups); translate with L.t() when displaying
    let points: Double
    let max: Double
    let detail: String
}

struct AlertInfo: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var offerSettings = false
}

// User-adjustable importance of each scoring category (1.0 = default, 0 = ignore).
struct Weights: Codable, Equatable {
    var resolution = 1.0
    var bitrate = 1.0
    var encode = 1.0
    var bitDepth = 1.0
    var hdr = 1.0
    var audio = 1.0
    var frame = 1.0
    var source = 1.0
    var extras = 1.0
    var visual = 1.0
    var playback = 1.0
    var detail = 1.0
    var audioHealth = 1.0

    static let storageKey = "MVC.weights.v2"

    static func load() -> Weights {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let w = try? JSONDecoder().decode(Weights.self, from: data) { return w }
        return Weights()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Weights.storageKey)
        }
    }

    static let balanced = Weights()
    static let pictureFirst = Weights(resolution: 1.5, bitrate: 1.4, encode: 1.4, bitDepth: 1.2, hdr: 1.0,
                                      audio: 0.5, frame: 1.0, source: 1.0, extras: 0.5, visual: 1.6,
                                      playback: 1.0, detail: 1.6, audioHealth: 0.5)
    static let audioFirst = Weights(resolution: 0.8, bitrate: 0.8, encode: 0.8, bitDepth: 0.8, hdr: 0.8,
                                    audio: 2.0, frame: 1.0, source: 1.0, extras: 1.0, visual: 0.8,
                                    playback: 1.0, detail: 0.8, audioHealth: 1.6)
    static let cinema = Weights(resolution: 1.2, bitrate: 1.0, encode: 1.0, bitDepth: 1.3, hdr: 1.8,
                                audio: 1.5, frame: 1.0, source: 1.0, extras: 0.8, visual: 1.2,
                                playback: 1.0, detail: 1.2, audioHealth: 1.2)
}

struct VideoInfo: Identifiable {
    let id = UUID()
    let url: URL
    var engine = ""
    var failure: String?
    var readDenied = false

    // Video
    var width = 0
    var height = 0
    var fps: Double = 0
    var videoBitrate: Double = 0
    var codec = "Unknown"
    var codecProfile = ""
    var bitDepth = 8
    var chroma = ""
    var hdrFormat = "SDR"
    var dolbyVision = false
    var dvProfile = 0
    var interlaced = false
    var variableFrameRate = false
    var encoder = ""
    var crf: Double?
    var duration: Double = 0
    var truncated = false
    var fileSize: Int64 = 0      // informational only, never scored

    // Audio (best track)
    var audioName = "No audio"
    var audioKey = ""
    var audioChannels = 0
    var audioLossless = false
    var audioObject = false
    var audioBitrate: Double = 0
    var audioBitDepth = 0
    var audioTrackCount = 0
    var avOffsetMs: Double?      // audio start relative to video, milliseconds

    // Extras
    var subtitleCount = 0
    var subtitleFormats: [String] = []
    var hasChapters = false

    // Deep analysis (ffmpeg)
    var activeWidth = 0          // picture area without baked-in black bars (0 = not checked)
    var activeHeight = 0
    var cropX = 0
    var cropY = 0
    var integrityChecked = false
    var integrityErrors = 0
    var integrityMode = ""
    var visualNorm: Double?      // 0...1 similarity to the reference version
    var visualKind = ""          // "VMAF" or "SSIM"
    var visualShown = ""
    var visualSkip: String?
    var isReference = false
    var detailSSIM: Double?      // round-trip SSIM (upscale / softness detection)
    var audioChecked = false
    var audioPeakDB: Double = -99
    var audioLRA: Double = 0
    var audioLUFS: Double = 0
    var blurValue: Double?
    var blockValue: Double?

    // Result
    var sourceLabel = "Unknown"
    var score: Double = 0        // normalized 0...100
    var rawTotal: Double = 0
    var maxTotal: Double = 0
    var rank = 0
    var breakdown: [ScorePart] = []
    var baseNotes: [String] = []
    var durationNote: String?
    var playbackIssues: [String] = []

    var isAnalyzed: Bool { failure == nil }

    var videoText: String {
        var s = "\(width)×\(height)"
        if fps > 0 {
            let f = (fps * 100).rounded() / 100
            s += " @ " + String(format: "%g", f)
        }
        return s + " · " + codec
    }
    var bitrateText: String { videoBitrate > 0 ? String(format: "%.1f Mbps", videoBitrate / 1_000_000) : L.t("Unknown") }
    var depthHDRText: String { "\(bitDepth)-bit · \(hdrFormat)" }
    var audioText: String { audioChannels > 0 ? "\(L.t(audioName)) · \(audioChannels)ch" : L.t(audioName) }
    var durationText: String {
        guard duration > 0 else { return "—" }
        let total = Int(duration)
        return "\(total / 3600)h \((total % 3600) / 60)m"
    }
    var scoreText: String { String(format: "%.1f", score) }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file) }
    var containerText: String { url.pathExtension.uppercased() }
    var aspectText: String {
        let w = activeWidth > 0 ? activeWidth : width
        let h = activeHeight > 0 ? activeHeight : height
        return h > 0 ? String(format: "%.2f:1", Double(w) / Double(h)) : "—"
    }
    var durationClock: String {
        guard duration > 0 else { return "—" }
        let t = Int(duration)
        return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }

    // Edition tag taken from the file name (Extended, Director's Cut, IMAX …)
    var edition: String {
        let n = url.deletingPathExtension().lastPathComponent.lowercased()
        let tokens = Set(n.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        var found: [String] = []
        if tokens.contains("extended") { found.append("Extended") }
        if tokens.contains("unrated") { found.append("Unrated") }
        if tokens.contains("uncut") { found.append("Uncut") }
        if tokens.contains("theatrical") { found.append("Theatrical") }
        if tokens.contains("directors") || tokens.contains("director") || tokens.contains("dc") { found.append("Director's Cut") }
        if tokens.contains("imax") { found.append("IMAX") }
        if tokens.contains("remastered") { found.append("Remastered") }
        if tokens.contains("ultimate") || tokens.contains("special") { found.append("Special/Ultimate") }
        return found.isEmpty ? "—" : found.joined(separator: " + ")
    }

    var integrityText: String {
        if truncated { return L.t("truncated") }
        if !integrityChecked { return L.t("not checked") }
        return integrityErrors == 0
            ? L.f("clean (%@)", L.t(integrityMode))
            : L.f("%@ error(s) (%@)", "\(integrityErrors)", L.t(integrityMode))
    }
    var visualText: String {
        if isReference { return L.f("reference (%@)", visualKind) }
        if visualNorm != nil { return "\(visualKind) \(visualShown)" }
        if let visualSkip { return L.f("n/a: %@", L.t(visualSkip)) }
        return L.t("not run")
    }
    var detailText: String {
        guard let s = detailSSIM else { return L.t("not run") }
        return String(format: "%.3f", s)
    }
    var audioHealthText: String {
        guard audioChecked else { return L.t("not run") }
        return String(format: "%.1f LUFS · LRA %.1f · %.1f dBTP", audioLUFS, audioLRA, audioPeakDB)
    }
    var avOffsetText: String {
        guard let o = avOffsetMs else { return "—" }
        return String(format: "%+.0f ms", o)
    }
    var subtitleFormatsText: String {
        if subtitleFormats.isEmpty { return subtitleCount > 0 ? "\(subtitleCount)" : "—" }
        var counts: [String: Int] = [:]
        for f in subtitleFormats { counts[f, default: 0] += 1 }
        return counts.keys.sorted().map { "\($0)×\(counts[$0] ?? 0)" }.joined(separator: " ")
    }
    var checksText: String {
        var parts = [sourceLabel]
        if integrityChecked { parts.append(integrityErrors == 0 ? L.t("✓ clean") : L.f("⚠︎ %@ errors", "\(integrityErrors)")) }
        if isReference { parts.append(L.t("visual ref")) }
        else if visualNorm != nil { parts.append("\(visualKind) \(visualShown)") }
        else if visualSkip != nil { parts.append(L.t("visual n/a")) }
        return parts.joined(separator: " · ")
    }
    var notesText: String {
        if let failure { return L.t(failure) }
        var all = baseNotes
        if let durationNote { all.append(durationNote) }
        return all.joined(separator: " · ")
    }
}
