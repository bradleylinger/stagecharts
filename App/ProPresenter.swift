import SwiftUI
import ProPresenterKit
import StageMIDI

/// A ProPresenter computer the user added (stored on this device; its password in the Keychain).
struct SavedProPresenter: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int
    var flavor: PPFlavor = .auto
    /// The computer's name as ProPresenter 7 reports it, to find it again when the network gives it a new address.
    var computerName: String?
}

/// A MIDI mapping that works ProPresenter: a switch for Next slide, Clear, a stage message, a macro…
struct ProPresenterButton: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var trigger: MIDITrigger?
    /// The ProPresenter's saved name.
    var computer: String
    var command: PPCommand
}

extension ProPresenterButton {
    func with(id: UUID) -> ProPresenterButton { var b = self; b.id = id; return b }
}

/// What's on each ProPresenter's screen, apart from the store so the many slide changes only redraw what shows them.
@MainActor
final class ProPresenterLive: ObservableObject {
    @Published var statuses: [UUID: PPStatus] = [:]
}

/// Connections to the ProPresenters set up on this device: kept connected while StageCharts runs (they reconnect by
/// themselves), what each is showing, and running commands from mappings and buttons. Connecting never changes
/// what's on anyone's screen: following ProPresenter is a separate switch, off unless turned on.
@MainActor
final class ProPresenterStore: ObservableObject {
    static let shared = ProPresenterStore()

    @Published private(set) var computers: [SavedProPresenter] = []
    @Published private(set) var states: [UUID: ProPresenterClient.State] = [:]
    /// Looks and macros each one has (ProPresenter 7), for choosing in a mapping.
    @Published private(set) var looks: [UUID: [PPItem]] = [:]
    @Published private(set) var macros: [UUID: [PPItem]] = [:]
    /// What mappings and buttons sent lately, newest first.
    @Published private(set) var recent: [String] = []
    let live = ProPresenterLive()

