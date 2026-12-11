import SwiftUI
import Combine
import StageMIDI

/// What's on stage: the loaded set (or the library) and the song open from it. Kept outside any one screen so
/// MIDI song changes, band follow and the "when a song opens" rules keep working whichever workspace is showing.
@available(iOS 18, macOS 14, *)
@MainActor
final class PerformSession: ObservableObject {
    static let activeSetKey = "activeSetID"

    /// Song id (library) or "item:<uuid>" (set). Setting it runs the song-open rules and tells the band.
    @Published var selection: String? {
        didSet {
            if let s = selection, s.hasPrefix("item:") { lastSetSelection = s }
            if selection != oldValue { selectionChanged() }
        }
    }
    /// The last song opened from the loaded set.
    private var lastSetSelection: String?
    /// The loaded set's id, "" = the library. Same value as the "activeSetID" default (other code reads that).
    @Published private(set) var activeSetRaw: String
    /// Direction of the last next/previous move: the new song slides in from that side (0 = crossfade).
    @Published var songDirection = 0
    /// Narrow screens: switching lists shows the list instead of opening its first song (set by the Perform screen).
    var listFirst = false

    private let library: SongLibrary
    private let midi: MIDIController
    private let band: BandSync
    private var bag: Set<AnyCancellable> = []

