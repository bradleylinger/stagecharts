import Foundation
import CoreMIDI
import StageMIDI
import ProPresenterKit
import ChordProKit

/// Commands the views act on (from MIDI, keyboard or toolbar).
enum MIDIAction: Equatable {
    case selectProgram(Int)          // 1-128 (Ableton numbering), by list position
    case selectSong(String)          // song id
    case selectSetPosition(Int)      // 1-based position in the loaded set
    case goToSection(Int)            // 1-based section number
    case nextSong, previousSong
    case pageDown, pageUp
    case nextSection, previousSection
    case scrollTo(Double)            // 0...1 of the chart
    case scrollBy(Int)               // knob steps: + = down the chart
    case keyUp, keyDown
    case clickStartStop, tapTempo, padOnOff, padEngage, trackStartStop    // handled by StageAudio, never reach the views
    case autoscroll                  // the chart on screen

    init(_ resolved: ResolvedAction) {
        switch resolved {
        case .scroll(let f): self = .scrollTo(f)
        case .scrollKnob: self = .scrollBy(0)        // handle() fills in the steps
        case .selectSongProgram(let n): self = .selectProgram(n)
        case .selectSong(let id): self = .selectSong(id)
        case .selectSetPosition(let n): self = .selectSetPosition(n)
        case .goToSection(let n): self = .goToSection(n)
        case .perform(let a):
            switch a {
            case .pageDown: self = .pageDown
            case .pageUp: self = .pageUp
            case .nextSection: self = .nextSection
            case .previousSection: self = .previousSection
            case .nextSong: self = .nextSong
            case .previousSong: self = .previousSong
            case .keyUp: self = .keyUp
            case .keyDown: self = .keyDown
            case .scrollPosition: self = .scrollTo(0)
            case .scrollKnob: self = .scrollBy(0)
            case .goToSection: self = .goToSection(1)
            case .clickStartStop: self = .clickStartStop
            case .tapTempo: self = .tapTempo
            case .padOnOff: self = .padOnOff
            case .padEngage: self = .padEngage
            case .autoscroll: self = .autoscroll
            case .trackStartStop: self = .trackStartStop
            }
        }
    }

    var label: String {
        switch self {
        case .selectProgram(let n): return "Song at position \(n)"
        case .selectSong: return "Select song"
        case .selectSetPosition(let n): return "Set song \(n)"
        case .goToSection(let n): return "Go to section \(n)"
        case .scrollTo(let f): return String(format: "Scroll to %.0f%%", f * 100)
        case .scrollBy(let n): return n >= 0 ? "Scroll down \(n)" : "Scroll up \(-n)"
        case .nextSong: return StageAction.nextSong.title
        case .previousSong: return StageAction.previousSong.title
        case .pageDown: return StageAction.pageDown.title
        case .pageUp: return StageAction.pageUp.title
        case .nextSection: return StageAction.nextSection.title
        case .previousSection: return StageAction.previousSection.title
        case .keyUp: return StageAction.keyUp.title
        case .keyDown: return StageAction.keyDown.title
        case .clickStartStop: return StageAction.clickStartStop.title
        case .tapTempo: return StageAction.tapTempo.title
        case .padOnOff: return StageAction.padOnOff.title
        case .padEngage: return StageAction.padEngage.title
        case .autoscroll: return StageAction.autoscroll.title
        case .trackStartStop: return StageAction.trackStartStop.title
        }
    }
}

struct MIDILogEntry: Identifiable {
    let id = UUID()
    let time = Date()
    let message: String
    let result: String?
}

/// What learn mode is waiting to assign.
enum LearnTarget: Equatable {
    case action(StageAction)
    /// From Connections: adds a trigger for the action (its second one if it already has one).
    case addAction(StageAction)
    case song(id: String)
    /// A footswitch for a video switcher (Settings → Video switchers).
    case switcherButton(UUID)
    /// A footswitch or pedal for a mixer.
    case mixerButton(UUID)
    /// A control for ProPresenter.
    case proPresenterButton(UUID)
}

extension LearnTarget {
    /// The MIDI map or a song (not a footswitch).
    var isMapOrSong: Bool {
        switch self { case .action, .addAction, .song: return true; default: return false }
    }
}

/// Learning a message that already does something else: the question waiting for the user.
struct LearnConflict: Identifiable {
    let id = UUID()
    /// What was being learned.
    let target: LearnTarget
    let message: MIDIMessage
    /// The message as shown ("Ch 1 · CC 20").
    let title: String
    /// What it already does, for the question.
    let uses: [String]

    var footswitch: UUID? {
        switch target { case .switcherButton(let id), .mixerButton(let id), .proPresenterButton(let id): return id; default: return nil }
    }
}

