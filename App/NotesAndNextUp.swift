import SwiftUI
import ChordProKit

// MARK: - Sticky notes

/// A sticky note on a song: at the top of the chart (section nil) or on one section.
struct SongNote: Codable, Identifiable, Hashable {
    enum Tint: String, Codable, CaseIterable { case yellow, pink, blue, green }
    var id = UUID()
    var section: Int?          // SongSection.id, or nil for the top of the chart
    var text: String
    var tint: Tint = .yellow
    /// Where it was dragged to, in text sizes from the top-left of its section (or of the chart, for a note at the
    /// top), so it stays put when the text size or columns change. nil = in line under the section name.
    var x: Double? = nil
    var y: Double? = nil

    var isPlaced: Bool { x != nil && y != nil }
}

extension SongNote.Tint {
    var color: Color {
        switch self {
        case .yellow: return Color(red: 1.0, green: 0.93, blue: 0.55)
        case .pink: return Color(red: 1.0, green: 0.78, blue: 0.84)
        case .blue: return Color(red: 0.74, green: 0.88, blue: 1.0)
        case .green: return Color(red: 0.78, green: 0.95, blue: 0.74)
        }
    }
}

/// One sticky note as drawn on the chart.
struct StickyNoteView: View {
    let note: SongNote
    let size: CGFloat
    var onTap: (() -> Void)? = nil

    var body: some View {
        Text(note.text.isEmpty ? "…" : note.text)
            .font(.custom("MarkerFelt-Wide", size: size * 0.95))
            .foregroundStyle(Color.black.opacity(0.85))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, size * 0.6)
            .padding(.vertical, size * 0.4)
            .frame(maxWidth: size * 18, alignment: .leading)
            .background(note.tint.color, in: RoundedRectangle(cornerRadius: 3))
            .shadow(color: .black.opacity(0.25), radius: 3, x: 1, y: 2)
            .rotationEffect(.degrees(-1.2))
            .contentShape(Rectangle())
            .onTapGesture { onTap?() }
            .accessibilityLabel("Note: \(note.text)")
    }
}

/// A sticky note that can be moved anywhere on the chart: touch and hold, then drag (on the Mac, just drag).
/// `space` is the coordinate space the note's position is measured in (its section, or the chart).
struct MovableNote: View {
    let note: SongNote
    let size: CGFloat
    let space: String
    var onTap: () -> Void
    /// The note's new top-left, in points in `space`.
    var onMove: (CGPoint) -> Void

    @State private var origin: CGPoint = .zero
    @State private var start: CGPoint?
    @State private var drag: CGSize = .zero

    var body: some View {
        StickyNoteView(note: note, size: size, onTap: onTap)
            .background(GeometryReader { g in
                Color.clear.preference(key: NoteOriginKey.self, value: g.frame(in: .named(space)).origin)
            })
            .onPreferenceChange(NoteOriginKey.self) { if start == nil { origin = $0 } }
            .scaleEffect(start == nil ? 1 : 1.06)
            .shadow(color: .black.opacity(start == nil ? 0 : 0.3), radius: 8, y: 4)
            .offset(drag)
            .gesture(moveGesture)
            .zIndex(start == nil ? 0 : 1)
    }

    private func moved(_ t: CGSize) {
        if start == nil { start = origin }
        drag = t
    }

    private func dropped(_ t: CGSize) {
        if let s = start { onMove(CGPoint(x: s.x + t.width, y: s.y + t.height)) }
        start = nil
        drag = .zero
    }

    private var moveGesture: some Gesture {
        #if os(iOS)
        // Hold first, so a finger scrolling the chart over a note still scrolls.
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(space)))
            .onChanged { v in if case .second(true, let d?) = v { moved(d.translation) } }
            .onEnded { v in
                if case .second(true, let d?) = v { dropped(d.translation) } else { start = nil; drag = .zero }
            }
        #else
        DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
            .onChanged { moved($0.translation) }
            .onEnded { dropped($0.translation) }
        #endif
    }
}

private struct NoteOriginKey: PreferenceKey {
    static var defaultValue: CGPoint = .zero
    static func reduce(value: inout CGPoint, nextValue: () -> CGPoint) { value = nextValue() }
}

