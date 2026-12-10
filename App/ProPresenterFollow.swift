import SwiftUI
import Combine
import ProPresenterKit

/// StageCharts and ProPresenter keeping together, in one direction or the other (off unless turned on, per device):
/// - StageCharts follows: when ProPresenter's operator puts up a song, this device opens it (from the loaded set if
///   it's there) and moves to the section on screen. On a band leader the band follows too.
/// - ProPresenter follows, for churches without a lyrics operator: the song opened here gets its presentation ready
///   in ProPresenter, and each section a musician moves to (section pedal, keys, buttons) goes on screen.
@MainActor
final class ProPresenterFollow: ObservableObject {
    static let shared = ProPresenterFollow()

    enum Direction: String, CaseIterable, Identifiable {
        case follow, lead
        var id: String { rawValue }
        var title: String { self == .follow ? "StageCharts follows ProPresenter" : "ProPresenter follows StageCharts" }
    }

    /// The ProPresenter kept together with; nil = off (the default).
    @Published var computerID: UUID? = UUID(uuidString: UserDefaults.standard.string(forKey: "propresenter.follow") ?? "") {
        didSet {
            UserDefaults.standard.set(computerID?.uuidString ?? "", forKey: "propresenter.follow")
            restart()
        }
    }
    @Published var direction: Direction = Direction(rawValue: UserDefaults.standard.string(forKey: "propresenter.direction") ?? "") ?? .follow {
        didSet {
            UserDefaults.standard.set(direction.rawValue, forKey: "propresenter.direction")
            restart()
        }
    }
    /// Following: also move to the section on screen (else only the song follows).
    @Published var followsSections: Bool = UserDefaults.standard.object(forKey: "propresenter.followSections") as? Bool ?? true {
        didSet { UserDefaults.standard.set(followsSections, forKey: "propresenter.followSections") }
    }
    /// Leading: put the song's first slide on screen when it opens (else it's only made ready, and the first
    /// section moved to puts it up).
    @Published var showsFirstSlide: Bool = UserDefaults.standard.bool(forKey: "propresenter.showsFirstSlide") {
        didSet { UserDefaults.standard.set(showsFirstSlide, forKey: "propresenter.showsFirstSlide") }
    }

    var isFollowing: Bool { computerID != nil && direction == .follow }
    var isLeading: Bool { computerID != nil && direction == .lead }

    private func restart() {
        lastKey = nil; lastGroup = nil; lastSongID = nil
        pendingSection?.cancel()
        showing = nil
        leading = nil; leadPresentation = nil; leadGroup = nil; leadToken = nil
        if isFollowing { evaluate() }
        if isLeading, let s = currentSongID { lead(s) }
    }

    /// What's being followed, for the settings page.
    struct Showing: Equatable {
        var presentation: String
        var songID: String?
        var songTitle: String?
        var linked = false
        var group: String?
        var section: String?
    }
    @Published private(set) var showing: Showing?

    private var library: SongLibrary?
    private var midi: MIDIController?
    private var bag: Set<AnyCancellable> = []
    private var lastKey: String?          // presentation followed (its id, else name)
    private var lastGroup: Int?           // group index moved to, in that presentation
    private var lastSongID: String?       // song opened for it
    private var pendingSection: DispatchWorkItem?