    private var clients: [UUID: ProPresenterClient] = [:]
    private var started = false
    private static let savedKey = "propresenter.saved"
    private static let keychainService = "StageCharts.ProPresenter"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.savedKey),
           let s = try? JSONDecoder().decode([SavedProPresenter].self, from: d) { computers = s }
        #if DEBUG
        // Testing: -proPresenterHost api:20652 (repeatable; mode is the stand-in's) and -proPresenterPassword.
        let a = ProcessInfo.processInfo.arguments
        let pw = a.firstIndex(of: "-proPresenterPassword").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } ?? ""
        for (i, arg) in a.enumerated() where arg == "-proPresenterHost" && i + 1 < a.count {
            let parts = a[i + 1].split(separator: ":")
            guard parts.count == 2, let port = Int(parts[1]) else { continue }
            let name = "Test \(parts[0])"
            if let existing = computers.first(where: { $0.name == name }) { Keychain.write(existing.id.uuidString, pw, service: Self.keychainService); continue }
            let c = SavedProPresenter(name: name, host: "127.0.0.1", port: port)
            computers.append(c)
            Keychain.write(c.id.uuidString, pw, service: Self.keychainService)
        }
        #endif
    }

    /// Connects to every saved ProPresenter (once, at launch).
    func startAll() {
        guard !started else { return }
        started = true
        for c in computers { connect(c) }
        #if DEBUG
        // -proPresenterNext <name>: presses Next three times, 2 s apart, noting the slide after each (pp-next.txt).
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-proPresenterNext"), i + 1 < a.count, let c = computer(named: a[i + 1]) {
            Task { @MainActor in
                for _ in 0..<100 where !isConnected(c.id) || status(c.id).slideIndex == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
                @MainActor func line() -> String { let s = self.status(c.id); return "\(s.presentation?.name ?? "-") slide \(s.slideIndex.map { String($0 + 1) } ?? "-") of \(s.presentation?.slideCount ?? 0)" }
                var log = ["start: " + line()]
                for n in 1...3 {
                    perform(.next, on: c.name, label: "Next \(n)")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    log.append("after Next \(n): " + line())
                }
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pp-next.txt")
                try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            }
        }
        #endif
    }

    func status(_ id: UUID) -> PPStatus { live.statuses[id] ?? PPStatus() }

    func isConnected(_ id: UUID) -> Bool { clients[id]?.isConnected == true }

    /// The looks and macros a connected ProPresenter has (ProPresenter 7.9 and later tell remotes).
    func items(_ id: UUID) -> (looks: [PPItem], macros: [PPItem]) {
        (looks[id] ?? [], macros[id] ?? [])
    }

    /// The connection to ProPresenter `id` (for finding and showing presentations).
    func client(_ id: UUID) -> ProPresenterClient? { clients[id] }

    func statusText(_ id: UUID) -> String {
        switch states[id] {
        case nil, .stopped: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected(_, let version): return "Connected · \(version)"
        case .failed(let why): return searching.contains(id) ? why + " Looking for it on the network…" : why
        }
    }

    func computer(named name: String) -> SavedProPresenter? {
        let n = name.trimmingCharacters(in: .whitespaces)
        return computers.first { $0.name.compare(n, options: .caseInsensitive) == .orderedSame }
            ?? (computers.count == 1 && n.isEmpty ? computers.first : nil)
    }

    // MARK: Setting up

    func add(name: String, host: String, port: Int, flavor: PPFlavor, password: String) {
        let c = SavedProPresenter(name: name.isEmpty ? host : name, host: host.trimmingCharacters(in: .whitespaces), port: port, flavor: flavor)
        computers.append(c)
        Keychain.write(c.id.uuidString, password, service: Self.keychainService)
        persist()
        connect(c)
    }

    /// Changes the address, version or password (nil: keep the password) and reconnects.
    func update(_ c: SavedProPresenter, password: String?) {
        guard let i = computers.firstIndex(where: { $0.id == c.id }) else { return }
        computers[i] = c
        if let password { Keychain.write(c.id.uuidString, password, service: Self.keychainService) }
        persist()
        connect(c)
    }

    func remove(_ id: UUID) {
        clients[id]?.stop()
        clients[id] = nil
        states[id] = nil
        live.statuses[id] = nil
        computers.removeAll { $0.id == id }
        Keychain.delete(id.uuidString, service: Self.keychainService)
        persist()
    }

    func reconnect(_ id: UUID) {
        if let c = computers.first(where: { $0.id == id }) { connect(c) }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(computers) { UserDefaults.standard.set(d, forKey: Self.savedKey) }
    }

    private func connect(_ c: SavedProPresenter) {
        clients[c.id]?.stop()
        let password = Keychain.read(c.id.uuidString, service: Self.keychainService) ?? ""
        let client = ProPresenterClient(host: c.host, port: c.port, password: password, flavor: c.flavor)
        let id = c.id
        client.onState = { [weak self] s in
            self?.states[id] = s
            if case .connected = s { self?.rememberName(of: id) }
            if case .failed = s { self?.findIfMoved(id) }
        }
        client.onStatus = { [weak self] s in self?.live.statuses[id] = s }
        client.onItems = { [weak self] l, m in self?.looks[id] = l; self?.macros[id] = m }
        #if DEBUG
        // -proPresenterRawLog: what each ProPresenter sends, in Documents/pp-raw.txt (passwords are only ever sent).
        if ProcessInfo.processInfo.arguments.contains("-proPresenterRawLog") {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pp-raw.txt")
            let name = c.name
            func log(_ s: String) {
                let line = "\(Date().timeIntervalSince1970) \(name) \(s.prefix(4000))\n"
                if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
                else { try? line.write(to: url, atomically: true, encoding: .utf8) }
            }
            client.onReceived = { t in log("← " + t) }
        }
        #endif
        clients[id] = client
        client.start()
        started = true
    }

    // MARK: Finding a computer whose address changed

    @Published private(set) var searching: Set<UUID> = []
    private var lastSearch: [UUID: Date] = [:]

    /// Asks a connected ProPresenter 7 for its computer's name (once), so it can be found at a new address later.
    private func rememberName(of id: UUID) {
        guard let c = computers.first(where: { $0.id == id }), c.computerName == nil,
              let url = URL(string: "http://\(c.host):\(c.port)/version") else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let name = PPDiscovery.computerName(data),
                  let i = computers.firstIndex(where: { $0.id == id }) else { return }
            computers[i].computerName = name
            persist()
        }
    }

    /// When a ProPresenter can't be reached, look for it on the network on the same port: the computer with the same
    /// name (ProPresenter 7), or else the only one answering that none of the other saved ones is using.
    private func findIfMoved(_ id: UUID) {
        guard let c = computers.first(where: { $0.id == id }), !searching.contains(id),
              Date().timeIntervalSince(lastSearch[id] ?? .distantPast) > 30 else { return }
        searching.insert(id); lastSearch[id] = Date()
        Task {
            let taken = Set(computers.filter { $0.id != id && isConnected($0.id) }.map(\.host))
            let found = await PPDiscovery.search(port: c.port).filter { $0.host != c.host && !taken.contains($0.host) }
            searching.remove(id)
            let match = c.computerName.map { n in found.first { $0.computerName == n } } ?? (found.count == 1 ? found.first : nil)
            guard let match, !isConnected(id), let i = computers.firstIndex(where: { $0.id == id }) else { return }
            computers[i].host = match.host
            persist()
            connect(computers[i])
        }
    }

    // MARK: Commands

    /// Does `command` on the ProPresenter saved as `name` (from a mapping or a button), and notes it.
    func perform(_ command: PPCommand, on name: String, label: String) {
        guard let c = computer(named: name), let client = clients[c.id] else {
            note("\(label): not sent, no ProPresenter named “\(name)” on this device"); return
        }
        guard client.isConnected else { note("\(label): not sent, \(c.name) isn't connected"); return }
        if command.needsPro7, client.connectedFlavor == .remote6 {
            note("\(label): not sent, ProPresenter 6 has no looks or macros"); return
        }
        if command.needsPro7, client.connectedFlavor == .remote7, client.looks.isEmpty, client.macros.isEmpty {
            // 7.0–7.8 doesn't answer remotes asking for looks or macros (seen with 7.4.2).
            note("\(label): not sent, \(c.name) is a ProPresenter 7 before 7.9, which doesn't let remotes change looks or run macros"); return
        }
        if client.perform(command) {
            note("\(label) → \(c.name): \(command.summary)")
        } else {
            note("\(label): not sent, \(c.name) has no \(command.summary.lowercased())")
        }
    }

    #if DEBUG
    /// -proPresenterTest (with stand-ins from -proPresenterHost): each connects the right way and shows what's on
    /// screen; MIDI mappings run next, a stage message and a macro; a 6 refuses a macro. Writes pp-test.txt.
    func selfTest(midi: MIDIController) async {
        var log: [String] = []
        let maps = DeviceMappingStore.shared, saved = maps.all
        for _ in 0..<80 where computers.contains(where: { !isConnected($0.id) }) { try? await Task.sleep(nanoseconds: 100_000_000) }
        for c in computers {
            let s = status(c.id)
            log.append("\(c.name): \(statusText(c.id)); on screen \(s.presentation?.name ?? "-") slide \(s.slideIndex.map(String.init) ?? "-") \(s.groupName ?? "-")")
        }
        func cc(_ n: Int) -> MIDITrigger { MIDITrigger(.controlChange, n, channel: 1) }
        var buttons: [ProPresenterButton] = []
        for (i, c) in computers.enumerated() {
            buttons.append(ProPresenterButton(name: "Next \(c.name)", trigger: cc(60 + i), computer: c.name, command: .next))
            buttons.append(ProPresenterButton(name: "Stage \(c.name)", trigger: cc(70 + i), computer: c.name, command: .stageMessage("Two minutes")))
            buttons.append(ProPresenterButton(name: "Macro \(c.name)", trigger: cc(80 + i), computer: c.name, command: .macro("walk-in")))
        }
        maps.proPresenterButtons = buttons
        for (i, c) in computers.enumerated() {
            let before = status(c.id).slideIndex ?? -1
            for n in [60, 70, 80] {
                midi.simulate(.controlChange(channel: 1, controller: n + i, value: 127))
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            midi.simulate(.controlChange(channel: 1, controller: 60 + i, value: 0))      // a release: nothing
            try? await Task.sleep(nanoseconds: 300_000_000)
            let after = status(c.id)
            log.append("\(c.name): next moved \(before) → \(after.slideIndex.map(String.init) ?? "-") (\(after.groupName ?? "-"): \(after.text ?? "-"))")
        }
        log.append("recent:")
        log += recent.prefix(12).map { "  " + $0 }
        maps.all = saved
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pp-test.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif

    private func note(_ s: String) {
        let f = DateFormatter(); f.timeStyle = .medium
        recent.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if recent.count > 30 { recent.removeLast(recent.count - 30) }
    }
}
