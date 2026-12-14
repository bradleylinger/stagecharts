import SwiftUI
import ChordProKit
#if os(iOS)
import UIKit
#endif

// MARK: - What's on stage

/// The live chart (Perform, not a preview): the song, its key and capo there, the section being played, and how far
/// down the chart is. The stage display (TV, projector, floor monitor) and the web viewer for bandmates follow it.
@MainActor
final class OnStage: ObservableObject {
    static let shared = OnStage()
    /// The library, for the stage display's own windows (they're made outside the app's view tree on iPad).
    weak var library: SongLibrary?

    @Published private(set) var songID: String?
    @Published private(set) var semitones = 0
    @Published private(set) var capo = 0
    @Published private(set) var setID: UUID?
    @Published private(set) var itemID: UUID?
    /// The section being played (index into the chart's sections); nil before the first one.
    @Published private(set) var section: Int?
    /// How far down the chart is scrolled, 0…1.
    @Published private(set) var scroll: Double = 0
    /// Bumps whenever the song or its key changes (the web viewer reloads the chart on it).
    @Published private(set) var revision = 0

    func show(songID: String, semitones: Int, capo: Int, setID: UUID?, itemID: UUID?) {
        let changed = songID != self.songID
        guard changed || semitones != self.semitones || capo != self.capo || setID != self.setID || itemID != self.itemID else { return }
        self.songID = songID; self.semitones = semitones; self.capo = capo; self.setID = setID; self.itemID = itemID
        if changed { section = nil; scroll = 0 }
        revision += 1
    }

    func scrolled(_ fraction: Double, section: Int?) {
        let f = min(1, max(0, fraction))
        if abs(f - scroll) > 0.0005 { scroll = f }
        if let section, section != self.section { self.section = section }
    }

    func sectionChanged(_ index: Int) { if index != section { section = index } }

    /// The song on stage, from the library.
    var file: SongFile? { library?.song(id: songID) }

    /// The chart in the key the band hears (the stage display and web viewer don't apply a capo unless asked).
    func chart(capo: Int = 0) -> ChordProSong? {
        guard let f = file else { return nil }
        let shift = semitones - capo
        guard shift % 12 != 0, f.song.source.isTransposable else { return f.song }
        let key = f.song.key?.transposed(by: shift)
        return ChordProSong(Transposer.transpose(chordPro: f.raw, by: shift, preferFlats: key?.prefersFlats))
    }

    /// A section's words only (no chords, no bar lines or notes), for the room.
    static func lyrics(of section: SongSection) -> String {
        var lines: [String] = []
        for line in section.lines {
            switch line {
            case .lyrics(let segs):
                if SectionView.isBarLine(segs) { continue }
                let words = ChordProHTML.joinSyllables(segs.map(\.lyric).joined())
                if !words.isEmpty { lines.append(words) }
            case .blank: if lines.last?.isEmpty == false { lines.append("") }
            case .comment, .label: break
            }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Settings

enum StageDisplayMode: String, CaseIterable, Identifiable {
    case lyrics, chart, blank, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .lyrics: return "Lyrics for the room"
        case .chart: return "Chart for the band (teleprompter)"
        case .blank: return "Blank (black)"
        case .off: return "Off (the screen shows a copy of this one)"
        }
    }

    static var current: StageDisplayMode {
        StageDisplayMode(rawValue: UserDefaults.standard.string(forKey: StageDisplayKeys.mode) ?? "") ?? .lyrics
    }

    /// The choices offered: Off is for iPhone / iPad, where a connected screen otherwise always gets the stage
    /// display (on a Mac it's a window you open or close).
    static var choices: [StageDisplayMode] {
        #if os(iOS)
        return allCases
        #else
        return [.lyrics, .chart, .blank]
        #endif
    }
}

enum StageDisplayKeys {
    static let mode = "stageDisplayMode"
    static let chords = "stageDisplayChords"
    static let scale = "stageDisplayScale"
    static let mirror = "stageDisplayMirror"
    static let titleCard = "stageDisplayTitleCard"
}

// MARK: - The display

/// What a TV, projector or floor monitor shows: the section being sung in big words, or the whole chart scrolled
/// along with the iPad (a teleprompter), or nothing.
struct StageDisplayView: View {
    @ObservedObject var stage = OnStage.shared
    @AppStorage(StageDisplayKeys.mode) private var modeRaw = StageDisplayMode.lyrics.rawValue
    @AppStorage(StageDisplayKeys.chords) private var chords = true
    @AppStorage(StageDisplayKeys.scale) private var scale = 1.0
    @AppStorage(StageDisplayKeys.mirror) private var mirror = false
    @AppStorage(StageDisplayKeys.titleCard) private var titleCard = true
    /// Settings shows a small copy: it's drawn as if it were a 1920-point-wide screen, then shrunk.
    var preview = false

