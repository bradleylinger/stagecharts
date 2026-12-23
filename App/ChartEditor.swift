import SwiftUI
import PDFKit
import ChordProKit

/// Edit chart: fix a converted chart by hand. "Chords" shows the chart with every chord as a button (tap one to change
/// or remove it, here or everywhere it appears); "Text" edits the ChordPro text itself (words, sections, adding chords).
/// Chords are in the chart's own key; the key you play it in is applied on top, as before.
struct ChartEditorSheet: View {
    let file: SongFile

    @EnvironmentObject var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var mode = Mode.chords
    @State private var editing: ChordSpot?
    @State private var confirmDiscard = false
    @State private var showOriginal = false
    @State private var problem: String?
    @State private var reporting = false

    private var converted: Bool {
        let source = file.song.meta["x_source"] ?? ""
        return ConvertChartsAgainSheet.convertedSources.contains(source) || source == "ai"
    }

    enum Mode: String, CaseIterable, Identifiable {
        case chords = "Chords", text = "Text"
        var id: String { rawValue }
    }

    init(file: SongFile) {
        self.file = file
        _text = State(initialValue: file.raw)
    }

    private var changed: Bool { text != file.raw }

    var body: some View {
        SheetNavigation {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    Picker("Edit", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    .padding(.vertical, 8)
                    Divider()
                    switch mode {
                    case .chords:
                        chordsView
                    case .text:
                        if geo.size.width >= 760 {
                            HStack(spacing: 0) {
                                textView.frame(width: geo.size.width * 0.5)
                                Divider()
                                chordsView
                            }
                        } else {
                            textView
                        }
                    }
                }
            }
            .navigationTitle("Edit – \(file.song.title)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if changed { confirmDiscard = true } else { dismiss() } }
                }
                if file.originalURL != nil || file.pdfURL != nil {
                    ToolbarItem(placement: .automatic) {
                        Button("Original", systemImage: "doc.text.magnifyingglass") { showOriginal = true }
                            .help("Show the document this chart was made from")
                    }
                }
                if converted {
                    ToolbarItem(placement: .automatic) {
                        Button("Report a conversion problem", systemImage: "exclamationmark.bubble") { reporting = true }
                            .help("Tell the Cues team what the converter got wrong, so it can be fixed")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!changed)
                }
            }
            .confirmationDialog("Discard your changes to this chart?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .sheet(isPresented: $reporting) { ConversionReportSheet(file: file, chart: text) }
            .sheet(isPresented: $showOriginal) {
                if let u = file.originalURL ?? file.pdfURL { OriginalDocumentSheet(url: u, title: file.song.title) }
            }
            .alert("Couldn't save", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
        }
        #if os(macOS)
        .frame(minWidth: 860, minHeight: 700)
        #endif
        .interactiveDismissDisabled(changed)
    }

    // MARK: Chords