/// Receives MIDI from every source (network session, USB, Bluetooth, virtual) and publishes actions.
@MainActor
final class MIDIController: ObservableObject {
    struct Command: Equatable {
        let seq: Int
        let action: MIDIAction
        var local = false      // true = the user did this on this device (swipe, tap): may be announced to Ableton
    }

    @Published var mapping: MIDIMapping { didSet { saveMapping() } }
    @Published private(set) var command: Command?
    @Published private(set) var log: [MIDILogEntry] = []
    @Published private(set) var sourceNames: [String] = []
    @Published private(set) var status = "Starting…"
    @Published var learning: LearnTarget?
    /// A footswitch learned a message something else already uses: waiting for the user to choose (see `resolveConflict`).
    @Published private(set) var learnConflict: LearnConflict?
    @Published private(set) var learnNotice: String?
    /// The last trigger learned from Connections (for naming it).
    @Published var lastLearned: MIDITrigger?

    /// Wired to the song library by the app.
    var songTriggers: () -> [(id: String, trigger: MIDITrigger)] = { [] }
    var onLearnSongTrigger: ((String, MIDITrigger) -> Void)?
    var onActionClaimedTrigger: ((MIDITrigger) -> Void)?
    var songTitle: (String) -> String = { $0 }
    /// Number of songs in the loaded set list (nil when browsing the Library).
    var activeSetLength: () -> Int? = { nil }

