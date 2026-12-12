import SwiftUI
import ChordProKit
#if os(macOS)
import Sparkle

/// Sparkle auto-updater (Mac only): checks the GitHub releases appcast daily.
/// Development builds (Debug, numbered 1.0.0 / 1) never start it: the public release would otherwise
/// install itself over the build being tested.
final class AppUpdater {
    #if DEBUG
    let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    #else
    let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif
}
#endif

@main
struct StageChartsApp: App {
    @StateObject private var library: SongLibrary
    @StateObject private var googleAuth: GoogleAuth
    @StateObject private var drive: GoogleDriveSync
    @StateObject private var importer: AutoImporter
    @StateObject private var pcoAuth: PlanningCenterAuth
    @StateObject private var pco: PlanningCenterSync

    init() {
        AccountStore.shared.start()        // Clerk, when accounts are set up in this build
        let lib = SongLibrary(), auth = GoogleAuth(), pAuth = PlanningCenterAuth()
        OnStage.shared.library = lib
        let m = MIDIController(), b = BandSync()
        _midi = StateObject(wrappedValue: m)
        _band = StateObject(wrappedValue: b)
        if #available(iOS 18, macOS 14, *) {
            let session = PerformSession(library: lib, midi: m, band: b)
            _sessionBox = StateObject(wrappedValue: SessionBox(session))
            // The mix assistant follows who leads the song on stage (here, or the leader's song when following).
            StreamAssistant.shared.leadForCurrentSong = { [weak session] in session?.currentLeadVocal }
            StreamAssistant.shared.speakersNow = { [weak session] in session?.currentSpeakers ?? [] }
        } else {
            _sessionBox = StateObject(wrappedValue: SessionBox(nil))
        }
        _pcoAuth = StateObject(wrappedValue: pAuth)
        _pco = StateObject(wrappedValue: PlanningCenterSync(auth: pAuth, library: lib))
        _library = StateObject(wrappedValue: lib)
        _googleAuth = StateObject(wrappedValue: auth)
        _drive = StateObject(wrappedValue: GoogleDriveSync(auth: auth, library: lib))
        _importer = StateObject(wrappedValue: AutoImporter(library: lib))
    }
    @StateObject private var midi: MIDIController
    @StateObject private var band: BandSync
    /// What's on stage (iPadOS 18+ / macOS 14+), kept for the whole app rather than one screen.
    @StateObject private var sessionBox: SessionBox
    @StateObject private var workspace = WorkspaceModel()
    #if os(macOS)
    private let updater = AppUpdater()
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("chartStyle") private var styleRaw = ChartStyle.classic.rawValue

    var body: some Scene {
        WindowGroup {
            root
                .environmentObject(library)
                .environmentObject(midi)
                .environmentObject(band)
                .environmentObject(googleAuth)
                .environmentObject(drive)
                .environmentObject(importer)
                .environmentObject(pcoAuth)
                .environmentObject(pco)
                #if os(iOS)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }   // keep screen on stage
                #endif
                #if os(macOS)
                .overlay(alignment: .top) { OSUpdateBanner() }
                #endif
                .task { await OSUpdates.shared.refresh() }
                .preferredColorScheme((ChartStyle(rawValue: styleRaw) ?? .classic).colorScheme)
                .onAppear { wireLearning(); exportForTesting() }
                #if os(macOS)
                .onAppear { LiveControl.shared.attach(midi: midi, library: library) }
                #elseif DEBUG
                .onAppear {   // testing: -liveControlTest turns on full live control in the simulator (Mac only otherwise)
                    if CommandLine.arguments.contains("-liveControlTest") { LiveControl.shared.mode = .full; LiveControl.shared.attach(midi: midi, library: library) }
                }
                #endif
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])   // open files in this window
                #if os(iOS)
                // A Bluetooth MIDI pedal that drops out mid-set says so (and is looked for again).
                .onReceive(midi.$sourceNames) { BluetoothPedals.shared.sourcesChanged($0) }
                .overlay(alignment: .top) {
                    VStack(spacing: 6) { BluetoothPedalBanner(midi: midi); OSUpdateBanner() }
                }
                .onAppear { BluetoothPedals.shared.lookForMissing() }
                #endif
                .onChange(of: scenePhase) { phase in
                    guard phase == .active else { return }
                    if library.usesCustomFolder { library.reloadAll() }   // pick up synced changes
                    else { library.reloadIfChangedOnDisk() }               // e.g. Claude changed it through the MCP server
                    LibraryBackups.shared.dailyIfNeeded()
                    WebViewer.shared.startIfEnabled()
                    importSharedCharts()
                    drive.scheduleSync(after: 0)
                    Task { await pco.syncAll() }
                    Task { await TicketStore.shared.refreshIfDue() }
                    Task { await AccountStore.shared.refresh() }
                }
                .onAppear {
                    LibraryBackups.shared.attach(library)
                    LibraryBackups.shared.dailyIfNeeded()
                    WebViewer.shared.startIfEnabled()
                    importSharedCharts()
                    drive.scheduleSync(after: 0); Task { await pco.syncAll() }
                }
                #if DEBUG
                .task {
                    if CommandLine.arguments.contains("-assistantRoomTest") {
                        try? await Task.sleep(nanoseconds: 3_000_000_000); await StreamAssistant.shared.roomSelfTest()
                    }
                    if CommandLine.arguments.contains("-assistantSelfTest") {
                        try? await Task.sleep(nanoseconds: 3_000_000_000); await StreamAssistant.shared.selfTest()
                    }
                }
                .task {   // -stageDemo: the stage display's preview shows the first set's first song, section 1
                    guard CommandLine.arguments.contains("-stageDemo"), let set = library.setLists.first,
                          let item = set.items.first(where: { !$0.isMoment }) else { return }
                    OnStage.shared.show(songID: item.songID, semitones: 0, capo: 0, setID: set.id, itemID: item.id)
                    OnStage.shared.sectionChanged(0)
                }
                .task { if CommandLine.arguments.contains("-accountTest") { try? await Task.sleep(nanoseconds: 1_000_000_000); await AccountStore.shared.selfTest() } }
                .task { if CommandLine.arguments.contains("-feedbackTest") { try? await Task.sleep(nanoseconds: 1_000_000_000); await TicketStore.shared.selfTest(library: library, midi: midi) } }
                .task { if CommandLine.arguments.contains("-safetySelfTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await SafetySelfTest.run(library: library, midi: midi) } }
                .task { if CommandLine.arguments.contains("-pcoSelfTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await pco.selfTest() } }
                .task { if CommandLine.arguments.contains("-proPresenterTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await ProPresenterStore.shared.selfTest(midi: midi) } }
                .task { if CommandLine.arguments.contains("-proPresenterLeadTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await ProPresenterFollow.shared.leadSelfTest() } }
                .task { if CommandLine.arguments.contains("-proPresenterFollowTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await ProPresenterFollow.shared.selfTest() } }
                .task { if CommandLine.arguments.contains("-typeTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await MixerRemote.shared.typeTest(midi: midi) } }
                .task { if CommandLine.arguments.contains("-conflictTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await MixerRemote.shared.conflictTest(midi: midi) } }
                .task { if CommandLine.arguments.contains("-reconnectTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await MixerRemote.shared.reconnectTest(midi: midi) } }
                .task { if CommandLine.arguments.contains("-footswitchTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await MixerRemote.shared.selfTest(midi: midi) } }
                .task { if CommandLine.arguments.contains("-switcherRuleTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await SwitcherStore.shared.ruleTest(midi: midi) } }
                .task { if CommandLine.arguments.contains("-switcherSelfTest") { try? await Task.sleep(nanoseconds: 2_000_000_000); await SwitcherStore.shared.selfTest() } }
                #endif
        }
        #if os(macOS)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.controller.checkForUpdates(nil) }
            }
            CommandGroup(after: .importExport) {
                ForEach(Migrations.all, id: \.id) { m in
                    Button("Move from \(m.name)…") { workspace.migration = MigrationRequest(source: m.id) }
                }
            }
        }
        #endif
        #if os(macOS)
        Window("Mixer", id: "mixer") {
            MixerPanel(showsDone: false)
        }
        Window("Stage display", id: "stage-display") {
            StageDisplayView()
        }
        .defaultSize(width: 1280, height: 720)
        .defaultSize(width: 900, height: 520)
        Window("Video switchers", id: "switcher") {
            SwitcherPanel(showsDone: false)
        }
        .defaultSize(width: 760, height: 600)
        Settings {          // ⌘, on the Mac
            SettingsView(showsDoneButton: false)
                .onAppear { exportForTesting() }      // dev hooks also run if only Settings reopens
                .environmentObject(library)
                .environmentObject(googleAuth)
                .environmentObject(drive)
                .environmentObject(importer)
                .environmentObject(pcoAuth)
                .environmentObject(pco)
                .environmentObject(midi)
                .environmentObject(band)
                .preferredColorScheme((ChartStyle(rawValue: styleRaw) ?? .classic).colorScheme)
        }
        #endif
    }

    /// Full app on iPadOS 18+ / macOS; the band viewer on older iPads (or when chosen in Settings).
    @ViewBuilder private var root: some View {
        #if DEBUG
        // -demoChord G/B: only the chord popover's content (for simulator screenshots)
        if let i = CommandLine.arguments.firstIndex(of: "-demoChord"), i + 1 < CommandLine.arguments.count {
            ChordHelpView(chord: CommandLine.arguments[i + 1]).frame(width: 360).border(.gray)
        } else { normalRoot }
        #else
        normalRoot
        #endif
    }
    @ViewBuilder private var normalRoot: some View {
        if #available(iOS 18, macOS 14, *), !UserDefaults.standard.bool(forKey: "bandViewerMode"),
           let session = sessionBox.session as? PerformSession {
            RootView()
                .environmentObject(session)
                .environmentObject(workspace)
        } else {
            ViewerRootView()
        }
    }

    /// Developer hook: STAGECHARTS_EXPORT_PDF=/path.pdf exports the active set as a PDF, then quits.
    private func exportForTesting() {
        #if os(macOS) && DEBUG
        if ProcessInfo.processInfo.environment["STAGECHARTS_CLICK_TEST"] != nil {
            for (bpm, time, countIn, routing, ch) in [(120.0, "4/4", nil, AudioRouting.together, 2), (90.0, "6/8", nil, .clickLeft, 2),
                                                      (100.0, "3/4", Optional(1), .clickRight, 2), (120.0, "4/4", nil, .outputs, 4)] {
                let r = StageAudio.debugRender(bpm: bpm, time: time, countInBars: countIn, routing: routing, channels: ch,
                                               seconds: 4, link: midi.link)
                let gaps = zip(r.onsets.dropFirst(), r.onsets).map { Double($0 - $1) / 48000 }
                print("CLICK \(bpm) \(time) countIn=\(countIn.map(String.init) ?? "-") \(routing.rawValue): \(r.onsets.count) clicks, first at \(r.onsets.first ?? -1), gaps \(gaps.map { String(format: "%.3f", $0) }.joined(separator: " ")), peaks \(r.peaks.map { String(format: "%.2f", $0) })")
            }
            exit(0)
        }
        if let out = ProcessInfo.processInfo.environment["STAGECHARTS_PAD_TEST"] {
            func wav(_ samples: [Float], _ name: String) {
                var d = Data()
                func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
                func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
                d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 4)); d.append(contentsOf: Array("WAVEfmt ".utf8))
                u32(16); u16(3); u16(2); u32(48000); u32(48000 * 8); u16(8); u16(32)
                d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 4))
                samples.withUnsafeBytes { d.append(contentsOf: $0) }
                try? d.write(to: URL(fileURLWithPath: out + "/" + name))
            }
            /// 10 s: the first sound in E for 3 s, then G, off at 7 s, then the tail.
            func run(_ name: String, first: (PadSynth) -> Void, second: (PadSynth) -> Void) {
                let pad = PadSynth(); pad.chord = .triad; pad.fadeSeconds = 2
                first(pad); pad.requestSerial = 1; pad.on = true
                var samples: [Float] = [], cpu = 0.0, sum = 0.0, switched = false
                for block in 0..<(10 * 48000 / 512) {
                    let t = Double(block * 512) / 48000
                    if t >= 3 && !switched { second(pad); pad.requestSerial = 2; switched = true }
                    if t >= 7 { pad.on = false }
                    let t0 = Date()
                    pad.render(frames: 512, rate: 48000)
                    cpu += Date().timeIntervalSince(t0)
                    for i in 0..<512 {
                        samples.append(pad.scratchL[i]); samples.append(pad.scratchR[i])
                        if t >= 1 && t < 3 { sum += Double(pad.scratchL[i] * pad.scratchL[i]) }
                    }
                }
                wav(samples, "pad-\(name).wav")
                print("PAD \(name): 10 s rendered in \(String(format: "%.3f", cpu)) s, peak \(String(format: "%.2f", samples.map(abs).max() ?? 0)), rms 1-3 s \(String(format: "%.3f", (sum / 96000).squareRoot())), audible at end \(pad.audible)")
            }
            for patch in PadPatch.allCases {
                run(patch.rawValue, first: { $0.requestPatch = patch; $0.requestRoot = 4 }, second: { $0.requestRoot = 7 })
            }
            // A "recording": 20 s of a soft C4 tone with its octave, saved as a WAV and loaded like a pack file.
            var tone: [Float] = []
            for i in 0..<(20 * 48000) {
                let x = Double(i) / 48000 * 2 * .pi * 261.63
                let v = Float(0.3 * sin(x) + 0.1 * sin(2 * x))
                tone += [v, v]
            }
            wav(tone, "source-C.wav")
            let pack = PadPack(name: "Test", files: [0: URL(fileURLWithPath: out + "/source-C.wav")])
            print("PACK nearest: E → \(pack.file(for: 4).map { "C +\($0.semitones)" } ?? "-"), G → \(pack.file(for: 7).map { "C \($0.semitones)" } ?? "-")")
            do {
                let loop = try PadLoop.load(URL(fileURLWithPath: out + "/source-C.wav"))
                print("LOOP frames \(loop.frames) (\(String(format: "%.1f", Double(loop.frames) / loop.rate)) s)")
                let raw = Unmanaged.passUnretained(loop).toOpaque()
                // C, then D (the C file 2 semitones up): a pack missing D.
                run("loop", first: { $0.requestLoop = raw; $0.requestRoot = 0 },
                    second: { $0.requestLoop = raw; $0.requestRoot = 2; $0.requestPitch = pow(2, 2.0 / 12) })
                withExtendedLifetime(loop) {}
            } catch { print("LOOP ERROR \(error)") }
            exit(0)
        }
        if ProcessInfo.processInfo.environment["STAGECHARTS_ENGINE_TEST"] != nil {
            Task { @MainActor in
                midi.audio.songChanged(id: "test", bpm: 120, time: "4/4", key: Key("D"))
                print("ENGINE " + (await midi.audio.debugSilentRun()))
                exit(0)
            }
        }
        #endif
        if let files = ProcessInfo.processInfo.environment["STAGECHARTS_IMPORT"] {
            library.importFiles(files.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
            print("IMPORT RESULT:", library.lastError ?? "ok")
            UserDefaults.standard.synchronize()
            exit(0)
        }
        if let folder = ProcessInfo.processInfo.environment["STAGECHARTS_LIBRARY_FOLDER"] {
            if folder == "device" { library.useDeviceStorage() } else { try? library.useFolder(URL(fileURLWithPath: folder)) }
            UserDefaults.standard.synchronize()
            exit(0)
        }
        guard let out = ProcessInfo.processInfo.environment["STAGECHARTS_EXPORT_PDF"],
              let set = UUID(uuidString: UserDefaults.standard.string(forKey: "activeSetID") ?? "").flatMap({ library.setList(id: $0) })
        else { return }
        let songs = set.items.compactMap { item -> RenderedSong? in
            guard let f = library.song(id: item.songID) else { return nil }
            let s = library.settings(for: f.id)
            return RenderedSong(file: f, semitones: item.semitones ?? s.semitones, capo: item.capo ?? s.capo, tempo: library.settings(for: f.id).tempo)
        }
        if out.hasSuffix(".stageset"), let url = try? library.exportSetBundle(set) {
            try? FileManager.default.removeItem(atPath: out)
            try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: out))
        } else if #available(iOS 16, macOS 13, *) {
            try? ChartPDF.data(for: songs, setTitle: set.name).write(to: URL(fileURLWithPath: out))
        }
        exit(0)
    }

    /// Connects MIDI learning/lookup to the song library.
    private func wireLearning() {
        midi.songTriggers = { [library] in library.songTriggers }
        midi.songTitle = { [library] id in library.song(id: id)?.song.title ?? id }
        midi.activeSetLength = { [library] in
            UUID(uuidString: UserDefaults.standard.string(forKey: "activeSetID") ?? "")
                .flatMap { library.setList(id: $0)?.items.count }
        }
        midi.onLearnSongTrigger = { [library] id, trigger in library.setTrigger(trigger, for: id) }
        midi.onActionClaimedTrigger = { [library] trigger in library.releaseTrigger(trigger) }
        // Band follower: the leader's set / library song and scrolling. Wired here, once for the app, so it
        // doesn't depend on which window is open (the leader's song choice is picked up by every window).
        band.onSet = { [library] bundle in
            guard (try? library.importSetBundle(bundle)) != nil else { return }
            let id = bundle.set.id.uuidString
            if UserDefaults.standard.string(forKey: "activeSetID") != id { UserDefaults.standard.set(id, forKey: "activeSetID") }
        }
        band.onSong = { [library] s in
            try? library.importShared(s)
            library.reload()
            if UserDefaults.standard.string(forKey: "activeSetID") ?? "" != "" { UserDefaults.standard.set("", forKey: "activeSetID") }   // leader is in the library
        }
        band.onScroll = { [midi] f in midi.send(.scrollTo(f)) }
        // A page turn goes to followers as a page turn, so each turns a whole page of its own screen.
        band.onTurn = { [midi] down in midi.send(down ? .pageDown : .pageUp) }
        midi.onPageTurn = { [band] down in band.sendTurn(down: down) }
        // Following ProPresenter (off unless turned on): wired here for the same reason.
        ProPresenterFollow.shared.attach(library: library, midi: midi)
    }

    /// Charts shared to StageCharts from other apps ("Add to StageCharts" in the share sheet) come in here.
    private func importSharedCharts() {
        #if os(iOS)
        let files = SharedInbox.pending()
        guard !files.isEmpty else { return }
        // An OnSong backup goes to Move from OnSong (copied out first: the inbox is emptied now).
        for b in files where Migrations.source(for: b) != nil {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(b.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            if (try? FileManager.default.copyItem(at: b, to: copy)) != nil, let m = Migrations.source(for: copy) {
                workspace.migration = MigrationRequest(source: m.id, file: copy)
            }
        }
        let charts = files.filter { Migrations.source(for: $0) == nil }
        if !charts.isEmpty { library.importFiles(charts, announceAdded: true) }
        SharedInbox.remove(files)
        #endif
    }
}

/// Holds the PerformSession without naming its type in a stored property (it needs iPadOS 18; the app runs on 15).
@MainActor
final class SessionBox: ObservableObject {
    let session: AnyObject?
    init(_ session: AnyObject?) { self.session = session }
}
