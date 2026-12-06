import SwiftUI
import ChordProKit

/// Wraps a chord on the chart so tapping it shows how to play it (guitar or piano).
struct ChordTapTarget<Label: View>: View {
    let chord: String
    @ViewBuilder let label: () -> Label
    @AppStorage("chordTapHelp") private var enabled = true
    @State private var showing = false

    var body: some View {
        if enabled, ChordSpelling.parse(chord) != nil {
            label()
                .contentShape(Rectangle())
                .onTapGesture { showing = true }
                .popover(isPresented: $showing) {
                    ChordHelpView(chord: chord)
                        .modifier(CompactSheet())
                }
        } else {
            label()
        }
    }
}

/// On iPhone the popover becomes a half-height sheet.
private struct CompactSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, macOS 13.3, *) {
            content.presentationDetents([.medium, .large]).presentationCompactAdaptation(.sheet)
        } else {
            content
        }
    }
}

/// The song's own guitar tuning ({tuning: DADGAD} in its ChordPro), set by the song view.
private struct SongTuningKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var songTuning: String? {
        get { self[SongTuningKey.self] }
        set { self[SongTuningKey.self] = newValue }
    }
    /// The capo the chart is showing shapes for (0 = none), set by the song view.
    var songCapo: Int {
        get { self[SongCapoKey.self] }
        set { self[SongCapoKey.self] = newValue }
    }
}
private struct SongCapoKey: EnvironmentKey { static let defaultValue = 0 }

/// Settings → Chart: the guitar tuning chord boxes use unless a song says otherwise.
enum TuningSetting {
    static let key = "guitarTuning"
    static func resolve(song: String?, setting: String) -> (GuitarTuning, fromSong: Bool) {
        if let s = song, let t = GuitarTuning.parse(s) { return (t, true) }
        return (GuitarTuning.parse(setting) ?? .standard, false)
    }
}

enum ChordInstrument: String, CaseIterable, Identifiable {
    case guitar, piano
    var id: String { rawValue }
    var title: String { self == .guitar ? "Guitar" : "Piano" }
}

/// The chord's notes and how to play them.
struct ChordHelpView: View {
    let chord: String
    @AppStorage("chordHelpInstrument") private var instrumentRaw = ChordInstrument.guitar.rawValue
    @State private var shape = 0
    @State private var fingerings: [GuitarFingering] = []
    @AppStorage(TuningSetting.key) private var tuningSetting = GuitarTuning.standard.name
    @Environment(\.songTuning) private var songTuning
    @Environment(\.songCapo) private var capo
    private var tuning: (GuitarTuning, fromSong: Bool) { TuningSetting.resolve(song: songTuning, setting: tuningSetting) }

    private var spelling: ChordSpelling? { ChordSpelling.parse(chord) }
    private var instrument: ChordInstrument { ChordInstrument(rawValue: instrumentRaw) ?? .guitar }

