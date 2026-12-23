import SwiftUI
import PDFKit
import ChordProKit

/// Settings → Library & sync → PDF charts: convert again, with the latest converter, the charts made from PDFs (from
/// the kept originals) and the PDF-only songs it can now read. Nothing changes until you choose which to replace.
struct ConvertAgainSection: View {
    @State private var showing = false

    var body: some View {
        Section {
            Button("Convert PDF charts again…", systemImage: "arrow.triangle.2.circlepath") { showing = true }
        } header: {
            Text("PDF charts")
        } footer: {
            Text("When Cues gets better at reading PDFs, this converts your PDF charts again, and turns PDF-only songs it can now read into charts you can transpose. You see what would change and choose which to replace; set lists, keys, notes and MIDI are kept, and the library is backed up first.")
        }
        .sheet(isPresented: $showing) { ConvertChartsAgainSheet() }
    }
}

/// One song that converting again would change.
struct ReconvertCandidate: Identifiable {
    enum Kind { case chart, pdfOnly }
    enum Edits { case none, some, unknown }
    let id: String               // song id
    let title: String
    let kind: Kind
    let edits: Edits
    let newRaw: String
    let doubtful: Int
    var include: Bool
}

struct ConvertChartsAgainSheet: View {
    @EnvironmentObject var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [ReconvertCandidate] = []
    @State private var checked = 0
    @State private var total = 0
    @State private var finished = false
    @State private var previewing: ReconvertCandidate?
    @State private var result: String?
    @State private var task: Task<Void, Never>?

    static let convertedSources: Set<String> = ["chord-chart", "songselect-pdf", "onsong-songselect", "chord-chart-image"]

    var body: some View {
        SheetNavigation {
            Form {
                if !finished {
                    Section {
                        ProgressView(value: Double(checked), total: Double(max(total, 1))) {
                            Text("Reading PDFs… \(checked) of \(total)")
                        }
                        Text("Nothing changes yet. PDFs without text (older SongSelect charts, scans) are read on this device, which takes a second or two each.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let result {
                    Section { Label(result, systemImage: "checkmark.circle").foregroundStyle(.green) }
                }
                let pdfOnly = candidates.indices.filter { candidates[$0].kind == .pdfOnly }
                let charts = candidates.indices.filter { candidates[$0].kind == .chart }
                if !pdfOnly.isEmpty {
                    Section {
                        ForEach(pdfOnly, id: \.self) { row($0) }
                    } header: {
                        Text("PDF-only songs that can become charts (\(pdfOnly.count))")
                    } footer: {
                        Text("These become charts you can transpose. The PDF is kept: Show original opens it.")
                    }
                }
                if !charts.isEmpty {
                    Section {
                        ForEach(charts, id: \.self) { row($0) }
                    } header: {
                        Text("Charts that would come out differently (\(charts.count))")
                    } footer: {
                        Text("Charts you've edited by hand are left unticked: converting again would replace your changes.")
                    }
                }
                if finished && candidates.isEmpty && result == nil {
                    Section { Text("Everything is up to date: converting again wouldn't change any of your charts.").foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Convert PDF charts again")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(result == nil ? "Cancel" : "Done") { task?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    let n = candidates.filter(\.include).count
                    Button(n == 0 ? "Convert" : "Convert \(n)") { apply() }.disabled(n == 0 || result != nil)
                }
            }
            .sheet(item: $previewing) { c in ReconvertPreview(candidate: c) }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 600)
        #endif
        .onAppear { if task == nil { start() } }
    }

    private func row(_ i: Int) -> some View {
        let c = candidates[i]
        return HStack {
            Toggle(isOn: $candidates[i].include) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title)
                    Text(detail(c)).font(.caption).foregroundStyle(c.edits == .some ? Color.orange : Color.secondary)
                }
            }
            Button("Preview") { previewing = c }.buttonStyle(.borderless)
        }
    }

    private func detail(_ c: ReconvertCandidate) -> String {
        var parts: [String] = []
        switch (c.kind, c.edits) {
        case (.pdfOnly, _): parts.append("PDF only now")
        case (.chart, .some): parts.append("Edited by hand since it was converted")
        case (.chart, .none): parts.append("Not edited since it was converted")
        case (.chart, .unknown): parts.append("Converted by an earlier version")
        }
        if c.doubtful > 0 { parts.append("\(c.doubtful) chord\(c.doubtful == 1 ? "" : "s") to check") }
        return parts.joined(separator: " · ")
    }

