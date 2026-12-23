import SwiftUI
import PDFKit
import ChordProKit

/// Converts a chart with Claude, shows the result, and saves it when accepted. `useAI: false`: converts a chart's
/// kept original PDF again with Cues' own converter (after the converter improves, or to undo hand edits).
struct AIConvertSheet: View {
    enum Source { case song(SongFile), file(URL) }
    let source: Source
    var useAI = true
    var onSaved: (String) -> Void = { _ in }

    @EnvironmentObject var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("chartStyle") private var styleRaw = ChartStyle.classic.rawValue
    @State private var result: String?
    @State private var error: String?
    @State private var working = false

    private var style: ChartStyle { ChartStyle(rawValue: styleRaw) ?? .classic }
    private var title: String {
        switch source {
        case .song(let f): return f.song.title
        case .file(let u): return u.deletingPathExtension().lastPathComponent
        }
    }

    var body: some View {
        SheetNavigation {
            Group {
                if let result {
                    preview(ChordProSong(result))
                } else if let error {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                        Text(error).multilineTextAlignment(.center)
                        Button("Try again") { start() }.buttonStyle(.borderedProminent)
                    }
                    .padding(30)
                } else {
                    VStack(spacing: 14) {
                        ProgressView()
                        Text(useAI ? "Reading “\(title)” with AI…" : "Reading “\(title)”…").font(.headline)
                        if useAI { Text("This usually takes 30–90 seconds.").font(.caption).foregroundColor(.secondary) }
                    }
                    .padding(30)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(useAI ? "Convert with AI" : replacesEdits ? "Convert again" : "Convert to a chart")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use this chart") { save() }.disabled(result == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 760, minHeight: 760)
        #endif
        .onAppear { if result == nil && !working { start() } }
    }

    private func preview(_ song: ChordProSong) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(replacesEdits
                     ? "Check it against the original before using it. Using it replaces the chart, including any changes you made to it by hand (a backup is kept)."
                     : "Check it against the original before using it. You can convert again if something's off.")
                    .font(.caption).foregroundColor(.secondary)
                Text(song.title).font(ChartFonts.heading(28))
                Text([song.key.map { "Key \($0.description)" }, song.tempo.map { "\($0) BPM" }, song.time,
                      song.ccli.map { "CCLI \($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.bold())
                ForEach(song.sections) { SectionView(section: $0, size: 17, style: style) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(style.background)
    }

    /// Replacing a chart (not a PDF-only song): hand edits to it are replaced too.
    private var replacesEdits: Bool {
        if case .song(let f) = source { return f.pdfURL == nil }
        return false
    }

    private func start() {
        error = nil; working = true
        Task {
            do {
                let raw: String
                switch source {
                case .song(let f) where !useAI:
                    let url = f.originalURL ?? f.pdfURL, old = f.raw
                    // Off the main thread: a PDF without text is read from its page pictures, which takes a moment.
                    let chart: String? = await Task.detached(priority: .userInitiated) {
                        guard let url, let data = SongLibrary.coordinatedData(url), let doc = PDFDocument(data: data),
                              let chart = PDFChordSheetImporter.chart(from: doc) else { return nil }
                        // Keeps the title the chart has now (it may have been completed from the file name or fixed by
                        // hand) and details the new reading doesn't have.
                        return ConversionStamp.merged(old: old, new: chart)
                    }.value
                    guard let chart else {
                        throw NSError(domain: "Cues", code: 1, userInfo: [NSLocalizedDescriptionKey:
                            "Cues couldn't find chords over the words in the original. Convert with AI can read harder layouts."])
                    }
                    raw = chart
                case .song(let f):
                    guard let url = f.pdfURL ?? f.originalURL else { throw AIError.unsupported("This") }
                    raw = try await AIChartConverter.convert(fileURL: url, hints: f.song)
                case .file(let u):
                    let scoped = u.startAccessingSecurityScopedResource()
                    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                    raw = try await AIChartConverter.convert(fileURL: u)
                }
                await MainActor.run { result = raw; working = false }
            } catch {
                await MainActor.run { self.error = error.localizedDescription; working = false }
            }
        }
    }

    private func save() {
        guard let result else { return }
        do {
            var existing: SongFile? = nil, original: URL? = nil
            switch source {
            case .song(let f): existing = f
            case .file(let u): original = u
            }
            if let existing, existing.pdfURL == nil {
                LibraryBackups.shared.backUpNow(reason: "Before converting “\(existing.song.title)” again")
            }
            let scoped = original?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { original?.stopAccessingSecurityScopedResource() } }
            let id = try library.saveAIChart(result, replacing: existing, original: original)
            onSaved(id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            self.result = nil
        }
    }
}

/// Transitions from one song into the next: earlier AI suggestions for this pair (kept), a button to ask
/// Claude for more, and the one chosen for this set (shown at the bottom of the chart).
struct TransitionSheet: View {
    let from: RenderedSong
    let to: RenderedSong
    /// Capo on this device: shapes are shown under the sounding chords.
    let capo: Int
    let chosen: ChosenTransition?
    let onChoose: (ChosenTransition?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var ideas: [TransitionIdea] = []
    @State private var error: String?
    @State private var working = false

    private var pairID: String { AITransitions.cacheID(from, to) }

    var body: some View {
        SheetNavigation {
            List {
                Section {
                    HStack {
                        songLabel(from)
                        Image(systemName: "arrow.right").foregroundColor(.secondary)
                        songLabel(to)
                    }
                }
                if let chosen, !ideas.contains(chosen.idea) {
                    // Chosen earlier for other keys or tempos (or removed from the list): still selectable to clear.
                    ideaSection(chosen.idea, note: chosen.pair == pairID ? nil : "Chosen when the songs had different keys or tempos")
                }
                ForEach(ideas) { idea in ideaSection(idea, note: nil) }

                Section {
                    if working {
                        HStack(spacing: 10) { ProgressView(); Text("Writing transitions with AI…") }
                    } else {
                        Button {
                            suggest()
                        } label: {
                            Label(ideas.isEmpty ? "Suggest transitions" : "Suggest more transitions", systemImage: "sparkles")
                        }
                        .disabled(!AIKey.isSet)
                    }
                    if let error { Text(error).foregroundColor(.orange) }
                } footer: {
                    Text(AIKey.isSet
                         ? "Asks AI for 3 ideas using both songs' keys, tempos and chords (a few cents on your AI account). Earlier ideas stay here."
                         : "Add your AI API key in Settings → AI to get transition ideas.")
                }
            }
            .navigationTitle("Transition")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 560)
        #endif
        .onAppear { ideas = AITransitions.cached(pairID) }
    }

    private func isChosen(_ idea: TransitionIdea) -> Bool { chosen?.idea == idea }

    private func ideaSection(_ idea: TransitionIdea, note: String?) -> some View {
        Section {
            Text(idea.bars).font(.system(.title3, design: .monospaced).bold()).textSelection(.enabled)
            if capo > 0 {
                Text("Capo \(capo): " + AITransitions.shapes(idea.bars, capo: capo, key: from.soundingKey))
                    .font(.system(.body, design: .monospaced)).foregroundColor(.red)
            }
            Text(idea.explanation).font(.callout).foregroundColor(.secondary)
            if let note { Text(note).font(.caption).foregroundColor(.orange) }
            HStack {
                if isChosen(idea) {
                    Label("Showing at the bottom of the chart", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                    Spacer()
                    Button("Stop showing") { onChoose(nil) }.buttonStyle(.borderless)
                } else {
                    Button("Use this transition") { onChoose(ChosenTransition(idea: idea, pair: pairID)) }
                        .buttonStyle(.borderless)
                    Spacer()
                    if ideas.contains(idea) {
                        Button("Remove", role: .destructive) { ideas = AITransitions.remove(idea, for: pairID) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text(idea.name)
        }
    }

    private func songLabel(_ r: RenderedSong) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(r.song.title).font(.headline).lineLimit(1)
            Text([r.soundingKey.map { "Key \($0.description)" }, r.tempo.map { "\($0) BPM" }].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundColor(.secondary)
        }
    }

    private func suggest() {
        working = true; error = nil
        let id = pairID
        Task {
            do {
                let new = try await AITransitions.suggest(from: from, to: to)
                let list = AITransitions.add(new, for: id)
                await MainActor.run { ideas = list; working = false }
            } catch {
                await MainActor.run { self.error = error.localizedDescription; working = false }
            }
        }
    }
}

/// Settings → AI: the API key the AI features use (kept in the Keychain on this device).
struct AISettingsSection: View {
    @State private var keyField = ""
    @State private var hasKey = AIKey.isSet

    var body: some View {
        Section {
            if hasKey {
                HStack {
                    Label("API key saved on this device", systemImage: "checkmark.seal.fill").foregroundColor(.green)
                    Spacer()
                    Button("Remove", role: .destructive) { AIKey.remove(); hasKey = false }
                }
            } else {
                SecureField("API key (sk-ant-…)", text: $keyField)
                Button("Save key") { AIKey.save(keyField); keyField = ""; hasKey = AIKey.isSet }
                    .disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
                Link("Get an API key", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
            }
        } header: {
            Text("API key")
        } footer: {
            Text("The AI features use your own API key, kept on this device. Only what a feature needs (a chart, two songs, a set's songs, a device's manual) is sent to the AI service, and each request is billed to your AI account — usually a few cents.")
        }
        Section {
            Text("• Convert with AI: a PDF, photo or scan of a chart into a chart you can transpose")
            Text("• Transition ideas between two songs in a set")
            Text("• Build a set from an email or message")
            Text("• Helix presets for a set, and devices made from a MIDI manual")
            Text("• Ask AI in Help & questions")
        } header: {
            Text("What uses it")
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
