import SwiftUI
import ChordProKit
import PencilKit

/// Full-screen chord chart with live key changes, section navigation, and 1- or 2-column layout.
@available(iOS 18, macOS 15, *)
struct SongView: View {
    @EnvironmentObject var library: SongLibrary
    @EnvironmentObject var midi: MIDIController
    @EnvironmentObject var band: BandSync
    @EnvironmentObject var importer: AutoImporter
    @AppStorage("chartStyle") private var styleRaw = ChartStyle.classic.rawValue
    @AppStorage("chartColumns") private var columnsRaw = ChartColumns.auto.rawValue
    let file: SongFile
    var setID: UUID? = nil          // when opened from a set list, key/capo come from the set item
    var itemID: UUID? = nil
    /// Plan workspace: a look at the chart only. Doesn't change the live tempo, scroll the band, turn pages from
    /// MIDI or move to another song.
    var preview = false

    @State private var currentSection = -1
    @State private var position = ScrollPosition(edge: .top)
    @State private var metrics = ScrollMetrics()
    /// Where knob turns are heading, so quick clicks add up instead of starting from a mid-animation offset.
    @State private var knobTarget: (y: CGFloat, at: Date)?
    @State private var editingNote: EditingNote?
    /// Toolbar hidden/shown. Per window, not per song: swiping or picking another song keeps it as it was.
    @SceneStorage("chromeHidden") private var chromeHidden = ProcessInfo.processInfo.arguments.contains("-chromeHidden")
    @State private var showOriginal = false
    @State private var showAIConvert = false
    @State private var editingChart = false
    /// How wide the chart is (the toolbar keeps fewer buttons out when the sidebar leaves it less room).
    @State private var chartWidth: CGFloat = 2000
    @State private var convertingAgain = false
    @State private var showTransition = false     // iOS: tap the chart to hide / show the top bar
    @State private var editingInfo = false
    @State private var explainingKey = false
    /// The song's backing track file (looked up when the song opens or its track changes).
    @State private var trackURL: URL?
    @State private var trackRevision = 0
    // Autoscroll
    @ObservedObject private var scroller = AutoScroller.shared
    @State private var autoY: CGFloat = 0
    @State private var lastAutoY: CGFloat = -1
    /// A page turn or section jump is animating: autoscroll waits for it, then carries on from there.
    @State private var autoHoldUntil = Date.distantPast
    @AppStorage(PedalKeys.storageKey) private var pedalKeysRaw = ""
    @AppStorage(StageDisplayKeys.mode) private var stageModeRaw = StageDisplayMode.lyrics.rawValue
    @AppStorage("pageDownNextSong") private var pageDownNextSong = false
    @AppStorage("tapHidesToolbar") private var tapHidesToolbar = true
    @AppStorage("nextUpLarge") private var nextUpLarge = false
    @State private var findingSong = false
    @State private var practicing = ProcessInfo.processInfo.arguments.contains("-songPractice")   // testing
    @State private var showMixer = ProcessInfo.processInfo.arguments.contains("-openMixer")    // testing
    @State private var showSwitcher = ProcessInfo.processInfo.arguments.contains("-openSwitcher")    // testing
    // Pencil markings
    @State private var marking = false
    @State private var inkSeed = PKDrawing()
    @State private var inkSeedID = UUID()
    @State private var inkHand = false
    /// Where each word/line/heading is on the chart right now (filled in while drawing the chart).
    @State private var inkFrames = InkFrames()
    /// Where each section is in the chart (for placing notes dropped anywhere on it).
    @State private var sectionFrames = InkFrames()
    /// From a set: mark this set's copy only, or the song everywhere.
    @AppStorage("inkSetOnly") private var inkSetOnly = false

    struct EditingNote: Identifiable {
        let id = UUID()
        var note: SongNote
        var isNew: Bool
    }

    struct ScrollMetrics: Equatable {
        var offset: CGFloat = 0
        var content: CGFloat = 0
        var container: CGFloat = 0
        /// Top inset the scroll view already adds by itself (safe area it still honours).
        var insetTop: CGFloat = 0
        var maxOffset: CGFloat { max(0, content - container) }
    }

    private var style: ChartStyle { ChartStyle(rawValue: styleRaw) ?? .classic }
    private var columns: ChartColumns { ChartColumns(rawValue: columnsRaw) ?? .auto }
    private var settings: SongSettings { library.settings(for: file.id) }
    private var item: SetItem? { library.setList(id: setID)?.items.first { $0.id == itemID } }
    private var semitones: Int { item?.semitones ?? settings.semitones }
    @AppStorage(FollowerCapo.storageKey) private var followerCaposRaw = ""
    private var following: Bool { band.role == .follow }
    /// Following: this device's own capo (the leader's isn't applied). Otherwise the set item's / song's.
    private var capo: Int { following ? FollowerCapo.capo(for: file.id, in: followerCaposRaw) : (item?.capo ?? settings.capo) }
    private var originalKey: Key? { file.song.key }
    /// The key the band hears.
    private var currentKey: Key? { originalKey?.transposed(by: semitones) }
    /// The chord shapes played with the capo on (e.g. key E, capo 2 → D shapes).
    private var shapeKey: Key? { currentKey?.transposed(by: -capo) }

    /// Song re-parsed with chords shifted to the sounding key, then down by the capo.
    private var displayed: ChordProSong {
        let shift = semitones - capo
        guard shift % 12 != 0 else { return file.song }
        return ChordProSong(Transposer.transpose(chordPro: file.raw, by: shift, preferFlats: shapeKey?.prefersFlats))
    }

    private func setSemitones(_ v: Int) {
        if let setID, let itemID { library.updateItem(set: setID, item: itemID) { $0.semitones = v } }
        else { library.update(file.id) { $0.semitones = v } }
    }

    private func setCapo(_ v: Int) {
        if following { followerCaposRaw = FollowerCapo.setting(v, for: file.id, in: followerCaposRaw); return }
        if let setID, let itemID { library.updateItem(set: setID, item: itemID) { $0.capo = v } }
        else { library.update(file.id) { $0.capo = v } }
    }

