import SwiftUI
import StageMIDI
#if os(iOS)
import CoreBluetooth
#endif

// MARK: - Keys a page-turner pedal sends

/// Keys page-turner pedals send (AirTurn, PageFlip, Donner, Coda… in their keyboard modes).
enum PedalKey: String, CaseIterable, Identifiable {
    case down, up, right, left, pageDown, pageUp, space, enter
    var id: String { rawValue }

    var title: String {
        switch self {
        case .down: return "Down arrow"
        case .up: return "Up arrow"
        case .right: return "Right arrow"
        case .left: return "Left arrow"
        case .pageDown: return "Page Down"
        case .pageUp: return "Page Up"
        case .space: return "Space"
        case .enter: return "Return"
        }
    }

    var equivalent: KeyEquivalent {
        switch self {
        case .down: return .downArrow
        case .up: return .upArrow
        case .right: return .rightArrow
        case .left: return .leftArrow
        case .pageDown: return .pageDown
        case .pageUp: return .pageUp
        case .space: return .space
        case .enter: return .return
        }
    }

    /// What each key did before keys could be chosen (arrows move by section, Page keys by page).
    var defaultAction: PedalAction {
        switch self {
        case .down: return .nextSection
        case .up: return .previousSection
        case .pageDown: return .pageDown
        case .pageUp: return .pageUp
        case .right, .left, .space, .enter: return .nothing
        }
    }

    init?(_ key: KeyEquivalent) {
        guard let k = PedalKey.allCases.first(where: { $0.equivalent.character == key.character }) else { return nil }
        self = k
    }
}

/// What a pedal key does on a chart.
enum PedalAction: String, CaseIterable, Identifiable {
    case nothing, pageDown, pageUp, nextSection, previousSection, nextSong, previousSong, autoscroll, track, click
    var id: String { rawValue }

    var title: String {
        switch self {
        case .nothing: return "Nothing"
        case .pageDown: return "Page down"
        case .pageUp: return "Page up"
        case .nextSection: return "Next section"
        case .previousSection: return "Previous section"
        case .nextSong: return "Next song"
        case .previousSong: return "Previous song"
        case .autoscroll: return "Autoscroll start / stop"
        case .track: return "Backing track play / stop"
        case .click: return "Click start / stop"
        }
    }

    var midiAction: MIDIAction? {
        switch self {
        case .nothing: return nil
        case .pageDown: return .pageDown
        case .pageUp: return .pageUp
        case .nextSection: return .nextSection
        case .previousSection: return .previousSection
        case .nextSong: return .nextSong
        case .previousSong: return .previousSong
        case .autoscroll: return .autoscroll
        case .track: return .trackStartStop
        case .click: return .clickStartStop
        }
    }
}

/// Tapping the left or right quarter of a chart (iPhone and iPad): what each side does, saved on this device.
enum EdgeTaps {
    static let leftKey = "tapLeftAction", rightKey = "tapRightAction"
    static let leftDefault = PedalAction.previousSong, rightDefault = PedalAction.nextSong
    /// The share of the chart's width each side covers.
    static let width: CGFloat = 0.25

    static func action(left: Bool) -> PedalAction {
        let raw = UserDefaults.standard.string(forKey: left ? leftKey : rightKey)
        return raw.flatMap(PedalAction.init(rawValue:)) ?? (left ? leftDefault : rightDefault)
    }
}

/// The chosen action for each key, saved on this device ("down=nextSection;left=pageUp").
enum PedalKeys {
    static let storageKey = "pedalKeys"

    static func action(for key: PedalKey, in raw: String) -> PedalAction {
        for pair in raw.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == key.rawValue, let a = PedalAction(rawValue: kv[1]) { return a }
        }
        return key.defaultAction
    }

    static func setting(_ action: PedalAction, for key: PedalKey, in raw: String) -> String {
        var d: [String: String] = [:]
        for k in PedalKey.allCases { d[k.rawValue] = Self.action(for: k, in: raw).rawValue }
        d[key.rawValue] = action.rawValue
        return PedalKey.allCases.map { "\($0.rawValue)=\(d[$0.rawValue]!)" }.joined(separator: ";")
    }
}