    private func start() {
        // What to read: converted charts made by an older converter (with their original kept), and PDF-only songs.
        let jobs: [(id: String, title: String, kind: ReconvertCandidate.Kind, raw: String, pdf: URL)] = library.songs.compactMap { f in
            if let pdf = f.pdfURL, pdf.pathExtension.lowercased() == "pdf" { return (f.id, f.song.title, .pdfOnly, f.raw, pdf) }
            if let o = f.originalURL, o.pathExtension.lowercased() == "pdf",
               Self.convertedSources.contains(f.song.meta["x_source"] ?? ""),
               ConversionStamp.version(of: f.raw) < ConversionStamp.converterVersion {
                return (f.id, f.song.title, .chart, f.raw, o)
            }
            return nil
        }
        total = jobs.count
        task = Task {
            for job in jobs {
                if Task.isCancelled { return }
                let made: String? = await Task.detached(priority: .userInitiated) {
                    guard let data = SongLibrary.coordinatedData(job.pdf), let doc = PDFDocument(data: data),
                          let chart = PDFChordSheetImporter.chart(from: doc) else { return nil }
                    return ConversionStamp.merged(old: job.raw, new: chart)
                }.value
                checked += 1
                guard let made else { continue }
                if job.kind == .chart && ConversionStamp.sameChart(made, job.raw) { continue }
                let edits: ReconvertCandidate.Edits = job.kind == .pdfOnly ? .none
                    : ConversionStamp.isUnedited(job.raw).map { $0 ? .none : .some } ?? .unknown
                candidates.append(ReconvertCandidate(id: job.id, title: job.title, kind: job.kind, edits: edits, newRaw: made,
                                                     doubtful: ChordCheck.doubtful(in: made).count, include: edits != .some))
            }
            finished = true
        }
    }

    private func apply() {
        let chosen = candidates.filter(\.include)
        LibraryBackups.shared.backUpNow(reason: "Before converting \(chosen.count) PDF chart\(chosen.count == 1 ? "" : "s") again")
        var done = 0, failed: [String] = []
        for c in chosen {
            guard let f = library.song(id: c.id) else { continue }
            do {
                try library.saveAIChart(c.newRaw, replacing: f)
                done += 1
            } catch { failed.append(c.title) }
        }
        candidates.removeAll { $0.include }
        result = "Converted \(done) chart\(done == 1 ? "" : "s")." + (failed.isEmpty ? "" : " Couldn't save: " + failed.joined(separator: ", "))
    }
}

/// The new chart beside the PDF it comes from.
private struct ReconvertPreview: View {
    let candidate: ReconvertCandidate
    @EnvironmentObject var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("chartStyle") private var styleRaw = ChartStyle.classic.rawValue
    @State private var showOriginal = false

    var body: some View {
        let song = ChordProSong(candidate.newRaw)
        let style = ChartStyle(rawValue: styleRaw) ?? .classic
        let file = library.song(id: candidate.id)
        SheetNavigation {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let doubtful = ChordCheck.doubtful(in: candidate.newRaw)
                    if !doubtful.isEmpty {
                        Text("Unusual for the key, so worth checking: " + doubtful.map(\.chord).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text(song.title).font(ChartFonts.heading(28))
                    Text([song.key.map { "Key \($0.description)" }, song.tempo.map { "\($0) BPM" }, song.time]
                        .compactMap { $0 }.joined(separator: " · ")).font(.subheadline.bold())
                    ForEach(song.sections) { SectionView(section: $0, size: 17, style: style) }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(style.background)
            .navigationTitle("Preview")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if let u = file?.pdfURL ?? file?.originalURL {
                    ToolbarItem(placement: .automatic) {
                        Button("Original", systemImage: "doc.text.magnifyingglass") { showOriginal = true }
                            .sheet(isPresented: $showOriginal) { OriginalDocumentSheet(url: u, title: candidate.title) }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 640)
        #endif
    }
}

/// After an import: PDFs Cues couldn't read as charts on this device, offered to the AI one after another.
struct AIConvertOffer: ViewModifier {
    @EnvironmentObject var library: SongLibrary
    @State private var queue: [String] = []
    @State private var current: CurrentSong?

    struct CurrentSong: Identifiable { let id: String }

    func body(content: Content) -> some View {
        content
            // Waits for the import message to be closed, so the two don't collide.
            .alert("Convert with AI?", isPresented: Binding(get: { !library.aiOffer.isEmpty && library.lastError == nil },
                                                             set: { if !$0 { library.aiOffer = [] } })) {
                Button("Convert with AI") { queue = library.aiOffer; library.aiOffer = []; next() }
                Button("Not now", role: .cancel) { library.aiOffer = [] }
            } message: {
                let titles = library.aiOffer.compactMap { library.song(id: $0)?.song.title }
                Text("Cues couldn't find chords over the words in \(titles.joined(separator: ", ")). The AI can read harder layouts, using your AI API key. You check each one before it's used. (You can also do this later: open the song and tap Convert with AI.)")
            }
            .sheet(item: $current) { c in
                if let f = library.song(id: c.id) {
                    AIConvertSheet(source: .song(f)) { _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() }
                    }
                }
            }
    }

    private func next() {
        guard !queue.isEmpty else { current = nil; return }
        current = CurrentSong(id: queue.removeFirst())
    }
}