    init(library: SongLibrary, midi: MIDIController, band: BandSync) {
        self.library = library
        self.midi = midi
        self.band = band
        activeSetRaw = UserDefaults.standard.string(forKey: Self.activeSetKey) ?? ""
        midi.$command.dropFirst().compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.handleMIDI($0) }
            .store(in: &bag)
        band.$leaderSelection.compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.followLeader($0) }
            .store(in: &bag)
        library.$setLists.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.setsChanged() }
            .store(in: &bag)
        // The band follower code (and others) write the default directly.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.defaultsChanged() }
            .store(in: &bag)
        DispatchQueue.main.async { [weak self] in self?.leadSendSet() }
        #if DEBUG
        // -sessionStepTest: two "next song" commands a few seconds in, whichever workspace is showing.
        if ProcessInfo.processInfo.arguments.contains("-sessionStepTest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { midi.sendLocal(.nextSong) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { midi.sendLocal(.nextSong) }
        }
        #endif
    }

    var activeSet: SetList? { UUID(uuidString: activeSetRaw).flatMap { library.setList(id: $0) } }

    /// Loads a set ("" or nil = the library).
    func load(set id: UUID?) {
        let raw = id?.uuidString ?? ""
        UserDefaults.standard.set(raw, forKey: Self.activeSetKey)
        if raw != activeSetRaw { activeSetRaw = raw; activeSetChanged() }
    }

    /// Opens a song from the library (leaving the loaded set).
    func open(librarySong id: String) {
        load(set: nil)
        selection = id
    }

    private func defaultsChanged() {
        let raw = UserDefaults.standard.string(forKey: Self.activeSetKey) ?? ""
        if raw != activeSetRaw { activeSetRaw = raw; activeSetChanged() }
    }

    private func activeSetChanged() {
        // Keep a song that's in the new list (e.g. the band leader's pick that came with its set).
        if !orderedSelections.contains(selection ?? "") { if listFirst { selection = nil } else { selectFirst() } }
        leadSendSet()
    }

    private var lastSentSets: [SetList] = []
    private func setsChanged() {
        guard library.setLists != lastSentSets else { return }
        lastSentSets = library.setLists
        leadSendSet()
    }

    // MARK: Selection

    /// The moment on stage (a part of the service between songs), with its place in the set.
    var currentMoment: (moment: SetMoment, position: Int, total: Int, next: String?)? {
        guard let id = openItemID, let set = activeSet, let i = set.items.firstIndex(where: { $0.id == id }),
              let m = set.items[i].moment else { return nil }
        var next: String?
        if i + 1 < set.items.count {
            let n = set.items[i + 1]
            next = n.moment.map { "\(i + 2). \($0.title)" } ?? library.song(id: n.songID).map { "\(i + 2). \($0.song.title)" }
        }
        return (m, i + 1, set.items.count, next)
    }

    /// The mics someone's speaking into for the moment on stage, for the mix assistant (console channels).
    var currentSpeakers: [Int] { currentMoment?.moment.speakers ?? [] }

    /// The console channel leading the song on stage (this set's choice, else the song's usual leader), for the mix
    /// assistant; nil = the assistant's own lead vocal.
    var currentLeadVocal: Int? {
        guard let (file, setID, itemID) = resolveSelection() else { return nil }
        let item = setID.flatMap { library.setList(id: $0) }?.items.first { $0.id == itemID }
        return item?.leadVocal ?? library.settings(for: file.id).leadVocal
    }

    func resolveSelection() -> (SongFile, UUID?, UUID?)? {
        guard let selection else { return nil }
        if selection.hasPrefix("item:"), let set = activeSet,
           let itemID = UUID(uuidString: String(selection.dropFirst(5))),
           let item = set.items.first(where: { $0.id == itemID }),
           let file = library.song(id: item.songID) {
            return (file, set.id, itemID)
        }
        return library.song(id: selection).map { ($0, nil, nil) }
    }

    /// Ordered selectable ids for the current list (set order, or library order).
    var orderedSelections: [String] {
        if let set = activeSet { return set.items.map { "item:" + $0.id.uuidString } }
        return library.songs.map(\.id)
    }

    func selectFirst() { selection = orderedSelections.first }

    /// The set item id that's open, if a set song is open.
    var openItemID: UUID? {
        guard let s = selection, s.hasPrefix("item:") else { return nil }
        return UUID(uuidString: String(s.dropFirst(5)))
    }

    private func handleMIDI(_ cmd: MIDIController.Command) {
        switch cmd.action {
        case .selectProgram(let n):          // position in the set (or library)
            let list = orderedSelections
            if list.indices.contains(n - 1) { selectRemotely(list[n - 1]) }
        case .selectSong(let id):            // the song's own trigger; prefer its entry in the active set
            if let item = activeSet?.items.first(where: { $0.songID == id }) {
                selectRemotely("item:" + item.id.uuidString)
            } else {
                selectRemotely(id)
            }
        case .selectSetPosition(let n):      // CC 101-110 → songs 1-10 of the loaded set
            if let items = activeSet?.items, items.indices.contains(n - 1) {
                selectRemotely("item:" + items[n - 1].id.uuidString)
            }
        case .nextSong: step(1, remote: !cmd.local)
        case .previousSong: step(-1, remote: !cmd.local)
        default: break      // handled by SongView
        }
    }

    /// Selection from MIDI / band follow.
    private func selectRemotely(_ id: String?) {
        guard id != selection else { return }
        selection = id
    }

    func step(_ delta: Int, remote: Bool = false) {
        let list = orderedSelections
        guard !list.isEmpty else { return }
        // A song opened from outside the set (Find a song): Next / Previous carry on from where the set was.
        let current = list.firstIndex(of: selection ?? "") ?? lastSetSelection.flatMap { list.firstIndex(of: $0) } ?? -delta
        let target = list[max(0, min(list.count - 1, current + delta))]
        guard target != selection else { return }
        // Set the direction first (so the outgoing song gets the matching exit), then switch.
        songDirection = delta > 0 ? 1 : -1
        DispatchQueue.main.async {
            if remote { self.selectRemotely(target) } else { self.selection = target }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.songDirection = 0 }
        }
    }

    private func selectionChanged() {
        leadSendSelection()
        if let (file, _, _) = resolveSelection() { ProPresenterFollow.shared.songOpened(file.id) }
        #if DEBUG
        Self.debugLog("selected \(selection ?? "nil")")
        #endif
        guard let new = selection, let set = activeSet,
              let i = set.items.firstIndex(where: { "item:" + $0.id.uuidString == new }), !set.items[i].isMoment else { return }
        // "When a song opens" rules: Helix snapshot and guitar EQ, Morningstar names, backing tracks…
        let guitars = GuitarStore.shared
        let g = guitars.guitar(for: set.items[i], in: set)
        if let g { midi.lastGuitarName = g.name }
        RigStore.shared.songOpened(SongContext(position: i + 1, snapshot: set.items[i].helixSnapshot,
                                               guitar: g.map { [$0.level, $0.low, $0.high].map(MyGuitar.cc) },
                                               values: set.items[i].allValues),
                                   switchNames: library.helixSwitchNames(set), follower: band.role == .follow, midi: midi)
    }

    /// Sends the open song's guitar again after a change.
    func resendGuitar() {
        guard let itemID = openItemID, let set = activeSet,
              let item = set.items.first(where: { $0.id == itemID }),
              let g = GuitarStore.shared.guitar(for: item, in: set) else { return }
        midi.sendHelixGuitar(g)
    }

    // MARK: Band follow mode

    private var currentSelectMessage: BandMessage? {
        // A moment: its place in the set (followers find it by position; it has no song).
        if let id = openItemID, let set = activeSet, let i = set.items.firstIndex(where: { $0.id == id }), set.items[i].isMoment {
            return .select(position: i + 1, songID: "")
        }
        guard selection != nil, let (file, _, itemID) = resolveSelection() else { return nil }
        let pos = activeSet?.items.firstIndex { $0.id == itemID }.map { $0 + 1 }
        return .select(position: pos, songID: file.id)
    }

    private func leadSendSelection() {
        guard let m = currentSelectMessage else { return }
        if activeSet == nil, let (file, _, _) = resolveSelection() { band.send(.song(library.sharedSong(file))) }
        band.send(m)
    }

    func leadSendSet() {
        if let set = activeSet { band.send(.set(library.makeSetBundle(set))) } else { band.leftSet() }
    }

    /// Follower: show the song the leader picked.
    private func followLeader(_ pick: BandSync.LeaderSelection) {
        guard band.role == .follow else { return }
        if let id = pick.selectionID(in: library) { selectRemotely(id) }
        BandSync.log("select \(pick.position.map(String.init) ?? "nil") \(pick.songID); activeSet \(activeSet?.name ?? "nil"); selection \(selection ?? "nil"), resolves \(resolveSelection().map { $0.0.id } ?? "NO")")
    }

    #if DEBUG
    /// -sessionLog: song changes go to Documents/session-log.txt (workspace testing).
    static func debugLog(_ line: String) {
        guard ProcessInfo.processInfo.arguments.contains("-sessionLog"),
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("session-log.txt")
        let text = "\(Date().formatted(date: .omitted, time: .standard)) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }
    #endif
}
