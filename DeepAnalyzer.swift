import Foundation

// Keeps track of the running ffmpeg process so "Cancel" can stop it immediately.
final class ProcessRegistry: @unchecked Sendable {
    static let shared = ProcessRegistry()
    private let lock = NSLock()
    private var current: Process?
    private var cancelled = false

    func set(_ p: Process?) { lock.lock(); current = p; lock.unlock() }
    func reset() { lock.lock(); cancelled = false; lock.unlock() }
    func cancel() { lock.lock(); cancelled = true; current?.terminate(); lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

struct DeepOptions: Sendable {
    var crop = true
    var integrity = true
    var full = false
    var detail = true
    var audio = true
    var blurBlock = true
    var hasBlur = false
    var hasBlock = false
}

struct BasicDeepResult: Sendable {
    var detailSSIM: Double?
    var audioChecked = false
    var audioPeakDB = -99.0
    var audioLRA = 0.0
    var audioLUFS = 0.0
    var blur: Double?
    var block: Double?
    var activeWidth = 0
    var activeHeight = 0
    var cropX = 0
    var cropY = 0
    var integrityChecked = false
    var integrityErrors = 0
    var integrityMode = ""
}

struct VisualResult: Sendable {
    var norm: Double?
    var kind = ""
    var shown = ""
    var skip: String?
}

enum DeepAnalyzer {

    // MARK: Process helpers

    static func runStderr(_ tool: String, _ args: [String], timeout: TimeInterval) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        ProcessRegistry.shared.set(process)
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        ProcessRegistry.shared.set(nil)
        return String(decoding: data, as: UTF8.self)
    }

    static func hasFilter(_ name: String, ffmpeg: String) async -> Bool {
        guard let data = Analyzer.run(ffmpeg, ["-hide_banner", "-filters"]) else { return false }
        return String(decoding: data, as: UTF8.self).contains(name)
    }

    static func ts(_ t: Double) -> String { String(format: "%.2f", max(0, t)) }

    // MARK: Letterbox + integrity

    static func lastCrop(_ log: String) -> (w: Int, h: Int, x: Int, y: Int)? {
        guard let re = try? NSRegularExpression(pattern: "crop=(\\d+):(\\d+):(\\d+):(\\d+)") else { return nil }
        let range = NSRange(log.startIndex..., in: log)
        guard let m = re.matches(in: log, range: range).last, m.numberOfRanges == 5 else { return nil }
        func val(_ i: Int) -> Int {
            guard let r = Range(m.range(at: i), in: log) else { return 0 }
            return Int(log[r]) ?? 0
        }
        return (val(1), val(2), val(3), val(4))
    }

    static let benign = ["co located POCs unavailable", "Missing reference picture", "reference picture missing"]

    static func countErrors(_ log: String, ignoreSeekNoise: Bool) -> Int {
        var n = 0
        for line in log.split(separator: "\n") {
            let l = String(line)
            if l.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if ignoreSeekNoise && benign.contains(where: { l.contains($0) }) { continue }
            n += 1
        }
        return n
    }

    static func allMatches(_ text: String, pattern: String) -> [Double] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var out: [Double] = []
        for m in re.matches(in: text, range: range) where m.numberOfRanges > 1 {
            if let r = Range(m.range(at: 1), in: text), let v = Double(text[r]) { out.append(v) }
        }
        return out
    }