/// Ignores a pedal pressed again within a moment (a bumped stand or a bouncing switch turning two pages).
enum PedalGuard {
    static let storageKey = "pedalGuard"
    private static var last = Date.distantPast

    /// Seconds; 0 = off.
    static var window: Double { UserDefaults.standard.double(forKey: storageKey) }

    /// True if this press should count (and remembers it).
    static func allow() -> Bool {
        let now = Date()
        if window > 0, now.timeIntervalSince(last) < window { return false }
        last = now
        return true
    }

    /// Actions a stray press could turn: moving through the chart or the set.
    static func guards(_ action: MIDIAction) -> Bool {
        switch action {
        case .pageDown, .pageUp, .nextSection, .previousSection, .nextSong, .previousSong: return true
        default: return false
        }
    }
}

// MARK: - Settings → Pedals & scrolling

@available(iOS 18, macOS 14, *)
struct PedalSettingsSections: View {
    @EnvironmentObject var midi: MIDIController
    @AppStorage(PedalKeys.storageKey) private var keysRaw = ""
    @AppStorage(PedalGuard.storageKey) private var guardWindow = 0.0
    @AppStorage(PageTurn.storageKey) private var pageTurnRaw = PageTurn.scroll.rawValue
    @AppStorage("pageDownNextSong") private var pageDownNextSong = false
    @AppStorage(AutoScroller.waitKey) private var scrollWait = 0.0
    @AppStorage(AutoScroller.onOpenKey) private var scrollOnOpen = false
    #if os(iOS)
    @ObservedObject private var bluetooth = BluetoothPedals.shared
    #endif

