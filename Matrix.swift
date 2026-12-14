import SwiftUI

// One comparable attribute. Columns whose values are identical across all analyzed files
// are shown on the right (dimmed); columns with differences are shown on the left.
struct MatrixColumn: Identifiable {
    let id: String
    let title: String                  // English key, translated with L.t() when displayed
    var part: String? = nil            // score category shown as points under the value
    var maxWidth: CGFloat = 210
    let value: (VideoInfo) -> String
    var metric: ((VideoInfo) -> Double)? = nil   // higher = better (green / orange highlight)
}

enum MatrixColumns {
    static func partMetric(_ name: String) -> (VideoInfo) -> Double {
        return { v in v.breakdown.first(where: { $0.name == name })?.points ?? 0 }
    }

    static func pixels(_ v: VideoInfo) -> Double {
        if v.activeWidth > 0 { return Double(v.activeWidth * v.activeHeight) }
        return Double(v.width * v.height)
    }

    static let all: [MatrixColumn] = [
        MatrixColumn(id: "res", title: "Resolution", part: "Resolution",
                     value: { "\($0.width)×\($0.height)" }, metric: { pixels($0) }),
        MatrixColumn(id: "active", title: "Active picture",
                     value: { $0.activeWidth > 0 ? "\($0.activeWidth)×\($0.activeHeight)" : "—" },
                     metric: { $0.activeWidth > 0 ? pixels($0) : 0 }),
        MatrixColumn(id: "aspect", title: "Aspect", value: { $0.aspectText }),
        MatrixColumn(id: "fps", title: "Frame rate", part: "Frame rate & scan",
                     value: { v in
                         guard v.fps > 0 else { return "—" }
                         let f = (v.fps * 100).rounded() / 100
                         return String(format: "%g", f) + (v.interlaced ? " i" : " p") + (v.variableFrameRate ? " VFR" : "")
                     }),
        MatrixColumn(id: "codec", title: "Codec",
                     value: { $0.codec + ($0.codecProfile.isEmpty ? "" : " (\($0.codecProfile))") }),
        MatrixColumn(id: "bitrate", title: "Video bitrate", part: "Bitrate efficiency",
                     value: { $0.bitrateText }, metric: partMetric("Bitrate efficiency")),
        MatrixColumn(id: "depth", title: "Bit depth", part: "Bit depth",
                     value: { "\($0.bitDepth)-bit" }, metric: partMetric("Bit depth")),
        MatrixColumn(id: "chroma", title: "Chroma", value: { $0.chroma.isEmpty ? "—" : $0.chroma }),
        MatrixColumn(id: "hdr", title: "HDR / Dolby Vision", part: "HDR / Dolby Vision",
                     value: { $0.hdrFormat }, metric: partMetric("HDR / Dolby Vision")),
        MatrixColumn(id: "encoder", title: "Encoder / CRF", part: "Encode quality",
                     value: { v in
                         if v.encoder.isEmpty { return "—" }
                         if let crf = v.crf { return v.encoder + String(format: " · CRF %.1f", crf) }
                         return v.encoder
                     }, metric: partMetric("Encode quality")),
        MatrixColumn(id: "detail", title: "Real detail", part: "Real detail",
                     value: { $0.detailText }, metric: partMetric("Real detail")),
        MatrixColumn(id: "blur", title: "Blur (lower = sharper)",
                     value: { $0.blurValue.map { String(format: "%.2f", $0) } ?? "—" },
                     metric: { $0.blurValue.map { -$0 } ?? 0 }),
        MatrixColumn(id: "block", title: "Blockiness (lower = cleaner)",
                     value: { $0.blockValue.map { String(format: "%.2f", $0) } ?? "—" },
                     metric: { $0.blockValue.map { -$0 } ?? 0 }),
        MatrixColumn(id: "audio", title: "Best audio", part: "Audio",
                     value: { $0.audioText }, metric: partMetric("Audio")),
        MatrixColumn(id: "audiobr", title: "Audio bitrate",
                     value: { $0.audioBitrate > 0 ? String(format: "%.0f kbps", $0.audioBitrate / 1000) : "—" },
                     metric: { $0.audioBitrate }),
        MatrixColumn(id: "audiohealth", title: "Audio health", part: "Audio health", maxWidth: 260,
                     value: { $0.audioHealthText }, metric: partMetric("Audio health")),
        MatrixColumn(id: "avoffset", title: "A/V offset", value: { $0.avOffsetText }),
        MatrixColumn(id: "audiotracks", title: "Audio tracks", value: { "\($0.audioTrackCount)" },
                     metric: { Double($0.audioTrackCount) }),
        MatrixColumn(id: "subs", title: "Subtitles", part: "Extras",
                     value: { $0.subtitleFormatsText }, metric: { Double($0.subtitleCount) }),
        MatrixColumn(id: "chapters", title: "Chapters", value: { $0.hasChapters ? L.t("Yes") : L.t("No") },
                     metric: { $0.hasChapters ? 1 : 0 }),
        MatrixColumn(id: "playback", title: "Playback", part: "Playback",
                     value: { v in
                         if v.playbackIssues.isEmpty { return L.t("direct play") }
                         return L.f("%@ issue(s)", "\(v.playbackIssues.count)")
                     }, metric: partMetric("Playback")),
        MatrixColumn(id: "source", title: "Source (name)", part: "Source (name)",
                     value: { $0.sourceLabel }, metric: partMetric("Source (name)")),
        MatrixColumn(id: "edition", title: "Edition", value: { v in
            let e = v.edition
            return e == "—" ? e : L.t(e)
        }),
        MatrixColumn(id: "container", title: "Container", value: { $0.containerText }),
        MatrixColumn(id: "duration", title: "Duration", value: { $0.durationClock }),
        MatrixColumn(id: "integrity", title: "Integrity", part: "Integrity",
                     value: { $0.integrityText }, metric: partMetric("Integrity")),
        MatrixColumn(id: "visual", title: "Visual match", part: "Visual match",
                     value: { $0.visualText }, metric: partMetric("Visual match")),
        MatrixColumn(id: "size", title: "File size (info)", value: { $0.sizeText }),
        MatrixColumn(id: "notes", title: "Notes", maxWidth: 320, value: { $0.notesText.isEmpty ? "—" : $0.notesText })
    ]