    private var chordsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tap a chord to change or remove it. To change words, sections or add a chord, use Text.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.bottom, 6)
                if let key = ChordProSong(text).key {
                    Text("Chords are in the chart's own key (\(key.description)). The key you play it in still applies.")
                        .font(.caption).foregroundStyle(.secondary)
                    let doubtful = ChordCheck.doubtful(in: text)
                    if !doubtful.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Unusual in \(key.description), so worth checking against the original (shown in orange):",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                            ForEach(doubtful, id: \.chord) { d in
                                HStack(spacing: 10) {
                                    Text("\(d.chord) (\(d.count == 1 ? "once" : "\(d.count) times"))").font(.callout.monospaced())
                                    if let s = d.suggestion {
                                        Button("Change to \(s)") { text = text.replacingOccurrences(of: "[\(d.chord)]", with: "[\(s)]") }
                                            .buttonStyle(.bordered).controlSize(.small)
                                            .help("Used more often in this chart: the \(d.chord) may be missing a ♯ or ♭")
                                    }
                                }
                            }
                            if converted {
                                Text("If they're right, just save: the chart is then marked as checked.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
                    }
                }
                let doubtfulChords = Set(ChordCheck.doubtful(in: text).map(\.chord))
                ForEach(Array(ChartEditing.lines(text).enumerated()), id: \.offset) { _, line in
                    lineView(line, doubtful: doubtfulChords)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .popover(item: $editing) { spot in
            ChordChangePopover(spot: spot, count: ChartEditing.count(of: spot.chord, in: text)) { change in
                text = ChartEditing.apply(change, at: spot, in: text)
                editing = nil
            }
            .presentationCompactAdaptation(.popover)
        }
    }

    @ViewBuilder
    private func lineView(_ line: ChartEditing.Line, doubtful: Set<String>) -> some View {
        switch line.kind {
        case .title(let t):
            Text(t).font(.title2.bold()).padding(.top, 4)
        case .heading(let h):
            Text(h).font(.headline).padding(.top, 12)
        case .blank:
            Color.clear.frame(height: 6)
        case .other(let t):
            Text(t).font(.caption).foregroundStyle(.secondary)
        case .lyrics(let pieces):
            FlowLayout(lineSpacing: 2) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading, spacing: 0) {
                        if let spot = p.spot {
                            Button { editing = spot } label: {
                                Text(spot.chord)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(chordColor(spot.chord, doubtful: doubtful))
                                    .padding(.horizontal, 3)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(chordColor(spot.chord, doubtful: doubtful).opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                            .help("Change or remove this chord")
                        } else {
                            Text(" ").font(.system(size: 15, weight: .bold))
                        }
                        Text(p.lyric.isEmpty ? " " : p.lyric).font(.system(size: 16))
                            .padding(.trailing, p.lyric.isEmpty ? 6 : 0)
                    }
                }
            }
        }
    }

    /// Red: not read as a chord. Orange: unusual for the key. Otherwise the accent colour.
    private func chordColor(_ chord: String, doubtful: Set<String>) -> Color {
        if Transposer.transposeChord(chord, by: 0, preferFlats: false) == nil && !ChartEditing.isMark(chord) { return .red }
        let inner = chord.hasPrefix("(") && chord.hasSuffix(")") ? String(chord.dropFirst().dropLast()) : chord
        return doubtful.contains(inner) ? .orange : .accentColor
    }

    // MARK: Text

    private var textView: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: $text)
                .font(.system(size: 15, design: .monospaced))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .scrollContentBackground(.hidden)
                .padding(8)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("[C] just before a word puts the chord over it. {comment: Bridge} starts a section. Lines like {key: E} hold the song's details.")
                let odd = ChartEditing.unrecognised(text)
                if !odd.isEmpty {
                    Text("Not read as chords, so they won't change key: " + odd.map { "[\($0)]" }.joined(separator: " "))
                        .foregroundStyle(.red)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(12)
        }
    }

    private func save() {
        do {
            // A converted chart that's been through Edit chart has been checked: its "chords to check" note goes.
            try library.saveEditedChart(file, raw: converted ? ChordProDocument.setting("x_checked", to: "yes", in: text) : text)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Where a chord sits in the chart text: line number and where its "[chord]" starts in that line (in characters).
struct ChordSpot: Identifiable, Equatable {
    var line: Int
    var nth: Int                        // which chord in the line
    var start: Int
    var chord: String
    var id: String { "\(line).\(nth)" }
}

/// The text-side work of Edit chart, kept apart from the views so it's easy to follow (and test).
enum ChartEditing {
    struct Piece { var spot: ChordSpot?; var lyric: String }
    struct Line {
        enum Kind { case title(String), heading(String), blank, other(String), lyrics([Piece]) }
        var kind: Kind
    }
    enum Change { case to(String, everywhere: Bool), remove(everywhere: Bool) }

    static let chordPattern = try! NSRegularExpression(pattern: #"\[([^\]\n]*)\]"#)

    /// Bar lines, repeat slashes and "no chord" marks written in brackets: fine as they are.
    static func isMark(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || ["/", "|", "||", "-", "%", "N.C.", "N.C", "NC", "(N.C.)", "x2", "x3", "x4"].contains(t)
            || t.hasPrefix("*") || t.allSatisfy { "/|.:-%".contains($0) }
    }

    static func lines(_ text: String) -> [Line] {
        text.components(separatedBy: "\n").enumerated().map { i, raw in
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return Line(kind: .blank) }
            if t.hasPrefix("{"), t.hasSuffix("}") {
                let inner = t.dropFirst().dropLast()
                let parts = inner.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let name = parts.first?.lowercased() ?? "", value = parts.count > 1 ? parts[1] : ""
                switch name {
                case "title", "t": return Line(kind: .title(value))
                case "comment", "c", "comment_italic", "ci", "comment_box", "cb":
                    return Line(kind: .heading(value))
                case "start_of_chorus", "soc": return Line(kind: .heading(value.isEmpty ? "Chorus" : value))
                case "start_of_verse", "sov": return Line(kind: .heading(value.isEmpty ? "Verse" : value))
                case "start_of_bridge", "sob": return Line(kind: .heading(value.isEmpty ? "Bridge" : value))
                case "chorus": return Line(kind: .heading(value.isEmpty ? "Chorus (repeat)" : value))
                case "key", "tempo", "time", "artist", "capo": return Line(kind: .other("\(name.capitalized): \(value)"))
                default: return Line(kind: .blank)
                }
            }
            if !t.contains("["), ChordProSong.looksLikeSectionLabel(t) { return Line(kind: .heading(t)) }
            if t.hasPrefix("#") { return Line(kind: .blank) }
            return Line(kind: .lyrics(pieces(raw, line: i)))
        }
    }

    static func pieces(_ line: String, line index: Int) -> [Piece] {
        var out: [Piece] = []
        var cursor = line.startIndex
        var pending: ChordSpot?
        let ns = NSRange(line.startIndex..., in: line)
        for m in chordPattern.matches(in: line, range: ns) {
            guard let r = Range(m.range, in: line), let c = Range(m.range(at: 1), in: line) else { continue }
            let lyric = String(line[cursor..<r.lowerBound])
            if pending != nil || !lyric.isEmpty { out.append(Piece(spot: pending, lyric: lyric)) }
            pending = ChordSpot(line: index, nth: out.count, start: line.distance(from: line.startIndex, to: r.lowerBound),
                                chord: String(line[c]))
            cursor = r.upperBound
        }
        let rest = String(line[cursor...])
        if pending != nil || !rest.isEmpty { out.append(Piece(spot: pending, lyric: rest)) }
        return out
    }

    static func count(of chord: String, in text: String) -> Int {
        text.components(separatedBy: "[\(chord)]").count - 1
    }

    static func apply(_ change: Change, at spot: ChordSpot, in text: String) -> String {
        let replacement: String, everywhere: Bool
        switch change {
        case .to(let c, let all):
            let t = c.trimmingCharacters(in: .whitespaces)
            replacement = t.isEmpty ? "" : "[\(t)]"; everywhere = all
        case .remove(let all):
            replacement = ""; everywhere = all
        }
        if everywhere { return text.replacingOccurrences(of: "[\(spot.chord)]", with: replacement) }
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(spot.line) else { return text }
        var line = lines[spot.line]
        // Only if the line still has this chord there.
        let bracketed = "[\(spot.chord)]"
        guard let a = line.index(line.startIndex, offsetBy: spot.start, limitedBy: line.endIndex),
              let b = line.index(a, offsetBy: bracketed.count, limitedBy: line.endIndex),
              line[a..<b] == bracketed else { return text }
        line.replaceSubrange(a..<b, with: replacement)
        lines[spot.line] = line
        return lines.joined(separator: "\n")
    }

    /// Bracketed text that isn't a chord (and isn't a bar line or repeat mark): it won't change key.
    static func unrecognised(_ text: String) -> [String] {
        var seen: [String] = []
        for line in text.components(separatedBy: "\n") where !line.hasPrefix("{") {
            for m in chordPattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let r = Range(m.range(at: 1), in: line) else { continue }
                let c = String(line[r])
                if !isMark(c), Transposer.transposeChord(c, by: 0, preferFlats: false) == nil, !seen.contains(c) { seen.append(c) }
            }
        }
        return seen
    }
}

/// The small box for changing one chord.
private struct ChordChangePopover: View {
    let spot: ChordSpot
    let count: Int
    let onChange: (ChartEditing.Change) -> Void
    @State private var chord: String
    @State private var everywhere = false
    @FocusState private var focused: Bool

    init(spot: ChordSpot, count: Int, onChange: @escaping (ChartEditing.Change) -> Void) {
        self.spot = spot; self.count = count; self.onChange = onChange
        _chord = State(initialValue: spot.chord)
    }

    private var trimmed: String { chord.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change \(spot.chord)").font(.headline)
            TextField("Chord, e.g. F#/A#", text: $chord)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 17, weight: .semibold))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused($focused)
                .onSubmit { change() }
            if !trimmed.isEmpty, Transposer.transposeChord(trimmed, by: 0, preferFlats: false) == nil, !ChartEditing.isMark(trimmed) {
                Text("This isn't read as a chord, so it won't change key.").font(.caption).foregroundStyle(.red)
            }
            if count > 1 {
                Toggle("All \(count) \(spot.chord) chords in this chart", isOn: $everywhere)
                    .font(.callout)
            }
            HStack {
                Button("Remove", role: .destructive) { onChange(.remove(everywhere: everywhere)) }
                Spacer()
                Button("Change") { change() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || trimmed == spot.chord)
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { focused = true }
    }

    private func change() {
        guard !trimmed.isEmpty, trimmed != spot.chord else { return }
        onChange(.to(trimmed, everywhere: everywhere))
    }
}

