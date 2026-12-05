import SwiftUI
import SwitcherKit

/// An ATEM switcher the user has added (stored on this device: addresses differ between venues).
struct SavedSwitcher: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
}

/// Connections to every saved switcher (a church may run several, e.g. one for cameras and one per stream)
/// and what each is doing. Connected while a switcher panel is open, and for a minute after.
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

    private var clients: [UUID: ATEMClient] = [:]
    private var openPanels = 0
    private var idleDisconnect: Task<Void, Never>?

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
        case .noReply: return "No reply. Check the switcher is on and on this network."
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
    }

    func move(from: IndexSet, to: Int) {
        switchers.move(fromOffsets: from, toOffset: to)
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(switchers) { UserDefaults.standard.set(d, forKey: Self.savedKey) }
    }

    // MARK: Connection

    func panelOpened() {
        openPanels += 1
        idleDisconnect?.cancel()
        for s in switchers where clients[s.id] == nil { connect(s) }
    }

    func panelClosed() {
        openPanels = max(0, openPanels - 1)
        guard openPanels == 0 else { return }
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
        c.onState = { state in Task { @MainActor [weak self] in self?.states[id] = state } }
        c.onStatus = { status in Task { @MainActor [weak self] in self?.statuses[id] = status } }
        clients[id] = c
        statuses[id] = .connecting
        c.start()
    }

    private func disconnectAll() {
        for c in clients.values { c.stop() }
        clients.removeAll()
        statuses.removeAll()
        states.removeAll()
    }

    // MARK: Control

    /// Sends to one switcher unless the panel is locked.
    func send(_ id: UUID, _ commands: [ATEMCommand]) {
        guard !locked, isConnected(id) else { return }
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

    private func write(_ log: [String]) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("switcher-selftest.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif
}