    /// Wired once for the app.
    func attach(library: SongLibrary, midi: MIDIController) {
        guard self.library == nil else { return }
        self.library = library
        self.midi = midi
        #if DEBUG
        // -proPresenterFollow <name>: follow that ProPresenter this run (testing, screenshots).
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-proPresenterFollow"), i + 1 < a.count,
           let c = ProPresenterStore.shared.computer(named: a[i + 1]) { direction = .follow; computerID = c.id }
        // -proPresenterLead <name>: ProPresenter follows this device this run.
        if let i = a.firstIndex(of: "-proPresenterLead"), i + 1 < a.count,
           let c = ProPresenterStore.shared.computer(named: a[i + 1]) { direction = .lead; computerID = c.id }
        #endif
        // Status arrives in pieces (presentation, then slide): wait for it to settle before acting.
        ProPresenterStore.shared.live.$statuses
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.evaluate() }
            .store(in: &bag)
        // A presentation linked to a song (here or on another device sharing the library), or songs added: look again.
        library.$settings
            .map { $0.compactMapValues(\.proPresenterName) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.evaluate()
                // A presentation chosen for the open song: get that one ready.
                if self.isLeading, let s = self.currentSongID, self.leading?.linkName != self.library?.settings(for: s).proPresenterName {
                    self.lead(s)
                }
            }
            .store(in: &bag)
        // Leading: a ProPresenter that connects (or reconnects) gets the open song.
        ProPresenterStore.shared.$states
            .map { [weak self] states in self?.computerID.flatMap { states[$0] }.map { if case .connected = $0 { return true }; return false } ?? false }
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isLeading, let s = self.currentSongID else { return }
                self.lead(s)
            }
            .store(in: &bag)
        library.$songs
            .map { $0.count }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.evaluate() }
            .store(in: &bag)
    }

    private func evaluate() {
        guard isFollowing, let id = computerID, let library, let midi,
              let p = ProPresenterStore.shared.status(id).presentation else { showing = nil; return }
        let status = ProPresenterStore.shared.status(id)
        let key = p.id.isEmpty ? p.name : p.id
        let match = song(for: p.name, in: library)
        var now = Showing(presentation: p.name, songID: match?.id, songTitle: match?.title, linked: match?.linked ?? false)

        // A new presentation, or the same one now matched to another song (just linked): open the song.
        let newPresentation = key != lastKey || match?.id != lastSongID
        if newPresentation {
            lastKey = key
            lastSongID = match?.id
            lastGroup = nil
            if let songID = match?.id { midi.send(.selectSong(songID)); trail("open \(songID)") }
        }

        guard let songID = match?.id, let slide = status.slideIndex,
              let pos = PPMatch.groupPosition(in: p, slide: slide) else { showing = now; return }
        now.group = pos.name
        let labels = library.song(id: songID)?.song.sections.map(\.label) ?? []
        if let s = PPMatch.section(group: pos.name, occurrence: pos.occurrence, in: labels) {
            now.section = labels[s] ?? "Section \(s + 1)"
            if followsSections, pos.index != lastGroup {
                lastGroup = pos.index
                // A song just opened needs a moment on screen before it can scroll.
                pendingSection?.cancel()
                let work = DispatchWorkItem { [weak midi] in midi?.send(.goToSection(s + 1)) }
                trail("section \(s + 1) \(labels[s] ?? "-")")
                pendingSection = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (newPresentation ? 0.6 : 0), execute: work)
            }
        } else {
            lastGroup = pos.index      // a blank or a part the chart doesn't have: stay put
        }
        showing = now
    }

    /// The song presentation `name` is: one linked to it, else a title match in the loaded set, else in the library.
    func song(for name: String, in library: SongLibrary) -> (id: String, title: String, linked: Bool)? {
        let n = PPMatch.normalized(name)
        guard !n.isEmpty else { return nil }
        if let f = library.songs.first(where: { library.settings(for: $0.id).proPresenterName.map(PPMatch.normalized) == n }) {
            return (f.id, f.song.title, true)
        }
        let setID = UUID(uuidString: UserDefaults.standard.string(forKey: PerformSessionKeys.activeSet) ?? "")
        let inSet = setID.flatMap { library.setList(id: $0) }?.items.compactMap { library.song(id: $0.songID) } ?? []
        for f in inSet + library.songs where PPMatch.titlesMatch(presentation: name, song: f.song.title) {
            return (f.id, f.song.title, false)
        }
        return nil
    }

    // MARK: Leading (ProPresenter follows StageCharts)

    /// What leading found for the open song, for the settings page.
    struct Leading: Equatable {
        var songID: String
        var songTitle: String
        var looked = false                // ProPresenter's presentations have been searched
        var presentationID: String?
        var presentationName: String?
        var linkName: String?             // the song's chosen presentation, if any
        var section: String?              // last section put on screen (or why not)
    }
    @Published private(set) var leading: Leading?
    /// ProPresenter's presentations, last fetched, for choosing one for a song.
    @Published private(set) var presentations: [PPItem] = []
    private var currentSongID: String?
    private var leadPresentation: PPPresentation?
    private var leadGroup: Int?
    private var leadToken: UUID?

    /// The song open on this device changed (PerformSession).
    func songOpened(_ songID: String) {
        guard songID != currentSongID else { return }
        currentSongID = songID
        if isLeading { lead(songID) }
    }

    /// A musician moved to section `index` of song `songID` (SongView).
    func sectionStarted(songID: String, index: Int) {
        guard isLeading, let l = leading, l.songID == songID, let p = leadPresentation, let pid = l.presentationID,
              let library, let id = computerID, let client = ProPresenterStore.shared.client(id), client.isConnected else { return }
        let labels = library.song(id: songID)?.song.sections.map(\.label) ?? []
        guard labels.indices.contains(index) else { return }
        guard let gi = PPMatch.group(forSection: index, labels: labels, in: p, after: leadGroup) else {
            leading?.section = "\(labels[index] ?? "Section \(index + 1)") has no slides"
            return
        }
        leadGroup = gi
        let slide = PPMatch.firstSlide(ofGroup: gi, in: p)
        client.show(presentation: pid, slide: slide)
        leading?.section = p.groups[gi].name
        trail("show \(p.groups[gi].name) (slide \(slide + 1))")
    }

    /// Finds song `songID`'s presentation and gets it ready (or puts its first slide up).
    private func lead(_ songID: String) {
        guard let library, let file = library.song(id: songID), let id = computerID,
              let client = ProPresenterStore.shared.client(id), client.isConnected else { leading = nil; return }
        let title = file.song.title
        let link = library.settings(for: songID).proPresenterName
        leadPresentation = nil; leadGroup = nil
        leading = Leading(songID: songID, songTitle: title, linkName: link)
        let token = UUID()
        leadToken = token
        client.loadPresentations { [weak self] items in
            guard let self, self.leadToken == token else { return }
            self.presentations = items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.leading?.looked = true
            let linked = link.map(PPMatch.normalized).flatMap { l in items.first { PPMatch.normalized($0.name) == l } }
            guard let m = linked ?? items.first(where: { PPMatch.titlesMatch(presentation: $0.name, song: title) }) else {
                self.trail("no presentation for \(title)")
                return
            }
            self.leading?.presentationID = m.id
            self.leading?.presentationName = m.name
            if self.showsFirstSlide {
                client.show(presentation: m.id, slide: 0)
                self.trail("show \(m.name) slide 1")
            } else {
                client.ready(presentation: m.id)
                self.trail("ready \(m.name)")
            }
            client.details(of: m.id) { [weak self] p in
                guard let self, self.leadToken == token else { return }
                self.leadPresentation = p
            }
        }
    }

    /// Makes presentation `name` the one for song `songID` (nil name: back to matching by title).
    func choosePresentation(_ name: String?, for songID: String) {
        library?.update(songID) { $0.proPresenterName = name }
    }

    /// The library's songs by title, for choosing one to link.
    var songChoices: [(id: String, title: String)] {
        (library?.songs ?? []).map { ($0.id, $0.song.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Makes `songID` the song for presentation `name` (nil songID: forget the link), on every device sharing the library.
    func link(presentation name: String, to songID: String?) {
        guard let library else { return }
        let n = PPMatch.normalized(name)
        for f in library.songs where library.settings(for: f.id).proPresenterName.map(PPMatch.normalized) == n && f.id != songID {
            library.update(f.id) { $0.proPresenterName = nil }
        }
        if let songID { library.update(songID) { $0.proPresenterName = name } }
    }
}

#if DEBUG
extension ProPresenterFollow {
    private static var trailLines: [String] = []
    fileprivate func trail(_ s: String) { Self.trailLines.append(s) }

    /// -proPresenterFollowTest (with a stand-in from -proPresenterHost api:PORT): opens another song, follows the
    /// stand-in while its operator moves through Way Maker, then links the presentation to another song and back.
    /// Writes pp-follow.txt.
    func selfTest() async {
        guard let library, let midi, let c = ProPresenterStore.shared.computers.first(where: { $0.name.hasPrefix("Test ") }),
              let other = library.songs.first(where: { !$0.song.title.contains("Way") }) else { return }
        var log: [String] = []
        func note(_ what: String) {
            let s = showing.map { "\($0.presentation) → \($0.songTitle ?? "no song")\($0.linked ? " (chosen)" : "") · \($0.group ?? "-") → \($0.section ?? "-")" } ?? "nothing"
            log.append("\(what): \(s) | sent: \(Self.trailLines.joined(separator: ", "))")
            Self.trailLines.removeAll()
        }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let saved = computerID
        computerID = nil
        midi.send(.selectSong(other.id))
        for _ in 0..<50 where !ProPresenterStore.shared.isConnected(c.id) { await sleep(0.2) }
        await sleep(1)
        Self.trailLines.removeAll()
        direction = .follow
        computerID = c.id
        await sleep(1.5)
        note("follow on")
        let port = c.port
        for step in 1...4 {
            _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/fake/advance")!)
            await sleep(1.2)
            note("operator next \(step)")
        }
        if let blm = library.songs.first(where: { $0.song.title == "Build My Life" }) {
            link(presentation: "Way Maker", to: blm.id)
            await sleep(1.2)
            note("chose Build My Life")
            link(presentation: "Way Maker", to: nil)
            await sleep(1.2)
            note("back to title")
        }
        computerID = nil
        await sleep(0.5)
        note("follow off")
        computerID = saved
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pp-follow.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

extension ProPresenterFollow {
    /// -proPresenterLeadTest (with a stand-in from -proPresenterHost): ProPresenter follows this device through Way
    /// Maker's sections, a song with no presentation gets one chosen and back, and "show the first slide".
    /// Writes pp-lead.txt.
    func leadSelfTest() async {
        guard let library, let midi, let c = ProPresenterStore.shared.computers.first(where: { $0.name.hasPrefix("Test ") }),
              let way = library.songs.first(where: { $0.song.title == "Way Maker" }),
              let other = library.songs.first(where: { $0.song.title.hasPrefix("Amazing") }) else { return }
        var log: [String] = []
        func note(_ what: String) {
            let l = leading.map { "\($0.songTitle) → \($0.presentationName ?? ($0.looked ? "none" : "looking"))\($0.linkName != nil ? " (chosen)" : "") · \($0.section ?? "-")" } ?? "nothing"
            log.append("\(what): \(l) | sent: \(Self.trailLines.joined(separator: ", "))")
            Self.trailLines.removeAll()
        }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func section(_ label: String) -> Int? { way.song.sections.firstIndex { $0.label == label }.map { $0 + 1 } }
        let saved = (computerID, direction, showsFirstSlide)
        computerID = nil
        showsFirstSlide = false
        midi.send(.selectSong(other.id))
        for _ in 0..<50 where !ProPresenterStore.shared.isConnected(c.id) { await sleep(0.2) }
        await sleep(1)
        direction = .lead
        computerID = c.id
        await sleep(1.5)
        Self.trailLines.removeAll()
        midi.send(.selectSong(way.id)); await sleep(1.5); note("open Way Maker")
        for label in ["Verse 1", "Chorus", "Intro"] {
            if let n = section(label) { midi.send(.goToSection(n)); await sleep(1.2); note("go to \(label)") }
        }
        midi.send(.selectSong(other.id)); await sleep(1.5); note("open \(other.song.title)")
        choosePresentation("Holy Forever", for: other.id); await sleep(1.5); note("chose Holy Forever")
        choosePresentation(nil, for: other.id); await sleep(1.5); note("back to title")
        showsFirstSlide = true
        midi.send(.selectSong(way.id)); await sleep(1.5); note("open Way Maker, first slide on")
        computerID = nil
        (computerID, direction, showsFirstSlide) = saved
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pp-lead.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
#else
extension ProPresenterFollow {
    fileprivate func trail(_ s: String) {}
}
#endif

/// The loaded-set default PerformSession keeps (readable here without needing iPadOS 18).
enum PerformSessionKeys {
    static let activeSet = "activeSetID"
}