    static func basic(path: String, duration: Double, width: Int, height: Int, ffmpeg: String,
                      options o: DeepOptions) async -> BasicDeepResult {
        var result = BasicDeepResult()
        let doCrop = o.crop
        let doIntegrity = o.integrity
        let full = o.full

        // --- Letterbox / pillarbox detection: union of the picture area over several scenes
        if doCrop {
            let fractions: [Double] = duration >= 120 ? [0.2, 0.35, 0.5, 0.65, 0.8] : [0.3, 0.6]
            var minX = Int.max, minY = Int.max, maxX = 0, maxY = 0
            var found = false
            for f in fractions {
                if ProcessRegistry.shared.isCancelled { return result }
                let t = duration > 0 ? duration * f : 0
                let args = ["-hide_banner", "-nostdin", "-nostats", "-v", "info", "-ss", ts(t), "-i", path,
                            "-t", "3", "-an", "-sn", "-vf", "cropdetect=round=2", "-f", "null", "-"]
                let log = runStderr(ffmpeg, args, timeout: 90)
                guard let c = lastCrop(log) else { continue }
                if c.w * c.h < width * height * 4 / 10 { continue }   // dark scene, unreliable
                minX = min(minX, c.x); minY = min(minY, c.y)
                maxX = max(maxX, c.x + c.w); maxY = max(maxY, c.y + c.h)
                found = true
            }
            if found {
                var w = maxX - minX
                var h = maxY - minY
                w -= w % 2
                h -= h % 2
                if abs(w - width) <= 8 && abs(h - height) <= 8 {
                    result.activeWidth = width; result.activeHeight = height
                    result.cropX = 0; result.cropY = 0
                } else {
                    result.activeWidth = w; result.activeHeight = h
                    result.cropX = minX; result.cropY = minY
                }
            }
        }

        // --- Integrity: decode and count errors
        if doIntegrity {
            var errors = 0
            if full {
                let args = ["-hide_banner", "-nostdin", "-v", "error", "-i", path,
                            "-map", "0:v:0", "-map", "0:a?", "-f", "null", "-"]
                let log = runStderr(ffmpeg, args, timeout: 6 * 3600)
                if ProcessRegistry.shared.isCancelled { return result }
                errors = countErrors(log, ignoreSeekNoise: false)
                result.integrityMode = "full scan"
            } else {
                let fractions: [Double] = duration >= 120 ? [0.05, 0.3, 0.55, 0.8] : [0.0]
                for f in fractions {
                    if ProcessRegistry.shared.isCancelled { return result }
                    var args = ["-hide_banner", "-nostdin", "-v", "error", "-ss", ts(duration * f), "-i", path]
                    if duration >= 120 { args += ["-t", "15"] }
                    args += ["-map", "0:v:0", "-map", "0:a?", "-f", "null", "-"]
                    errors += countErrors(runStderr(ffmpeg, args, timeout: 300), ignoreSeekNoise: true)
                }
                if duration >= 120 {
                    // The end of the file reveals truncated downloads.
                    let tail = ["-hide_banner", "-nostdin", "-v", "error", "-sseof", "-20", "-i", path,
                                "-map", "0:v:0", "-map", "0:a?", "-f", "null", "-"]
                    errors += countErrors(runStderr(ffmpeg, tail, timeout: 300), ignoreSeekNoise: true)
                }
                result.integrityMode = "quick scan"
            }
            if ProcessRegistry.shared.isCancelled { return result }
            result.integrityChecked = true
            result.integrityErrors = errors
        }

        let aw = result.activeWidth > 0 ? result.activeWidth : width
        let ah = result.activeHeight > 0 ? result.activeHeight : height
        let cropPrefix = result.activeWidth > 0
            ? "crop=\(result.activeWidth):\(result.activeHeight):\(result.cropX):\(result.cropY),"
            : ""

        // --- Real detail: down-scale then up-scale and compare. A picture that barely changes was
        //     probably upscaled from a lower resolution (or is very soft).
        if o.detail && aw >= 1000 && ah > 0 && duration > 30 {
            var w2 = aw >= 3000 ? aw / 2 : aw * 2 / 3
            w2 -= w2 % 2
            var h2 = ah * w2 / aw
            h2 -= h2 % 2
            if h2 < 2 { h2 = 2 }
            var values: [Double] = []
            for f in [0.25, 0.5, 0.7] {
                if ProcessRegistry.shared.isCancelled { return result }
                let graph = "[0:v:0]\(cropPrefix)format=yuv420p,split[o][t];"
                    + "[t]scale=\(w2):\(h2):flags=bicubic,scale=\(aw):\(ah):flags=bicubic[u];[o][u]ssim"
                let args = ["-hide_banner", "-nostdin", "-nostats", "-v", "info", "-ss", ts(duration * f), "-i", path,
                            "-frames:v", "1", "-an", "-sn", "-filter_complex", graph, "-f", "null", "-"]
                let log = runStderr(ffmpeg, args, timeout: 90)
                if let m = Analyzer.firstMatch(log, pattern: "All:([0-9.]+)"), let v = Double(m) { values.append(v) }
            }
            if !values.isEmpty {
                values.sort()
                result.detailSSIM = values[values.count / 2]
            }
        }

        // --- Audio health: loudness, loudness range, true peak (clipping)
        if o.audio {
            var lufs: [Double] = []
            var lra: [Double] = []
            var peaks: [Double] = []
            let fractions: [Double] = duration >= 120 ? [0.2, 0.5, 0.75] : [0.3]
            for f in fractions {
                if ProcessRegistry.shared.isCancelled { return result }
                let args = ["-hide_banner", "-nostdin", "-nostats", "-v", "info", "-ss", ts(duration * f), "-t", "20",
                            "-i", path, "-map", "0:a:0", "-vn", "-sn",
                            "-af", "ebur128=peak=true:framelog=quiet", "-f", "null", "-"]
                let log = runStderr(ffmpeg, args, timeout: 120)
                if let a = Analyzer.firstMatch(log, pattern: "I:\\s+(-?[0-9.]+) LUFS"), let v = Double(a) { lufs.append(v) }
                if let a = Analyzer.firstMatch(log, pattern: "LRA:\\s+([0-9.]+) LU"), let v = Double(a) { lra.append(v) }
                if let a = Analyzer.firstMatch(log, pattern: "Peak:\\s+(-?[0-9.]+) dBFS"), let v = Double(a) { peaks.append(v) }
            }
            if !lufs.isEmpty {
                result.audioChecked = true
                result.audioLUFS = lufs.reduce(0, +) / Double(lufs.count)
                result.audioLRA = lra.isEmpty ? 0 : lra.reduce(0, +) / Double(lra.count)
                result.audioPeakDB = peaks.max() ?? -99
            }
        }

        // --- Blur / blockiness (needs ffmpeg 7+ with blurdetect / blockdetect); informational, relative
        if o.blurBlock && (o.hasBlur || o.hasBlock) && duration > 30 {
            var blurs: [Double] = []
            var blocks: [Double] = []
            var chain = ""
            if o.hasBlur { chain += "blurdetect," }
            if o.hasBlock { chain += "blockdetect," }
            for f in [0.25, 0.5, 0.75] {
                if ProcessRegistry.shared.isCancelled { return result }
                let vf = "\(cropPrefix)scale=1920:-2:flags=bicubic,\(chain)metadata=mode=print:file=/dev/stderr"
                let args = ["-hide_banner", "-nostdin", "-nostats", "-v", "info", "-ss", ts(duration * f), "-t", "3",
                            "-i", path, "-an", "-sn", "-vf", vf, "-f", "null", "-"]
                let log = runStderr(ffmpeg, args, timeout: 120)
                blurs += allMatches(log, pattern: "lavfi\\.blur=([0-9.]+)")
                blocks += allMatches(log, pattern: "lavfi\\.block=([0-9.]+)")
            }
            if !blurs.isEmpty { result.blur = blurs.reduce(0, +) / Double(blurs.count) }
            if !blocks.isEmpty { result.block = blocks.reduce(0, +) / Double(blocks.count) }
        }
        return result
    }