    static func split(_ files: [VideoInfo]) -> (differing: [MatrixColumn], same: [MatrixColumn]) {
        let analyzed = files.filter { $0.isAnalyzed }
        guard analyzed.count >= 2 else { return ([], all) }
        var differing: [MatrixColumn] = []
        var same: [MatrixColumn] = []
        for col in all {
            let values = Set(analyzed.map { col.value($0) })
            if values.count > 1 { differing.append(col) } else { same.append(col) }
        }
        return (differing, same)
    }
}

struct ComparisonMatrix: View {
    @ObservedObject var model: CheckerModel
    private let rowHeight: CGFloat = 50
    private let headerHeight: CGFloat = 30

    var body: some View {
        let files = model.files
        let analyzed = files.filter { $0.isAnalyzed }
        let split = MatrixColumns.split(files)
        let showSeparator = !split.differing.isEmpty && !split.same.isEmpty

        VStack(alignment: .leading, spacing: 6) {
            summaryLine(split, analyzedCount: analyzed.count)
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    fixedGrid(files)
                    ScrollView(.horizontal) {
                        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow {
                                ForEach(split.differing) { col in headerCell(L.t(col.title), dimmed: false) }
                                if showSeparator { separatorCell(height: headerHeight) }
                                ForEach(split.same) { col in headerCell(L.t(col.title), dimmed: true) }
                            }
                            ForEach(files) { f in
                                GridRow {
                                    ForEach(split.differing) { col in
                                        valueCell(col, f, same: false, analyzed: analyzed)
                                    }
                                    if showSeparator { separatorCell(height: rowHeight) }
                                    ForEach(split.same) { col in
                                        valueCell(col, f, same: true, analyzed: analyzed)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        // The matrix always keeps "differences on the left, identical on the right", even in Arabic mode.
        .environment(\.layoutDirection, .leftToRight)
    }

    // MARK: Summary

    private func summaryLine(_ split: (differing: [MatrixColumn], same: [MatrixColumn]), analyzedCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if analyzedCount < 2 {
                Text(L.t("Add at least two files to see which attributes differ.")).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("◀ " + L.t("Differences") + ": "
                     + (split.differing.isEmpty ? L.t("none") : split.differing.map { L.t($0.title) }.joined(separator: " · ")))
                    .font(.caption)
                Text(L.t("Identical in all files") + " ▶: "
                     + (split.same.isEmpty ? L.t("none") : split.same.map { L.t($0.title) }.joined(separator: " · ")))
                    .font(.caption2).foregroundStyle(.secondary)
                Text(L.t("Green = best value in that column, orange = weakest."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Fixed left part (rank, file, score)

    private func fixedGrid(_ files: [VideoInfo]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                headerCell(L.t("Rank"), dimmed: false, width: 54)
                headerCell(L.t("File"), dimmed: false, width: 270)
                headerCell(L.t("Score"), dimmed: false, width: 130)
            }
            ForEach(files) { f in
                GridRow {
                    rowCell(f, width: 54) {
                        Text(!f.isAnalyzed ? "—" : (f.rank == 1 ? "🏆 1" : "\(f.rank)")).font(.caption.bold())
                    }
                    rowCell(f, width: 270) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.url.lastPathComponent).font(.caption.bold())
                                .lineLimit(1).truncationMode(.middle)
                            Text(f.isAnalyzed ? "\(f.width)×\(f.height) · \(f.codec)" : L.t(f.failure ?? ""))
                                .font(.caption2).foregroundStyle(f.isAnalyzed ? Color.secondary : Color.orange)
                                .lineLimit(1)
                        }
                        .help(f.url.path)
                    }
                    rowCell(f, width: 130) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.isAnalyzed ? f.scoreText : "—").font(.callout.bold())
                            if f.isAnalyzed {
                                Text(String(format: "%.1f / %.1f pts", f.rawTotal, f.maxTotal))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Cells

    private func headerCell(_ title: String, dimmed: Bool, width: CGFloat? = nil) -> some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(dimmed ? Color.secondary : Color.primary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(width: width, height: headerHeight, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
    }

    private func separatorCell(height: CGFloat) -> some View {
        Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 2, height: height)
    }

    private func rowColor(_ f: VideoInfo) -> Color {
        if model.selection == f.id { return Color.accentColor.opacity(0.18) }
        if f.isAnalyzed && f.rank == 1 { return Color.green.opacity(0.08) }
        return Color.clear
    }

    private func rowCell<Content: View>(_ f: VideoInfo, width: CGFloat? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 8)
            .frame(width: width, height: rowHeight, alignment: .leading)
            .background(rowColor(f))
            .contentShape(Rectangle())
            .onTapGesture { model.selection = f.id }
    }

    private func valueCell(_ col: MatrixColumn, _ f: VideoInfo, same: Bool, analyzed: [VideoInfo]) -> some View {
        let text = f.isAnalyzed ? col.value(f) : "—"
        var color: Color = same ? Color.secondary : Color.primary
        var bold = false
        if !same, f.isAnalyzed, let metric = col.metric {
            let all = analyzed.map(metric)
            if let hi = all.max(), let lo = all.min(), hi - lo > 1e-9 {
                let mine = metric(f)
                if abs(mine - hi) < 1e-9 { color = Color.green; bold = true }
                else if abs(mine - lo) < 1e-9 { color = Color.orange }
            }
        }
        var points: String?
        if model.showPoints, f.isAnalyzed, let part = col.part,
           let p = f.breakdown.first(where: { $0.name == part }) {
            points = String(format: "%.1f / %.1f pts", p.points, p.max)
        }
        let finalColor = color
        let isBold = bold
        let pointsText = points
        return rowCell(f) {
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                    .font(isBold ? Font.caption.bold() : Font.caption)
                    .foregroundStyle(finalColor)
                    .lineLimit(pointsText == nil ? 2 : 1)
                if let pointsText {
                    Text(pointsText).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: col.maxWidth, alignment: .leading)
            .help(text)
        }
    }
}
