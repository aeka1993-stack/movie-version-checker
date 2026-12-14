import SwiftUI
import UniformTypeIdentifiers
import AppKit

final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URL] = []
    func add(_ url: URL) { lock.lock(); items.append(url); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return items }
}

// MARK: - Model

@MainActor
final class CheckerModel: ObservableObject {
    static let maxFiles = 10

    @Published var files: [VideoInfo] = []
    @Published var isScanning = false
    @Published var status = L.t("Drop up to 10 versions of the same movie here.")
    @Published var showDeleteConfirmation = false
    @Published var alert: AlertInfo?
    @Published var isDropTargeted = false
    @Published var selection: UUID?
    @Published var showPoints = true

    // Scoring weights (persisted); changing them re-scores instantly.
    @Published var weights: Weights = Weights.load() {
        didSet {
            weights.save()
            rescoreAll()
        }
    }

    // Playback target (device the movie will be played on)
    @Published var playbackTarget: PlaybackTarget = PlaybackTarget.load() {
        didSet {
            playbackTarget.save()
            rescoreAll()
        }
    }

    // UI language (English / Arabic)
    @Published var language: AppLanguage = L.lang {
        didSet {
            L.setLanguage(language)
            if files.isEmpty { status = L.t("Drop up to 10 versions of the same movie here.") }
            rescoreAll()
        }
    }

    // Deep analysis (ffmpeg)
    @Published var isDeepRunning = false
    @Published var deepStatus = ""
    @Published var doLetterbox = true
    @Published var doIntegrity = true
    @Published var fullIntegrity = false
    @Published var doVisual = true
    @Published var doDetail = true
    @Published var doAudioHealth = true
    @Published var doBlurBlock = true
    private var deepTask: Task<Void, Never>?

    let mediaInfoPath = Analyzer.findTool("mediainfo")
    let ffprobePath = Analyzer.findTool("ffprobe")
    let ffmpegPath = Analyzer.findTool("ffmpeg")

    var winner: VideoInfo? { files.first { $0.isAnalyzed } }
    var losers: [VideoInfo] {
        guard let best = winner else { return [] }
        return files.filter { $0.isAnalyzed && $0.id != best.id }
    }
    var notAnalyzed: [VideoInfo] { files.filter { !$0.isAnalyzed } }

    var engineText: String {
        var text: String
        if mediaInfoPath != nil { text = L.t("Engine: MediaInfo") }
        else if ffprobePath != nil { text = L.t("Engine: ffprobe + AVFoundation (for best accuracy: brew install mediainfo)") }
        else { text = L.t("Engine: AVFoundation only — weak with MKV/TS/AVI (run: brew install mediainfo)") }
        text += ffmpegPath != nil ? " · " + L.t("Deep analysis: ffmpeg available") : " · " + L.t("Deep analysis needs ffmpeg (brew install ffmpeg)")
        return text
    }

    // MARK: Adding files