    /// MIDI clock: send, receive or pass through (see MIDIClock.swift).
    nonisolated let clock = MIDIClockEngine()
    /// MIDI thru routes (input / channel → output / channel), applied on the MIDI thread.
    nonisolated let router = MIDIRouter()
    @Published var routes: [MIDIRoute] = (UserDefaults.standard.data(forKey: "midiRoutes")
        .flatMap { try? JSONDecoder().decode([MIDIRoute].self, from: $0) }) ?? [] {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(routes), forKey: "midiRoutes")
            router.setRoutes(routes)
        }
    }
    /// Inputs and outputs for the route pickers (unique ID + name with connection kind).
    @Published private(set) var inputs: [MIDIEndpointInfo] = []
    @Published private(set) var outputs: [MIDIEndpointInfo] = []
    /// Ableton Link (see LinkSession.swift).
    let link = LinkSession()
    /// Joins other devices' network MIDI sessions and rejoins them (see NetworkJoin.swift).
    let networkJoin = NetworkJoiner()
    /// The click (and later pads): StageCharts' own audio (see StageAudio.swift).
    lazy var audio = StageAudio(link: link)
    @Published var clockMode: MIDIClockMode = MIDIClockMode(rawValue: UserDefaults.standard.string(forKey: "midiClockMode") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(clockMode.rawValue, forKey: "midiClockMode"); clock.setMode(clockMode); watchClock() }
    }
    /// Send mode: also send Start whenever a song is picked (off by default – it starts whatever follows the clock).
    @Published var clockStartOnSong = UserDefaults.standard.bool(forKey: "midiClockStartOnSong") {
        didSet { UserDefaults.standard.set(clockStartOnSong, forKey: "midiClockStartOnSong") }
    }
    @Published private(set) var clockState = MIDIClockEngine.Snapshot()
    private var clockTimer: Timer?

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var destination = MIDIEndpointRef()
    private var outputPort = MIDIPortRef()
    private var virtualSource = MIDIEndpointRef()
    private var connected = Set<MIDIUniqueID>()
    private var seq = 0
    private static let storageKey = "midiMapping.v2"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let m = try? JSONDecoder().decode(MIDIMapping.self, from: data) {
            mapping = m
        } else {
            mapping = MIDIMapping()
        }
        start()
    }

    /// Name this device shows up as in Audio MIDI Setup's network directory.
    var networkSessionName: String {
        let name = MIDINetworkSession.default().networkName
        if !name.isEmpty { return name }
        #if os(macOS)
        return Host.current().localizedName ?? "this Mac"
        #else
        return "this iPad"
        #endif
    }

    private func start() {
        var err = MIDIClientCreateWithBlock("StageCharts" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged {
                Task { @MainActor in self?.connectSources() }
            }
        }
        guard err == noErr else { status = "MIDI unavailable (error \(err))"; return }

        let clock = self.clock
        let router = self.router
        let networkSource = MIDIController.networkEndpoint(source: true)
        let receive: MIDIReceiveBlock = { [weak self] list, refCon in
            // Clock and transport are handled right here on the MIDI thread (timing matters).
            let fromNetwork = refCon.map { MIDIEndpointRef(UInt(bitPattern: $0)) } == networkSource && networkSource != 0
            for (status, word, time) in MIDIController.systemMessages(list) {
                if let forward = clock.received(status, word: word, hostTime: time) {
                    clock.output(forward, 0, !fromNetwork)      // don't echo the network's clock back to it
                }
            }
            if let refCon {
                var uid: MIDIUniqueID = 0
                MIDIObjectGetIntegerProperty(MIDIEndpointRef(UInt(bitPattern: refCon)), kMIDIPropertyUniqueID, &uid)
                router.route(list, sourceID: uid)
            }
            MC8Link.collect(list, source: refCon.map { UInt(bitPattern: $0) } ?? 0)   // SysEx replies (MC8)
            let messages = MIDIController.decode(list)
            guard !messages.isEmpty else { return }
            let source = refCon.map { UInt(bitPattern: $0) } ?? 0
            let time = Date().timeIntervalSinceReferenceDate
            Task { @MainActor in messages.forEach { self?.handle($0, source: source, at: time) } }
        }
        err = MIDIInputPortCreateWithProtocol(client, "StageCharts In" as CFString, ._1_0, &inputPort, receive)
        guard err == noErr else { status = "MIDI input failed (error \(err))"; return }

        // Virtual destination so apps on the same device (e.g. Ableton on the Mac) can target us directly.
        MIDIDestinationCreateWithProtocol(client, "StageCharts" as CFString, ._1_0, &destination, receive)

        // Output: a virtual source other apps can listen to, plus the network session.
        MIDIOutputPortCreate(client, "StageCharts Out" as CFString, &outputPort)
        MIDISourceCreateWithProtocol(client, "StageCharts" as CFString, ._1_0, &virtualSource)
        let (port, source) = (outputPort, virtualSource)
        router.configure(port: port, appsOutput: source)
        MC8Link.shared.configure(port: port)
        router.setRoutes(routes)
        clock.output = { words, time, toNetwork in
            var list = MIDIEventList()
            let packet = MIDIEventListInit(&list, ._1_0)
            var w = words
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, time, w.count, &w)
            let network = MIDIController.networkDestination()
            if toNetwork, network != 0 { MIDISendEventList(port, network, &list) }
            if source != 0 { MIDIReceivedEventList(source, &list) }
        }
        clock.setMode(clockMode)
        watchClock()

        // Network MIDI (RTP-MIDI): makes this device visible in Audio MIDI Setup → Network.
        let session = MIDINetworkSession.default()
        session.isEnabled = true
        session.connectionPolicy = .anyone
        networkJoin.start()

        connectSources()
        status = "Listening"
    }

    /// Connects the input port to every MIDI source (re-run when devices appear/disappear).
    /// The network session's endpoint. On the Mac, Audio MIDI Setup owns the session and MIDINetworkSession's own
    /// endpoints don't reach it, so find "Network Session" among the endpoints (RTP-MIDI driver) instead.
    nonisolated static func networkEndpoint(source: Bool) -> MIDIEndpointRef {
        #if os(macOS)
        let count = source ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations()
        for i in 0..<count {
            let e = source ? MIDIGetSource(i) : MIDIGetDestination(i)
            if connectionKind(e) == "Network" { return e }
        }
        #endif
        let session = MIDINetworkSession.default()
        return source ? session.sourceEndpoint() : session.destinationEndpoint()
    }
    nonisolated static func networkDestination() -> MIDIEndpointRef { networkEndpoint(source: false) }

    /// USB / Bluetooth / Network / IAC / app, from the driver that owns the endpoint's device.
    nonisolated static func connectionKind(_ endpoint: MIDIEndpointRef) -> String? {
        var entity = MIDIEntityRef(), device = MIDIDeviceRef()
        guard MIDIEndpointGetEntity(endpoint, &entity) == noErr, MIDIEntityGetDevice(entity, &device) == noErr else {
            return "app"      // virtual source published by another app (e.g. Ableton, Playback)
        }
        var owner: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(device, kMIDIPropertyDriverOwner, &owner)
        let o = (owner?.takeRetainedValue() as String?) ?? ""
        if o.contains("USB") { return "USB" }
        if o.contains("Bluetooth") || o.contains("BLE") { return "Bluetooth" }
        if o.contains("RTP") || o.contains("Network") { return "Network" }
        if o.contains("IAC") { return "IAC" }
        return nil
    }

    func connectSources() {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            var uid: MIDIUniqueID = 0
            MIDIObjectGetIntegerProperty(src, kMIDIPropertyUniqueID, &uid)
            if src == virtualSource { continue }     // our own output: listening to it would loop
            if !connected.contains(uid),
               MIDIPortConnectSource(inputPort, src, UnsafeMutableRawPointer(bitPattern: UInt(src))) == noErr {
                connected.insert(uid)
            }
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &name)
            let n = (name?.takeRetainedValue() as String?) ?? "Source \(i + 1)"
            names.append(Self.connectionKind(src).map { "\(n) · \($0)" } ?? n)
        }
        sourceNames = names

        var ins: [MIDIEndpointInfo] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            guard src != virtualSource else { continue }
            ins.append(Self.info(src))
        }
        inputs = ins
        var outs: [MIDIEndpointInfo] = [], map: [Int32: MIDIEndpointRef] = [:]
        for i in 0..<MIDIGetNumberOfDestinations() {
            let d = MIDIGetDestination(i)
            guard d != destination else { continue }       // our own input
            let inf = Self.info(d)
            outs.append(inf); map[inf.id] = d
        }
        outputs = outs
        router.setDestinations(map)
        rebindRoutes()
    }

    /// A route remembers its ports by ID, which differs between computers (an imported rig) and can change when
    /// a device is plugged in elsewhere. When a route's port isn't here but exactly one port with its name is,
    /// the route moves to that port.
    func rebindRoutes() {
        func plain(_ s: String) -> String { s.components(separatedBy: " · ").first ?? s }
        func match(_ id: Int32, _ name: String, in list: [MIDIEndpointInfo]) -> Int32? {
            guard !list.contains(where: { $0.id == id }) else { return nil }
            let same = list.filter { plain($0.name) == name }
            return same.count == 1 ? same[0].id : nil
        }
        var fixed = routes
        for i in fixed.indices {
            if fixed[i].sourceID != 0, let id = match(fixed[i].sourceID, fixed[i].sourceName, in: inputs) { fixed[i].sourceID = id }
            if fixed[i].destID != MIDIRoute.appsOutput, let id = match(fixed[i].destID, fixed[i].destName, in: outputs) { fixed[i].destID = id }
        }
        if fixed != routes { routes = fixed }
    }

    nonisolated static func info(_ e: MIDIEndpointRef) -> MIDIEndpointInfo {
        var uid: MIDIUniqueID = 0
        MIDIObjectGetIntegerProperty(e, kMIDIPropertyUniqueID, &uid)
        var name: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name)
        let n = (name?.takeRetainedValue() as String?) ?? "MIDI \(uid)"
        return MIDIEndpointInfo(id: uid, name: connectionKind(e).map { "\(n) · \($0)" } ?? n)
    }

    // MARK: Decoding

    /// Extracts MIDI 1.0 channel-voice messages from a Universal MIDI Packet event list.
    nonisolated static func decode(_ list: UnsafePointer<MIDIEventList>) -> [MIDIMessage] {
        var out: [MIDIMessage] = []
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            withUnsafeBytes(of: packet.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                var i = 0
                while i < count {
                    let w = words[i]
                    let type = w >> 28
                    if type == 0x2, let m = MIDIMessage(status: UInt8((w >> 16) & 0xFF),
                                                        data1: Int((w >> 8) & 0x7F), data2: Int(w & 0x7F)) {
                        out.append(m)
                    }
                    // UMP sizes by message type: 0,1,2 = 1 word; 3,4 = 2 words; 5 = 4 words.
                    switch type { case 0x3, 0x4: i += 2; case 0x5: i += 4; default: i += 1 }
                }
            }
        }
        return out
    }

    /// System real-time / common messages (clock, start, continue, stop, song position) with their timestamps.
    nonisolated static func systemMessages(_ list: UnsafePointer<MIDIEventList>) -> [(UInt8, UInt32, UInt64)] {
        var out: [(UInt8, UInt32, UInt64)] = []
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount), time = packet.pointee.timeStamp
            withUnsafeBytes(of: packet.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                var i = 0
                while i < count {
                    let w = words[i], type = w >> 28
                    if type == 0x1 { out.append((UInt8((w >> 16) & 0xFF), w, time)) }
                    switch type { case 0x3, 0x4: i += 2; case 0x5: i += 4; default: i += 1 }
                }
            }
        }
        return out
    }

    /// Publishes the clock's tempo / transport a few times a second while the clock is on.
    private func watchClock() {
        clockTimer?.invalidate(); clockTimer = nil
        clockState = clock.snapshot
        guard clockMode != .off else { return }
        clockTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let s = self.clock.snapshot
                if s.bpm.map({ ($0 * 10).rounded() }) != self.clockState.bpm.map({ ($0 * 10).rounded() })
                    || s.running != self.clockState.running || (s.lastTick == nil) != (self.clockState.lastTick == nil) {
                    self.clockState = s
                }
            }
        }
    }

    /// The song on screen changed: in send mode the clock follows its tempo (and may send Start).
    func songTempoChanged(_ bpm: Int?, songID: String? = nil, time: String? = nil, key: Key? = nil,
                          choices: SongAudio? = nil) {
        if let songID { audio.songChanged(id: songID, bpm: bpm, time: time, key: key, choices: choices ?? SongAudio()) }
        link.songTempoChanged(bpm)
        guard clockMode == .send, let bpm, bpm > 0 else { return }
        clock.setTempo(Double(bpm))
        if clockStartOnSong { clock.start() }
        clockState = clock.snapshot
    }

    func clockStart() { clock.start(); clockState = clock.snapshot }
    func clockStop() { clock.stop(); clockState = clock.snapshot }

    // MARK: Handling

    private var knob = KnobTracker()
    private var duplicates = DuplicateFilter()

    private func handle(_ m: MIDIMessage, source: UInt = 0, at time: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        if duplicates.isDuplicate(m, source: source, at: time) {
            record(m.description, "Ignored: same message from a second input")
            return
        }
        if let target = learning, learn(m, for: target) { return }
        // Footswitches first, then the MIDI map: a message mapped to both (chosen when it was learned) does both.
        let pressed = pressDeviceButtons(m)
        let resolved = mapping.resolve(m, songTriggers: songTriggers(), setLength: activeSetLength(), fallbacks: !pressed)
        var action = resolved.map(MIDIAction.init)
        if case .scrollKnob(let v)? = resolved {
            let steps = knob.steps(for: v)
            action = steps == 0 ? nil : .scrollBy(steps)
        }
        if pressed && action == nil { return }
        if let a = action, PedalGuard.guards(a), !PedalGuard.allow() {
            record(m.description, "Ignored: pressed again within \(PedalGuard.window) s (Settings → Pedals & scrolling)")
            return
        }
        var label = action?.label
        if case .selectSong(let id)? = action { label = "Song: " + songTitle(id) }
        record(m.description, label)
        if let action { send(action) }
    }

    #if DEBUG
    /// Testing: handles a message as if it arrived from a MIDI input.
    func simulate(_ m: MIDIMessage) { handle(m) }
    #endif

    /// Mixer and switcher footswitches and pedals this message works (on the channel each was learned on). A CC's
    /// release (value 0) and a note off only count for a pedal or a switch the action follows.
    private func pressDeviceButtons(_ m: MIDIMessage) -> Bool {
        let value: Int
        switch m {
        case .controlChange(_, _, let v): value = v
        case .noteOn: value = 127
        case .programChange: value = 127
        case .noteOff: value = 0
        }
        // A note off works the same note's footswitches that follow the switch.
        var probe = m
        if case .noteOff(let c, let n) = m { probe = .noteOn(channel: c, note: n, velocity: 1) }
        let rig = DeviceMappingStore.shared
        var handled = false
        for b in rig.switcherButtons where b.trigger?.matches(probe) == true {
            handled = true
            guard value > 0 || b.usesValue else { continue }
            let label = b.name.isEmpty ? "Switcher MIDI mapping" : b.name
            if case .tBar = b.action {
                pedal(b.id, value) { v in SwitcherStore.shared.perform(b.action, on: b.switcher, manual: true, label: label, value: v) }
            } else {
                let action = b.action(for: value)
                record(m.description, "\(b.switcher): \(action.summary)")
                SwitcherStore.shared.perform(action, on: b.switcher, manual: true, label: label, value: value)
            }
        }
        for b in rig.mixerButtons where b.trigger?.matches(probe) == true {
            handled = true
            guard value > 0 || b.action.usesValue else { continue }
            let label = b.name.isEmpty ? "Mixer MIDI mapping" : b.name
            if b.action.usesValue {
                pedal(b.id, value) { v in MixerRemote.shared.perform(b.action, on: b.mixer, value: v, manual: true, label: label) }
            } else {
                record(m.description, "\(b.mixer): \(b.action.summary())")
                MixerRemote.shared.perform(b.action, on: b.mixer, value: value, manual: true, label: label)
            }
        }
        for b in rig.proPresenterButtons where b.trigger?.matches(probe) == true {
            handled = true
            guard value > 0 else { continue }          // a press; the release does nothing
            record(m.description, "\(b.computer): \(b.command.summary)")
            ProPresenterStore.shared.perform(b.command, on: b.computer, label: b.name.isEmpty ? "ProPresenter MIDI mapping" : b.name)
        }
        return handled
    }

    /// Pedals send a stream of values: send the latest at most every 20 ms, in order.
    private var pedalLatest: [UUID: Int] = [:]
    private var pedalBusy: Set<UUID> = []
    private func pedal(_ id: UUID, _ value: Int, _ send: @escaping (Int) -> Void) {
        pedalLatest[id] = value
        guard !pedalBusy.contains(id) else { return }
        pedalBusy.insert(id)
        Task { @MainActor [weak self] in
            while let self, let v = self.pedalLatest.removeValue(forKey: id) {
                send(v)
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            self?.pedalBusy.remove(id)
        }
    }

    /// Returns true if the message was consumed by learn mode.
    private func learn(_ m: MIDIMessage, for target: LearnTarget, asked: Bool = false) -> Bool {
        // The MIDI map and songs: a message a footswitch already uses asks first (both would happen).
        if !asked, target.isMapOrSong, MIDITrigger(learningForSong: m) != nil {
            let uses = footswitchUses(m)
            if !uses.isEmpty {
                learnConflict = LearnConflict(target: target, message: m, title: MIDITrigger(learningForSong: m)!.description, uses: uses)
                record(m.description, "Learned: already used, asking")
                learning = nil
                return true
            }
        }
        switch target {
        case .action(let action):
            guard var trigger = MIDITrigger(learning: m, for: action) else { return false }
            if mapping.listenChannel != 0 { trigger.channel = nil }   // follows the listen channel
            let displaced = mapping.assign(trigger, to: action)
            onActionClaimedTrigger?(trigger)
            learnNotice = "\(action.title) ← \(trigger)"
                + (displaced.map { " (removed from \($0.title))" } ?? "")
        case .addAction(let action):
            guard var trigger = MIDITrigger(learning: m, for: action) else { return false }
            if mapping.listenChannel != 0 { trigger.channel = nil }
            var displaced: StageAction?
            if mapping.bindings[action.rawValue] == nil || mapping.bindings[action.rawValue] == trigger {
                displaced = mapping.assign(trigger, to: action)
            } else {
                for other in StageAction.allCases where other != action {
                    if mapping.bindings[other.rawValue] == trigger { mapping.bindings[other.rawValue] = nil; displaced = other }
                    if mapping.extraBindings[other.rawValue] == trigger { mapping.extraBindings[other.rawValue] = nil; displaced = other }
                }
                mapping.extraBindings[action.rawValue] = trigger
            }
            onActionClaimedTrigger?(trigger)
            lastLearned = trigger
            learnNotice = "\(action.title) ← \(trigger)" + (displaced.map { " (removed from \($0.title))" } ?? "")
        case .song(let id):
            guard var trigger = MIDITrigger(learningForSong: m) else { return false }
            if mapping.listenChannel != 0 { trigger.channel = nil }
            mapping.release(trigger)
            onLearnSongTrigger?(id, trigger)
            learnNotice = "\(songTitle(id)) ← \(trigger)"
        case .switcherButton(let id), .mixerButton(let id), .proPresenterButton(let id):
            guard let trigger = MIDITrigger(learningForSong: m) else { return false }
            let uses = asked ? [] : usesOf(trigger, message: m, except: id)
            if uses.isEmpty {
                assignFootswitch(id, trigger)
            } else {
                // Already does something else: ask whether to move it here or do both.
                learnConflict = LearnConflict(target: target, message: m, title: trigger.description, uses: uses)
                record(m.description, "Learned: already used, asking")
                learning = nil
                return true
            }
        }
        record(m.description, "Learned")
        learning = nil
        return true
    }

    /// What a message already does, other than footswitch `id`: MIDI map actions, songs, other footswitches.
    private func usesOf(_ trigger: MIDITrigger, message m: MIDIMessage, except id: UUID) -> [String] {
        var uses: [String] = []
        let follow = mapping.listenChannel != 0
        if !follow || m.channel == mapping.listenChannel {
            for a in StageAction.allCases {
                if mapping.bindings[a.rawValue]?.matches(m, ignoreChannel: follow) == true
                    || mapping.extraBindings[a.rawValue]?.matches(m, ignoreChannel: follow) == true {
                    uses.append("StageCharts: \(a.title)")
                }
            }
            for (song, t) in songTriggers() where t.matches(m, ignoreChannel: follow) { uses.append("Opens “\(songTitle(song))”") }
        }
        for b in DeviceMappingStore.shared.everyMapping where b.id != id && b.trigger == trigger {
            uses.append("\(b.name.isEmpty ? b.what : b.name) (\(b.device))")
        }
        return uses
    }

    /// The footswitches a message works.
    private func footswitchUses(_ m: MIDIMessage) -> [String] {
        DeviceMappingStore.shared.everyMapping.filter { $0.trigger?.matches(m) == true }
            .map { "\($0.name.isEmpty ? $0.what : $0.name) (\($0.device))" }
    }

    private func assignFootswitch(_ id: UUID, _ trigger: MIDITrigger) {
        var p = DeviceMappingStore.shared.all
        var name = ""
        if let i = p.switcherButtons.firstIndex(where: { $0.id == id }) {
            p.switcherButtons[i].trigger = trigger; name = p.switcherButtons[i].name
        } else if let i = p.mixerButtons.firstIndex(where: { $0.id == id }) {
            p.mixerButtons[i].trigger = trigger; name = p.mixerButtons[i].name
        } else if let i = p.proPresenterButtons.firstIndex(where: { $0.id == id }) {
            p.proPresenterButtons[i].trigger = trigger; name = p.proPresenterButtons[i].name
        } else { return }
        DeviceMappingStore.shared.all = p
        learnNotice = "\(name.isEmpty ? "Mapping" : name) ← \(trigger)"
    }

    enum ConflictChoice { case onlyHere, both, cancel }

    /// The user's answer to `learnConflict`.
    func resolveConflict(_ choice: ConflictChoice) {
        guard let c = learnConflict else { return }
        learnConflict = nil
        guard choice != .cancel else { return }
        let m = c.message
        if choice == .onlyHere {
            if c.footswitch != nil {
                // Off the MIDI map, songs and other footswitches.
                let follow = mapping.listenChannel != 0
                if !follow || m.channel == mapping.listenChannel {
                    for a in StageAction.allCases {
                        if mapping.bindings[a.rawValue]?.matches(m, ignoreChannel: follow) == true { mapping.bindings[a.rawValue] = nil }
                        if mapping.extraBindings[a.rawValue]?.matches(m, ignoreChannel: follow) == true { mapping.extraBindings[a.rawValue] = nil }
                    }
                    if let t = MIDITrigger(learningForSong: m) {     // songs let it go (theirs may have no channel)
                        onActionClaimedTrigger?(t)
                        onActionClaimedTrigger?(MIDITrigger(t.kind, t.number))
                    }
                }
            }
            // Off the footswitches (other than the one learning).
            var p = DeviceMappingStore.shared.all
            for j in p.switcherButtons.indices where p.switcherButtons[j].id != c.footswitch && p.switcherButtons[j].trigger?.matches(m) == true {
                p.switcherButtons[j].trigger = nil
            }
            for j in p.mixerButtons.indices where p.mixerButtons[j].id != c.footswitch && p.mixerButtons[j].trigger?.matches(m) == true {
                p.mixerButtons[j].trigger = nil
            }
            for j in p.proPresenterButtons.indices where p.proPresenterButtons[j].id != c.footswitch && p.proPresenterButtons[j].trigger?.matches(m) == true {
                p.proPresenterButtons[j].trigger = nil
            }
            DeviceMappingStore.shared.all = p
        }
        _ = learn(m, for: c.target, asked: true)
        learnNotice = (learnNotice ?? "") + (choice == .onlyHere ? " (removed from " : " (also: ") + c.uses.joined(separator: ", ") + ")"
    }

    /// Helix: recall snapshot `index` (0–7) now, through the rig's snapshot rule (number and channel from Settings → Helix).
    func sendHelixSnapshot(_ index: Int) {
        RigStore.shared.runHelix(snapshot: true, SongContext(snapshot: max(0, min(7, index))), midi: self)
    }

    /// Helix: the guitar block's level, low and high now, through the rig's guitar EQ rule (-12…+12 dB over 0–127).
    func sendHelixGuitar(_ g: MyGuitar) {
        lastGuitarName = g.name
        RigStore.shared.runHelix(snapshot: false, SongContext(guitar: [g.level, g.low, g.high].map(MyGuitar.cc)), midi: self)
    }
    /// The guitar last sent (for MIDI monitor's routing map).
    var lastGuitarName = ""

    /// Sends what a "When a song opens" rule produces for `song`: to the rule's MIDI output if it names one
    /// that's connected, otherwise to the network session and the "StageCharts" output.
    func send(rule: SongRule, song: SongContext) {
        let msgs = rule.messages(for: song)
        guard !msgs.isEmpty else { return }
        send(msgs, output: rule.output, label: rule.name)
        if rule.device == DeviceKind.helix.rawValue { noteHelixSent(rule, song) }
    }

    /// Sends channel messages to the named output, or else the network session and the "StageCharts" output.
    func send(_ msgs: [(status: UInt8, data1: UInt8, data2: UInt8)], output: String?, label: String) {
        guard !msgs.isEmpty else { return }
        var list = MIDIEventList()
        var packet = MIDIEventListInit(&list, ._1_0)
        for m in msgs {
            var w = (UInt32(0x2) << 28) | (UInt32(m.status) << 16) | (UInt32(m.data1) << 8) | UInt32(m.data2)
            packet = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &w)
        }
        if let name = output, let o = outputs.first(where: { $0.name == name }) {
            var obj: MIDIObjectRef = 0
            var type: MIDIObjectType = .other
            if MIDIObjectFindByUniqueID(o.id, &obj, &type) == noErr { MIDISendEventList(outputPort, MIDIEndpointRef(obj), &list) }
        } else {
            let network = MIDIController.networkDestination()
            if network != 0 { MIDISendEventList(outputPort, network, &list) }
            if virtualSource != 0 { MIDIReceivedEventList(virtualSource, &list) }
        }
        let text = msgs.compactMap { MIDIMessage(status: $0.status, data1: Int($0.data1), data2: Int($0.data2))?.description }
            .joined(separator: ", ")
        record("→ sent " + text, label)
    }

    private func noteHelixSent(_ rule: SongRule, _ song: SongContext) {
        do {
            let snapshot: Bool = { if case .controlChange(_, .snapshot) = rule.action { return true }; return false }()
            let key = snapshot ? "snapshot" : "guitar"
            let detail = snapshot ? "snapshot \((song.snapshot ?? 0) + 1)" : MyGuitar.shortName(lastGuitarName)
            helixSent[key] = HelixSend(time: Date(), text: "\(rule.summary) · \(detail)", count: (helixSent[key]?.count ?? 0) + 1)
        }
    }

    /// One control change on the Helix channel to the "StageCharts" output and the network session. Returns the channel.
    @discardableResult
    func sendHelixCC(_ cc: Int, _ value: Int) -> Int {
        let channel = max(1, min(16, UserDefaults.standard.object(forKey: "helixChannel") as? Int ?? 1))
        let status = UInt32(0xB0 | (channel - 1))
        var w = (UInt32(0x2) << 28) | (status << 16) | (UInt32(cc & 0x7F) << 8) | UInt32(max(0, min(127, value)))
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &w)
        let network = MIDIController.networkDestination()
        if network != 0 { MIDISendEventList(outputPort, network, &list) }
        if virtualSource != 0 { MIDIReceivedEventList(virtualSource, &list) }
        let key = cc == 69 ? "snapshot" : HelixBuilder.guitarKnobs.contains(where: { $0.knob == cc }) ? "guitar" : "other"
        let v = max(0, min(127, value))
        helixSent[key] = HelixSend(time: Date(), text: "CC \(cc) = \(v)", count: (helixSent[key]?.count ?? 0) + 1)
        return channel
    }

    /// The last Helix message of each kind ("snapshot", "guitar", "other"), for MIDI monitor's routing map.
    struct HelixSend { var time: Date; var text: String; var count: Int }
    @Published private(set) var helixSent: [String: HelixSend] = [:]
    func clearHelixSent() { helixSent = [:] }

    /// A message typed in rather than learned (the controller isn't here): handled exactly as if it had arrived
    /// while learning `target`, including asking when it already does something else.
    func enter(_ m: MIDIMessage, for target: LearnTarget) {
        learnNotice = nil
        learning = nil
        _ = learn(m, for: target)
    }

    func startLearning(_ target: LearnTarget) {
        learnNotice = nil
        learning = (learning == target) ? nil : target   // tapping again cancels
    }

    /// Also used by on-screen/keyboard controls so everything goes through one path.
    /// Called for every page turn shown here (the band leader passes it on to followers).
    var onPageTurn: ((_ down: Bool) -> Void)?

    func send(_ action: MIDIAction) {
        if handleAudio(action) { return }
        notePageTurn(action)
        seq += 1
        command = Command(seq: seq, action: action)
    }

    /// An action performed by the user on this device (swipe, tap).
    func sendLocal(_ action: MIDIAction) {
        if handleAudio(action) { return }
        notePageTurn(action)
        seq += 1
        command = Command(seq: seq, action: action, local: true)
    }

    private func notePageTurn(_ action: MIDIAction) {
        if action == .pageDown { onPageTurn?(true) } else if action == .pageUp { onPageTurn?(false) }
    }

    /// Click actions go straight to the audio engine (they work on any screen, not just a chart).
    private func handleAudio(_ action: MIDIAction) -> Bool {
        switch action {
        case .clickStartStop: audio.toggle(); return true
        case .tapTempo: audio.tap(); return true
        case .padOnOff: audio.togglePad(); return true
        case .padEngage: audio.engagePad(); return true
        case .trackStartStop: audio.toggleTrack(); return true
        default: return false
        }
    }

    private func record(_ message: String, _ result: String?) {
        log.insert(MIDILogEntry(message: message, result: result), at: 0)
        if log.count > 50 { log.removeLast(log.count - 50) }
    }

    func clearLog() { log.removeAll() }

    private func saveMapping() {
        if let data = try? JSONEncoder().encode(mapping) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }
}
