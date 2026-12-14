import Foundation

enum Report {
    static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func csv(_ files: [VideoInfo]) -> String {
        let partNames = files.first(where: { $0.isAnalyzed })?.breakdown.map { $0.name } ?? []
        let header = ["Rank", "File", "Path", "Score (0-100)", "Resolution", "Active picture", "FPS", "Codec",
                      "Video bitrate (Mbps)", "Bit depth", "HDR", "Audio", "Source (name)", "Duration (min)",
                      "Integrity", "Visual match", "Real detail (SSIM)", "Audio health", "A/V offset", "Subtitles", "Edition", "Playback issues", "Notes"] + partNames.map { $0 + " pts" }
        var lines = [header.map(csvEscape).joined(separator: ",")]
        for f in files {
            var row: [String] = [
                f.isAnalyzed ? "\(f.rank)" : "-",
                f.url.lastPathComponent,
                f.url.path,
                f.isAnalyzed ? f.scoreText : "",
                "\(f.width)x\(f.height)",
                f.activeWidth > 0 ? "\(f.activeWidth)x\(f.activeHeight)" : "",
                f.fps > 0 ? String(format: "%.3f", f.fps) : "",
                f.codec,
                String(format: "%.1f", f.videoBitrate / 1_000_000),
                "\(f.bitDepth)",
                f.hdrFormat,
                f.audioText,
                f.sourceLabel,
                String(format: "%.0f", f.duration / 60),
                f.integrityText,
                f.visualText,
                f.detailSSIM.map { String(format: "%.3f", $0) } ?? "",
                f.audioHealthText,
                f.avOffsetText,
                f.subtitleFormatsText,
                f.edition,
                f.playbackIssues.joined(separator: "; "),
                f.notesText
            ]
            for name in partNames {
                if let p = f.breakdown.first(where: { $0.name == name }) {
                    row.append(String(format: "%.2f", p.points))
                } else {
                    row.append("")
                }
            }
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return "\u{FEFF}" + lines.joined(separator: "\n")
    }

    static func html(_ files: [VideoInfo], weights: Weights, engine: String) -> String {
        let e = htmlEscape
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let winner = files.first(where: { $0.isAnalyzed })

        var h = """
        <!doctype html><html><head><meta charset="utf-8"><title>Movie Version Report</title>
        <style>
        body{font-family:-apple-system,Helvetica,Arial,sans-serif;margin:32px;color:#1d1d1f}
        h1{margin-bottom:4px}.sub{color:#6e6e73;font-size:13px}
        .win{background:#e8f7ec;border:1px solid #b6e3c1;border-radius:10px;padding:14px 18px;margin:18px 0}
        .win .tag{color:#1a7f37;font-weight:700;font-size:12px;letter-spacing:.05em}
        .win .name{font-family:Menlo,monospace;font-size:18px;margin-top:6px;word-break:break-all}
        table{border-collapse:collapse;width:100%;font-size:12px;margin-top:14px}
        th,td{border:1px solid #d2d2d7;padding:6px 8px;text-align:left;vertical-align:top}
        th{background:#f5f5f7}tr.best td{background:#f1fbf3}
        .note{color:#6e6e73;font-size:12px;margin-top:18px}
        </style></head><body>
        <h1>Movie Version Report</h1>
        <div class="sub">\(e(df.string(from: Date()))) · \(e(engine))</div>

        """
        if let w = winner {
            h += "<div class=\"win\"><div class=\"tag\">BEST VERSION</div><div class=\"name\">\(e(w.url.lastPathComponent))</div>"
            h += "<div class=\"sub\">Score \(e(w.scoreText)) / 100 · \(e(w.videoText)) · \(e(w.depthHDRText)) · \(e(w.audioText))</div></div>\n"
        }
        h += "<table><tr><th>Rank</th><th>File</th><th>Score</th><th>Video</th><th>Bitrate</th><th>Depth / HDR</th><th>Audio</th><th>Checks</th><th>Duration</th><th>Notes</th></tr>\n"
        for f in files {
            let cls = (f.isAnalyzed && f.rank == 1) ? " class=\"best\"" : ""
            h += "<tr\(cls)><td>\(f.isAnalyzed ? "\(f.rank)" : "–")</td><td>\(e(f.url.lastPathComponent))</td>"
            h += "<td>\(f.isAnalyzed ? e(f.scoreText) : "–")</td><td>\(e(f.videoText))</td><td>\(e(f.bitrateText))</td>"
            h += "<td>\(e(f.depthHDRText))</td><td>\(e(f.audioText))</td><td>\(e(f.checksText))</td>"
            h += "<td>\(e(f.durationText))</td><td>\(e(f.notesText))</td></tr>\n"
        }
        h += "</table>\n"

        let analyzed = files.filter { $0.isAnalyzed }
        if let first = analyzed.first {
            h += "<h3>Score breakdown (weighted points)</h3><table><tr><th>File</th>"
            for p in first.breakdown { h += "<th>\(e(p.name))</th>" }
            h += "</tr>\n"
            for f in analyzed {
                h += "<tr><td>\(e(f.url.lastPathComponent))</td>"
                for p in f.breakdown { h += "<td>\(String(format: "%.1f", p.points))<br><span class=\"sub\">\(e(p.detail))</span></td>" }
                h += "</tr>\n"
            }
            h += "</table>\n"
        }
        h += "<div class=\"note\">Weights — resolution \(weights.resolution), bitrate \(weights.bitrate), encode \(weights.encode), bit depth \(weights.bitDepth), HDR \(weights.hdr), audio \(weights.audio), frame \(weights.frame), source \(weights.source), extras \(weights.extras), visual \(weights.visual). File size is not used. Ranking is an estimate from metadata and sampled comparisons, not a full visual quality test.</div>\n</body></html>"
        return h
    }
}