    private var mode: StageDisplayMode { StageDisplayMode(rawValue: modeRaw) ?? .lyrics }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                switch mode {
                case .blank, .off: EmptyView()
                case .lyrics: lyrics(geo.size)
                case .chart:
                    if #available(iOS 18, macOS 15, *) {
                        ChartPrompter(stage: stage, chords: chords, size: max(18, geo.size.width / 40) * scale)
                    } else {
                        lyrics(geo.size)
                    }
                }
            }
            .scaleEffect(x: mirror ? -1 : 1, y: 1)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func lyrics(_ size: CGSize) -> some View {
        let song = stage.chart()
        if let song, let i = stage.section, song.sections.indices.contains(i) {
            let words = OnStage.lyrics(of: song.sections[i])
            Text(words)
                .font(.system(size: max(24, size.width / 18) * scale, weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .minimumScaleFactor(0.2)
                .padding(size.width * 0.05)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id("\(stage.songID ?? "")-\(i)")
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: i)
        } else if let song, titleCard {
            VStack(spacing: size.width * 0.015) {
                Text(song.title).font(.system(size: max(28, size.width / 16) * scale, weight: .bold))
                if !song.artists.isEmpty { Text(song.artists.joined(separator: ", ")).font(.system(size: max(16, size.width / 40) * scale)).foregroundStyle(.white.opacity(0.7)) }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .minimumScaleFactor(0.3)
            .padding(size.width * 0.05)
        }
    }
}

/// The whole chart, large, white on black, scrolled to match the iPad.
@available(iOS 18, macOS 15, *)
private struct ChartPrompter: View {
    @ObservedObject var stage: OnStage
    let chords: Bool
    let size: CGFloat
    @State private var position = ScrollPosition(edge: .top)
    @State private var maxOffset: CGFloat = 0

    var body: some View {
        if let song = stage.chart() {
            ScrollView {
                VStack(alignment: .leading, spacing: size * 1.2) {
                    Text(song.title).font(.system(size: size * 1.5, weight: .bold)).foregroundStyle(.white)
                    ForEach(song.sections) { section in
                        if chords {
                            SectionView(section: section, size: size, style: .stage)
                        } else {
                            VStack(alignment: .leading, spacing: size * 0.3) {
                                if let l = section.label {
                                    Text(l.uppercased()).font(.system(size: size * 0.8, weight: .heavy)).foregroundStyle(.white.opacity(0.6))
                                }
                                Text(OnStage.lyrics(of: section)).font(.system(size: size * 1.15, weight: .medium)).foregroundStyle(.white)
                            }
                        }
                    }
                    Color.clear.frame(height: size * 4)
                }
                .padding(size)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { g in max(0, g.contentSize.height - g.containerSize.height) } action: { _, m in maxOffset = m }
            .onChange(of: stage.scroll) { _, f in
                withAnimation(.linear(duration: 0.12)) { position.scrollTo(y: maxOffset * f) }
            }
            .onChange(of: stage.revision) { position.scrollTo(edge: .top) }
        }
    }
}

// MARK: - TV / projector (iPad, iPhone) and a window (Mac)

#if os(iOS)
/// A second screen (HDMI, USB-C, or AirPlay to an Apple TV): shows the stage display instead of a copy of the iPad.
/// Stage display set to Off: no window on that screen, so it goes back to showing a copy of the iPad.
final class StageDisplaySceneDelegate: NSObject, UIWindowSceneDelegate {
    var window: UIWindow?
    private weak var screen: UIWindowScene?
    private var watching: NSObjectProtocol?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        screen = scene
        // Turned on or off while the screen is connected (Settings or the Display menu).
        watching = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        apply()
        Task { @MainActor in StageScreens.shared.connected += 1 }
    }

    private func apply() {
        let on = StageDisplayMode.current != .off
        if on, window == nil, let screen {
            let w = UIWindow(windowScene: screen)
            w.rootViewController = UIHostingController(rootView: StageDisplayView())
            w.isHidden = false
            window = w
        } else if !on, let w = window {
            w.isHidden = true
            window = nil
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let watching { NotificationCenter.default.removeObserver(watching) }
        watching = nil
        window = nil
        Task { @MainActor in StageScreens.shared.connected = max(0, StageScreens.shared.connected - 1) }
    }
}

#endif

/// Whether a second screen is showing the stage display.
@MainActor
final class StageScreens: ObservableObject {
    static let shared = StageScreens()
    @Published var connected = 0
}

// MARK: - Settings → Stage display

@available(iOS 18, macOS 14, *)
struct StageDisplaySettingsSections: View {
    @ObservedObject private var screens = StageScreens.shared
    @AppStorage(StageDisplayKeys.mode) private var modeRaw = StageDisplayMode.lyrics.rawValue
    @AppStorage(StageDisplayKeys.chords) private var chords = true
    @AppStorage(StageDisplayKeys.scale) private var scale = 1.0
    @AppStorage(StageDisplayKeys.mirror) private var mirror = false
    @AppStorage(StageDisplayKeys.titleCard) private var titleCard = true
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        Section {
            #if os(iOS)
            LabeledContent("Second screen", value: screens.connected == 0 ? "None connected"
                           : modeRaw == StageDisplayMode.off.rawValue ? "Connected — showing a copy of this screen" : "Connected — showing the stage display")
            #else
            Button("Open the stage display window", systemImage: "rectangle.on.rectangle") { openWindow(id: "stage-display") }
            #endif
            Picker("Shows", selection: $modeRaw) {
                ForEach(StageDisplayMode.choices) { Text($0.title).tag($0.rawValue) }
            }
            if modeRaw == StageDisplayMode.chart.rawValue {
                Toggle("Chords", isOn: $chords)
            }
            if modeRaw == StageDisplayMode.lyrics.rawValue {
                Toggle("Song title before the first section", isOn: $titleCard)
            }
            LabeledContent("Text size") {
                Slider(value: $scale, in: 0.5...2)
            }
            Toggle("Mirror (for a teleprompter's glass)", isOn: $mirror)
        } header: {
            Text("Stage display")
        } footer: {
            #if os(iOS)
            Text("Connect a TV, projector or floor monitor (HDMI or USB-C adapter, or AirPlay to an Apple TV with Screen Mirroring): instead of a copy of the iPad it shows the song on stage. Choose Off to have it show a copy of the iPad instead. Lyrics for the room shows the section being sung in big words: it follows Next / Previous section (a pedal or MIDI) and, as you scroll, the section near the top of the chart. Chart for the band shows the whole chart scrolled along with yours, for a stage monitor or teleprompter. No ProPresenter needed.")
            #else
            Text("Opens a window to drag onto a projector, TV or second display and make full screen (green button). Lyrics for the room shows the section being sung in big words: it follows Next / Previous section (a pedal or MIDI) and, as you scroll, the section near the top of the chart. Chart for the band shows the whole chart scrolled along with yours, for a stage monitor or teleprompter. No ProPresenter needed.")
            #endif
        }
        Section("Preview") {
            StageDisplayView(preview: true)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: 480)
        }
    }
}