    var body: some View {
        // On iPhone it's a half-height sheet: when the chord is taller than that, scroll from the top instead of
        // centring it and cutting off the chord name. In a popover (iPad, Mac) it fits and keeps its natural size.
        Group {
            if #available(iOS 16, macOS 13, *) {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
            } else {
                ScrollView { content }
            }
        }
        .task(id: "\(chord)|\(tuning.0.spelled)") {
            shape = 0
            if let s = spelling { fingerings = Guitar.fingerings(for: s, tuning: tuning.0) }
        }
    }

    private var content: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                ChordLabel.text(chord, size: 30, color: .primary)
                Spacer()
                if let s = spelling {
                    Text(s.noteNames.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
            }
            Picker("Instrument", selection: $instrumentRaw) {
                ForEach(ChordInstrument.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let s = spelling {
                switch instrument {
                case .guitar: guitar
                case .piano: PianoDiagram(notes: Piano.notes(for: s), spelling: s).frame(height: 130)
                }
                if capo > 0 { capoNote }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)          // clear of the sheet's grab handle
        .padding(.bottom, 20)
        .frame(minWidth: 300, idealWidth: 340, maxWidth: 420)
    }

    /// With a capo on, the chart shows shapes: say so, and what the chord sounds as.
    private var capoNote: some View {
        let sounds = Transposer.transposeChord(chord, by: capo, preferFlats: chord.dropFirst().first == "b")
        let what = instrument == .guitar
            ? "Capo \(capo): this is the shape you play, with frets counted from the capo. It isn't adjusted for the capo."
            : "Capo \(capo): these are the notes of the shape on the chart, not adjusted for the capo."
        return Label {
            Text(what + (sounds.map { " It sounds as \($0)." } ?? ""))
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.callout)
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var tuningRow: some View {
        let (t, fromSong) = tuning
        HStack {
            if fromSong {
                Text("Tuning: \(t.name == t.spelled ? t.name : "\(t.name) (\(t.spelled))") · from this song")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Picker("Tuning", selection: $tuningSetting) {
                    ForEach(GuitarTuning.presets) { p in
                        Text(p.isStandard ? p.name : (p.name == p.spelled ? p.name : "\(p.name) (\(p.spelled))")).tag(p.name)
                    }
                    if !GuitarTuning.presets.contains(where: { $0.name == t.name }) { Text(t.name).tag(tuningSetting) }
                }
                .fixedSize()
            }
            Spacer()
        }
    }

    @ViewBuilder private var guitar: some View {
        tuningRow
        if fingerings.isEmpty {
            Text("No guitar shape found for this chord.").foregroundStyle(.secondary).frame(height: 220)
        } else {
            let f = fingerings[min(shape, fingerings.count - 1)]
            VStack(spacing: 8) {
                GuitarDiagram(fingering: f, stringNames: tuning.0.isStandard ? nil : tuning.0.stringNames)
                    .frame(width: 200, height: tuning.0.isStandard ? 230 : 250)
                HStack {
                    Button { shape = (shape + fingerings.count - 1) % fingerings.count } label: {
                        Image(systemName: "chevron.left")
                    }
                    Text("Shape \(shape + 1) of \(fingerings.count)").font(.callout.monospacedDigit())
                        .frame(minWidth: 110)
                    Button { shape = (shape + 1) % fingerings.count } label: {
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(.bordered)
                Text(f.tab.map(String.init).joined(separator: " ").uppercased())
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
    }
}

/// A chord box: strings low E (left) to high E (right), the nut or a fret number, dots, barre, x/o markers.
struct GuitarDiagram: View {
    let fingering: GuitarFingering
    /// Open-string names shown under the strings (for non-standard tunings).
    var stringNames: [String]? = nil
    private let fretsShown = 5

    var body: some View {
        Canvas { ctx, size in
            let f = fingering.frets
            let top: CGFloat = 30, left: CGFloat = 34, right: CGFloat = 14, bottom: CGFloat = stringNames == nil ? 6 : 26
            let w = size.width - left - right, h = size.height - top - bottom
            let sx = w / 5, fy = h / CGFloat(fretsShown)
            let first = fingering.highestFret <= fretsShown ? 1 : fingering.lowestFret
            let line = GraphicsContext.Shading.color(.primary)

            // Strings and frets
            for s in 0..<6 {
                var p = Path(); p.move(to: .init(x: left + CGFloat(s) * sx, y: top)); p.addLine(to: .init(x: left + CGFloat(s) * sx, y: top + h))
                ctx.stroke(p, with: line, lineWidth: 1)
            }
            for i in 0...fretsShown {
                var p = Path(); let y = top + CGFloat(i) * fy
                p.move(to: .init(x: left, y: y)); p.addLine(to: .init(x: left + w, y: y))
                ctx.stroke(p, with: line, lineWidth: i == 0 && first == 1 ? 5 : 1)
            }
            if let names = stringNames {
                for (s, n) in names.prefix(6).enumerated() {
                    ctx.draw(Text(n).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary),
                             at: .init(x: left + CGFloat(s) * sx, y: top + h + 14))
                }
            }
            if first > 1 {
                ctx.draw(Text("\(first)fr").font(.system(size: 13, weight: .semibold)),
                         at: .init(x: left - 18, y: top + fy / 2))
            }
            // x / o above the nut
            for s in 0..<6 where f[s] <= 0 {
                ctx.draw(Text(f[s] < 0 ? "×" : "○").font(.system(size: 15, weight: .medium)),
                         at: .init(x: left + CGFloat(s) * sx, y: top - 13))
            }
            let dot = min(sx, fy) * 0.62
            func center(_ s: Int, _ fret: Int) -> CGPoint {
                .init(x: left + CGFloat(s) * sx, y: top + (CGFloat(fret - first) + 0.5) * fy)
            }
            if let b = fingering.barre {
                let a = center(b.from, b.fret), z = center(b.to, b.fret)
                let r = CGRect(x: a.x - dot / 2, y: a.y - dot / 2, width: z.x - a.x + dot, height: dot)
                ctx.fill(Path(roundedRect: r, cornerRadius: dot / 2), with: .color(.accentColor))
            }
            for s in 0..<6 where f[s] > 0 && !(fingering.barre.map { $0.fret == f[s] && (s >= $0.from && s <= $0.to) } ?? false) {
                let c = center(s, f[s])
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - dot / 2, y: c.y - dot / 2, width: dot, height: dot)),
                         with: .color(.accentColor))
            }
        }
        .accessibilityLabel("Guitar chord \(fingering.tab)")
    }
}

/// A keyboard spanning the chord's notes with the chord tones highlighted and named.
struct PianoDiagram: View {
    let notes: [Int]          // MIDI note numbers
    let spelling: ChordSpelling

    var body: some View {
        Canvas { ctx, size in
            let lo = ((notes.min() ?? 60) / 12) * 12            // C below the lowest note
            let hi = max(((notes.max() ?? 60) / 12) * 12 + 11, lo + 23)   // at least two octaves
            let whites = (lo...hi).filter { !Self.isBlack($0) }
            let ww = size.width / CGFloat(whites.count), hgt = size.height
            let on = Set(notes)
            var xOf: [Int: CGFloat] = [:]
            for (i, n) in whites.enumerated() {
                let r = CGRect(x: CGFloat(i) * ww, y: 0, width: ww, height: hgt)
                xOf[n] = r.minX
                ctx.fill(Path(r), with: .color(on.contains(n) ? .accentColor : .white))
                ctx.stroke(Path(r), with: .color(.gray), lineWidth: 1)
                if on.contains(n) {
                    ctx.draw(Text(spelling.name(n % 12)).font(.system(size: 12, weight: .bold)).foregroundColor(.white),
                             at: .init(x: r.midX, y: hgt - 14))
                }
                if n % 12 == 0 {
                    ctx.draw(Text("C\(n / 12 - 1)").font(.system(size: 9)).foregroundColor(.gray),
                             at: .init(x: r.midX, y: hgt * 0.62))
                }
            }
            for n in lo...hi where Self.isBlack(n) {
                guard let x = xOf[n - 1] else { continue }
                let bw = ww * 0.62
                let r = CGRect(x: x + ww - bw / 2, y: 0, width: bw, height: hgt * 0.6)
                ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(on.contains(n) ? .accentColor : .black))
                if on.contains(n) {
                    ctx.draw(Text(spelling.name(n % 12)).font(.system(size: 10, weight: .bold)).foregroundColor(.white),
                             at: .init(x: r.midX, y: r.maxY - 11))
                }
            }
        }
        .accessibilityLabel("Piano notes " + spelling.noteNames.joined(separator: ", "))
    }

    static func isBlack(_ n: Int) -> Bool { [1, 3, 6, 8, 10].contains(n % 12) }
}
