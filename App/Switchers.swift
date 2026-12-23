import SwiftUI
import SwitcherKit
import StageMIDI

/// An ATEM switcher the user has added (stored on this device: addresses differ between venues).
struct SavedSwitcher: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    /// The model it reports ("ATEM Mini Pro"), to find it again when the network gives it a new address.
    var product: String?
}

/// Connections to every saved switcher (a church may run several, e.g. one for cameras and one per stream)
/// and what each is doing. Connected while a switcher panel is open (and for a minute after), and all the time
/// while a rule or footswitch uses it.
@MainActor
final class SwitcherStore: ObservableObject {
    static let shared = SwitcherStore()

    @Published private(set) var switchers: [SavedSwitcher] = []
    @Published var selectedID: UUID? {
        didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: Self.selectedKey) }
    }
    @Published private(set) var states: [UUID: ATEMState] = [:]
    @Published private(set) var statuses: [UUID: ATEMClient.Status] = [:]
    @Published var locked = UserDefaults.standard.bool(forKey: "switcher.locked") {
        didSet { UserDefaults.standard.set(locked, forKey: "switcher.locked") }
    }

    /// What rules and footswitches did lately, newest first (Settings → Video switchers).
    @Published private(set) var recent: [String] = []

    private var clients: [UUID: ATEMClient] = [:]
    private var openPanels = 0
    private var idleDisconnect: Task<Void, Never>?
    /// Switchers rules or footswitches use: kept connected.
    private var standbyIDs: Set<UUID> = []
    private var standbyNames: Set<String> = []
    /// Actions waiting for a switcher's state to load (a rule that fired just as it connected).
    private var waiting: [UUID: [(action: SwitcherAction, value: Int?, label: String, until: Date)]] = [:]

    private static let savedKey = "switcher.saved"
    private static let selectedKey = "switcher.selected"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.savedKey),
           let s = try? JSONDecoder().decode([SavedSwitcher].self, from: d) { switchers = s }
        #if DEBUG
        // Testing: -switcherHost 127.0.0.1:9911 (repeatable) adds stand-in switchers.
        let args = ProcessInfo.processInfo.arguments
        for (i, a) in args.enumerated() where a == "-switcherHost" && i + 1 < args.count {
            let host = args[i + 1]
            if !switchers.contains(where: { $0.host == host }) {
                switchers.append(SavedSwitcher(name: "Test \(switchers.count + 1)", host: host))
            }
        }
        #endif
        selectedID = UserDefaults.standard.string(forKey: Self.selectedKey).flatMap(UUID.init)
        if !switchers.contains(where: { $0.id == selectedID }) { selectedID = switchers.first?.id }
        #if DEBUG
        if let i = args.firstIndex(of: "-switcherTab"), i + 1 < args.count, let n = Int(args[i + 1]), n >= 1, n <= switchers.count {
            selectedID = switchers[n - 1].id
        }
        #endif
    }

    var selected: SavedSwitcher? { switchers.first { $0.id == selectedID } }

    func state(_ id: UUID) -> ATEMState? { states[id] }

    func isConnected(_ id: UUID) -> Bool { statuses[id] == .connected && states[id]?.initComplete == true }

    func statusText(_ id: UUID) -> String {
        switch statuses[id] {
        case nil: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected: return states[id]?.initComplete == true ? "Connected" : "Loading…"
        case .noReply:
            return searching.contains(id) ? "No reply. Looking for it on the network…"
                : "No reply. Check the switcher is on and on this network."
        case .failed(let e): return e
        }
    }

    // MARK: Saved switchers

    func add(name: String, host: String) {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        if let i = switchers.firstIndex(where: { $0.host == host }) {
            if !name.isEmpty { switchers[i].name = name }
        } else {
            let s = SavedSwitcher(name: name.isEmpty ? host : name, host: host)
            switchers.append(s)
            if selectedID == nil { selectedID = s.id }
            if openPanels > 0 { connect(s) }
        }
        persist()
        standby(names: standbyNames)
    }

    func remove(_ id: UUID) {
        clients[id]?.stop()
        clients[id] = nil
        states[id] = nil
        statuses[id] = nil
        switchers.removeAll { $0.id == id }
        if selectedID == id { selectedID = switchers.first?.id }
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = switchers.firstIndex(where: { $0.id == id }) else { return }
        switchers[i].name = name
        persist()
        standby(names: standbyNames)
    }

    func move(from: IndexSet, to: Int) {
        switchers.move(fromOffsets: from, toOffset: to)
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(switchers) { UserDefaults.standard.set(d, forKey: Self.savedKey) }
    }

    // MARK: Connection

    /// Ending the stream from here (a button, rule or footswitch) is on purpose: the stream monitor doesn't alert.
    private func noteStreamEnding(_ id: UUID, _ commands: [ATEMCommand]) {
        if commands.contains(ATEMCommands.streaming(false)) { StreamMonitor.shared.endingOnPurpose(id) }
    }

    /// Asks for the stream's time on air. Only reads, so it's allowed while the panel is locked.
    func requestStreamDuration(_ id: UUID) {
        guard isConnected(id) else { return }
        clients[id]?.send([ATEMCommands.requestStreamDuration])
    }

    func panelOpened() {
        openPanels += 1
        idleDisconnect?.cancel()
        for s in switchers where clients[s.id] == nil { connect(s) }
    }

    func panelClosed() {
        openPanels = max(0, openPanels - 1)
        if openPanels == 0 { scheduleIdleDisconnect() }
    }

    /// Disconnects, in a minute, switchers no panel, rule or footswitch needs.
    private func scheduleIdleDisconnect() {
        idleDisconnect?.cancel()
        idleDisconnect = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            self?.disconnectAll()
        }
    }

    func reconnect(_ id: UUID) {
        clients[id]?.stop()
        clients[id] = nil
        if let s = switchers.first(where: { $0.id == id }) { connect(s) }
    }

    private func connect(_ s: SavedSwitcher) {
        let c = ATEMClient(host: s.host)
        let id = s.id
        c.onState = { state in Task { @MainActor [weak self] in
            self?.states[id] = state; self?.flushWaiting(id); self?.remember(product: state.productName, of: id)
        } }
        c.onStatus = { status in Task { @MainActor [weak self] in
            self?.statuses[id] = status
            if status == .noReply { self?.findIfMoved(id) }
        } }
        clients[id] = c
        statuses[id] = .connecting
        c.start()
    }

    // MARK: Finding a switcher whose address changed

    @Published private(set) var searching: Set<UUID> = []
    /// Shown in Settings → Video switchers: one found at a new address, or one that needs choosing.
    @Published private(set) var movedNote: String?
    private var lastSearch: [UUID: Date] = [:]

    private func remember(product: String, of id: UUID) {
        guard !product.isEmpty, let i = switchers.firstIndex(where: { $0.id == id }), switchers[i].product != product else { return }
        switchers[i].product = product
        persist()
    }

    /// When a switcher stops answering, look for it at another address: a switcher of the same model that none of
    /// the other saved switchers is using. With two of the same model both moved, it can't tell which is which,
    /// so it says so instead of guessing.
    private func findIfMoved(_ id: UUID) {
        guard let s = switchers.first(where: { $0.id == id }), let product = s.product, !searching.contains(id),
              Date().timeIntervalSince(lastSearch[id] ?? .distantPast) > 20 else { return }
        searching.insert(id); lastSearch[id] = Date()
        Task {
            let found = await ATEMDiscovery.search()
            searching.remove(id)
            let taken = Set(switchers.filter { $0.id != id && isConnected($0.id) }.map(\.host))
            let candidates = found.filter { $0.product == product && $0.host != s.host && !taken.contains($0.host) }
            guard statuses[id] != .connected, let i = switchers.firstIndex(where: { $0.id == id }) else { return }
            if candidates.count == 1, let match = candidates.first {
                switchers[i].host = match.host
                persist()
                movedNote = "Found \(s.name) at its new address, \(match.host)."
                reconnect(id)
            } else if candidates.count > 1 {
                movedNote = "\(s.name) isn't answering at \(s.host), and there are \(candidates.count) \(product)s on the network. Edit \(s.name) and choose its new address from the list."
            }
        }
    }

    private func disconnectAll() {
        for (id, c) in clients where !standbyIDs.contains(id) {
            c.stop()
            clients[id] = nil
            statuses[id] = nil
            states[id] = nil
        }
    }

    /// Keeps the switchers with these names connected (the ones rules and footswitches use).
    func standby(names: Set<String>) {
        standbyNames = names
        standbyIDs = Set(names.compactMap { switcher(named: $0)?.id })
        for s in switchers where standbyIDs.contains(s.id) && clients[s.id] == nil { connect(s) }
        if openPanels == 0 { scheduleIdleDisconnect() }
    }

    /// The saved switcher a rule names (any case); with only one switcher saved, that one.
    func switcher(named name: String) -> SavedSwitcher? {
        let n = name.trimmingCharacters(in: .whitespaces)
        return switchers.first { $0.name.compare(n, options: [.caseInsensitive]) == .orderedSame }
            ?? (switchers.count == 1 && n.isEmpty ? switchers.first : nil)
    }

    // MARK: Control

    /// Sends to one switcher unless the panel is locked.
    func send(_ id: UUID, _ commands: [ATEMCommand]) {
        guard !locked, isConnected(id) else { return }
        noteStreamEnding(id, commands)
        clients[id]?.send(commands)
    }

    func program(_ id: UUID, me: Int, source: Int) { send(id, [ATEMCommands.program(me: me, source: source)]) }
    func preview(_ id: UUID, me: Int, source: Int) { send(id, [ATEMCommands.preview(me: me, source: source)]) }
    func cut(_ id: UUID, me: Int) { send(id, [ATEMCommands.cut(me: me)]) }
    func auto(_ id: UUID, me: Int) { send(id, [ATEMCommands.auto(me: me)]) }
    func fadeToBlack(_ id: UUID, me: Int) { send(id, [ATEMCommands.fadeToBlack(me: me)]) }

    func toggleDownstreamKey(_ id: UUID, _ key: Int) {
        let on = states[id]?.downstreamKeys[key]?.onAir ?? false
        send(id, [ATEMCommands.downstreamKey(key, onAir: !on)])
    }

    func autoDownstreamKey(_ id: UUID, _ key: Int) {
        send(id, [ATEMCommands.downstreamKeyAuto(key, protocolVersion: states[id]?.protocolVersion ?? 0)])
    }

    func toggleUpstreamKey(_ id: UUID, me: Int, key: Int) {
        let on = states[id]?.upstreamKeys[.init(me: me, key: key)] ?? false
        send(id, [ATEMCommands.upstreamKey(me: me, key: key, onAir: !on)])
    }

    func runMacro(_ id: UUID, _ index: Int) { send(id, [ATEMCommands.runMacro(index)]) }
    func stopMacro(_ id: UUID) { send(id, [ATEMCommands.stopMacro()]) }
    func continueMacro(_ id: UUID) { send(id, [ATEMCommands.continueMacro()]) }
    func setStreaming(_ id: UUID, _ on: Bool) { send(id, [ATEMCommands.streaming(on)]) }
    func setRecording(_ id: UUID, _ on: Bool) { send(id, [ATEMCommands.recording(on)]) }

    // MARK: Rules and footswitches

    /// Does `action` on the switcher saved as `name`. `manual` (a footswitch) is blocked by Lock; song and section
    /// rules aren't (they have their own on/off switches). Connects if needed, and sends once the state has loaded.
    func perform(_ action: SwitcherAction, on name: String, manual: Bool, label: String, value: Int? = nil) {
        guard let s = switcher(named: name) else { return note("\(label): no switcher named “\(name)”") }
        if manual && locked { return note("\(label): not sent, the switcher panel is locked") }
        standbyIDs.insert(s.id)
        if clients[s.id] == nil { connect(s) }
        if isConnected(s.id) {
            run(action, on: s.id, label: label, value: value)
        } else {
            waiting[s.id, default: []].append((action, value, label, Date().addingTimeInterval(5)))
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_200_000_000)
                self?.expireWaiting(s.id)
            }
        }
    }

    private func flushWaiting(_ id: UUID) {
        guard isConnected(id), let list = waiting.removeValue(forKey: id) else { return }
        for w in list where w.until > Date() { run(w.action, on: id, label: w.label, value: w.value) }
    }

    private func expireWaiting(_ id: UUID) {
        guard let list = waiting[id] else { return }
        let late = list.filter { $0.until <= Date() }
        waiting[id] = list.filter { $0.until > Date() }
        for w in late { note("\(w.label): not sent, \(switchers.first { $0.id == id }?.name ?? "the switcher") didn't connect (\(statusText(id)))") }
    }

    private func run(_ action: SwitcherAction, on id: UUID, label: String, value: Int? = nil) {
        guard let st = states[id] else { return }
        let commands = Self.commands(for: action, state: st, value: value)
        if commands.isEmpty { return note("\(label): nothing to do (already so)") }
        noteStreamEnding(id, commands)
        clients[id]?.send(commands)
        // A pedal sends a stream of values: note it once, not every step.
        if case .tBar = action, recent.first?.hasSuffix(action.summary) == true { return }
        note("\(label) → \(switchers.first { $0.id == id }?.name ?? ""): \(action.summary)")
    }

    /// The commands for an action, given what the switcher is doing (a key already on isn't switched again).
    static func commands(for action: SwitcherAction, state st: ATEMState, value: Int? = nil) -> [ATEMCommand] {
        switch action {
        case .runMacro(let n): return n >= 1 ? [ATEMCommands.runMacro(n - 1)] : []
        case .preview(let me, let input): return [ATEMCommands.preview(me: me - 1, source: input)]
        case .program(let me, let input): return [ATEMCommands.program(me: me - 1, source: input)]
        case .cut(let me): return [ATEMCommands.cut(me: me - 1)]
        case .auto(let me): return [ATEMCommands.auto(me: me - 1)]
        case .fadeToBlack(let me): return [ATEMCommands.fadeToBlack(me: me - 1)]
        case .upstreamKey(let me, let key, let on):
            let now = st.upstreamKeys[.init(me: me - 1, key: key - 1)] ?? false
            let want = on ?? !now
            return want == now && on != nil ? [] : [ATEMCommands.upstreamKey(me: me - 1, key: key - 1, onAir: want)]
        case .downstreamKey(let key, let on):
            let now = st.downstreamKeys[key - 1]?.onAir ?? false
            if let on, on == now { return [] }
            return [ATEMCommands.downstreamKeyAuto(key - 1, protocolVersion: st.protocolVersion)]
        case .downstreamKeyCut(let key, let on):
            let now = st.downstreamKeys[key - 1]?.onAir ?? false
            if let on, on == now { return [] }
            return [ATEMCommands.downstreamKey(key - 1, onAir: !now)]
        case .stopMacro: return [ATEMCommands.stopMacro()]
        case .continueMacro: return [ATEMCommands.continueMacro()]
        case .streaming(let on):
            let now = st.streaming == .streaming || st.streaming == .connecting
            if let on, on == now { return [] }
            return [ATEMCommands.streaming(!now)]
        case .recording(let on):
            let now = st.recording == .recording
            if let on, on == now { return [] }
            return [ATEMCommands.recording(!now)]
        case .tBar(let me):
            let v = max(0, min(127, value ?? 0))
            return [ATEMCommands.transitionPosition(me: me - 1, v * 10000 / 127)]
        case .aux(let output, let input): return output >= 1 ? [ATEMCommands.aux(output - 1, source: input)] : []
        case .transitionStyle(let me, let style): return [ATEMCommands.transitionStyle(me: me - 1, style: style)]
        }
    }

    private func note(_ s: String) {
        let f = DateFormatter(); f.timeStyle = .medium; f.dateStyle = .none
        recent.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if recent.count > 12 { recent.removeLast(recent.count - 12) }
    }

    /// Any switcher streaming right now (for the toolbar button's badge).
    var anyLive: Bool { states.values.contains { $0.streaming == .streaming } }

    #if DEBUG
    /// -switcherSelfTest: drives the stand-in switchers (scratchpad fake_atem.py) through every control and writes
    /// what each reported back to switcher-selftest.txt in Documents.
    func selfTest() async {
        var log: [String] = []
        func note(_ s: String) { log.append(s) }
        panelOpened()
        for _ in 0..<50 where !switchers.allSatisfy({ isConnected($0.id) }) { try? await Task.sleep(nanoseconds: 200_000_000) }
        for s in switchers {
            guard let st = states[s.id] else { note("\(s.name): no state (\(statusText(s.id)))"); continue }
            note("\(s.name) \(s.host): \(st.productName), \(st.mixEffects) M/E, \(st.downstreamKeyers) DSK, keys \(st.keyers[0] ?? 0), program \(st.name(of: st.program[0])), preview \(st.name(of: st.preview[0])), inputs \(st.switchableInputs(me: 0).map(\.name)), macros \(st.usedMacros.map(\.macro.name)), streaming \(String(describing: st.streaming)), recording \(String(describing: st.recording)) \(st.recordingProblem ?? "")")
        }
        guard let main = switchers.first?.id, let stream = switchers.dropFirst().first?.id else { return write(log) }
        func wait(_ what: String, _ ok: @escaping (ATEMState) -> Bool, on id: UUID) async {
            for _ in 0..<25 { if let st = states[id], ok(st) { note("✓ \(what)"); return }; try? await Task.sleep(nanoseconds: 100_000_000) }
            note("✗ \(what)")
        }
        preview(main, me: 0, source: 3)
        await wait("preview → 3", { $0.preview[0] == 3 }, on: main)
        let before = states[main]?.program[0]
        cut(main, me: 0)
        await wait("cut: 3 on program, \(before ?? -1) on preview", { $0.program[0] == 3 && $0.preview[0] == before }, on: main)
        fadeToBlack(main, me: 0)
        await wait("fade to black", { $0.fadeToBlack[0]?.fullyBlack == true }, on: main)
        fadeToBlack(main, me: 0)
        await wait("back from black", { $0.fadeToBlack[0]?.fullyBlack == false }, on: main)
        autoDownstreamKey(main, 1)
        await wait("DSK 2 on", { $0.downstreamKeys[1]?.onAir == true }, on: main)
        toggleUpstreamKey(main, me: 0, key: 0)
        await wait("key 1 on", { $0.upstreamKeys[.init(me: 0, key: 0)] == true }, on: main)
        runMacro(main, 1)
        await wait("macro 2 running", { $0.runningMacro == 1 }, on: main)
        await wait("macro finished", { $0.runningMacro == nil }, on: main)
        locked = true
        program(main, me: 0, source: 1)
        try? await Task.sleep(nanoseconds: 500_000_000)
        note(states[main]?.program[0] == 3 ? "✓ locked: program unchanged" : "✗ locked but program changed")
        locked = false
        setStreaming(stream, true)
        await wait("stream connecting", { $0.streaming == .connecting || $0.streaming == .streaming }, on: stream)
        await wait("stream live", { $0.streaming == .streaming }, on: stream)
        if let third = switchers.dropFirst(2).first?.id {
            note(states[third]?.streaming == .idle ? "✓ other stream untouched" : "✗ other stream changed")
        }
        setRecording(stream, true)
        await wait("recording", { $0.recording == .recording }, on: stream)
        setRecording(stream, false)
        await wait("recording stopped", { $0.recording == .idle }, on: stream)
        setStreaming(stream, false)
        await wait("stream ended", { $0.streaming == .idle }, on: stream)
        let found = await ATEMDiscovery.search()
        note("search found: \(found.map { "\($0.product) at \($0.host)" })")
        setStreaming(stream, true)          // leave it live for the screenshot
        write(log)
    }

    /// -switcherRuleTest: song and section rules and a footswitch against the stand-in switchers ("Test 1", "Test 2"),
    /// starting disconnected. Writes switcher-ruletest.txt in Documents. Puts the rig back as it was.
    func ruleTest(midi: MIDIController) async {
        var log: [String] = []
        func note(_ s: String) { log.append(s) }
        guard let main = switchers.first else { return write(["no switchers"], to: "switcher-ruletest.txt") }
        func wait(_ what: String, _ ok: @escaping (ATEMState) -> Bool, on id: UUID = main.id) async {
            for _ in 0..<40 { if let st = states[id], isConnected(id), ok(st) { note("✓ \(what)"); return }; try? await Task.sleep(nanoseconds: 100_000_000) }
            note("✗ \(what) (\(statusText(id)))")
        }
        let rig = RigStore.shared
        let saved = rig.profile
        note("connected before: \(clients.isEmpty ? "none" : "\(clients.count)")")

        // A song-open rule on a cold connection: queued until the switcher has loaded.
        var p = saved
        p.rules = [
            SongRule(name: "Camera 2 to preview", action: .switcher(name: main.name.lowercased(), action: .preview(me: 1, input: 2))),
            SongRule(name: "Chorus: lyrics on", action: .switcher(name: main.name, action: .downstreamKey(key: 1, on: true)), section: "chorus"),
            SongRule(name: "Verse: lyrics off", action: .switcher(name: main.name, action: .downstreamKey(key: 1, on: false)), section: "Verse"),
            SongRule(name: "Off rule", enabled: false, action: .switcher(name: main.name, action: .runMacro(3))),
        ]
        rig.profile = p
        let maps = DeviceMappingStore.shared, savedMaps = maps.all
        maps.switcherButtons = [SwitcherButton(name: "Wide shot", trigger: MIDITrigger(.controlChange, 80, channel: 4), switcher: main.name, action: .runMacro(1))]
        try? await Task.sleep(nanoseconds: 100_000_000)
        note(clients[main.id] != nil ? "✓ standby: rules' switcher connecting without a panel" : "✗ rules' switcher not connected")
        let wasSending = rig.sendsHere
        rig.sendsHere = true
        rig.songOpened(SongContext(position: 1), switchNames: [], follower: false, midi: midi)
        await wait("song opened: input 2 on preview", { $0.preview[0] == 2 })
        await wait("disabled rule didn't run a macro", { $0.runningMacro == nil })

        rig.sectionStarted("Chorus 2", follower: false, midi: midi)
        await wait("section Chorus 2: DSK 1 on", { $0.downstreamKeys[0]?.onAir == true })
        rig.sectionStarted("Chorus", follower: false, midi: midi)
        try? await Task.sleep(nanoseconds: 600_000_000)
        note(states[main.id]?.downstreamKeys[0]?.onAir == true ? "✓ second chorus: key stays on (not toggled off)" : "✗ second chorus toggled the key off")
        rig.sectionStarted("Pre-Chorus", follower: true, midi: midi)
        rig.sectionStarted("Verse 1", follower: true, midi: midi)
        try? await Task.sleep(nanoseconds: 600_000_000)
        note(states[main.id]?.downstreamKeys[0]?.onAir == true ? "✓ follower sends nothing" : "✗ follower sent")
        rig.sectionStarted("Verse 1", follower: false, midi: midi)
        await wait("section Verse 1: DSK 1 off", { $0.downstreamKeys[0]?.onAir == false })

        // Footswitch: CC 80 on channel 4 runs macro 1; its release (value 0) does nothing; Lock blocks it.
        midi.simulate(.controlChange(channel: 4, controller: 80, value: 127))
        await wait("footswitch: macro 1 running", { $0.runningMacro == 0 })
        await wait("macro finished", { $0.runningMacro == nil })
        midi.simulate(.controlChange(channel: 4, controller: 80, value: 0))
        midi.simulate(.controlChange(channel: 5, controller: 80, value: 127))
        try? await Task.sleep(nanoseconds: 500_000_000)
        note(states[main.id]?.runningMacro == nil ? "✓ release and other channel ignored" : "✗ release or other channel ran the macro")
        locked = true
        midi.simulate(.controlChange(channel: 4, controller: 80, value: 127))
        try? await Task.sleep(nanoseconds: 500_000_000)
        note(states[main.id]?.runningMacro == nil ? "✓ locked: footswitch blocked" : "✗ locked but footswitch ran")
        rig.sectionStarted("Chorus", follower: false, midi: midi)
        await wait("locked: section rule still runs (DSK 1 on)", { $0.downstreamKeys[0]?.onAir == true })
        locked = false

        // Unknown switcher name.
        perform(.cut(me: 1), on: "Nowhere", manual: false, label: "Bad name")

        if !ProcessInfo.processInfo.arguments.contains("-switcherKeepRules") { rig.profile = saved; maps.all = savedMaps }   // screenshots keep them
        rig.sendsHere = wasSending
        note("recent:")
        log += recent.map { "  " + $0 }
        write(log, to: "switcher-ruletest.txt")
    }

    private func write(_ log: [String], to name: String) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func write(_ log: [String]) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("switcher-selftest.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif
}