    /// Phones get a smaller base size, margins and indent so lines don't wrap.
    private var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }
    private var size: CGFloat { (isPhone ? 15 : 22) * settings.fontScale }

    var body: some View {
        Group {
            if let pdf = file.pdfURL { pdfBody(pdf) } else { textBody.environment(\.songTuning, file.song.meta["tuning"]).environment(\.songCapo, capo) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
        .sheet(isPresented: $showAIConvert) { AIConvertSheet(source: .song(file)) }
        .sheet(isPresented: $editingChart) { ChartEditorSheet(file: file) }
        .sheet(isPresented: $convertingAgain) { AIConvertSheet(source: .song(file), useAI: false) }
        .sheet(isPresented: $explainingKey) { KeyExplainerSheet(file: file, setID: setID, itemID: itemID) }
        .sheet(isPresented: $findingSong) { SongPickerSheet { f in midi.sendLocal(.selectSong(f.id)) } }
        .sheet(isPresented: $practicing) {
            #if os(iOS)
            PracticeView(file: file, semitones: semitones).presentationSizing(.page)
            #else
            PracticeView(file: file, semitones: semitones)
            #endif
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { showMixer && isPhone }, set: { showMixer = $0 })) {
            // iPhone: half height with the chart still usable above it; drag up for the full board.
            MixerPanel()
                .presentationDetents([.fraction(0.55), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.55)))
        }
        .overlay(alignment: .bottom) {
            // iPad: docked along the bottom so the chart stays in view above it.
            if showMixer && !isPhone {
                MixerPanel(onClose: { showMixer = false })
                    .frame(height: 440)
                    // A solid backing: vibrant secondary text vanished on a material under a shadow.
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.3)))
                    .shadow(color: .black.opacity(0.2), radius: 12)
                    .padding(.horizontal, 12).padding(.bottom, 8)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeOut(duration: 0.2), value: showMixer)
        .sheet(isPresented: $showSwitcher) {
            SwitcherPanel()
                .switcherSheetSizing()
        }
        #endif
        .sheet(isPresented: $showTransition) {
            if let (a, b) = transitionPair {
                TransitionSheet(from: a, to: b, capo: capo, chosen: item?.transition) { choice in
                    if let setID, let itemID { library.updateItem(set: setID, item: itemID) { $0.transition = choice } }
                }
            }
        }
        // MIDI clock (send mode) follows the song on screen.
        .task(id: "\(file.id)|\(library.tempo(for: file) ?? 0)|\(file.song.time ?? "")|\(currentKey?.description ?? "")|\(library.settings(for: file.id).audio?.signature ?? "")") {
            guard !preview else { return }
            midi.songTempoChanged(library.tempo(for: file), songID: file.id, time: file.song.time, key: currentKey,
                                  choices: library.settings(for: file.id).audio)
        }
        // The backing track (decoded ahead so it starts at once), and autoscroll for this song only.
        .task(id: TrackKey(songID: file.id, revision: trackRevision, options: settings.track ?? TrackOptions(), base: library.base)) {
            trackURL = BackingTrack.url(for: file.id, base: library.base)
            guard !preview else { return }
            midi.audio.setTrack(songID: file.id, url: trackURL, options: settings.track ?? TrackOptions())
        }
        // The stage display and the web viewer follow the song on stage, in this set's key.
        .task(id: "\(file.id)|\(semitones)|\(capo)|\(itemID?.uuidString ?? "")") {
            guard !preview else { return }
            OnStage.shared.show(songID: file.id, semitones: semitones, capo: capo, setID: setID, itemID: itemID)
        }
        .task(id: file.id) {
            guard !preview else { return }
            scroller.songOpened(file.id)
            if AutoScroller.startsOnOpen { scroller.start(songID: file.id, seconds: scrollSeconds) }
            #if DEBUG
            let a = ProcessInfo.processInfo.arguments      // testing: -autoscroll <seconds>
            if let i = a.firstIndex(of: "-autoscroll"), i + 1 < a.count, let s = Double(a[i + 1]) {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                scroller.start(songID: file.id, seconds: s, wait: 0)
            }
            #endif
        }
        .sheet(isPresented: $editingInfo) { songSettingsSheet }
    }

    private struct TrackKey: Equatable { var songID: String; var revision: Int; var options: TrackOptions; var base: URL }

    /// How long this song's chart takes to autoscroll.
    private var scrollSeconds: Double {
        AutoScroller.seconds(settings: settings, song: file.song,
                             trackSeconds: midi.audio.trackSongID == file.id && midi.audio.trackReady ? midi.audio.trackDuration : nil)
    }

    /// Tempo, time signature, this song's click and pad, its backing track and its scroll length.
    private var songSettingsSheet: some View {
        TempoEditor(tempo: library.tempo(for: file) ?? 0, chartTempo: file.song.tempo.flatMap { Int($0) },
                    time: file.song.time ?? "4/4", audio: library.settings(for: file.id).audio ?? SongAudio(),
                    padSounds: midi.audio.soundChoices,
                    track: settings.track ?? TrackOptions(), trackURL: trackURL,
                    scrollSeconds: settings.scrollSeconds ?? Int(scrollSeconds.rounded()),
                    scrollWorkedOut: settings.scrollSeconds == nil,
                    attachTrack: { url in
                        let kept = try BackingTrack.attach(url, to: file.id, base: library.base)
                        trackRevision += 1
                        library.onLocalChange?()
                        return kept
                    },
                    onRemoveTrack: {
                        BackingTrack.remove(for: file.id, base: library.base)
                        trackRevision += 1
                        library.onLocalChange?()
                    }) { bpm, time, audio, track, scroll in
            let chart = file.song.tempo.flatMap { Int($0) }
            library.update(file.id) {
                $0.audio = audio.isDefault ? nil : audio
                $0.track = track == TrackOptions() ? nil : track
                $0.scrollSeconds = scroll
            }
            library.setTempoAndTime(file.id, ourTempo: (bpm == 0 || bpm == chart) ? nil : bpm, time: time)
        }
    }

    /// The chosen transition into the next song, as played on this device (capo shapes when there's a capo).
    private var chosenTransitionChords: String? {
        guard let t = item?.transition else { return nil }
        return AITransitions.shapes(t.idea.bars, capo: capo, key: currentKey)
    }
    private var chosenTransitionNote: String? {
        guard let t = item?.transition else { return nil }
        if let (a, b) = transitionPair, t.pair != AITransitions.cacheID(a, b) { return "written for other keys" }
        return capo > 0 ? "capo \(capo) shapes" : nil
    }

    /// This song and the next one in the set, both in the sounding key (no capo), for transition ideas.
    private var transitionPair: (RenderedSong, RenderedSong)? {
        guard let set = library.setList(id: setID),
              let i = set.items.firstIndex(where: { $0.id == itemID }), i + 1 < set.items.count else { return nil }
        let item = set.items[i + 1]
        guard let f = library.song(id: item.songID), file.song.source.isTransposable, f.song.source.isTransposable else { return nil }
        let s = library.settings(for: f.id)
        return (RenderedSong(file: file, semitones: semitones, capo: 0, tempo: library.settings(for: file.id).tempo),
                RenderedSong(file: f, semitones: item.semitones ?? s.semitones, capo: 0, tempo: s.tempo))
    }

    /// PDF-only songs: the original document, with a compact title bar.
    private func pdfBody(_ url: URL) -> some View {
        VStack(spacing: 0) {
            PDFSongBar(file: file, key: currentKey, tempo: library.tempo(for: file), capo: capo,
                       notes: settings.notes, onTapNote: { editingNote = EditingNote(note: $0, isNew: false) },
                       onGetFromSongSelect: { importer.open(song: file) },
                       onConvertWithAI: file.pdfURL.map { u in ["pdf", "jpg", "jpeg", "png", "heic", "gif", "webp", "tif", "tiff"]
                           .contains(u.pathExtension.lowercased()) } == true ? { showAIConvert = true } : nil,
                       onConvert: file.pdfURL?.pathExtension.lowercased() == "pdf" && !preview ? { convertingAgain = true } : nil)
            Divider()
            PDFKitView(url: url, command: preview ? nil : midi.command,
                       scroll: scroller.isRunning(file.id) ? (scroller.seconds, scroller.startsAt) : nil,
                       onScrolledToEnd: { scroller.stop() },
                       onPastEnd: pageDownNextSong && setID != nil && !preview ? { midi.sendLocal(.nextSong) } : nil)
        }
        .onReceive(midi.$command.dropFirst().compactMap { $0 }) { cmd in
            guard !preview, cmd.action == .autoscroll else { return }
            scroller.toggle(songID: file.id, seconds: scrollSeconds)
        }
        .modifier(SongSwipe(enabled: !preview) { next in midi.sendLocal(next ? .nextSong : .previousSong) })
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let next = nextUp {
                NextUpBar(position: next.position, total: next.total, next: next.song, size: nextUpLarge ? size * 1.5 : size, style: style,
                          onTap: { if !preview { midi.sendLocal(.nextSong) } },
                          onTransition: transitionPair == nil ? nil : { showTransition = true },
                          transition: chosenTransitionChords, transitionNote: chosenTransitionNote)
            } else if let m = nextMoment {
                NextMomentBar(position: m.position, total: m.total, moment: m.moment, size: nextUpLarge ? size * 1.5 : size,
                              onTap: { if !preview { midi.sendLocal(.nextSong) } })
            }
        }
        .sheet(item: $editingNote) { e in
            NoteEditor(note: e.note, sectionName: nil, onSave: { saveNote($0) },
                       onDelete: e.isNew ? nil : { deleteNote(e.note) })
        }
        .sheet(isPresented: $showOriginal) {
            if let u = file.originalURL { OriginalDocumentSheet(url: u, title: file.song.title) }
        }
        .toolbar { toolbar(sectionCount: 0) }
        .background(phoneShortcuts(sectionCount: 0))
        .navigationTitle(file.song.title)
    }

    private var textBody: some View {
        let song = displayed
        return GeometryReader { geo in
            let horizontalPadding = isPhone ? 8 : max(16, geo.size.width * 0.03)
            let usable = geo.size.width - horizontalPadding * 2
            let columnCount = columns.count(forWidth: usable, textSize: size)
            ScrollView {
                VStack(alignment: .leading, spacing: size * 1.4) {
                    header(song).id(-1)
                    let topNotes = settings.notes.filter { $0.section == nil && !$0.isPlaced }
                    if !topNotes.isEmpty {
                        VStack(alignment: .leading, spacing: size * 0.5) {
                            ForEach(topNotes) { n in
                                MovableNote(note: n, size: size, space: Self.topNoteSpace,
                                            onTap: { editingNote = EditingNote(note: n, isNew: false) },
                                            onMove: { dropNote(n, at: $0) })
                            }
                        }
                    }
                    if columnCount == 2 {
                        let (left, right) = Self.split(song.sections)
                        HStack(alignment: .top, spacing: size * 2) {
                            column(left)
                            column(right)
                        }
                    } else {
                        column(song.sections)
                    }
                    footer(song)
                }
                // Every note that was dragged somewhere is drawn here, over the whole chart, so it can go anywhere.
                .coordinateSpace(name: Self.topNoteSpace)
                .overlayPreferenceValue(SectionFramesKey.self) { anchors in
                    GeometryReader { proxy in
                        let frames = Dictionary(uniqueKeysWithValues: anchors.map { ("\($0.key)", proxy[$0.value]) })
                        let _ = sectionFrames.value = frames
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            ForEach(settings.notes.filter(\.isPlaced)) { n in
                                let origin = n.section.flatMap { frames["\($0)"]?.origin } ?? .zero
                                MovableNote(note: n, size: size, space: Self.topNoteSpace,
                                            onTap: { editingNote = EditingNote(note: n, isNew: false) },
                                            onMove: { dropNote(n, at: $0) })
                                    .alignmentGuide(.leading) { _ in -(origin.x + CGFloat(n.x ?? 0) * size) }
                                    .alignmentGuide(.top) { _ in -(origin.y + CGFloat(n.y ?? 0) * size) }
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, horizontalPadding)
                .padding(.bottom, size * 1.2)
                .padding(.top, (chromeHidden ? size * 0.4 : size * 1.2) + max(0, geo.safeAreaInsets.top - metrics.insetTop))
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlayPreferenceValue(InkAnchorsKey.self) { anchors in
                    GeometryReader { proxy in
                        let frames = anchors.mapValues { proxy[$0] }
                        let _ = inkFrames.value = frames
                        InkLayerView(ink: visibleInk, frames: frames, size: size, dark: style == .stage)
                    }
                }
                #if os(iOS)
                .overlay {
                    if marking {
                        InkCanvas(seed: inkSeed, seedID: inkSeedID, dark: style == .stage, fingerDraws: fingerDraws,
                                  handMode: inkHand) { saveInk($0) }
                    }
                }
                #endif
            }
            #if os(iOS)
            // The chart re-wrapped (rotation, text size, columns, key): put the strokes being edited back on their words.
            .onChange(of: "\(Int(geo.size.width))|\(size)|\(columnCount)|\(semitones - capo)") {
                guard marking else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if marking { startMarking() } }
            }
            #endif
            .background(style.background)
            #if os(iOS)
            .ignoresSafeArea(.container, edges: .top)        // the top bar overlays the chart instead of pushing it
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { p in
                guard !marking else { return }
                if edgeTap(at: p.x, width: geo.size.width, sectionCount: song.sections.count) { return }
                if tapHidesToolbar { withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() } }
            }
            .onChange(of: tapHidesToolbar) { if !tapHidesToolbar { chromeHidden = false } }
            .scrollDisabled(marking && fingerDraws && !inkHand)
            #endif
            .scrollPosition($position)
            .task(id: scroller.isRunning(file.id)) { await autoscroll() }
            .onScrollGeometryChange(for: ScrollMetrics.self) { g in
                ScrollMetrics(offset: g.contentOffset.y + g.contentInsets.top,
                              content: g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom,
                              container: g.containerSize.height, insetTop: g.contentInsets.top)
            } action: { _, new in
                metrics = new
                if new.maxOffset > 0 && !preview { band.sendScroll(Double(min(1, max(0, new.offset / new.maxOffset)))) }
                if !preview {
                    OnStage.shared.scrolled(new.maxOffset > 0 ? Double(new.offset / new.maxOffset) : 0, section: sectionAtReadingLine(new))
                }
            }
        }
        .background(style.background.ignoresSafeArea())
        .modifier(SongSwipe(enabled: !preview && !marking) { next in midi.sendLocal(next ? .nextSong : .previousSong) })
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let next = nextUp, !marking {
                NextUpBar(position: next.position, total: next.total, next: next.song, size: nextUpLarge ? size * 1.5 : size, style: style,
                          onTap: { if !preview { midi.sendLocal(.nextSong) } },
                          onTransition: transitionPair == nil ? nil : { showTransition = true },
                          transition: chosenTransitionChords, transitionNote: chosenTransitionNote)
            } else if let m = nextMoment, !marking {
                NextMomentBar(position: m.position, total: m.total, moment: m.moment, size: nextUpLarge ? size * 1.5 : size,
                              onTap: { if !preview { midi.sendLocal(.nextSong) } })
            }
        }
        #if os(iOS)
        .overlay(alignment: .top) { if marking { markupBar } }
        .onChange(of: file.id) { if marking { stopMarking() } }
        .onChange(of: inkSetOnly) { if marking { startMarking() } }
        #endif
        #if DEBUG && os(iOS)
        .task {   // -markUp: open in mark-up mode (screenshots)
            guard ProcessInfo.processInfo.arguments.contains("-markUp") else { return }
            try? await Task.sleep(nanoseconds: 800_000_000)
            startMarking()
            if ProcessInfo.processInfo.arguments.contains("-demoInk") { saveInk(InkGeometry.demo(frames: inkFrames.value)); stopMarking() }
        }
        #endif
        .sheet(item: $editingNote) { e in
            NoteEditor(note: e.note,
                       sectionName: e.note.section.flatMap { id in song.sections.first { $0.id == id }?.label },
                       onSave: { saveNote($0) },
                       onDelete: e.isNew ? nil : { deleteNote(e.note) })
        }
        // onReceive, not onChange: on macOS the view behind a sheet (e.g. Settings) stops updating,
        // so page turns from a pedal would be dropped while Settings is open. dropFirst: the publisher repeats the
        // last command when a song opens, and a song must open at the top, not replay the last page turn.
        .onReceive(midi.$command.dropFirst().compactMap { $0 }) { cmd in
            guard !preview else { return }
            perform(cmd.action, sectionCount: song.sections.count)
        }
        .toolbar { toolbar(sectionCount: song.sections.count) }
        .background(phoneShortcuts(sectionCount: song.sections.count))
        .navigationTitle(song.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(chromeHidden ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(chromeHidden)
        #endif
    }

    private func column(_ sections: [SongSection]) -> some View {
        VStack(alignment: .leading, spacing: size * 1.4) {
            ForEach(sections) { section in
                let indent: CGFloat? = isPhone ? size * 0.8 : nil
                SectionView(section: section, size: size, style: style, indent: indent,
                            notes: settings.notes.filter { $0.section == section.id },
                            onAddNote: { editingNote = EditingNote(note: SongNote(section: section.id, text: ""), isNew: true) },
                            onEditNote: { editingNote = EditingNote(note: $0, isNew: false) },
                            // A note under a heading, dragged: its spot is in the section's space; make it the chart's.
                            onMoveNote: { n, p in
                                let o = sectionFrames.value["\(section.id)"]?.origin ?? .zero
                                dropNote(n, at: CGPoint(x: o.x + p.x, y: o.y + p.y))
                            },
                            inkAnchors: true, chartLevelNotes: true)
                    .id(section.id)
                    // While a note under this heading is dragged, it stays above the sections after it.
                    .zIndex(settings.notes.contains { $0.section == section.id && !$0.isPlaced } ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Splits sections into two columns of roughly equal height (sections are never broken).
    static func split(_ sections: [SongSection]) -> ([SongSection], [SongSection]) {
        func weight(_ s: SongSection) -> Int {
            s.lines.reduce(2) { total, line in
                if case .lyrics(let segs) = line, segs.contains(where: { $0.chord != nil }) { return total + 2 }
                return total + 1
            }
        }
        let weights = sections.map(weight)
        let total = weights.reduce(0, +)
        var best = sections.count, bestDiff = Int.max, running = 0
        for i in 0...sections.count {
            let diff = abs(running - (total - running))
            if diff < bestDiff { best = i; bestDiff = diff }
            if i < sections.count { running += weights[i] }
        }
        return (Array(sections[..<best]), Array(sections[best...]))
    }

    // MARK: Swipe left/right = next/previous song

    private var tempoLabel: String {
        let t = [library.tempo(for: file).map { "\($0) BPM" }, file.song.time].compactMap { $0 }.joined(separator: " · ")
        return t.isEmpty ? "Tempo" : t
    }

    // MARK: Notes

    private func saveNote(_ note: SongNote) {
        library.update(file.id) { s in
            if let i = s.notes.firstIndex(where: { $0.id == note.id }) { s.notes[i] = note } else { s.notes.append(note) }
        }
    }

    static let topNoteSpace = "notes-top"

    /// A note dropped at `p` (its top-left, in points from the chart's top-left): it belongs from now on to the
    /// section it was dropped on (so it moves with that section when the text size or columns change), or to the
    /// top of the chart when dropped above the first section.
    private func dropNote(_ note: SongNote, at p: CGPoint) {
        var n = note
        let frames = sectionFrames.value.compactMap { k, f in Int(k).map { ($0, f) } }
        let probe = CGPoint(x: p.x + size, y: p.y + size * 0.5)
        // The section under the note's corner; else the closest one above it in the same column.
        let under = frames.filter { $0.1.insetBy(dx: -size, dy: -size * 0.7).contains(probe) }.max { $0.1.minY < $1.1.minY }
        let above = frames.filter { $0.1.minY <= probe.y && probe.x >= $0.1.minX - size && probe.x <= $0.1.maxX }
            .max { $0.1.minY < $1.1.minY }
        if let (id, f) = under ?? above {
            n.section = id
            n.x = Double((p.x - f.minX) / size); n.y = Double((p.y - f.minY) / size)
        } else {
            n.section = nil
            n.x = Double(p.x / size); n.y = Double(p.y / size)
        }
        n.x = max(-4, n.x ?? 0)
        saveNote(n)
    }

    private func deleteNote(_ note: SongNote) {
        library.update(file.id) { $0.notes.removeAll { $0.id == note.id } }
    }

    // MARK: Pencil markings

    /// Markings shown everywhere for this song, then this set's own.
    private var inkLayers: [InkLayer] { [.song(file.id)] + (itemID.map { [.setItem($0)] } ?? []) }
    /// The layer being drawn on.
    private var editLayer: InkLayer { (inkSetOnly ? itemID : nil).map { .setItem($0) } ?? .song(file.id) }

    /// Markings to show (not the layer being edited, which is in the canvas): anchor → drawings.
    private var visibleInk: [String: [PKDrawing]] {
        _ = library.inkRevision
        var out: [String: [PKDrawing]] = [:]
        for layer in inkLayers where !(marking && layer == editLayer) {
            for (key, data) in library.ink(layer).sections {
                if let d = try? PKDrawing(data: data) { out[key, default: []].append(d) }
            }
        }
        return out
    }

    private var fingerDraws: Bool {
        #if os(iOS)
        !UIPencilInteraction.prefersPencilOnlyDrawing
        #else
        false
        #endif
    }

    private func startMarking() {
        let ink = library.ink(editLayer)
        var d = PKDrawing()
        for (key, data) in ink.sections {
            guard let f = inkFrames.value[key], let part = try? PKDrawing(data: data) else { continue }
            d.append(InkGeometry.place(part, at: f.origin, size: size))
        }
        inkSeed = d
        inkSeedID = UUID()
        inkHand = false
        marking = true
    }

    private func stopMarking() { marking = false }

    private func saveInk(_ d: PKDrawing) {
        library.setInk(InkGeometry.split(d, frames: inkFrames.value, size: size), for: editLayer)
    }

    #if os(iOS)
    private var markupBar: some View {
        HStack(spacing: 12) {
            if itemID != nil {
                Picker("Markings for", selection: $inkSetOnly) {
                    Text("This song").tag(false)
                    Text("This set only").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if fingerDraws {
                Toggle(isOn: $inkHand) { Label("Scroll", systemImage: "hand.draw") }
                    .toggleStyle(.button)
                    .help("Use your finger to scroll instead of draw")
            }
            Menu {
                Button("Clear markings", systemImage: "trash", role: .destructive) {
                    library.setInk(ChartInk(), for: editLayer)
                    inkSeed = PKDrawing(); inkSeedID = UUID()
                }
            } label: {
                Label("Clear", systemImage: "trash")
            }
            Button("Done") { stopMarking() }
                .buttonStyle(.borderedProminent)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 4)
        .padding(.top, 8)
    }
    #endif

    // MARK: Next up (set lists only)

    private var nextUp: (position: Int, total: Int, song: RenderedSong)? {
        guard let set = library.setList(id: setID),
              let i = set.items.firstIndex(where: { $0.id == itemID }), i + 1 < set.items.count else { return nil }
        let item = set.items[i + 1]
        guard let f = library.song(id: item.songID) else { return nil }
        let s = library.settings(for: f.id)
        return (i + 2, set.items.count, RenderedSong(file: f, semitones: item.semitones ?? s.semitones,
                                                       capo: following ? FollowerCapo.capo(for: f.id, in: followerCaposRaw) : (item.capo ?? s.capo), tempo: library.settings(for: f.id).tempo))
    }

    /// A moment (Communion, Announcements…) coming next in the set.
    private var nextMoment: (position: Int, total: Int, moment: SetMoment)? {
        guard let set = library.setList(id: setID),
              let i = set.items.firstIndex(where: { $0.id == itemID }), i + 1 < set.items.count,
              let m = set.items[i + 1].moment else { return nil }
        return (i + 2, set.items.count, m)
    }

    // MARK: Actions (shared by MIDI, keyboard and toolbar)

    private func perform(_ action: MIDIAction, sectionCount: Int) {
        // A PDF turns its own pages (keyboard pedals land here; MIDI goes to the PDF directly).
        if file.pdfURL != nil {
            switch action {
            case .pageDown, .pageUp, .nextSection, .previousSection, .goToSection: midi.sendLocal(action)
            case .autoscroll: scroller.toggle(songID: file.id, seconds: scrollSeconds)
            default: break
            }
            return
        }
        // At the end of a song in a set, Page down / Next section can open the next song.
        if action == .pageDown || action == .nextSection, pageDownNextSong, setID != nil, !preview,
           metrics.offset >= metrics.maxOffset - 4 {
            midi.sendLocal(.nextSong)
            return
        }
        switch action {
        case .pageDown, .pageUp, .nextSection, .previousSection, .goToSection, .scrollTo:
            autoHoldUntil = Date().addingTimeInterval(0.8)      // the slide takes up to 0.7 s to settle
        default: break
        }
        switch action {
        case .autoscroll:
            scroller.toggle(songID: file.id, seconds: scrollSeconds)
        case .pageDown, .pageUp:
            let turn = PageTurn.current
            let d = turn.distance(height: metrics.container - metrics.insetTop, size: size)
            scroll(toY: metrics.offset + (action == .pageDown ? d : -d), duration: turn.duration)
        case .scrollTo(let f):
            // Small steps (following a drag) track closely; a big jump glides so it isn't jarring.
            let y = metrics.maxOffset * f
            scroll(toY: y, duration: abs(y - metrics.offset) > metrics.container * 0.25 ? 0.4 : 0.15)
        case .scrollBy(let n):
            let from = knobTarget.flatMap { Date().timeIntervalSince($0.at) < 0.4 ? $0.y : nil } ?? metrics.offset
            let y = min(max(0, from + CGFloat(n) * (metrics.container - metrics.insetTop) * 0.02), metrics.maxOffset)
            knobTarget = (y, Date())
            scroll(toY: y, duration: 0.12)
        case .nextSection: goToSection(min(sectionCount - 1, currentSection + 1))
        case .previousSection: goToSection(max(-1, currentSection - 1))
        case .goToSection(let n): goToSection(min(sectionCount - 1, max(0, n - 1)))
        case .keyUp: shift(1)
        case .keyDown: shift(-1)
        case .selectProgram, .selectSong, .selectSetPosition, .nextSong, .previousSong: break   // ContentView
        case .clickStartStop, .tapTempo, .padOnOff, .padEngage, .trackStartStop: break                                 // StageAudio
        }
    }

    private func scroll(toY y: CGFloat, duration: Double = 0.45) {
        withAnimation(.smooth(duration: duration)) {
            position.scrollTo(y: min(max(0, y), metrics.maxOffset))
        }
    }

    /// The section whose heading is near the top of the chart (a quarter of the way down), for the stage display's
    /// lyrics. Nil in two columns (the order on screen isn't the order sung) or before anything's been laid out.
    private func sectionAtReadingLine(_ m: ScrollMetrics) -> Int? {
        let frames = inkFrames.value
        let line = m.offset + (m.container - m.insetTop) * 0.25
        var best: Int?, firstX: CGFloat?
        for (i, s) in displayed.sections.enumerated() {
            guard let f = frames["\(s.id)"] else { continue }
            if let x = firstX, f.minX > x + 60 { return nil }
            if firstX == nil { firstX = f.minX }
            if f.minY - size * 1.5 <= line { best = i }
        }
        return best
    }

    /// Runs while autoscroll is on for this song: moves the chart a little every frame so the whole chart takes
    /// the song's length. Moved by hand or a page turn: carries on from the new place. Stops at the bottom.
    private func autoscroll() async {
        guard !preview, scroller.isRunning(file.id) else { return }
        autoY = metrics.offset
        lastAutoY = -1
        var last = Date()
        while !Task.isCancelled, scroller.isRunning(file.id) {
            try? await Task.sleep(nanoseconds: 16_000_000)
            let now = Date(), dt = min(0.1, now.timeIntervalSince(last))
            last = now
            if now < scroller.startsAt || now < autoHoldUntil || marking { autoY = metrics.offset; lastAutoY = -1; continue }
            if lastAutoY >= 0, abs(metrics.offset - lastAutoY) > 30 { autoY = metrics.offset }
            let end = metrics.maxOffset
            guard end > 0 else { scroller.stop(); break }
            autoY = min(end, autoY + end / max(10, scroller.seconds) * dt)
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { position.scrollTo(y: autoY) }
            lastAutoY = autoY
            if autoY >= end - 0.5 { scroller.stop() }
        }
    }

    private func goToSection(_ index: Int) {
        let changed = index != currentSection
        currentSection = index
        // Rules for sections with this name ("When the Chorus starts: lyrics on").
        if changed, index >= 0, index < file.song.sections.count, let name = file.song.sections[index].label {
            RigStore.shared.sectionStarted(name, follower: following, midi: midi)
        }
        if changed, index >= 0, !preview { OnStage.shared.sectionChanged(index) }
        // ProPresenter following this device: that section's slides on screen.
        if changed, index >= 0, index < file.song.sections.count { ProPresenterFollow.shared.sectionStarted(songID: file.id, index: index) }
        withAnimation(.smooth(duration: 0.45)) {
            position.scrollTo(id: index < 0 ? -1 : index, anchor: .top)
        }
    }

    // MARK: Header / footer (SongSelect layout, shared with printing)

    private var rendered: RenderedSong { RenderedSong(file: file, semitones: semitones, capo: capo, tempo: library.settings(for: file.id).tempo) }

    private func header(_ song: ChordProSong) -> some View {
        ChartHeaderView(r: rendered, size: size, style: style, compact: true)
    }

    /// Chords in a converted chart that are unusual for its key, until someone has checked the chart (Edit chart).
    private var chordsToCheck: Int {
        let source = file.song.meta["x_source"] ?? ""
        guard !preview, file.song.meta["x_checked"] == nil,
              ConvertChartsAgainSheet.convertedSources.contains(source) || source == "ai" else { return 0 }
        return ChordCheck.doubtful(in: file.raw).count
    }

    private func footer(_ song: ChordProSong) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ChartFooterView(song: song, size: size, style: style)
            if chordsToCheck > 0 {
                Button { editingChart = true } label: {
                    Label("\(chordsToCheck) chord\(chordsToCheck == 1 ? "" : "s") in this converted chart look\(chordsToCheck == 1 ? "s" : "") unusual for the key. Check against the original…",
                          systemImage: "exclamationmark.triangle")
                        .font(.system(size: max(11, size * 0.55), weight: .semibold))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                Text(file.sourceDescription)
                    .font(.system(size: max(9, size * 0.45)))
                    .foregroundStyle(style.secondary)
                if file.originalURL != nil {
                    Button { showOriginal = true } label: {
                        Label("Show original", systemImage: "doc.text.magnifyingglass")
                            .font(.system(size: max(11, size * 0.55), weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if !preview {
                    Button { editingChart = true } label: {
                        Label("Edit chart", systemImage: "pencil")
                            .font(.system(size: max(11, size * 0.55), weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Fix a chord, words or section names in this chart")
                }
            }
        }
        .padding(.top, size)
    }

    // MARK: Print / share

    private var printMenu: some View {
        Menu {
            ShareLink(item: SharedPDF(name: rendered.song.title) { [rendered] in
                ChartPDF.file(for: [rendered], name: rendered.song.title)
            }, preview: SharePreview("\(rendered.song.title).pdf")) {
                Label("Share PDF…", systemImage: "square.and.arrow.up")
            }
            Button("Print…", systemImage: "printer") {
                let url = ChartPDF.file(for: [rendered], name: rendered.song.title)
                ChartPDF.print(url, jobName: rendered.song.title)
            }
        } label: {
            Label("Share or print", systemImage: "square.and.arrow.up")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(sectionCount: Int) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isPhone {
                // iPhone: the few things used mid-song, everything else in one menu. (Hidden keyboard
                // shortcuts live in the chart's background here; in the toolbar they took up empty slots.)
                if file.song.source.isTransposable { keyMenu }
                capoMenu
                if !preview && trackURL != nil { TrackToolbarButton(audio: midi.audio, songID: file.id) }
                if !preview { ClickToolbarButton(audio: midi.audio) }
                phoneMoreMenu
            } else if preview {
                // Plan's preview: a narrow column beside the iPad's floating tab bar, so only what planning needs.
                if file.song.source.isTransposable { keyMenu }
                capoMenu
                displayMenu
            } else {
                #if os(macOS)
                // Page-turner pedals send arrow keys: kept as hidden shortcuts, no toolbar buttons. (On iPad they're
                // behind the chart: in the toolbar they ended up in its overflow menu, which then didn't open.)
                hiddenShortcuts(sectionCount: sectionCount)
                #endif

                if file.song.source.isTransposable { keyMenu }
                capoMenu

                if roomyToolbar { printMenu }

                Button { editingInfo = true } label: {
                    Label(tempoLabel, systemImage: "slider.horizontal.3")
                        .labelStyle(.titleAndIcon)
                }
                .help("Song tempo (BPM), time signature, this song's click and pad, its backing track and scroll length")

                if !preview && setID != nil {
                    Button { findingSong = true } label: { Label("Find a song", systemImage: "magnifyingglass") }
                        .keyboardShortcut("f", modifiers: .command)
                        .help("Open any song in the library without leaving the set (Next song carries on with the set)")
                }
                if !preview {
                    if trackURL != nil { TrackToolbarButton(audio: midi.audio, songID: file.id) }
                    AutoscrollButton(songID: file.id, seconds: scrollSeconds)
                    ClickToolbarButton(audio: midi.audio)
                    PadToolbarButton(audio: midi.audio)
                    MixerToolbarButton(showing: $showMixer)
                    SwitcherToolbarButton(showing: $showSwitcher)
                }

                if roomyToolbar {
                    #if os(iOS)
                    if file.pdfURL == nil {
                        Button { marking ? stopMarking() : startMarking() } label: {
                            Label("Mark up", systemImage: marking ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                        }
                        .help("Draw on the chart with Apple Pencil")
                    }
                    #endif

                    Button { editingNote = EditingNote(note: SongNote(section: nil, text: ""), isNew: true) } label: {
                        Label("Add sticky note", systemImage: "note.text.badge.plus")
                    }
                    .help("Add a sticky note (long-press a section heading to note that section)")

                    displayMenu
                } else {
                    tabletMoreMenu
                }
            }
        }
    }

    /// Keyboard shortcuts with no visible button: arrows / Page Up / Page Down for page-turner pedals,
    /// [ and ] for half-step key changes.
    @ViewBuilder func hiddenShortcuts(sectionCount: Int) -> some View {
        // Page-turner pedals send keys: each does what Settings → Pedals & scrolling says.
        ForEach(PedalKey.allCases) { k in
            if let a = PedalKeys.action(for: k, in: pedalKeysRaw).midiAction {
                Button { pedalPressed(a, sectionCount: sectionCount) } label: { EmptyView() }
                    .keyboardShortcut(k.equivalent, modifiers: []).frame(width: 0).opacity(0)
            }
        }
        if file.song.source.isTransposable {
            Button { shift(-1) } label: { EmptyView() }
                .keyboardShortcut("[", modifiers: []).frame(width: 0).opacity(0)
            Button { shift(1) } label: { EmptyView() }
                .keyboardShortcut("]", modifiers: []).frame(width: 0).opacity(0)
        }
    }

    /// A pedal key: chart moves here, song changes and audio through the same path as MIDI (so the band follows).
    private func pedalPressed(_ a: MIDIAction, sectionCount: Int) {
        guard !preview else { return }
        if PedalGuard.guards(a), !PedalGuard.allow() { return }
        switch a {
        case .nextSong, .previousSong, .clickStartStop, .trackStartStop: midi.sendLocal(a)
        default: perform(a, sectionCount: sectionCount)
        }
    }

    /// A tap on the left or right quarter of the chart: does what Settings → Display says (previous / next song
    /// unless changed). False when the tap wasn't on a side, or that side does nothing here (a song change outside a
    /// set), so the tap does what a tap in the middle does.
    private func edgeTap(at x: CGFloat, width: CGFloat, sectionCount: Int) -> Bool {
        guard !preview, width > 0 else { return false }
        let left = x < width * EdgeTaps.width, right = x > width * (1 - EdgeTaps.width)
        guard left || right, let a = EdgeTaps.action(left: left).midiAction else { return false }
        if (a == .nextSong || a == .previousSong) && setID == nil { return false }
        pedalPressed(a, sectionCount: sectionCount)
        return true
    }

    /// iPhone and iPad: the hidden shortcuts behind the chart instead of in the toolbar.
    @ViewBuilder func phoneShortcuts(sectionCount: Int) -> some View {
        #if os(iOS)
        if !preview { ZStack { hiddenShortcuts(sectionCount: sectionCount) }.frame(width: 0, height: 0).accessibilityHidden(true) }
        #endif
    }

    private var capoMenu: some View {
        Menu {
            // Frets listed directly (no nested "Capo" submenu); a checkmark shows the current one.
            Button { setCapo(0) } label: {
                if capo == 0 { Label("No capo", systemImage: "checkmark") } else { Text("No capo") }
            }
            ForEach(1...9, id: \.self) { n in
                let name = "Capo \(n)" + (currentKey?.transposed(by: -n).description).map { "  (\($0) shapes)" }.orEmpty
                Button { setCapo(n) } label: {
                    if capo == n { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            if !file.song.source.isTransposable {
                Divider()
                Button("Why this key? · Song history", systemImage: "questionmark.circle") { explainingKey = true }
            }
        } label: {
            Text(capo == 0 ? "Capo" : "Capo \(capo)")
                .font(.headline)
                .foregroundStyle(capo == 0 ? Color.accentColor : Color.red)
        }
        .help("Capo: chords show the shapes to play; the key stays the sounding key")
    }

    private var displayMenu: some View {
        Menu {
            Button("Larger text", systemImage: "textformat.size.larger") {
                library.update(file.id) { $0.fontScale = min(3, $0.fontScale + 0.1) }
            }
            Button("Smaller text", systemImage: "textformat.size.smaller") {
                library.update(file.id) { $0.fontScale = max(0.5, $0.fontScale - 0.1) }
            }
            Divider()
            Picker("Columns", selection: $columnsRaw) {
                ForEach(ChartColumns.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Style", selection: $styleRaw) {
                ForEach(ChartStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Stage display (TV / projector)", selection: $stageModeRaw) {
                ForEach(StageDisplayMode.choices) { Text($0.title).tag($0.rawValue) }
            }
            if file.pdfURL == nil {
                Divider()
                Button("Edit chart…", systemImage: "pencil") { editingChart = true }
                if file.originalURL != nil {
                    Button("Show original", systemImage: "doc.text.magnifyingglass") { showOriginal = true }
                    if file.originalURL?.pathExtension.lowercased() == "pdf"
                        && ConvertChartsAgainSheet.convertedSources.contains(file.song.meta["x_source"] ?? "") {
                        Button("Convert the original again…", systemImage: "arrow.triangle.2.circlepath") { convertingAgain = true }
                    }
                    if AIKey.isSet {
                        Button("Convert the original with AI…", systemImage: "sparkles") { showAIConvert = true }
                    }
                }
            }
        } label: {
            Label("Display", systemImage: "textformat.size")
        }
    }

    /// Room for every button in the toolbar. With less (an iPad with the sidebar open), the less-used ones go in
    /// More, so nothing falls into the system's overflow menu.
    private var roomyToolbar: Bool {
        #if os(macOS)
        return true
        #else
        return chartWidth >= 1100
        #endif
    }

    /// iPad with less room: mark up, sticky note, display and print/share in one menu.
    private var tabletMoreMenu: some View {
        Menu {
            #if os(iOS)
            if file.pdfURL == nil {
                Button(marking ? "Stop marking up" : "Mark up", systemImage: "pencil.tip.crop.circle") {
                    marking ? stopMarking() : startMarking()
                }
            }
            #endif
            Button("Add sticky note", systemImage: "note.text.badge.plus") {
                editingNote = EditingNote(note: SongNote(section: nil, text: ""), isNew: true)
            }
            displayMenu
            printMenu
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    /// iPhone: tempo, pad, print/share, markup, notes and display in one menu.
    private var phoneMoreMenu: some View {
        Menu {
            Button { editingInfo = true } label: {
                Label("Tempo, click, pad & track… (\(tempoLabel))", systemImage: "slider.horizontal.3")
            }
            if !preview && setID != nil {
                Button("Find a song…", systemImage: "magnifyingglass") { findingSong = true }
            }
            if !preview {
                Button(scroller.isRunning(file.id) ? "Stop scrolling" : "Scroll by itself",
                       systemImage: scroller.isRunning(file.id) ? "pause.circle" : "arrow.down.circle") {
                    scroller.toggle(songID: file.id, seconds: scrollSeconds)
                }
                if scroller.isRunning(file.id) {
                    Button("Scroll faster", systemImage: "hare") { library.update(file.id) { $0.scrollSeconds = Int(scroller.adjust(0.9).rounded()) } }
                    Button("Scroll slower", systemImage: "tortoise") { library.update(file.id) { $0.scrollSeconds = Int(scroller.adjust(1.1).rounded()) } }
                }
                Button(midi.audio.padOn ? "Stop the pad" : "Start the pad",
                       systemImage: midi.audio.padOn ? "stop.fill" : "waveform.circle") { midi.audio.togglePad() }
                Button("Mixer…", systemImage: "slider.vertical.3") { showMixer = true }
            }
            if !preview && !SwitcherStore.shared.switchers.isEmpty {
                Button("Video switchers…", systemImage: "rectangle.on.rectangle") { showSwitcher = true }
            }
            if !preview {   // Plan's preview has its own Practice button
                Button("Practice tracks…", systemImage: "waveform") { practicing = true }
            }
            Divider()
            #if os(iOS)
            if file.pdfURL == nil {
                Button(marking ? "Stop marking up" : "Mark up", systemImage: "pencil.tip.crop.circle") {
                    marking ? stopMarking() : startMarking()
                }
            }
            #endif
            Button("Add sticky note", systemImage: "note.text.badge.plus") {
                editingNote = EditingNote(note: SongNote(section: nil, text: ""), isNew: true)
            }
            displayMenu
            printMenu
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    private var keyMenu: some View {
        Menu {
            if let original = originalKey {
                ForEach(0..<12, id: \.self) { pc in
                    let k = Key(root: pc, isMinor: original.isMinor)
                    Button {
                        setSemitones(original.semitones(to: k))
                    } label: {
                        let name = k.description + (k == original ? "  (original)" : "")
                        if k == currentKey { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } else {
                ForEach(-6...6, id: \.self) { n in
                    Button(n == 0 ? "Original" : String(format: "%+d semitones", n)) {
                        setSemitones(n)
                    }
                }
            }
            Divider()
            Button("Why this key? · Song history", systemImage: "questionmark.circle") { explainingKey = true }
        } label: {
            Text(currentKey.map { "Key: \($0.description)" } ?? "Key")
                .font(.headline)
                .foregroundStyle(Color.accentColor)
        }
    }

    private func shift(_ n: Int) {
        var v = semitones + n
        if v > 6 { v -= 12 }
        if v < -5 { v += 12 }
        setSemitones(v)
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

// MARK: - Section rendering

struct SectionView: View {
    let section: SongSection
    let size: CGFloat
    let style: ChartStyle
    var indent: CGFloat? = nil          // lyric indent under headings (default lyricIndent × text size)
    var notes: [SongNote] = []
    var onAddNote: (() -> Void)? = nil
    var onEditNote: ((SongNote) -> Void)? = nil
    /// Moving a note (new top-left in points from the section's top-left). nil: notes can't be moved here.
    var onMoveNote: ((SongNote, CGPoint) -> Void)? = nil
    /// Report where headings, lines and words are, so Pencil markings can stick to them.
    var inkAnchors = false
    /// The chart draws this section's dragged notes itself (over everything, so they can go anywhere): this view
    /// reports where it is instead.
    var chartLevelNotes = false

    /// Lyrics sit this many text sizes in from the section name (was 2.4; a smaller step reads as one block).
    static let lyricIndent: CGFloat = 1.3

    private func anchor(_ suffix: String) -> String? { inkAnchors ? "\(section.id)" + suffix : nil }
    private var noteSpace: String { "notes-\(section.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.25) {
            if let label = section.label {
                Text(label.uppercased())
                    .font(ChartFonts.heading(size * 1.1))
                    .foregroundStyle(style.text)
                    .inkAnchor(anchor(".h"))
                    .padding(.bottom, size * 0.3)
                    .contextMenu {
                        if let onAddNote { Button("Add sticky note", systemImage: "note.text.badge.plus", action: onAddNote) }
                    }
            }
            ForEach(notes.filter { !$0.isPlaced }) { note in
                Group {
                    if let onMoveNote {
                        MovableNote(note: note, size: size, space: noteSpace, onTap: { onEditNote?(note) },
                                    onMove: { onMoveNote(note, $0) })
                    } else {
                        StickyNoteView(note: note, size: size) { onEditNote?(note) }
                    }
                }
                .padding(.leading, section.label == nil ? 0 : (indent ?? size * SectionView.lyricIndent))
                .padding(.bottom, size * 0.3)
            }
            VStack(alignment: .leading, spacing: size * 0.25) {
                ForEach(Array(section.lines.enumerated()), id: \.offset) { i, line in
                    switch line {
                    case .lyrics(let segs) where Self.isBarLine(segs):
                        // "| [Eb] . . [Gm] | [Fsus] |" → one inline row; each chord can be tapped for its diagram
                        BarLineView(segments: segs, size: size, style: style)
                            .inkAnchor(anchor(".\(i)"))
                    case .lyrics(let segs):
                        ChordLyricLine(segments: segs, size: size, style: style, inkAnchor: anchor(".\(i)"))
                    case .comment(let c):
                        Text(c).italic().font(ChartFonts.lyric(size * 0.85)).foregroundStyle(style.secondary)
                            .inkAnchor(anchor(".\(i)"))
                    case .label(let l):
                        Text(l.uppercased()).font(ChartFonts.heading(size)).foregroundStyle(style.text)
                            .inkAnchor(anchor(".\(i)"))
                    case .blank:
                        Spacer().frame(height: size * 0.4)
                    }
                }
            }
            .padding(.leading, section.label == nil ? 0 : (indent ?? size * SectionView.lyricIndent))   // lyrics indented under the heading
        }
        // Whole-section anchor at the lyric column (markings saved before words were anchors).
        .background(alignment: .topLeading) {
            if inkAnchors {
                Color.clear.frame(width: 1, height: 1).inkAnchor(anchor(""))
                    .padding(.leading, section.label == nil ? 0 : (indent ?? size * SectionView.lyricIndent))
            }
        }
        // Notes dragged somewhere: drawn over the section at their saved spot (or by the chart, over everything).
        .modifier(SectionNotesLayer(notes: chartLevelNotes ? [] : notes, size: size, space: noteSpace,
                                    onTap: { onEditNote?($0) }, onMove: onMoveNote))
        .anchorPreference(key: SectionFramesKey.self, value: .bounds) { chartLevelNotes ? [section.id: $0] : [:] }
    }

    /// True when the lyric parts are only bar/beat symbols (intro/turnaround chord charts).
    static func isBarLine(_ segs: [Segment]) -> Bool {
        let lyric = segs.map(\.lyric).joined()
        return segs.contains { $0.chord != nil }
            && lyric.contains("|")
            && lyric.allSatisfy { " |./%:x0123456789()".contains($0) }
    }
}

/// An intro / turnaround line of chords and bar symbols on one row ("| G . . | D |"), wrapping when narrow.
/// Each chord is its own tappable piece so it shows its diagram like chords above lyrics do.
struct BarLineView: View {
    let segments: [Segment]
    let size: CGFloat
    let style: ChartStyle

    var body: some View {
        if #available(iOS 16, macOS 13, *) {
            FlowLayout(lineSpacing: size * 0.2) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in piece(seg) }
            }
        } else {
            segments.reduce(Text("")) { acc, s in
                acc + (s.chord.map { ChordLabel.text($0 + " ", size: size, color: style.chord) } ?? Text(""))
                    + Text(s.lyric).font(ChartFonts.lyric(size)).foregroundColor(style.text)
            }
        }
    }

    private func piece(_ seg: Segment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let chord = seg.chord {
                ChordTapTarget(chord: chord) { ChordLabel.text(chord + " ", size: size, color: style.chord) }
            } else {
                Text("\u{200B}").font(ChartFonts.chord(size))       // same line height as pieces with a chord
            }
            Text(seg.lyric).font(ChartFonts.lyric(size)).foregroundStyle(style.text)
        }
        .fixedSize()
    }
}

/// One line: chords above lyrics, wrapping by word when the column is narrow.
struct ChordLyricLine: View {
    let segments: [Segment]
    let size: CGFloat
    let style: ChartStyle
    /// "section.line": each word reports its place as "section.line.word" for Pencil markings.
    var inkAnchor: String? = nil

    private struct Chunk: Hashable { let chord: String?; let text: String }

    private var hasChords: Bool { segments.contains { $0.chord != nil } }

    /// Break segments into words so long lines can wrap; the chord stays on its first word.
    private var chunks: [Chunk] {
        var out: [Chunk] = []
        let regex = try! NSRegularExpression(pattern: #"\S+\s*|\s+"#)
        for seg in segments {
            let text = seg.lyric
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if matches.isEmpty {
                out.append(Chunk(chord: seg.chord, text: ""))
                continue
            }
            for (i, m) in matches.enumerated() {
                let word = String(text[Range(m.range, in: text)!])
                out.append(Chunk(chord: i == 0 ? seg.chord : nil, text: word))
            }
        }
        return out
    }

    var body: some View {
        let chunks = self.chunks
        if #available(iOS 16, macOS 13, *) {
            FlowLayout(lineSpacing: size * 0.2) {
                ForEach(Array(chunks.enumerated()), id: \.offset) { i, chunk in
                    chunkView(chunk).inkAnchor(inkAnchor.map { "\($0).\(i)" })
                }
            }
        } else {
            LegacyFlow(count: chunks.count, lineSpacing: size * 0.2) { chunkView(chunks[$0]) }
        }
    }

    private func chunkView(_ chunk: Chunk) -> some View {
                VStack(alignment: .leading, spacing: -size * 0.1) {
                    if hasChords {
                        // Fixed-height chord slot (room for raised extensions) keeps lyrics on one baseline.
                        Group {
                            if let chord = chunk.chord {
                                ChordTapTarget(chord: chord) {
                                    ChordLabel.text(chord, size: size, color: style.chord)
                                }
                                .padding(.trailing, size * 0.45)
                            } else {
                                Text(" ").font(ChartFonts.chord(size))
                            }
                        }
                        .frame(height: size * 1.6, alignment: .bottomLeading)
                    }
                    Text(chunk.text.isEmpty ? " " : chunk.text)
                        .font(ChartFonts.lyric(size * 1.05))
                        .foregroundStyle(style.text)
                }
                .fixedSize()
    }
}

private struct LegacyFlowHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Word-wrapping flow for iPadOS 15 (no Layout protocol): positions items with alignment guides.
struct LegacyFlow<Content: View>: View {
    let count: Int
    let lineSpacing: CGFloat
    let content: (Int) -> Content
    @State private var height: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
            ZStack(alignment: .topLeading) {
                ForEach(0..<count, id: \.self) { i in
                    content(i)
                        .alignmentGuide(.leading) { d in
                            if i == 0 { x = 0; y = 0; rowHeight = 0 }
                            if x + d.width > geo.size.width && x > 0 {
                                x = 0; y += rowHeight + lineSpacing; rowHeight = 0
                            }
                            let left = x
                            x += d.width
                            rowHeight = max(rowHeight, d.height)
                            return -left
                        }
                        .alignmentGuide(.top) { _ in -y }
                }
            }
            .background(GeometryReader { g in Color.clear.preference(key: LegacyFlowHeightKey.self, value: g.size.height) })
        }
        .frame(height: height)
        .onPreferenceChange(LegacyFlowHeightKey.self) { height = $0 }
    }
}

/// Simple left-to-right wrapping layout.
@available(iOS 16, macOS 13, *)
struct FlowLayout: Layout {
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
                x += s.width
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if !row.indices.isEmpty && row.width + s.width > width {
                rows.append(row)
                row = Row()
            }
            row.indices.append(i)
            row.width += s.width
            row.height = max(row.height, s.height)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}


/// Where each section is drawn (by section id), for notes the chart places over everything.
struct SectionFramesKey: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { a, _ in a }
    }
}

/// A section's own dragged notes, where the chart doesn't draw them (previews, printing).
private struct SectionNotesLayer: ViewModifier {
    let notes: [SongNote]
    let size: CGFloat
    let space: String
    let onTap: (SongNote) -> Void
    let onMove: ((SongNote, CGPoint) -> Void)?
    func body(content: Content) -> some View {
        content.placedNotes(notes, size: size, space: space, onTap: onTap, onMove: onMove)
    }
}


/// Swiping a chart sideways for the next or previous song. Kept in its own view so the drag only moves the chart
/// (the song view isn't redrawn on every frame), and measured against the screen, not the moving chart. The
/// direction is decided once, at the start: a drag that starts vertical scrolls and never slides the chart. The
/// slide springs back even when the scroll view takes the touch over part-way (a @GestureState resets itself).
struct SongSwipe: ViewModifier {
    var enabled: Bool
    var onSwipe: (_ next: Bool) -> Void

    struct Drag: Equatable {
        enum Axis { case undecided, horizontal, vertical }
        var axis = Axis.undecided
        var dx: CGFloat = 0
    }
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.3, dampingFraction: 0.85)))
    private var drag = Drag()

    func body(content: Content) -> some View {
        content
            .offset(x: drag.axis == .horizontal ? drag.dx * 0.35 : 0)
            .simultaneousGesture(gesture, including: enabled ? .all : .none)
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($drag) { v, state, _ in
                if state.axis == .undecided {
                    // Not from the screen's left edge: iPadOS uses that for the sidebar.
                    guard v.startLocation.x > 30 else { state.axis = .vertical; return }
                    let dx = abs(v.translation.width), dy = abs(v.translation.height)
                    guard max(dx, dy) >= 12 else { return }
                    state.axis = dx > dy * 1.3 ? .horizontal : .vertical
                }
                if state.axis == .horizontal { state.dx = v.translation.width }
            }
            .onEnded { v in
                let dx = v.translation.width, dy = v.translation.height
                guard v.startLocation.x > 30, abs(dx) > abs(dy) * 1.3,
                      abs(dx) > 70 || abs(v.predictedEndTranslation.width) > 160 else { return }
                onSwipe(dx < 0)
            }
    }
}