    // MARK: Visual comparison against the reference version (VMAF if available, else SSIM)

    static func cropStr(_ v: VideoInfo) -> String {
        guard v.activeWidth > 0, v.activeHeight > 0 else { return "" }
        return "crop=\(v.activeWidth):\(v.activeHeight):\(v.cropX):\(v.cropY),"
    }

    static func visual(candidate c: VideoInfo, reference r: VideoInfo, ffmpeg: String, useVMAF: Bool) async -> VisualResult {
        var out = VisualResult()
        out.kind = useVMAF ? "VMAF" : "SSIM"

        if (c.hdrFormat == "SDR") != (r.hdrFormat == "SDR") {
            out.skip = "HDR vs SDR can't be compared fairly"
            return out
        }
        guard r.duration >= 90, c.duration >= 90 else {
            out.skip = "file too short to sample"
            return out
        }

        let rw = r.activeWidth > 0 ? r.activeWidth : r.width
        let rh = r.activeHeight > 0 ? r.activeHeight : r.height
        guard rw > 0, rh > 0 else { out.skip = "unknown size"; return out }
        var tw = min(rw, 1920)
        tw -= tw % 2
        var th = Int((Double(tw) * Double(rh) / Double(rw) / 2).rounded()) * 2
        if th < 2 { th = 2 }

        let sameLength = abs(c.duration - r.duration) / r.duration <= 0.02
        let fractions: [Double] = [0.15, 0.4, 0.6, 0.85]
        var values: [Double] = []

        for f in fractions {
            if ProcessRegistry.shared.isCancelled { return out }
            let tr = r.duration * f
            let tc = sameLength ? tr : c.duration * f
            let metric = useVMAF ? "libvmaf=n_threads=4" : "ssim"
            let graph = "[0:v:0]\(cropStr(c))scale=\(tw):\(th):flags=bicubic,fps=12,format=yuv420p,setpts=PTS-STARTPTS[d];"
                + "[1:v:0]\(cropStr(r))scale=\(tw):\(th):flags=bicubic,fps=12,format=yuv420p,setpts=PTS-STARTPTS[r];"
                + "[d][r]\(metric)"
            let args = ["-hide_banner", "-nostdin", "-nostats", "-v", "info",
                        "-ss", ts(tc), "-t", "4", "-i", c.url.path,
                        "-ss", ts(tr), "-t", "4", "-i", r.url.path,
                        "-filter_complex", graph, "-an", "-sn", "-f", "null", "-"]
            let log = runStderr(ffmpeg, args, timeout: 300)
            let pattern = useVMAF ? "VMAF score:\\s*([0-9.]+)" : "All:([0-9.]+)"
            if let s = Analyzer.firstMatch(log, pattern: pattern), let value = Double(s) { values.append(value) }
        }

        guard !values.isEmpty else {
            out.skip = "comparison failed (ffmpeg error)"
            return out
        }
        let avg = values.reduce(0, +) / Double(values.count)
        if (useVMAF && avg < 35) || (!useVMAF && avg < 0.6) {
            out.skip = "doesn't line up with reference (different cut or offset?)"
            return out
        }
        out.norm = useVMAF ? avg / 100 : avg
        out.shown = useVMAF ? String(format: "%.1f", avg) : String(format: "%.3f", avg)
        return out
    }
}