    var body: some View {
        Section {
            PedalTester()
        } header: {
            Text("Test a pedal")
        } footer: {
            Text("Press your pedal: this shows what Cues received and what it does. Keyboard-style pedals (most page turners) send keys; MIDI pedals send MIDI messages, which you give jobs in Rig → MIDI mapping.")
        }

        Section {
            ForEach(PedalKey.allCases) { k in
                Picker(k.title, selection: Binding(get: { PedalKeys.action(for: k, in: keysRaw) },
                                                   set: { keysRaw = PedalKeys.setting($0, for: k, in: keysRaw) })) {
                    ForEach(PedalAction.allCases) { Text($0.title).tag($0) }
                }
            }
            Button("Back to the usual keys") { keysRaw = "" }
        } header: {
            Text("Keys from page-turner pedals")
        } footer: {
            Text("Most pedals send the arrow keys or Page Up / Page Down (AirTurn calls these modes). Choose what each key does on a chart.")
        }

        Section {
            Picker("Page up / down moves", selection: $pageTurnRaw) {
                ForEach(PageTurn.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Ignore a second press within", selection: $guardWindow) {
                Text("Off").tag(0.0)
                Text("¼ second").tag(0.25)
                Text("½ second").tag(0.5)
                Text("1 second").tag(1.0)
            }
            Toggle("At the end of a song, Page down goes to the next song", isOn: $pageDownNextSong)
        } header: {
            Text("Page turns")
        } footer: {
            Text("A whole page moves a full screen and keeps the last line at the top so you don't lose your place. Ignoring a second press stops a bumped mic stand or a bouncing switch turning two pages at once (for keys and for MIDI page, section and song changes). The next-song option works in a set: pressing Page down (or Next section) once the chart's end is on screen opens the next song.")
        }

        Section {
            Picker("Wait before scrolling", selection: $scrollWait) {
                Text("No wait").tag(0.0)
                Text("5 seconds").tag(5.0)
                Text("10 seconds").tag(10.0)
                Text("15 seconds").tag(15.0)
                Text("20 seconds").tag(20.0)
                Text("30 seconds").tag(30.0)
            }
            Toggle("Start scrolling when a song opens", isOn: $scrollOnOpen)
        } header: {
            Text("Autoscroll")
        } footer: {
            Text("The scroll button on a chart (or a pedal set to “Autoscroll start / stop”) scrolls it by itself so the whole chart takes the song's length: the length set in the song's tempo settings, else its {duration}, else its backing track's, else 3½ minutes. Its menu makes it faster or slower, and that's saved with the song. It stops at the bottom and when another song opens; moving the chart by hand carries on from there. A backing track can scroll the chart for you (in the song's settings).")
        }

        #if os(iOS)
        Section {
            Toggle("Reconnect Bluetooth MIDI pedals by themselves", isOn: $bluetooth.reconnects)
            if !bluetooth.known.isEmpty {
                ForEach(bluetooth.known, id: \.self) { name in
                    LabeledContent(name, value: bluetooth.present.contains(name) ? "Connected" : "Not connected")
                }
                Button("Forget these pedals", role: .destructive) { bluetooth.forget() }
            }
            BluetoothMIDIButton { midi.connectSources() }
            if let s = bluetooth.status { Text(s).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("Bluetooth MIDI pedals")
        } footer: {
            Text("Pedals you've connected are remembered. If one drops out, Cues says so at the top of the screen; with reconnecting on, it looks for the pedal and connects it again when it's back in range (it asks to use Bluetooth the first time).")
        }
        #endif
    }
}

/// Press a pedal: what arrived (a key or a MIDI message) and what it does.
@available(iOS 18, macOS 14, *)
struct PedalTester: View {
    @EnvironmentObject var midi: MIDIController
    @AppStorage(PedalKeys.storageKey) private var keysRaw = ""
    @FocusState private var focused: Bool
    @State private var startedAt = Date()
    @State private var got: String?
    @State private var does: String?
    @State private var key: PedalKey?
    @State private var count = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: got == nil ? "hand.point.down" : "checkmark.circle.fill")
                    .foregroundStyle(got == nil ? Color.secondary : Color.green)
                Text(got.map { "Received: \($0)" } ?? "Press a pedal now…").font(.headline)
                Spacer()
                if count > 0 { Text("\(count) press\(count == 1 ? "" : "es")").font(.caption).foregroundStyle(.secondary) }
            }
            if let does { Text(does).foregroundStyle(.secondary) }
            if let key, PedalKeys.action(for: key, in: keysRaw) == .nothing {
                Menu("Use \(key.title) for…") {
                    ForEach(PedalAction.allCases.filter { $0 != .nothing }) { a in
                        Button(a.title) { keysRaw = PedalKeys.setting(a, for: key, in: keysRaw); describe(key) }
                    }
                }
            }
            if !focused {
                Button("Listen for keys again") { focused = true }.font(.callout)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .focusable()
        .focused($focused)
        .onAppear { startedAt = Date(); focused = true }
        .onKeyPress(phases: .down) { press in
            if let k = PedalKey(press.key) {
                count += 1
                got = k.title + " key"
                key = k
                describe(k)
            } else {
                count += 1
                got = "the “\(press.characters)” key"
                key = nil
                does = "Pedals don't usually send this key; Cues doesn't use it."
            }
            return .handled
        }
        .onChange(of: midi.log.first?.id) {
            guard let e = midi.log.first, e.time > startedAt else { return }
            count += 1
            key = nil
            got = "MIDI " + e.message
            does = e.result.map { "Does: \($0)." } ?? "Not mapped yet: give it a job in Rig → MIDI mapping (Learn, then press the pedal)."
        }
    }

    private func describe(_ k: PedalKey) {
        let a = PedalKeys.action(for: k, in: keysRaw)
        does = a == .nothing ? "Does nothing on a chart yet." : "Does: \(a.title) (on a chart)."
    }
}

// MARK: - Bluetooth MIDI pedals (iPhone / iPad)

#if os(iOS)
/// Remembers the Bluetooth MIDI pedals used on this device, says when one drops out, and (when allowed) finds it
/// again and connects it. A pedal connected over Bluetooth LE shows up in Core MIDI like one connected from Apple's
/// Bluetooth MIDI screen; if it doesn't within a few seconds, the connection is let go and the warning stays, with a
/// button to that screen.
@MainActor
final class BluetoothPedals: NSObject, ObservableObject {
    static let shared = BluetoothPedals()
    static let midiService = CBUUID(string: "03B80E5A-EDE8-4B33-A751-6CE34EC4C700")

