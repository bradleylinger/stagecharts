import Foundation
import MixerKit
import StageMIDI

/// A MIDI message (an MC8 switch, an expression pedal) that does something on a mixer.
struct MixerButton: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var trigger: MIDITrigger?
    /// The mixer's saved name.
    var mixer: String
    var action: MixerAction
}

/// Works mixers for footswitches and pedals: its own connection to each console they use (alongside the mixer
/// panel's and anyone else's), kept up while footswitches need it, so a press works with no panel open.
@MainActor
final class MixerRemote: ObservableObject {
    static let shared = MixerRemote()

    /// What footswitches did lately, newest first.
    @Published private(set) var recent: [String] = []
    /// Bumped when console names arrive (the footswitch list and pickers show them).
    @Published private(set) var namesLoaded = 0

    private final class Link {
        let mixer: SavedMixer
        let client: MixerClient
        var values: [String: OSCValue] = [:]
        var connected = false
        init(_ m: SavedMixer) { mixer = m; client = MixerClient(host: m.host, family: m.family) }
    }
    private var links: [UUID: Link] = [:]
    private var standbyNames: Set<String> = []

    private var store: MixerStore { MixerStore.shared }

    /// The saved mixer a footswitch names (any case); with only one mixer saved, that one.
    func mixer(named name: String) -> SavedMixer? {
        let n = name.trimmingCharacters(in: .whitespaces)
        return store.mixers.first { $0.name.compare(n, options: [.caseInsensitive]) == .orderedSame }
            ?? (store.mixers.count == 1 && n.isEmpty ? store.mixers.first : nil)
    }

    /// Keeps the mixers footswitches use connected; lets the others go.
    func standby(names: Set<String>) {
        standbyNames = names
        let wanted = Set(names.compactMap { mixer(named: $0)?.id })
        for (id, l) in links where !wanted.contains(id) { l.client.stop(); links[id] = nil }
        for id in wanted { _ = link(id) }
    }

    private func link(_ id: UUID) -> Link? {
        guard let m = store.mixers.first(where: { $0.id == id }) else { return nil }
        if let l = links[id], l.mixer.host == m.host, l.mixer.family == m.family { return l }
        links[id]?.client.stop()
        let l = Link(m)
        l.client.onMessages = { [weak self] ms in
            Task { @MainActor in
                guard let self, let l = self.links[id] else { return }
                var names = false
                for msg in ms {
                    guard let v = msg.arguments.first else { continue }
                    if msg.address.hasSuffix("/config/name"), l.values[msg.address] != v { names = true }
                    l.values[msg.address] = v
                }
                if names { self.namesLoaded += 1 }
            }
        }
        l.client.onStatus = { [weak self] s in
            Task { @MainActor in
                guard let self, let l = self.links[id] else { return }
                let was = l.connected
                if case .connected = s { l.connected = true } else { l.connected = false }
                // Back after a gap: what we knew may be out of date (a mute toggled while we couldn't hear it).
                if l.connected && !was { l.values = [:]; self.loadNames(l) }
            }
        }
        links[id] = l
        l.client.start()
        return l
    }

    func isConnected(_ name: String) -> Bool { mixer(named: name).flatMap { links[$0.id]?.connected } ?? false }

    /// A console name for a strip, from the panel's connection or this one.
    func name(_ s: StripID, on mixerName: String) -> String {
        guard let m = mixer(named: mixerName) else { return s.label }
        let a = MixerAddresses(m.family)
        if m.id == store.activeID, let n = store.values[a.name(s)]?.stringValue, !n.isEmpty { return n }
        if let n = links[m.id]?.values[a.name(s)]?.stringValue, !n.isEmpty { return n }
        return s.label
    }

    /// Fetches strip names for the footswitch editor's pickers.
    func loadNames(_ mixerName: String) {
        guard let m = mixer(named: mixerName), let l = link(m.id) else { return }
        loadNames(l)
    }

    private func loadNames(_ l: Link) {
        let a = MixerAddresses(l.mixer.family)
        l.client.query(l.mixer.family.allStrips.map { OSCMessage(a.name($0)) })
    }