/// Sends the Cues team what the converter made of a PDF, so the converter can be fixed. The PDF itself isn't sent;
/// what made it (the app or website that wrote it) and whether it has text usually tells which layout it is.
struct ConversionReportSheet: View {
    let file: SongFile
    let chart: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("feedbackName") private var name = ""
    @AppStorage("feedbackEmail") private var email = ""
    @State private var what = ""
    @State private var includeChart = true
    @State private var sending = false
    @State private var error: String?
    @State private var sent = false

    var body: some View {
        SheetNavigation {
            Form {
                Section {
                    TextField("What came out wrong (e.g. “the End heading became a chord”)", text: $what, axis: .vertical)
                        .lineLimit(3...8)
                    Toggle("Include the chart as converted", isOn: $includeChart)
                } footer: {
                    Text("Sent to the Cues team only, to improve the PDF converter. With the chart included, the report has the song's words and chords as Cues read them. The PDF itself isn't sent. You'll see replies in Settings → Feedback.")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if sent { Section { Label("Sent. Thank you!", systemImage: "checkmark.circle").foregroundStyle(.green) } }
            }
            .formStyle(.grouped)
            .navigationTitle("Report a conversion problem")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(sent ? "Done" : "Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Send") { Task { await send() } }
                        .disabled(sending || sent || what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || Feedback.serviceURL == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 360)
        #endif
    }

    private var pdfDetails: String {
        guard let url = file.originalURL ?? file.pdfURL, let doc = PDFDocument(url: url) else { return "Original: not kept" }
        let a = doc.documentAttributes ?? [:]
        let producer = a[PDFDocumentAttribute.producerAttribute] as? String ?? "?"
        let creator = a[PDFDocumentAttribute.creatorAttribute] as? String ?? "?"
        let text = (doc.page(at: 0)?.string ?? "").count
        return "Original: \(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s"), made by \(creator) / \(producer), \(text) characters of text on page 1"
    }

    private func send() async {
        sending = true; error = nil
        defer { sending = false }
        let info = Bundle.main.infoDictionary
        let edited: String = switch ConversionStamp.isUnedited(file.raw) { case true?: "no"; case false?: "yes"; case nil: "unknown" }
        var details = what.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        details += "\(file.sourceDescription) · converter \(ConversionStamp.version(of: file.raw)) · edited by hand: \(edited)\n"
        details += pdfDetails + "\n"
        details += "App: \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))\n"
        if includeChart { details += "\n--- Chart ---\n" + String(chart.prefix(15_000)) }
        do {
            try await TicketStore.shared.send(kind: .bug, title: "PDF conversion: \(file.song.title)", details: details,
                                              name: name.trimmingCharacters(in: .whitespaces),
                                              email: email.trimmingCharacters(in: .whitespaces), appDetails: [:])
            sent = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}