extension View {
    /// Draws the notes that were dragged somewhere, over this view, at their saved places (`space` names this view's
    /// coordinate space). Without `onMove` they're shown but can't be moved.
    func placedNotes(_ notes: [SongNote], size: CGFloat, space: String,
                     onTap: @escaping (SongNote) -> Void, onMove: ((SongNote, CGPoint) -> Void)?) -> some View {
        coordinateSpace(name: space)
            .overlay(alignment: .topLeading) {
                ForEach(notes.filter(\.isPlaced)) { n in
                    Group {
                        if let onMove {
                            MovableNote(note: n, size: size, space: space, onTap: { onTap(n) }, onMove: { onMove(n, $0) })
                        } else {
                            StickyNoteView(note: n, size: size) { onTap(n) }
                        }
                    }
                    .alignmentGuide(.leading) { _ in -CGFloat(n.x ?? 0) * size }
                    .alignmentGuide(.top) { _ in -CGFloat(n.y ?? 0) * size }
                }
            }
    }
}

/// Sheet for writing/editing a note.
@available(iOS 16, macOS 13, *)
struct NoteEditor: View {
    @State var note: SongNote
    let sectionName: String?
    let onSave: (SongNote) -> Void
    let onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section(sectionName.map { "Note on \($0)" } ?? "Note at the top of the song") {
                    TextEditor(text: $note.text)
                        .font(.custom("MarkerFelt-Wide", size: 20))
                        .frame(minHeight: 120)
                        .focused($focused)
                        .scrollContentBackground(.hidden)
                        .background(note.tint.color.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    Picker("Colour", selection: $note.tint) {
                        ForEach(SongNote.Tint.allCases, id: \.self) { t in
                            Text(t.rawValue.capitalized).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if note.isPlaced {
                        Button("Put back under the section name", systemImage: "arrow.down.to.line") {
                            note.x = nil; note.y = nil
                        }
                    }
                    if let onDelete {
                        Button("Delete note", role: .destructive) { onDelete(); dismiss() }
                    }
                } footer: {
                    #if os(iOS)
                    Text("To move a note anywhere on the chart, touch and hold it, then drag.")
                    #else
                    Text("To move a note anywhere on the chart, drag it.")
                    #endif
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Sticky note")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(note); dismiss() }
                        .disabled(note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}

// MARK: - Next up

/// Bottom strip in a set: the next song, its key/capo, and its opening chords.
struct NextUpBar: View {
    let position: Int           // 1-based position of the NEXT song
    let total: Int
    let next: RenderedSong
    let size: CGFloat
    let style: ChartStyle
    var onTap: () -> Void
    var onTransition: (() -> Void)? = nil
    /// The transition chosen into the next song, as the chords to play (capo shapes if there's a capo).
    var transition: String? = nil
    var transitionNote: String? = nil
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    /// iPhone: the song on one line and its key, capo, tempo and opening chords under it.
    private var stacked: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    /// First chords of the song in order (consecutive repeats kept, like a chart's intro), max 8.
    static func openingChords(_ song: ChordProSong, limit: Int = 8) -> [String] {
        var out: [String] = []
        for section in song.sections {
            for line in section.lines {
                guard case .lyrics(let segs) = line else { continue }
                for seg in segs {
                    guard let c = seg.chord, let f = c.first, "ABCDEFG".contains(f) else { continue }
                    out.append(c)
                    if out.count == limit { return out }
                }
            }
        }
        return out
    }

    var body: some View {
        let s = size * 0.8
        VStack(spacing: 0) {
            if let transition { transitionRow(transition, s: s) }
            mainRow(s: s)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "INTO NEXT | C | D/C | Bm7 | E7sus E7 |": tap to change it.
    private func transitionRow(_ bars: String, s: CGFloat) -> some View {
        Button { onTransition?() } label: {
            HStack(spacing: s * 0.8) {
                Text("INTO NEXT")
                    .font(ChartFonts.heading(s * 0.6))
                    .foregroundStyle(style.chord)
                    .padding(.horizontal, s * 0.4)
                    .padding(.vertical, s * 0.12)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(style.chord, lineWidth: 1.5))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: s * 0.7) {
                        ForEach(Array(bars.split(separator: " ").enumerated()), id: \.offset) { _, tok in
                            let t = String(tok)
                            if let f = t.first, "ABCDEFG".contains(f) {
                                ChordLabel.text(t, size: s, color: style.chord)
                            } else {
                                Text(t).font(ChartFonts.heading(s)).foregroundStyle(style.secondary)
                            }
                        }
                    }
                }
                if let transitionNote {
                    Text(transitionNote).font(ChartFonts.heading(s * 0.7)).foregroundStyle(.red).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, s * 1.2)
            .padding(.vertical, s * 0.4)
            .frame(maxWidth: .infinity)
            .background(style.background)
            .overlay(alignment: .top) { Rectangle().fill(style.secondary.opacity(0.4)).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .help("The transition into the next song (tap to change it)")
    }

    private func mainRow(s: CGFloat) -> some View {
        HStack(spacing: 0) {
        Button(action: onTap) {
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: s * 0.3) {
                        HStack(spacing: s * 0.6) {
                            nextTag(s: s)
                            title(s: s)
                            Spacer(minLength: 0)
                            count
                        }
                        HStack(spacing: s * 0.7) {
                            details(s: s)
                            Divider().frame(height: s * 1.1)
                            chords(s: s)
                        }
                    }
                } else {
                    HStack(spacing: s * 0.8) {
                        nextTag(s: s)
                        title(s: s)
                        details(s: s)
                        Divider().frame(height: s * 1.2)
                        chords(s: s)
                        Spacer(minLength: 0)
                        count
                    }
                }
            }
            .padding(.horizontal, s * 1.2)
            .padding(.vertical, s * 0.55)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.background)
            .overlay(alignment: .top) { Rectangle().fill(style.secondary.opacity(0.4)).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .help("Go to the next song")
        if let onTransition {
            Button(action: onTransition) {
                Image(systemName: "sparkles").font(.system(size: s)).foregroundStyle(style.chord)
                    .padding(.horizontal, s * 0.9).padding(.vertical, s * 0.55)
                    .frame(maxHeight: .infinity)
                    .background(style.background)
                    .overlay(alignment: .top) { Rectangle().fill(style.secondary.opacity(0.4)).frame(height: 1) }
            }
            .buttonStyle(.plain)
            .help(transition == nil ? "Choose a transition into the next song" : "Change the transition into the next song")
        }
        }
    }
}

extension NextUpBar {
    fileprivate func nextTag(s: CGFloat) -> some View {
        Text("NEXT")
            .font(ChartFonts.heading(s * 0.75))
            .foregroundStyle(style.background)
            .fixedSize()
            .padding(.horizontal, s * 0.4)
            .padding(.vertical, s * 0.15)
            .background(style.text, in: RoundedRectangle(cornerRadius: 4))
    }

    fileprivate func title(s: CGFloat) -> some View {
        Text("\(position). \(next.song.title)")
            .font(ChartFonts.heading(s))
            .foregroundStyle(style.text)
            .lineLimit(1)
            .layoutPriority(1)
    }

    @ViewBuilder fileprivate func details(s: CGFloat) -> some View {
        if let k = next.soundingKey {
            Text("Key \(k.description)").font(ChartFonts.heading(s * 0.9)).foregroundStyle(style.secondary).fixedSize()
        }
        if next.capo > 0 {
            Text("Capo \(next.capo)").font(ChartFonts.heading(s * 0.9)).foregroundStyle(.red).fixedSize()
        }
        if let bpm = next.tempo {
            Text("\(bpm) BPM").font(ChartFonts.heading(s * 0.9)).foregroundStyle(style.secondary).fixedSize()
        }
    }

    fileprivate func chords(s: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: s * 0.9) {
                ForEach(Array(Self.openingChords(next.song).enumerated()), id: \.offset) { _, c in
                    ChordLabel.text(c, size: s, color: style.chord)
                }
                Text("…").foregroundStyle(style.secondary)
            }
        }
    }

    fileprivate var count: some View {
        HStack(spacing: 6) {
            Text("\(position - 1)/\(total)").font(.caption.monospacedDigit()).foregroundStyle(style.secondary)
            Image(systemName: "chevron.right").foregroundStyle(style.secondary)
        }
        .fixedSize()
    }
}

// MARK: - Format tag

/// Small tag showing what kind of chart a song is.
struct FormatTag: View {
    let song: ChordProSong

    private var label: (text: String, color: Color, help: String) {
        switch song.source {
        case .songSelectChordPro, .otherChordPro:
            return ("ChordPro", .green, "ChordPro chart")
        case .onSongSongSelect:
            return ("SongSelect", .blue, "From OnSong's SongSelect integration, converted to a transposable chart")
        case .convertedPDF where song.meta["x_source"] == "ai":
            return ("AI", .purple, "Converted with AI – check it against the original")
        case .convertedPDF:
            return ("PDF", .secondary, "Converted from a SongSelect PDF – import its ChordPro file to upgrade")
        case .pdfDocument:
            return ((song.documentKind ?? "PDF") + " only", .orange, "Original document shown as-is – the key can't be changed")
        }
    }

    var body: some View {
        let l = label
        Text(l.text)
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(l.color == .secondary ? .secondary : .white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(l.color == .secondary ? Color.secondary.opacity(0.18) : l.color, in: RoundedRectangle(cornerRadius: 3))
            .help(l.help)
    }
}

// MARK: - Tempo & time signature

/// Edit BPM (with tap tempo), time signature, the song's own click and pad choices, its backing track and how long
/// its chart takes to autoscroll.
struct TempoEditor: View {
    @State var tempo: Int
    let chartTempo: Int?
    @State var time: String
    @State var audio: SongAudio
    /// Pad sounds on this device (built-in, then packs).
    let padSounds: [PadSound]
    @State var track: TrackOptions
    @State var trackURL: URL?
    @State var scrollSeconds: Int
    /// The scroll length shown is worked out (not set for this song): saved only if it's changed.
    let scrollWorkedOut: Bool
    /// Copies a chosen audio file in as the song's backing track; returns where it's kept.
    let attachTrack: (URL) throws -> URL
    let onRemoveTrack: () -> Void
    let onSave: (Int, String, SongAudio, TrackOptions, Int?) -> Void
    @State private var scrollChanged = false
    @State private var choosingTrack = false
    @State private var trackProblem: String?
    @Environment(\.dismiss) private var dismiss
    @State private var taps: [Date] = []

    static let signatures = ["2/4", "3/4", "4/4", "5/4", "6/4", "6/8", "7/8", "9/8", "12/8"]

    var body: some View {
        SheetNavigation {
            Form {
                Section(header: Text("Our tempo"),
                        footer: Text(chartTempo.map { "The chart says \($0) BPM. Your tempo is used everywhere in Cues; the chart is left unchanged." }
                                     ?? "This chart has no tempo; set the one you use.")) {
                    Stepper(value: $tempo, in: 0...300) {
                        Text(tempo > 0 ? "\(tempo) BPM" : "Not set").font(.title2.monospacedDigit())
                    }
                    if let chartTempo, chartTempo != tempo {
                        Button("Use chart tempo (\(chartTempo) BPM)") { tempo = chartTempo }
                    }
                    Button { tap() } label: {
                        Text(taps.count < 2 ? "Tap tempo (tap in time)" : "Tap tempo — \(tempo) BPM")
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .font(.headline)
                    }
                    .buttonStyle(.bordered)
                }
                Section(header: Text("Time signature")) {
                    Picker("Time signature", selection: $time) {
                        ForEach(Self.signatures, id: \.self) { Text($0).tag($0) }
                        if !Self.signatures.contains(time) { Text(time).tag(time) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Section(header: Text("Click & pad for this song"),
                        footer: Text("“As in Settings” follows Settings → Click, pad & tracks. A song's pad sound replaces the usual one while the song is open (it crossfades). Saved with the song, so every device follows it; a pad pack only plays on devices that have it.")) {
                    Picker("Click", selection: $audio.click) {
                        Text("As in Settings").tag(SongAudio.Choice.auto)
                        Text("Start when the song opens").tag(SongAudio.Choice.start)
                        Text("No click (stops it)").tag(SongAudio.Choice.stop)
                    }
                    Picker("Pad", selection: $audio.pad) {
                        Text("As in Settings").tag(SongAudio.Choice.auto)
                        Text("Start when the song opens").tag(SongAudio.Choice.start)
                        Text("No pad (stops it)").tag(SongAudio.Choice.stop)
                    }
                    Picker("Pad sound", selection: $audio.padSound) {
                        Text("Usual sound").tag(String?.none)
                        ForEach(padSounds) { Text($0.title).tag(Optional($0.raw)) }
                        if let raw = audio.padSound, !padSounds.contains(where: { $0.raw == raw }) {
                            Text(PadSound(raw: raw).title + " (not on this device)").tag(Optional(raw))
                        }
                    }
                }
                TrackOptionsSection(trackURL: trackURL, options: $track, onChoose: { choosingTrack = true },
                                    onRemove: { onRemoveTrack(); trackURL = nil })
                if let trackProblem { Text(trackProblem).foregroundStyle(.red) }
                Section {
                    Stepper(value: Binding(get: { scrollSeconds }, set: { scrollSeconds = $0; scrollChanged = true }),
                            in: 15...1800, step: 5) {
                        LabeledContent("Song length", value: BackingTrack.time(Double(scrollSeconds))
                                       + (scrollWorkedOut && !scrollChanged ? " (worked out)" : ""))
                    }
                } header: {
                    Text("Length")
                } footer: {
                    Text("Used for set times and autoscroll (the scroll button takes this long from the top of the chart to the bottom). Unless you set it, it's the chart's {duration}, else its backing track's length, else 3½ minutes. Faster and Slower on the scroll button change it too.")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Tempo, click & track")
            .fileImporter(isPresented: $choosingTrack, allowedContentTypes: PracticeFiles.audioTypes) { result in
                guard case .success(let url) = result else { return }
                do { trackURL = try attachTrack(url); trackProblem = nil }
                catch { trackProblem = "Couldn't add the backing track: \(error.localizedDescription)" }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(tempo, time, audio, track, scrollWorkedOut && !scrollChanged ? nil : scrollSeconds)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 580, minHeight: 480)
        #endif
    }

    /// Average of the last few tap intervals; restarts after a 2-second pause.
    private func tap() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 2 { taps = [] }
        taps.append(now)
        taps = Array(taps.suffix(8))
        guard taps.count >= 2 else { return }
        let intervals = zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
        tempo = Int((60 / (intervals.reduce(0, +) / Double(intervals.count))).rounded())
    }
}

// MARK: - Google Drive settings

/// Sign in / status / sync now. Used in Settings and in the band viewer.
struct GoogleDriveSection: View {
    @EnvironmentObject var googleAuth: GoogleAuth
    @EnvironmentObject var drive: GoogleDriveSync
    @EnvironmentObject var library: SongLibrary
    @State private var signInError: String?

    var body: some View {
        Section(header: Text("Google Drive"),
                footer: Text("Keeps your library (songs, original PDFs, set lists, notes, keys) in “Cues Library” (“StageCharts Library” if you set it up before the app was called Cues) in your Google Drive and syncs it with every device signed in to the same account. StageCharts can only see files it created.")) {
            if !googleAuth.isConfigured {
                Text("Google sign-in isn't set up in this build yet.").foregroundColor(.secondary)
            } else if !googleAuth.isSignedIn {
                Button("Sign in with Google") {
                    Task {
                        do { try await googleAuth.signIn(); signInError = nil; await drive.syncNow() }
                        catch { signInError = error.localizedDescription }
                    }
                }
            } else {
                HStack {
                    Text(googleAuth.email ?? "Signed in")
                    Spacer()
                    Text(drive.isSyncing ? "Syncing…" : drive.status).foregroundColor(.secondary).font(.callout)
                }
                if let last = drive.lastSync {
                    Text("Last synced \(last.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundColor(.secondary)
                }
                Button("Sync now") { Task { await drive.syncNow() } }.disabled(drive.isSyncing)
                if library.usesCustomFolder {
                    Button("Keep the library on this device (recommended with Google sign-in)") { library.moveToDeviceStorage() }
                }
                Button("Sign out of Google", role: .destructive) { googleAuth.signOut() }
            }
            if let e = signInError ?? drive.lastError { Text(e).foregroundColor(.red).font(.caption) }
        }
    }
}
