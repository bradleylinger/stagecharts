import SwiftUI
import MixerKit

/// A console the user has added (stored on this device: addresses differ between venues and networks).
struct SavedMixer: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var family: MixerFamily
    /// The console's own name and model, as it reports them (an X32's default name ends with part of its hardware
    /// address). Used to find it again when the network gives it a new address.
    var consoleName: String?
    var model: String?
    /// Strips shown on the panel, in order. nil: the default set.
    var strips: [StripID]?

    var shownStrips: [StripID] { strips ?? Self.defaultStrips(family) }

    /// Every channel and aux input, then the main.
    static func defaultStrips(_ family: MixerFamily) -> [StripID] {
        family.allStrips.filter { $0.kind == .channel || $0.kind == .auxIn || $0.kind == .main }
    }
}

/// What the faders control: the main mix, or one mix bus (sends on faders, e.g. an in-ear mix).
enum MixerLayer: Hashable {
    case main
    case bus(Int)
}

/// The console's values (see `MixerStore.live`).
@MainActor
final class MixerLive: ObservableObject {
    @Published var values: [String: OSCValue] = [:]
}

/// Changes when the console's channel names do (see `MixerStore.names`).
@MainActor
final class MixerNames: ObservableObject {
    @Published var revision = 0
}

/// Input meters, kept apart from the rest so 20 updates a second only redraw the meters.
@MainActor
final class MixerMeters: ObservableObject {
    @Published var levels: [Float] = []
}

/// The connection to the chosen console and everything StageCharts knows about its state.
@MainActor
final class MixerStore: ObservableObject {
    static let shared = MixerStore()

    @Published private(set) var mixers: [SavedMixer] = []
    @Published private(set) var activeID: UUID?
    /// nil while not connected (no panel open, or no mixer chosen).
    @Published private(set) var status: MixerClient.Status?
    /// Everything the console has told us, by address. It changes many times a second while faders move, so it lives
    /// in its own object that only the strips watch: screens with menus and pickers aren't redrawn by every move.
    let live = MixerLive()
    private(set) var values: [String: OSCValue] {
        get { live.values }
        set { live.values = newValue }
    }
    /// Bumped when channel names change (for screens that show names but not levels).
    let names = MixerNames()
    /// Which preamp feeds a channel / aux strip (X32: -1 when none, e.g. a USB source).
    @Published private(set) var headamps: [StripID: Int] = [:]
    @Published var layer: MixerLayer = .main { didSet { if layer != oldValue { queryLayer() } } }
    @Published var locked = UserDefaults.standard.bool(forKey: "mixer.locked") {
        didSet { UserDefaults.standard.set(locked, forKey: "mixer.locked") }
    }
    let meters = MixerMeters()

    private var client: MixerClient?
    private var openPanels = 0
    private var idleDisconnect: Task<Void, Never>?
    private var pending: [String: OSCValue] = [:]
    private var flushScheduled = false
    private var hasLoaded = false