    // MARK: Doing it

    /// Does `action` on the mixer saved as `name`. `value`: the controller's value (0–127) for pedals and switches
    /// it follows. `manual` (a footswitch) is blocked by Lock on the mixer panel.
    func perform(_ action: MixerAction, on name: String, value: Int? = nil, manual: Bool, label: String) {
        guard let m = mixer(named: name) else { return note("\(label): no mixer named “\(name)”") }
        if manual && store.locked { return note("\(label): not sent, the mixer panel is locked") }
        if case .assistant(let sw) = action {
            let a = StreamAssistant.shared
            let on = sw.resolve(current: a.running, value: value)
            if on == a.running { return }
            if on { a.start() } else { a.stop() }
            return note("\(label): " + (on ? (a.problem.map { "the mix assistant didn't start: \($0)" } ?? "mix assistant started") : "mix assistant stopped"))
        }
        guard action.available(on: m.family) else { return note("\(label): \(m.family.title) can't do that") }
        guard let l = link(m.id) else { return }
        Task { await run(action, on: l, value: value, label: label) }
    }

    private func run(_ action: MixerAction, on l: Link, value: Int?, label: String) async {
        // Read what toggles and nudges need (up to three rounds: a preamp's number, then its gain).
        var known = l.values
        for _ in 0..<3 {
            let need = action.reads(l.mixer.family, known: known)
            guard !need.isEmpty else { break }
            l.client.query(need.map { OSCMessage($0) })
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                known = l.values
                if need.allSatisfy({ known[$0] != nil }) { break }
            }
            if !need.allSatisfy({ known[$0] != nil }) {
                return note("\(label): \(l.mixer.name) didn't answer (\(l.connected ? "no reply" : "not connected"))")
            }
        }
        let messages = action.messages(l.mixer.family, known: known, value: value)
        guard !messages.isEmpty else { return note("\(label): nothing to send") }
        for msg in messages {
            l.client.send(msg)
            if let v = msg.arguments.first { l.values[msg.address] = v }
        }
        // A pedal sends a stream of values: note it once.
        let text = "\(label) → \(l.mixer.name): \(action.summary { name($0, on: l.mixer.name) })"
        if action.usesValue, recent.first?.hasSuffix(text) == true { return }
        note(text)
    }

    private func note(_ s: String) {
        let f = DateFormatter(); f.timeStyle = .medium; f.dateStyle = .none
        recent.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if recent.count > 12 { recent.removeLast(recent.count - 12) }
    }

    #if DEBUG
    /// -reconnectTest: logs whether the footswitch connection is up every 2 s for 70 s (stop and restart the fake
    /// console meanwhile), then presses the first mixer footswitch. Writes reconnect-test.txt in Documents.
    func reconnectTest(midi: MIDIController) async {
        var log: [String] = []
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("reconnect-test.txt")
        guard let b = DeviceMappingStore.shared.mixerButtons.first(where: { $0.trigger != nil }), let t = b.trigger else { return }
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        for _ in 0..<35 {
            log.append("\(f.string(from: Date())) \(isConnected(b.mixer) ? "connected" : "not connected")")
            try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if t.kind == .controlChange { midi.simulate(.controlChange(channel: t.channel ?? 1, controller: t.number, value: 127)) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        log.append("pressed \(t): " + (recent.first ?? "nothing noted"))
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// -typeTest: MIDI typed in instead of learned works like learning (mixer mapping, StageCharts action, the
    /// "already used" question), then a typed message is pressed. Writes type-test.txt in Documents.
    func typeTest(midi: MIDIController) async {
        var log: [String] = []
        let maps = DeviceMappingStore.shared, saved = maps.all, savedMap = midi.mapping
        guard let m = store.mixers.first else { return }
        let a = MixerButton(name: "Typed", trigger: nil, mixer: m.name, action: .mute(StripID(.channel, 9), .toggle))
        maps.all = DeviceMappings(mixerButtons: [a])
        midi.enter(.controlChange(channel: 3, controller: 77, value: 127), for: .mixerButton(a.id))
        let t = maps.mixerButtons.first?.trigger
        log.append(t == MIDITrigger(.controlChange, 77, channel: 3) ? "✓ mixer mapping typed: \(t!)" : "✗ mixer mapping: \(String(describing: t))")
        midi.enter(.programChange(channel: 1, program: 12), for: .mixerButton(a.id))
        log.append(maps.mixerButtons.first?.trigger == MIDITrigger(.programChange, 12, channel: 1) ? "✓ retyped as Program 12" : "✗ retype")
        var map = savedMap; map.listenChannel = 0; map.bindings[StageAction.nextSong.rawValue] = nil; map.extraBindings[StageAction.nextSong.rawValue] = nil
        midi.mapping = map
        midi.enter(.noteOn(channel: 5, note: 60, velocity: 100), for: .addAction(.nextSong))
        let n = midi.mapping.bindings[StageAction.nextSong.rawValue]
        log.append(n == MIDITrigger(.note, 60, channel: 5) ? "✓ StageCharts Next song typed: \(n!)" : "✗ StageCharts: \(String(describing: n))")
        midi.enter(.noteOn(channel: 5, note: 60, velocity: 100), for: .mixerButton(a.id))
        log.append(midi.learnConflict.map { "✓ typed a used message: asks (\($0.uses.joined(separator: "; ")))" } ?? "✗ no question")
        midi.resolveConflict(.cancel)
        midi.enter(.controlChange(channel: 2, controller: 9, value: 127), for: .addAction(.scrollPosition))
        log.append("scroll position typed CC: \(midi.mapping.bindings[StageAction.scrollPosition.rawValue].map(\.description) ?? "none")")
        for _ in 0..<40 where !isConnected(m.name) { try? await Task.sleep(nanoseconds: 100_000_000) }
        midi.simulate(.programChange(channel: 1, program: 12))
        try? await Task.sleep(nanoseconds: 600_000_000)
        log.append("press Program 12: " + (recent.first ?? "nothing"))
        maps.all = saved
        midi.mapping = savedMap
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("type-test.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// -conflictTest: learning a message something else uses asks first; "both", "only here" and cancel; a footswitch
    /// on a Program Change doesn't also pick a song by number. Writes conflict-test.txt in Documents.
    func conflictTest(midi: MIDIController) async {
        var log: [String] = []
        let rig = DeviceMappingStore.shared
        let saved = rig.all, savedMap = midi.mapping
        guard let m = store.mixers.first else { return }
        func cc(_ n: Int) -> MIDITrigger { MIDITrigger(.controlChange, n, channel: 1) }
        func press(_ msg: MIDIMessage) async { midi.simulate(msg); try? await Task.sleep(nanoseconds: 600_000_000) }
        func learn(_ id: UUID, _ msg: MIDIMessage) async {
            midi.startLearning(.mixerButton(id)); midi.simulate(msg); try? await Task.sleep(nanoseconds: 200_000_000)
        }
        func trig(_ id: UUID) -> MIDITrigger? { rig.all.mixerButtons.first { $0.id == id }?.trigger }
        let a = MixerButton(name: "A mutes ch 6", trigger: cc(40), mixer: m.name, action: .mute(StripID(.channel, 6), .toggle))
        let b = MixerButton(name: "B mutes ch 7", trigger: nil, mixer: m.name, action: .mute(StripID(.channel, 7), .toggle))
        var p = saved; p.mixerButtons = [a, b]; p.switcherButtons = []; rig.all = p
        var map = savedMap
        map.listenChannel = 0
        map.bindings[StageAction.nextSong.rawValue] = cc(41)
        map.bindings[StageAction.previousSong.rawValue] = cc(42)
        map.programChangeSelectsSong = true
        midi.mapping = map
        for _ in 0..<40 where !isConnected(m.name) { try? await Task.sleep(nanoseconds: 100_000_000) }

        await learn(b.id, .controlChange(channel: 1, controller: 40, value: 127))
        log.append("1 asks: \(midi.learnConflict?.uses ?? ["(nothing)"]); B still \(String(describing: trig(b.id)))")
        midi.resolveConflict(.both)
        log.append("  both → A \(String(describing: trig(a.id))), B \(String(describing: trig(b.id)))")
        await press(.controlChange(channel: 1, controller: 40, value: 127))
        log.append("  press CC 40: " + recent.prefix(2).joined(separator: " | "))

        await learn(b.id, .controlChange(channel: 1, controller: 41, value: 127))
        log.append("2 asks: \(midi.learnConflict?.uses ?? ["(nothing)"])")
        midi.resolveConflict(.onlyHere)
        log.append("  only here → B \(String(describing: trig(b.id))), Next song now \(String(describing: midi.mapping.bindings[StageAction.nextSong.rawValue])), A \(String(describing: trig(a.id)))")

        await learn(a.id, .controlChange(channel: 1, controller: 41, value: 127))
        log.append("3 asks: \(midi.learnConflict?.uses ?? ["(nothing)"])")
        midi.resolveConflict(.cancel)
        log.append("  cancel → A \(String(describing: trig(a.id)))")

        await learn(a.id, .controlChange(channel: 1, controller: 42, value: 127))
        log.append("4 asks: \(midi.learnConflict?.uses ?? ["(nothing)"])")
        midi.resolveConflict(.both)
        await press(.controlChange(channel: 1, controller: 42, value: 127))
        log.append("  press CC 42: footswitch \(recent.first ?? "-"); MIDI map \(midi.log.first.map { "\($0.message) → \($0.result ?? "-")" } ?? "-")")

        await learn(b.id, .programChange(channel: 1, program: 5))
        log.append("5 asks: \(midi.learnConflict?.uses ?? ["(nothing)"]) → B \(String(describing: trig(b.id)))")
        await press(.programChange(channel: 1, program: 5))
        log.append("  press PC 5: footswitch \(recent.first ?? "-"); MIDI log \(midi.log.prefix(2).map { "\($0.message) → \($0.result ?? "-")" })")

        // The MIDI map learning a message footswitches use: asks too.
        var b2 = rig.all; if let i = b2.mixerButtons.firstIndex(where: { $0.id == b.id }) { b2.mixerButtons[i].trigger = cc(40) }; rig.all = b2
        midi.startLearning(.addAction(.pageDown)); midi.simulate(.controlChange(channel: 1, controller: 40, value: 127))
        try? await Task.sleep(nanoseconds: 200_000_000)
        log.append("6 MIDI map asks: \(midi.learnConflict?.uses ?? ["(nothing)"]); Page down \(String(describing: midi.mapping.bindings[StageAction.pageDown.rawValue]))")
        midi.resolveConflict(.both)
        await press(.controlChange(channel: 1, controller: 40, value: 127))
        log.append("  both → press CC 40: footswitches \(recent.prefix(2).joined(separator: " | ")); MIDI map \(midi.log.first.map { "\($0.message) → \($0.result ?? "-")" } ?? "-")")
        midi.startLearning(.addAction(.pageUp)); midi.simulate(.controlChange(channel: 1, controller: 40, value: 127))
        try? await Task.sleep(nanoseconds: 200_000_000)
        midi.resolveConflict(.onlyHere)
        log.append("7 MIDI map only here → A \(String(describing: trig(a.id))), B \(String(describing: trig(b.id))), Page up \(String(describing: midi.mapping.bindings[StageAction.pageUp.rawValue] ?? midi.mapping.extraBindings[StageAction.pageUp.rawValue]))")

        rig.all = saved
        midi.mapping = savedMap
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("conflict-test.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// -footswitchTest (with -mixerHost 127.0.0.1 and the scratchpad's fake_x32.py): mixer footswitches and a pedal,
    /// pressed as MIDI. Writes footswitch-test.txt in Documents; the fake console logs what arrived.
    func selfTest(midi: MIDIController) async {
        var log: [String] = []
        let rig = DeviceMappingStore.shared
        let saved = rig.all
        guard let m = store.mixers.first else { return }
        func cc(_ n: Int) -> MIDITrigger { MIDITrigger(.controlChange, n, channel: 1) }
        let a = MixerButton(name: "Mute vocal 2", trigger: cc(20), mixer: m.name, action: .mute(StripID(.channel, 2), .toggle))
        let b = MixerButton(name: "Keys pedal", trigger: cc(21), mixer: m.name, action: .fader(StripID(.channel, 3), .pedal(low: -90, high: 0)))
        let c = MixerButton(name: "Band mute", trigger: cc(22), mixer: m.name, action: .muteGroup(1, .follow))
        let d = MixerButton(name: "Scene 7", trigger: MIDITrigger(.note, 60, channel: 1), mixer: m.name, action: .scene(7))
        let e = MixerButton(name: "Gain up", trigger: cc(23), mixer: m.name, action: .gain(StripID(.channel, 5), by: 2))
        let f = MixerButton(name: "Talkback", trigger: cc(24), mixer: m.name, action: .osc(address: "/-stat/talk/A", value: .toggle))
        let g = MixerButton(name: "Less in bus 2", trigger: cc(25), mixer: m.name, action: .send(StripID(.channel, 4), bus: 2, .by(-3)))
        let h = MixerButton(name: "Program 5", trigger: MIDITrigger(.programChange, 5, channel: 1), mixer: m.name, action: .snippet(3))
        var p = saved
        p.mixerButtons = [a, b, c, d, e, f, g, h]
        rig.all = p
        for _ in 0..<40 where !isConnected(m.name) { try? await Task.sleep(nanoseconds: 100_000_000) }
        log.append(isConnected(m.name) ? "✓ standby: connected with no panel open" : "✗ not connected")
        func send(_ msg: MIDIMessage, _ what: String) async {
            log.append("→ \(msg) (\(what))")
            midi.simulate(msg)
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        await send(.controlChange(channel: 1, controller: 20, value: 127), "mute ch 2")
        await send(.controlChange(channel: 1, controller: 20, value: 0), "release: nothing")
        await send(.controlChange(channel: 1, controller: 20, value: 127), "unmute ch 2")
        await send(.controlChange(channel: 2, controller: 20, value: 127), "other channel: nothing")
        log.append("→ pedal sweep CC 21 0…127")
        for v in stride(from: 0, through: 127, by: 4) { midi.simulate(.controlChange(channel: 1, controller: 21, value: v)) }
        midi.simulate(.controlChange(channel: 1, controller: 21, value: 127))
        try? await Task.sleep(nanoseconds: 500_000_000)
        await send(.controlChange(channel: 1, controller: 22, value: 127), "mute group 1 on")
        await send(.controlChange(channel: 1, controller: 22, value: 0), "mute group 1 off")
        await send(.noteOn(channel: 1, note: 60, velocity: 100), "scene 7")
        await send(.noteOff(channel: 1, note: 60), "note off: nothing")
        await send(.controlChange(channel: 1, controller: 23, value: 127), "gain ch 5 +2")
        await send(.controlChange(channel: 1, controller: 24, value: 127), "talkback toggle")
        await send(.controlChange(channel: 1, controller: 25, value: 127), "ch 4 → bus 2 down 3")
        await send(.programChange(channel: 1, program: 5), "snippet 3")
        store.locked = true
        await send(.controlChange(channel: 1, controller: 20, value: 127), "locked: nothing")
        store.locked = false
        midi.startLearning(.mixerButton(a.id))
        midi.simulate(.controlChange(channel: 1, controller: 30, value: 127))
        try? await Task.sleep(nanoseconds: 200_000_000)
        let learned = rig.all.mixerButtons.first { $0.id == a.id }?.trigger
        log.append(learned == cc(30) ? "✓ learned CC 30" : "✗ learn gave \(String(describing: learned))")
        log.append("recent:")
        log += recent.map { "  " + $0 }
        log.append("midi log:")
        log += midi.log.prefix(20).map { "  \($0.message) → \($0.result ?? "-")" }
        if !ProcessInfo.processInfo.arguments.contains("-footswitchKeep") { rig.all = saved }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("footswitch-test.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif
}