    private func expand(_ urls: [URL]) -> (videos: [URL], unsupported: Int) {
        var all: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
                if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: options) {
                    for case let item as URL in e { all.append(item) }
                }
            } else {
                all.append(url)
            }
        }
        var videos: [URL] = []
        var unsupported = 0
        for u in all {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { continue }
            if Analyzer.videoExtensions.contains(u.pathExtension.lowercased()) { videos.append(u) } else { unsupported += 1 }
        }
        videos.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return (videos, unsupported)
    }

    func add(urls: [URL]) {
        guard !isScanning, !isDeepRunning else { return }
        let expanded = expand(urls)
        var seen = Set(files.map { $0.url.standardizedFileURL })
        var unique: [URL] = []
        for u in expanded.videos where seen.insert(u.standardizedFileURL).inserted { unique.append(u) }

        let room = max(0, Self.maxFiles - files.count)
        let chosen = Array(unique.prefix(room))
        guard !chosen.isEmpty else {
            if files.count >= Self.maxFiles { status = L.t("Maximum 10 files reached.") }
            else if expanded.unsupported > 0 { status = L.f("No supported video files found (%@ other file(s) ignored).", "\(expanded.unsupported)") }
            else { status = L.t("No new video files were added.") }
            return
        }
        let skipped = unique.count - chosen.count
        isScanning = true
        status = L.f("Analyzing %@ file(s)…", "\(chosen.count)")
        let mi = mediaInfoPath
        let fp = ffprobePath
        Task {
            var results: [VideoInfo] = []
            for url in chosen {
                results.append(await Analyzer.inspect(url: url, mediaInfo: mi, ffprobe: fp))
            }
            let denied = results.filter { $0.readDenied }
            files.append(contentsOf: results.filter { !$0.readDenied })
            rescoreAll()
            isScanning = false

            var text = L.f("%@ of 10 files loaded. Review the ranking before deleting anything.", "\(files.count)")
            if skipped > 0 { text += " " + L.f("(%@ skipped: limit is 10)", "\(skipped)") }
            status = text

            if !denied.isEmpty {
                let names = denied.map { $0.url.lastPathComponent }.joined(separator: "\n")
                alert = AlertInfo(
                    title: L.t("Permission needed"),
                    message: L.f("macOS did not allow reading:\n\n%@\n\nIf a permission prompt appeared, choose Allow and add the files again. For external/network drives you can also give this app Full Disk Access in System Settings → Privacy & Security.", names),
                    offerSettings: true)
            }
        }
    }

    // MARK: Scoring / sorting

    func rescoreAll() {
        for i in files.indices where files[i].isAnalyzed {
            Scoring.apply(to: &files[i], weights: weights, target: playbackTarget)
        }
        resort()
    }

    private func resort() {
        files.sort { a, b in
            if a.isAnalyzed != b.isAnalyzed { return a.isAnalyzed }
            if a.score != b.score { return a.score > b.score }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
        var r = 1
        for i in files.indices {
            if files[i].isAnalyzed { files[i].rank = r; r += 1 } else { files[i].rank = 0 }
        }
        annotateDurations()
    }

    private func annotateDurations() {
        let durations = files.filter { $0.isAnalyzed && $0.duration > 0 }.map { $0.duration }.sorted()
        for i in files.indices { files[i].durationNote = nil }
        guard durations.count >= 3 else { return }
        let median = durations[durations.count / 2]
        for i in files.indices where files[i].isAnalyzed && files[i].duration > 0 {
            let diff = files[i].duration - median
            if abs(diff) / median > 0.05 {
                let minutes = "\(Int((abs(diff) / 60).rounded()))"
                if diff > 0 && files[i].edition != "—" {
                    files[i].durationNote = L.f("Runs %@ min longer than typical (edition tag: %@)", minutes, L.t(files[i].edition))
                } else if diff < 0 {
                    files[i].durationNote = L.f("Runs %@ min shorter than typical (cut or incomplete?)", minutes)
                } else {
                    files[i].durationNote = L.f("Runs %@ min longer than typical (extended or different cut?)", minutes)
                }
            }
        }
    }

    private func mutate(_ id: UUID, _ change: (inout VideoInfo) -> Void) {
        if let i = files.firstIndex(where: { $0.id == id }) { change(&files[i]) }
    }

    // MARK: Deep analysis (letterbox, integrity, visual comparison)

    func runDeepAnalysis() {
        guard let ff = ffmpegPath, !isDeepRunning, !isScanning else { return }
        let targets = files.filter { $0.isAnalyzed }
        guard !targets.isEmpty else { return }
        ProcessRegistry.shared.reset()
        isDeepRunning = true
        let letterbox = doLetterbox
        let integrity = doIntegrity
        let visual = doVisual
        var built = DeepOptions()
        built.crop = doLetterbox
        built.integrity = doIntegrity
        built.full = fullIntegrity
        built.detail = doDetail
        built.audio = doAudioHealth
        built.blurBlock = doBlurBlock
        let baseOptions = built

        deepTask = Task {
            // Phase 1: letterbox detection + integrity scan per file
            if letterbox || integrity || baseOptions.detail || baseOptions.audio || baseOptions.blurBlock {
                var options = baseOptions
                options.hasBlur = await DeepAnalyzer.hasFilter("blurdetect", ffmpeg: ff)
                options.hasBlock = await DeepAnalyzer.hasFilter("blockdetect", ffmpeg: ff)
                for (i, f) in targets.enumerated() {
                    if ProcessRegistry.shared.isCancelled { break }
                    deepStatus = L.f("Checking %@/%@: %@", "\(i + 1)", "\(targets.count)", f.url.lastPathComponent)
                    let r = await DeepAnalyzer.basic(path: f.url.path, duration: f.duration,
                                                     width: f.width, height: f.height, ffmpeg: ff,
                                                     options: options)
                    if ProcessRegistry.shared.isCancelled { break }
                    mutate(f.id) { v in
                        if r.activeWidth > 0 {
                            v.activeWidth = r.activeWidth
                            v.activeHeight = r.activeHeight
                            v.cropX = r.cropX
                            v.cropY = r.cropY
                        }
                        if r.integrityChecked {
                            v.integrityChecked = true
                            v.integrityErrors = r.integrityErrors
                            v.integrityMode = r.integrityMode
                        }
                        if let d = r.detailSSIM { v.detailSSIM = d }
                        if r.audioChecked {
                            v.audioChecked = true
                            v.audioPeakDB = r.audioPeakDB
                            v.audioLRA = r.audioLRA
                            v.audioLUFS = r.audioLUFS
                        }
                        if let b = r.blur { v.blurValue = b }
                        if let b = r.block { v.blockValue = b }
                    }
                    rescoreAll()
                }
            }

            // Phase 2: visual comparison against the best version by specs
            let analyzedCount = files.filter { $0.isAnalyzed }.count
            if visual, !ProcessRegistry.shared.isCancelled, analyzedCount >= 2, let ref = winner {
                for i in files.indices {
                    files[i].isReference = false
                    files[i].visualNorm = nil
                    files[i].visualSkip = nil
                    files[i].visualShown = ""
                }
                let useVMAF = await DeepAnalyzer.hasFilter("libvmaf", ffmpeg: ff)
                mutate(ref.id) { v in
                    v.isReference = true
                    v.visualNorm = 1.0
                    v.visualKind = useVMAF ? "VMAF" : "SSIM"
                    v.visualShown = "ref"
                }
                let reference = files.first(where: { $0.id == ref.id }) ?? ref
                let others = files.filter { $0.isAnalyzed && $0.id != ref.id }
                for (i, o) in others.enumerated() {
                    if ProcessRegistry.shared.isCancelled { break }
                    deepStatus = L.f("Visual comparison %@/%@: %@", "\(i + 1)", "\(others.count)", o.url.lastPathComponent)
                    let res = await DeepAnalyzer.visual(candidate: o, reference: reference, ffmpeg: ff, useVMAF: useVMAF)
                    if ProcessRegistry.shared.isCancelled { break }
                    mutate(o.id) { v in
                        v.visualKind = res.kind
                        v.visualNorm = res.norm
                        v.visualShown = res.shown
                        v.visualSkip = res.skip
                    }
                    rescoreAll()
                }
            }

            let cancelled = ProcessRegistry.shared.isCancelled
            isDeepRunning = false
            deepStatus = cancelled ? L.t("Deep analysis cancelled.") : L.t("Deep analysis finished.")
            rescoreAll()
        }
    }

    func cancelDeepAnalysis() {
        ProcessRegistry.shared.cancel()
        deepTask?.cancel()
    }

    // MARK: Picking files

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = L.t("Choose video files (MKV, MP4, TS, M2TS, AVI, MOV, WMV, WEBM …)")
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let folder = panel.url { add(urls: [folder]) }
    }

    func clear() {
        guard !isDeepRunning else { return }
        files.removeAll()
        selection = nil
        deepStatus = ""
        status = L.t("Drop up to 10 versions of the same movie here.")
    }

    // MARK: Export

    func exportCSV() {
        guard !files.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "movie-versions.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Report.csv(files).write(to: url, atomically: true, encoding: .utf8)
            status = L.f("Saved %@", url.lastPathComponent)
        } catch {
            alert = AlertInfo(title: L.t("Export failed"), message: error.localizedDescription)
        }
    }

    func exportHTML() {
        guard !files.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "movie-versions-report.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Report.html(files, weights: weights, engine: engineText).write(to: url, atomically: true, encoding: .utf8)
            status = L.f("Saved %@ (open it in a browser, then File → Print → Save as PDF if you want a PDF)", url.lastPathComponent)
        } catch {
            alert = AlertInfo(title: L.t("Export failed"), message: error.localizedDescription)
        }
    }

    // MARK: Delete others (Trash only)

    func deleteOthers() {
        guard let best = winner else { return }
        var failedIDs = Set<UUID>()
        var failedNames: [String] = []
        var moved = 0
        for item in losers {
            guard item.url.standardizedFileURL != best.url.standardizedFileURL else { continue }
            do {
                try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                moved += 1
            } catch {
                failedIDs.insert(item.id)
                failedNames.append(item.url.lastPathComponent)
            }
        }
        let loserIDs = Set(losers.map { $0.id })
        files = files.filter { !loserIDs.contains($0.id) || failedIDs.contains($0.id) }
        resort()
        showDeleteConfirmation = false
        if failedNames.isEmpty {
            status = L.f("Moved %@ file(s) to Trash. The best version was kept untouched.", "\(moved)")
        } else {
            status = L.f("Moved %@ file(s) to Trash; %@ failed.", "\(moved)", "\(failedNames.count)")
            alert = AlertInfo(
                title: L.t("Some files could not be moved"),
                message: failedNames.sorted().joined(separator: "\n") + "\n\n" + L.t("Check file permissions, or give this app Full Disk Access in System Settings → Privacy & Security."),
                offerSettings: true)
        }
    }
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var model = CheckerModel()

    private let weightItems: [(String, WritableKeyPath<Weights, Double>)] = [
        ("Resolution", \.resolution), ("Bitrate efficiency", \.bitrate), ("Encode quality", \.encode),
        ("Bit depth", \.bitDepth), ("HDR / Dolby Vision", \.hdr), ("Audio", \.audio),
        ("Frame rate & scan", \.frame), ("Source (name)", \.source), ("Extras", \.extras),
        ("Visual match", \.visual), ("Playback", \.playback), ("Real detail", \.detail),
        ("Audio health", \.audioHealth)
    ]

    private var focused: VideoInfo? {
        if let id = model.selection, let f = model.files.first(where: { $0.id == id }), f.isAnalyzed { return f }
        return model.winner
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            dropZone
            statusRow
            if model.isDeepRunning || !model.deepStatus.isEmpty {
                Text(model.deepStatus).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let best = model.winner { winnerCard(best) }
            optionsPanel
            resultsTable
            if let f = focused {
                HStack(alignment: .top, spacing: 10) {
                    breakdownView(f)
                    detailsView(f)
                }
            }
            footer
        }
        .padding(18)
        .frame(minWidth: 1200, minHeight: 880)
        .environment(\.layoutDirection, model.language == .ar ? .rightToLeft : .leftToRight)
        .sheet(isPresented: $model.showDeleteConfirmation) {
            DeleteConfirmationView(model: model)
                .environment(\.layoutDirection, model.language == .ar ? .rightToLeft : .leftToRight)
        }
        .alert(model.alert?.title ?? "",
               isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
               presenting: model.alert) { info in
            if info.offerSettings {
                Button(L.t("Open Privacy Settings")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                    model.alert = nil
                }
                Button(L.t("Close"), role: .cancel) { model.alert = nil }
            } else {
                Button("OK") { model.alert = nil }
            }
        } message: { info in
            Text(info.message)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.t("Movie Version Checker")).font(.title2.bold())
                Text(L.t("Compare up to 10 versions of one movie")).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $model.language) {
                Text("English").tag(AppLanguage.en)
                Text("العربية").tag(AppLanguage.ar)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
            Button(L.t("Choose Files")) { model.chooseFiles() }.disabled(model.isScanning || model.isDeepRunning)
            Button(L.t("Choose Folder")) { model.chooseFolder() }.disabled(model.isScanning || model.isDeepRunning)
        }
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc").font(.system(size: 24)).foregroundStyle(.secondary)
            Text(L.t("Drag & drop video files or a folder here")).font(.headline)
            Text("MKV · MP4 · MOV · M4V · TS · M2TS · AVI · WMV · WEBM · MPG · VOB · FLV  •  " + L.t("Maximum 10 files"))
                .font(.caption).foregroundStyle(.secondary)
            if model.isDropTargeted { Text(L.t("Release to add")).foregroundStyle(.blue) }
        }
        .frame(maxWidth: .infinity, minHeight: 90)
        .background(model.isDropTargeted ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(model.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6]))
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onDrop(of: [UTType.fileURL], isTargeted: $model.isDropTargeted) { providers in
            let collector = URLCollector()
            let group = DispatchGroup()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { collector.add(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { model.add(urls: collector.all) }
            return true
        }
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if model.isScanning || model.isDeepRunning { ProgressView().controlSize(.small) }
            if model.isDeepRunning {
                Button(L.t("Cancel")) { model.cancelDeepAnalysis() }
            } else {
                Button(L.t("Run Deep Analysis")) { model.runDeepAnalysis() }
                    .disabled(model.files.isEmpty || model.isScanning || model.ffmpegPath == nil)
                    .help(model.ffmpegPath == nil ? L.t("Requires ffmpeg: brew install ffmpeg") : L.t("Letterbox, integrity, real detail, audio health and visual comparison"))
            }
            Menu(L.t("Export")) {
                Button(L.t("CSV…")) { model.exportCSV() }
                Button(L.t("HTML report…")) { model.exportHTML() }
            }
            .disabled(model.files.isEmpty)
            .fixedSize()
            Button(L.t("Clear")) { model.clear() }.disabled(model.files.isEmpty || model.isScanning || model.isDeepRunning)
        }
    }

    private func winnerCard(_ best: VideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L.t("BEST VERSION"), systemImage: "trophy.fill")
                .font(.caption.bold()).foregroundStyle(.green)
            Text(L.t("Winner")).font(.title3.bold())
            Text(best.url.lastPathComponent)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
            if let runner = model.files.first(where: { $0.isAnalyzed && $0.id != best.id }) {
                let text = advantages(best, over: runner)
                if !text.isEmpty {
                    Text(L.t("Ahead of #2 on:") + " " + text).font(.caption).foregroundStyle(.secondary)
                }
            }
            Button(role: .destructive) {
                model.showDeleteConfirmation = true
            } label: {
                Label(L.t("Keep Best & Delete Others"), systemImage: "trash")
            }
            .disabled(model.losers.isEmpty || model.isScanning || model.isDeepRunning)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func advantages(_ a: VideoInfo, over b: VideoInfo) -> String {
        var diffs: [(String, Double)] = []
        for p in a.breakdown {
            if let q = b.breakdown.first(where: { $0.name == p.name }) {
                let d = p.points - q.points
                if d >= 0.5 { diffs.append((L.t(p.name), d)) }
            }
        }
        diffs.sort { $0.1 > $1.1 }
        return diffs.prefix(3).map { "\($0.0) +\(String(format: "%.1f", $0.1))" }.joined(separator: " · ")
    }

    private var optionsPanel: some View {
        DisclosureGroup(L.t("Deep analysis options, playback target & scoring weights")) {
            VStack(alignment: .leading, spacing: 10) {
                if model.ffmpegPath == nil {
                    Text(L.t("Deep analysis needs ffmpeg. Install it with: brew install ffmpeg"))
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack(spacing: 18) {
                    Toggle(L.t("Letterbox detection"), isOn: $model.doLetterbox)
                    Toggle(L.t("Integrity scan"), isOn: $model.doIntegrity)
                    Toggle(L.t("Full scan (slow, whole file)"), isOn: $model.fullIntegrity).disabled(!model.doIntegrity)
                    Toggle(L.t("Visual comparison (VMAF / SSIM)"), isOn: $model.doVisual)
                }
                HStack(spacing: 18) {
                    Toggle(L.t("Real detail (upscale check)"), isOn: $model.doDetail)
                    Toggle(L.t("Audio health"), isOn: $model.doAudioHealth)
                    Toggle(L.t("Blur / blockiness (ffmpeg 7+)"), isOn: $model.doBlurBlock)
                    Toggle(L.t("Show points under values"), isOn: $model.showPoints)
                }
                .toggleStyle(.checkbox)
                .font(.caption)

                HStack(spacing: 8) {
                    Text(L.t("Playback target:")).font(.caption.bold())
                    Picker("", selection: $model.playbackTarget) {
                        ForEach(PlaybackTarget.allCases, id: \.self) { t in Text(t.title).tag(t) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 260)
                    Text(L.t("Penalizes versions that need transcoding, remuxing or subtitle burn-in on that device."))
                        .font(.caption2).foregroundStyle(.secondary)
                }

                Divider()

                HStack(spacing: 8) {
                    Text(L.t("Weights:")).font(.caption.bold())
                    Button(L.t("Balanced")) { model.weights = Weights.balanced }
                    Button(L.t("Picture first")) { model.weights = Weights.pictureFirst }
                    Button(L.t("Audio first")) { model.weights = Weights.audioFirst }
                    Button(L.t("HDR / Cinema")) { model.weights = Weights.cinema }
                    Spacer()
                    Text(L.t("0 = ignore · 1 = normal · 2 = double importance")).font(.caption2).foregroundStyle(.secondary)
                }
                .controlSize(.small)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)], spacing: 6) {
                    ForEach(weightItems, id: \.0) { item in
                        let kp = item.1
                        HStack {
                            Text(L.t(item.0)).font(.caption).frame(width: 130, alignment: .leading)
                            Slider(value: Binding(get: { model.weights[keyPath: kp] },
                                                  set: { model.weights[keyPath: kp] = $0 }),
                                   in: 0...2, step: 0.1)
                            Text(String(format: "%.1f", model.weights[keyPath: kp]))
                                .font(.caption.monospacedDigit()).frame(width: 30)
                        }
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.caption.bold())
    }

    @ViewBuilder
    private var resultsTable: some View {
        if model.files.isEmpty {
            Spacer()
            Text(L.t("No files analyzed yet")).foregroundStyle(.tertiary)
            Spacer()
        } else {
            ComparisonMatrix(model: model)
                .frame(minHeight: 200)
        }
    }

    private func breakdownView(_ v: VideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.t("Score breakdown —") + " " + v.url.lastPathComponent + "  " + L.t("(select a row to inspect another file)"))
                .font(.caption.bold()).lineLimit(1)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], alignment: .leading, spacing: 8) {
                ForEach(v.breakdown) { part in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L.t(part.name)).font(.caption2).foregroundStyle(.secondary)
                        Text(String(format: "%.1f / %.1f", part.points, part.max)).font(.caption.bold())
                        Text(part.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(L.f("Total %@ / %@  →  score %@ / 100", String(format: "%.1f", v.rawTotal),
                     String(format: "%.1f", v.maxTotal), String(format: "%.1f", v.score))
                 + " · " + L.t("engine:") + " " + v.engine)
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func detailsView(_ v: VideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L.t("File details")).font(.caption.bold())
            detailRow(L.t("Folder"), v.url.deletingLastPathComponent().path)
            detailRow(L.t("Container"), v.containerText)
            detailRow(L.t("Size (info only)"), v.sizeText)
            detailRow(L.t("Frame"), "\(v.width)×\(v.height) · \(v.aspectText)")
            if v.activeWidth > 0 { detailRow(L.t("Active picture"), "\(v.activeWidth)×\(v.activeHeight)") }
            detailRow(L.t("Video"), v.codec + (v.codecProfile.isEmpty ? "" : " (\(v.codecProfile))") + " · " + v.bitrateText)
            detailRow(L.t("Chroma / depth"), (v.chroma.isEmpty ? "—" : v.chroma) + " · \(v.bitDepth)-bit · " + v.hdrFormat)
            detailRow(L.t("Encoder"), v.encoder.isEmpty ? "—" : v.encoder + (v.crf != nil ? String(format: " · CRF %.1f", v.crf ?? 0) : ""))
            detailRow(L.t("Audio"), v.audioText + " · " + L.f("%@ track(s)", "\(v.audioTrackCount)"))
            detailRow(L.t("Audio health"), v.audioHealthText)
            detailRow(L.t("Subtitles"), v.subtitleFormatsText + (v.hasChapters ? " · " + L.t("chapters") : ""))
            detailRow(L.t("Edition"), v.edition == "—" ? "—" : L.t(v.edition))
            detailRow(L.t("Duration"), v.durationClock)
            detailRow(L.t("Real detail"), v.detailText)
            detailRow(L.t("Integrity"), v.integrityText)
            detailRow(L.t("Visual match"), v.visualText)
            if !v.playbackIssues.isEmpty {
                detailRow(L.t("Playback"), v.playbackIssues.joined(separator: "; "))
            }
        }
        .padding(10)
        .frame(width: 420, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func detailRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(key).font(.caption2).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).font(.caption2).textSelection(.enabled).lineLimit(3)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.engineText)
            Text(L.t("Ranking is an estimate, not a full visual quality test. File size is not used. Visual match compares sampled clips against the best version by specs — it shows which versions look different from it, not proof that it is the best. Real-detail and playback checks are heuristics. Check the winner before deleting."))
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct DeleteConfirmationView: View {
    @ObservedObject var model: CheckerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("Move other versions to Trash?")).font(.title3.bold())

            if let best = model.winner {
                Label(L.t("Will be KEPT (untouched):"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.subheadline.bold())
                Text(best.url.lastPathComponent)
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
            }

            Label(L.f("Will be moved to Trash (%@):", "\(model.losers.count)"), systemImage: "trash.fill")
                .foregroundStyle(.red).font(.subheadline.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.losers) { item in
                        Text(item.url.lastPathComponent)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
            }
            .frame(minHeight: 100, maxHeight: 220)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            if !model.notAnalyzed.isEmpty {
                Text(L.t("Not analyzed — these will NOT be touched:") + " " + model.notAnalyzed.map { $0.url.lastPathComponent }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.orange)
            }

            Text(L.t("Files go to the macOS Trash (not permanently deleted) and can be restored from there."))
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(L.t("Cancel"), role: .cancel) { model.showDeleteConfirmation = false }
                    .keyboardShortcut(.cancelAction)
                Button(L.f("Move %@ File(s) to Trash", "\(model.losers.count)"), role: .destructive) { model.deleteOthers() }
            }
        }
        .padding(20)
        .frame(width: 600)
    }
}

@main
struct MovieVersionCheckerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .windowStyle(.titleBar)
    }
}