    private static let savedKey = "mixer.saved"
    private static let activeKey = "mixer.active"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.savedKey),
           let m = try? JSONDecoder().decode([SavedMixer].self, from: d) { mixers = m }
        activeID = UserDefaults.standard.string(forKey: Self.activeKey).flatMap(UUID.init) ?? mixers.first?.id
        if !mixers.contains(where: { $0.id == activeID }) { activeID = mixers.first?.id }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments       // testing: -mixerHost 127.0.0.1
        if let i = args.firstIndex(of: "-mixerHost"), i + 1 < args.count, !mixers.contains(where: { $0.host == args[i + 1] }) {
            add(name: "Test X32", host: args[i + 1], family: .x32)
        }
        #endif
    }

    var active: SavedMixer? { mixers.first { $0.id == activeID } }
    var addresses: MixerAddresses? { active.map { MixerAddresses($0.family) } }

    // MARK: Saved mixers

    @discardableResult
    func add(name: String, host: String, family: MixerFamily) -> SavedMixer {
        let host = host.trimmingCharacters(in: .whitespaces)
        if let i = mixers.firstIndex(where: { $0.host == host && $0.family == family }) {
            mixers[i].name = name
            persist()
            return mixers[i]
        }
        let m = SavedMixer(name: name.isEmpty ? host : name, host: host, family: family)
        mixers.append(m)
        if activeID == nil { select(m.id) }
        persist()
        return m
    }

    func remove(_ id: UUID) {
        mixers.removeAll { $0.id == id }
        if activeID == id { select(mixers.first?.id) }
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = mixers.firstIndex(where: { $0.id == id }) else { return }
        mixers[i].name = name
        persist()
    }

    func setStrips(_ strips: [StripID]?, for id: UUID) {
        guard let i = mixers.firstIndex(where: { $0.id == id }) else { return }
        mixers[i].strips = strips
        persist()
        if id == activeID { queryLayer() }
    }

    func select(_ id: UUID?) {
        guard id != activeID else { return }
        activeID = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.activeKey)
        layer = .main
        disconnect()
        if openPanels > 0 { connect() }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(mixers) { UserDefaults.standard.set(d, forKey: Self.savedKey) }
    }

    // MARK: Connection

    /// Panels call these; the connection stays up for a minute after the last one closes.
    func panelOpened() {
        openPanels += 1
        idleDisconnect?.cancel()
        if client == nil { connect() }
        client?.setMeters(true)
    }

    func panelClosed() {
        openPanels = max(0, openPanels - 1)
        guard openPanels == 0 else { return }
        client?.setMeters(false)
        idleDisconnect = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, let self, self.openPanels == 0 else { return }
            self.disconnect()
        }
    }

    func reconnect() {
        disconnect()
        connect()
    }

    private func connect() {
        guard let m = active else { return }
        let c = MixerClient(host: m.host, family: m.family)
        c.onMessages = { [weak self] ms in Task { @MainActor in self?.apply(ms) } }
        c.onStatus = { [weak self] s in Task { @MainActor in self?.statusChanged(s) } }
        client = c
        status = .connecting
        c.start()
        if openPanels > 0 { c.setMeters(true) }
    }

    private func disconnect() {
        client?.stop()
        client = nil
        status = nil
        values = [:]
        names.revision += 1
        headamps = [:]
        meters.levels = []
        hasLoaded = false
    }

    private func statusChanged(_ s: MixerClient.Status) {
        status = s
        if case .connected(let model, let name) = s, !name.isEmpty, let i = mixers.firstIndex(where: { $0.id == activeID }),
           mixers[i].consoleName != name || (!model.isEmpty && mixers[i].model != model) {
            mixers[i].consoleName = name
            if !model.isEmpty { mixers[i].model = model }
            persist()
        }
        if case .noReply = s { findIfMoved() }
        if case .failed = s { findIfMoved() }
        if case .connected = s, !hasLoaded {
            hasLoaded = true
            loadAll()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-mixerSelfTest") {      // testing: changes the fake console logs
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                    let a = MixerAddresses(.x32)
                    toggleOn(a.on(StripID(.channel, 2)))
                    stepGain(StripID(.channel, 1), by: 3)
                    stepGain(StripID(.channel, 30), by: -1)
                    stepGain(StripID(.auxIn, 1), by: 1)
                    toggleOn(a.on(StripID(.auxIn, 2)))
                    nudge(a.fader(StripID(.auxIn, 3)), db: 2)
                    nudge(a.fader(StripID(.channel, 3)), db: -5)
                    layer = .bus(3)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                        if let f = faderAddress(StripID(.channel, 9)) { set(f, .float(0.8)) }
                        if let f = faderAddress(StripID(.auxIn, 4)) { set(f, .float(0.7)) }
                    }
                }
            }
            #endif
        }
        // Reload everything when it answers again: it may have changed while we couldn't hear it.
        switch s {
        case .noReply, .failed: hasLoaded = false
        default: break
        }
    }

    /// Names, colours, faders, mutes and preamps for every strip, then the current bus's sends.
    private func loadAll() {
        guard let m = active, let a = addresses else { return }
        var q: [OSCMessage] = []
        for s in m.family.allStrips {
            q += [a.name(s), a.color(s), a.fader(s), a.on(s)].map { OSCMessage($0) }
            if s.kind == .channel || s.kind == .auxIn {
                if let ha = a.headampIndexQuery(s) { q.append(OSCMessage(ha)) }
                else if let h = a.fixedHeadamp(s) { headamps[s] = h; q.append(OSCMessage(a.headampGain(h))) }
            }
        }
        client?.query(q)
        queryLayer()
    }

    private func queryLayer() {
        guard case .bus(let b) = layer, let m = active, let a = addresses else { return }
        let inputs = m.family.allStrips.filter { $0.kind.isInput }
        client?.query(inputs.flatMap { [OSCMessage(a.sendLevel($0, bus: b)), OSCMessage(a.sendOn($0, bus: b))] })
    }

    private func apply(_ ms: [OSCMessage]) {
        guard let m = active, let a = addresses else { return }
        for msg in ms {
            if msg.address == "/meters/1", let blob = msg.arguments.first?.blobValue {
                meters.levels = MixerScale.meters(blob, family: m.family)
            } else if let s = a.strip(forHeadampIndexAddress: msg.address), let i = msg.arguments.first?.intValue {
                headamps[s] = i
                if i >= 0 { client?.query([OSCMessage(a.headampGain(i))]) }
                else { client?.query([OSCMessage(a.trim(s))]) }
            } else if let v = msg.arguments.first, pending[msg.address] == nil {
                if values[msg.address] != v {
                    values[msg.address] = v
                    if msg.address.hasSuffix("/config/name") { names.revision += 1 }
                }
            }
        }
    }

    // MARK: Reading

    func float(_ address: String) -> Float? { values[address]?.floatValue }

    func name(_ s: StripID) -> String {
        if let a = addresses, let n = values[a.name(s)]?.stringValue, !n.isEmpty { return n }
        return s.label
    }

    func colorCode(_ s: StripID) -> Int? { addresses.flatMap { values[$0.color(s)]?.intValue } }

    func busName(_ b: Int) -> String {
        let s = StripID(.bus, b)
        let n = name(s)
        return n == s.label ? "Bus \(b)" : "Bus \(b): \(n)"
    }

    /// The fader address for a strip on the current layer (a send level for inputs on a bus layer).
    func faderAddress(_ s: StripID) -> String? {
        guard let a = addresses else { return nil }
        if case .bus(let b) = layer, s.kind.isInput { return a.sendLevel(s, bus: b) }
        return a.fader(s)
    }

    func onAddress(_ s: StripID) -> String? {
        guard let a = addresses else { return nil }
        if case .bus(let b) = layer, s.kind.isInput { return a.sendOn(s, bus: b) }
        return a.on(s)
    }

    /// The preamp gain address, or the digital trim when the channel's source has no preamp.
    func gainControl(_ s: StripID) -> (address: String, isTrim: Bool)? {
        guard let a = addresses, let h = headamps[s] else { return nil }
        return h >= 0 ? (a.headampGain(h), false) : (a.trim(s), true)
    }

    func isMuted(_ s: StripID) -> Bool? {
        guard let a = addresses, let v = values[a.on(s)]?.intValue else { return nil }
        return v == 0
    }

    /// The strips on the panel for the current layer: on a bus, the inputs (as sends) then that bus's master.
    var panelStrips: [StripID] {
        guard let m = active else { return [] }
        switch layer {
        case .main: return m.shownStrips
        case .bus(let b): return m.shownStrips.filter { $0.kind.isInput } + [StripID(.bus, b)]
        }
    }

    func meter(_ s: StripID) -> Float? {
        guard let m = active, let i = MixerScale.meterIndex(s, family: m.family), i < meters.levels.count else { return nil }
        return meters.levels[i]
    }

    // MARK: Changing

    /// Sets a value now on screen and sends it (fader drags are sent at most every 25 ms). `force` = the
    /// livestream assistant, which works while the panel is locked against touches.
    func set(_ address: String, _ v: OSCValue, force: Bool = false) {
        guard !locked || force else { return }
        values[address] = v
        pending[address] = v
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in self?.flush() }
    }

    private func flush() {
        flushScheduled = false
        for (a, v) in pending { client?.send(OSCMessage(a, [v])) }
        pending.removeAll()
    }

    func toggleOn(_ address: String) {
        let on = values[address]?.intValue ?? 1
        set(address, .int(on == 0 ? 1 : 0))
    }

    /// Nudges a fader by `db` decibels.
    func nudge(_ address: String, db: Float) {
        let cur = MixerScale.faderDB(float(address) ?? 0) ?? -90
        set(address, .float(MixerScale.faderPosition(min(10, max(-90, cur + db)))))
    }

    func stepGain(_ s: StripID, by db: Float) {
        guard let g = gainControl(s), let f = float(g.address) else { return }
        if g.isTrim {
            set(g.address, .float(MixerScale.trimPosition(MixerScale.trimDB(f) + db)))
        } else {
            set(g.address, .float(MixerScale.gainPosition(MixerScale.gainDB(f) + db)))
        }
    }

    // MARK: Finding a console whose address changed

    @Published private(set) var searching = false
    /// Shown under the status after the console was found at a new address.
    @Published private(set) var movedNote: String?
    private var lastSearch = Date.distantPast

    /// When the console stops answering, look for it on the network: the same console (by its own name) at another
    /// address, e.g. after the router gave it a new one. Without a known name, the only console of its kind found.
    private func findIfMoved() {
        guard let m = active, !searching, Date().timeIntervalSince(lastSearch) > 20 else { return }
        searching = true; lastSearch = Date()
        Task {
            let found = await MixerDiscovery.search().filter { $0.family == m.family && $0.host != m.host }
            searching = false
            let match = m.consoleName.map { n in found.first { $0.name == n } } ?? (found.count == 1 ? found.first : nil)
            guard let match, activeID == m.id, !isConnected, let i = mixers.firstIndex(where: { $0.id == m.id }) else { return }
            mixers[i].host = match.host
            persist()
            movedNote = "Found \(m.name) at its new address, \(match.host)."
            reconnect()
        }
    }

    var statusText: String {
        guard let m = active else { return "No mixer added" }
        if searching && !isConnected { return "No answer from \(m.host). Looking for \(m.name) on the network…" }
        switch status {
        case nil: return "Not connected"
        case .connecting: return "Connecting to \(m.host)…"
        case .connected(let model, let name):
            let what = [name, model].filter { !$0.isEmpty }.joined(separator: " · ")
            return what.isEmpty ? "Connected" : "Connected · \(what)"
        case .noReply: return "No answer from \(m.host). Is the console on and on this network?"
        case .failed(let e): return "Can't reach \(m.host): \(e)"
        }
    }

    var isConnected: Bool { if case .connected = status { return true } else { return false } }
}

extension Color {
    /// A console strip colour (the inverted variants use the same hue).
    init(mixerColor code: Int?) {
        switch (code ?? 0) & 7 {
        case 1: self = .red
        case 2: self = .green
        case 3: self = .yellow
        case 4: self = .blue
        case 5: self = .pink
        case 6: self = .cyan
        case 7: self = .white
        default: self = .gray
        }
    }
}