    @Published private(set) var known: [String] = UserDefaults.standard.stringArray(forKey: "bluetoothMIDIPedals") ?? [] {
        didSet { UserDefaults.standard.set(known, forKey: "bluetoothMIDIPedals") }
    }
    @Published private(set) var present: Set<String> = []
    /// Pedals that were connected this session and dropped out.
    @Published private(set) var lost: [String] = []
    @Published var reconnects: Bool = UserDefaults.standard.object(forKey: "bluetoothMIDIReconnect") as? Bool ?? true {
        didSet { UserDefaults.standard.set(reconnects, forKey: "bluetoothMIDIReconnect"); if reconnects { lookForMissing() } else { central?.stopScan() } }
    }
    @Published private(set) var status: String?

    private var central: CBCentralManager?
    private var connecting: [UUID: CBPeripheral] = [:]
    private var seenThisSession: Set<String> = []

    /// Core MIDI's sources changed ("Name · Bluetooth" for Bluetooth ones).
    func sourcesChanged(_ names: [String]) {
        let ble = Set(names.compactMap { n -> String? in
            n.hasSuffix(" · Bluetooth") ? String(n.dropLast(" · Bluetooth".count)) : nil
        })
        for n in ble where !known.contains(n) { known.append(n) }
        let dropped = seenThisSession.subtracting(ble)
        lost = known.filter { dropped.contains($0) }
        seenThisSession.formUnion(ble)
        present = ble
        if !lost.isEmpty { status = "\(lost.joined(separator: ", ")) disconnected."; lookForMissing() }
        else if !ble.isEmpty { status = nil }
    }

    func forget() {
        known = []; lost = []; seenThisSession = []
        central?.stopScan()
    }

    /// Looks for remembered pedals that aren't connected (asks for Bluetooth the first time).
    func lookForMissing() {
        guard reconnects, known.contains(where: { !present.contains($0) }) else { return }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
            return          // scanning starts once Bluetooth is on (centralManagerDidUpdateState)
        }
        scan()
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: [Self.midiService])
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.central?.stopScan() }
    }

    private func connected(_ p: CBPeripheral) {
        let name = p.name ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            self.connecting[p.identifier] = nil
            if self.present.contains(name) {
                self.status = "Reconnected \(name)."
            } else {
                // Core MIDI didn't take it up: let go, so Apple's Bluetooth MIDI screen can connect it.
                self.central?.cancelPeripheralConnection(p)
                self.status = "Found \(name) but couldn't reconnect it here: use Bluetooth MIDI devices…"
            }
        }
    }
}

extension BluetoothPedals: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in if central.state == .poweredOn { self.scan() } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        Task { @MainActor in
            guard self.known.contains(name), !self.present.contains(name), self.connecting[peripheral.identifier] == nil else { return }
            self.connecting[peripheral.identifier] = peripheral
            self.status = "Reconnecting \(name)…"
            central.connect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in self.connected(peripheral) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in self.connecting[peripheral.identifier] = nil }
    }
}

/// A strip at the top of the screen when a Bluetooth MIDI pedal drops out mid-set.
struct BluetoothPedalBanner: View {
    @ObservedObject private var pedals = BluetoothPedals.shared
    let midi: MIDIController
    @State private var pairing = false
    @State private var hidden: [String] = []

    var body: some View {
        if !pedals.lost.isEmpty, pedals.lost != hidden {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text("\(pedals.lost.joined(separator: ", ")) disconnected" + (pedals.reconnects ? " — looking for it…" : ""))
                    .font(.callout.weight(.semibold))
                Button("Reconnect…") { pairing = true }.buttonStyle(.bordered).controlSize(.small)
                Button { hidden = pedals.lost } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 4)
            .padding(.top, 6)
            .sheet(isPresented: $pairing, onDismiss: { midi.connectSources() }) {
                BluetoothMIDIPairingView { pairing = false }
            }
        }
    }
}
#endif
