import Foundation

/// What StageCharts knows about the song that just opened, for "When a song opens" rules.
public struct SongContext: Equatable {
    public var position: Int?           // 1-based position in the loaded set (nil: opened outside a set)
    public var snapshot: Int?           // the song's Helix snapshot, 0-based (= values["guitarProcessor.scene"])
    public var guitar: [Int]?           // the guitar's level, low, high as CC values (0–127)
    /// The song's values by role: "guitarProcessor.scene", "guitarProcessor.preset"… (0-based as sent).
    public var values: [String: Int]
    public init(position: Int? = nil, snapshot: Int? = nil, guitar: [Int]? = nil, values: [String: Int] = [:]) {
        self.position = position; self.snapshot = snapshot; self.guitar = guitar; self.values = values
        if let snapshot, self.values[SongValueKey.scene] == nil { self.values[SongValueKey.scene] = snapshot }
    }
    public func value(_ key: String) -> Int? { key == SongValueKey.scene ? (values[key] ?? snapshot) : values[key] }
}

/// Names for per-song values: "<role>.<value>", the role being the device's kind.
public enum SongValueKey {
    public static let scene = "guitarProcessor.scene"
    public static let preset = "guitarProcessor.preset"
    public static func key(role: String, value: String) -> String { "\(role).\(value)" }
    /// ("guitarProcessor", "scene")
    public static func parts(_ key: String) -> (role: String, value: String)? {
        let p = key.split(separator: ".", maxSplits: 1).map(String.init)
        return p.count == 2 ? (p[0], p[1]) : nil
    }
}

/// One rule: when a song opens, send a message to a device. Rules run in order; disabled rules are skipped,
/// and a rule whose value the song doesn't have (no snapshot, no guitar, not in a set) sends nothing.
public struct SongRule: Codable, Identifiable, Equatable {
    public enum Value: Codable, Equatable {
        case fixed(Int)                 // always this number
        case position(offset: Int)      // the song's set position + offset (position 1 + offset 0 = 1)
        case snapshot                   // the song's Helix snapshot (0 = snapshot 1)
        case songValue(String)          // a value the song stores by role, e.g. "guitarProcessor.preset" (0-based)
    }
    public enum Action: Codable, Equatable {
        case controlChange(number: Int, value: Value)
        case controlChangePerSong(first: Int, value: Int)   // CC (first + position − 1) = value: "open setlist item n"
        case programChange(Value)                         // Program number 1–128 (sent as 0–127)
        case guitarEQ(ccs: [Int])                         // the song's guitar: level, low, high
        case switchLabels                                 // Morningstar: name the switches (handled by the app)
        case switcher(name: String, action: SwitcherAction) // a video switcher, by the name it's saved under (handled by the app)
    }

    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var device: String?          // DeviceKind raw value, nil = not tied to a device
    public var action: Action
    public var channel: Int             // 1–16
    public var output: String?          // a MIDI destination's name; nil = network session + "StageCharts" output
    /// nil: runs when a song opens. Otherwise runs when the chart goes to a section whose name starts with this
    /// ("Chorus" also matches "Chorus 2"), in any song.
    public var section: String?

    public init(id: UUID = UUID(), name: String, enabled: Bool = true, device: String? = nil,
                action: Action, channel: Int = 1, output: String? = nil, section: String? = nil) {
        self.id = id; self.name = name; self.enabled = enabled; self.device = device
        self.action = action; self.channel = channel; self.output = output; self.section = section
    }

    /// Runs for a section with this name (case and spacing ignored; "Chorus" matches "Chorus 2" but not "Pre-Chorus").
    public func matches(section name: String) -> Bool {
        guard let section else { return false }
        let want = section.trimmingCharacters(in: .whitespaces).lowercased()
        guard !want.isEmpty else { return false }
        return name.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(want)
    }

    /// The MIDI messages (status, data1, data2) this rule sends for `song`; empty when it has nothing to send.
    public func messages(for song: SongContext) -> [(status: UInt8, data1: UInt8, data2: UInt8)] {
        guard enabled else { return [] }
        let ch = UInt8(max(1, min(16, channel)) - 1)
        func cc(_ n: Int, _ v: Int) -> (UInt8, UInt8, UInt8)? {
            guard (0...127).contains(n) else { return nil }
            return (0xB0 | ch, UInt8(n), UInt8(max(0, min(127, v))))
        }
        func resolve(_ v: Value) -> Int? {
            switch v {
            case .fixed(let n): return n
            case .position(let o): return song.position.map { $0 + o }
            case .snapshot: return song.value(SongValueKey.scene)
            case .songValue(let k): return song.value(k)
            }
        }
        switch action {
        case .controlChange(let n, let v):
            guard let value = resolve(v), let m = cc(n, value) else { return [] }
            return [m]
        case .controlChangePerSong(let first, let v):
            guard let p = song.position, let m = cc(first + p - 1, v) else { return [] }
            return [m]
        case .programChange(let v):
            // Song values are stored as sent (0-based); fixed and position numbers are 1–128.
            guard let r = resolve(v) else { return [] }
            let p: Int
            if case .songValue = v { p = r + 1 } else { p = r }
            guard (1...128).contains(p) else { return [] }
            return [(0xC0 | ch, UInt8(p - 1), 0)]
        case .guitarEQ(let ccs):
            guard let g = song.guitar else { return [] }
            return zip(ccs, g).compactMap { cc($0, $1) }
        case .switchLabels, .switcher:
            return []
        }
    }

    /// "preset" from "guitarProcessor.preset".
    static func valueName(_ key: String) -> String { SongValueKey.parts(key)?.value ?? key }

    /// The song value this rule sends, if any: "guitarProcessor.scene" for a snapshot rule.
    public var songValueKey: String? {
        switch action {
        case .controlChange(_, .snapshot), .programChange(.snapshot): return SongValueKey.scene
        case .controlChange(_, .songValue(let k)), .programChange(.songValue(let k)): return k
        default: return nil
        }
    }

    /// The same job for the same device (a device's song-open rule of which it needs only one):
    /// switch names, the Helix snapshot, the guitar EQ.
    public func sameKind(as other: SongRule) -> Bool {
        guard device == other.device else { return false }
        switch (action, other.action) {
        case (.switchLabels, .switchLabels), (.guitarEQ, .guitarEQ): return true
        case (.controlChange(_, .snapshot), .controlChange(_, .snapshot)): return true
        case (.programChange(.songValue(let a)), .programChange(.songValue(let b))): return a == b
        default: return false
        }
    }

    /// Plain-language summary for the rules list.
    public var summary: String {
        let ch = "ch \(channel)"
        if case .switcher(let name, let a) = action { return "\(name.isEmpty ? "Switcher" : name): \(a.summary)" }
        switch action {
        case .controlChange(let n, .fixed(let v)): return "CC \(n) = \(v), \(ch)"
        case .controlChange(let n, .snapshot): return "CC \(n) = song's snapshot, \(ch)"
        case .controlChange(let n, .position(let o)): return "CC \(n) = set position\(o == 0 ? "" : o > 0 ? " + \(o)" : " − \(-o)"), \(ch)"
        case .controlChangePerSong(let first, let v): return "CC \(first)+ (song 1 = CC \(first)) = \(v), \(ch)"
        case .programChange(.fixed(let p)): return "Program \(p), \(ch)"
        case .programChange(.position): return "Program = set position, \(ch)"
        case .programChange(.snapshot): return "Program = snapshot, \(ch)"
        case .controlChange(let n, .songValue(let k)): return "CC \(n) = song's \(Self.valueName(k)), \(ch)"
        case .programChange(.songValue(let k)): return "Program = song's \(Self.valueName(k)), \(ch)"
        case .guitarEQ(let ccs): return "CC " + ccs.map(String.init).joined(separator: ", ") + " = guitar level, low, high, \(ch)"
        case .switchLabels: return "Switch names for the song"
        case .switcher: return ""
        }
    }
}

/// Something to do on an ATEM video switcher, from a rule or a footswitch. M/E, key and macro numbers are
/// 1-based as the switcher shows them; inputs are the switcher's own numbers (1 = Camera 1, 0 = Black).
public enum SwitcherAction: Codable, Equatable, Hashable {
    case runMacro(Int)
    case preview(me: Int, input: Int)
    case program(me: Int, input: Int)
    case cut(me: Int)
    case auto(me: Int)
    case fadeToBlack(me: Int)
    /// on nil: toggle.
    case upstreamKey(me: Int, key: Int, on: Bool?)
    /// Mixes on or off at the key's own rate; on nil: toggle.
    case downstreamKey(key: Int, on: Bool?)
    /// Cuts a downstream key on or off straight away; on nil: toggle.
    case downstreamKeyCut(key: Int, on: Bool?)
    case stopMacro
    case continueMacro
    /// The switcher's own stream / recording (ATEM Mini Pro and newer); on nil: toggle.
    case streaming(on: Bool?)
    case recording(on: Bool?)
    /// An expression pedal works the T-bar (heel = one end, toe = the other).
    case tBar(me: Int)
    /// Puts an input on an aux output (1-based).
    case aux(output: Int, input: Int)
    /// The next transition's style: 0 mix, 1 dip, 2 wipe, 3 DVE, 4 stinger.
    case transitionStyle(me: Int, style: Int)

    public static let styleNames = ["Mix", "Dip", "Wipe", "DVE", "Stinger"]

    /// On or off, with on nil meaning toggle: these can follow a switch that sends on and off itself.
    public var isOnOff: Bool {
        switch self {
        case .upstreamKey, .downstreamKey, .downstreamKeyCut, .streaming, .recording: return true
        default: return false
        }
    }

    /// The same action, turning on or off (for a switch it follows).
    public func turning(_ on: Bool) -> SwitcherAction {
        switch self {
        case .upstreamKey(let m, let k, _): return .upstreamKey(me: m, key: k, on: on)
        case .downstreamKey(let k, _): return .downstreamKey(key: k, on: on)
        case .downstreamKeyCut(let k, _): return .downstreamKeyCut(key: k, on: on)
        case .streaming: return .streaming(on: on)
        case .recording: return .recording(on: on)
        default: return self
        }
    }

    public var summary: String {
        func me(_ n: Int) -> String { n == 1 ? "" : " (M/E \(n))" }
        func onOff(_ on: Bool?) -> String { on.map { $0 ? "on" : "off" } ?? "on / off" }
        switch self {
        case .runMacro(let n): return "run macro \(n)"
        case .preview(let m, let i): return "input \(i) to preview" + me(m)
        case .program(let m, let i): return "input \(i) to program" + me(m)
        case .cut(let m): return "cut" + me(m)
        case .auto(let m): return "auto transition" + me(m)
        case .fadeToBlack(let m): return "fade to black / back" + me(m)
        case .upstreamKey(let m, let k, let on): return "key \(k) \(onOff(on))" + me(m)
        case .downstreamKey(let k, let on): return "DSK \(k) \(onOff(on))"
        case .downstreamKeyCut(let k, let on): return "DSK \(k) \(onOff(on)) (cut)"
        case .stopMacro: return "stop the macro"
        case .continueMacro: return "continue the macro"
        case .streaming(let on): return "stream \(on.map { $0 ? "start" : "stop" } ?? "start / stop")"
        case .recording(let on): return "recording \(on.map { $0 ? "start" : "stop" } ?? "start / stop")"
        case .tBar(let m): return "T-bar with a pedal" + me(m)
        case .aux(let o, let i): return "input \(i) to aux \(o)"
        case .transitionStyle(let m, let st): return "next transition: \(st < Self.styleNames.count ? Self.styleNames[st] : "style \(st)")" + me(m)
        }
    }
}

/// A MIDI message (e.g. a footswitch) that does something on a video switcher.
public struct SwitcherButton: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var trigger: MIDITrigger?
    public var switcher: String
    public var action: SwitcherAction
    /// On while the switch is on, off when it sends 0 (an on / off action and a switch that sends both).
    public var follow: Bool?
    public init(id: UUID = UUID(), name: String = "", trigger: MIDITrigger? = nil, switcher: String, action: SwitcherAction, follow: Bool? = nil) {
        self.id = id; self.name = name; self.trigger = trigger; self.switcher = switcher; self.action = action; self.follow = follow
    }

    /// Uses the controller's value (a pedal, or a switch it follows), so every value, 0 included, counts.
    public var usesValue: Bool {
        if case .tBar = action { return true }
        return follow == true && action.isOnOff
    }

    /// What to do for a controller value (0–127; nil = pressed).
    public func action(for value: Int?) -> SwitcherAction {
        follow == true && action.isOnOff ? action.turning((value ?? 127) >= 64) : action
    }
}

/// Ready-made rules the app offers per device.
public enum SongRuleTemplates {
    public static func helixSnapshot(channel: Int, cc: Int = 69, enabled: Bool = true) -> SongRule {
        SongRule(name: "Recall the song's Helix snapshot", enabled: enabled, device: "helix",
                 action: .controlChange(number: cc, value: .snapshot), channel: channel)
    }
    public static func helixGuitar(channel: Int, ccs: [Int] = [14, 15, 16], enabled: Bool = true) -> SongRule {
        SongRule(name: "Set the guitar EQ for the song's guitar", enabled: enabled, device: "helix",
                 action: .guitarEQ(ccs: ccs), channel: channel)
    }
    public static func morningstarLabels(enabled: Bool = true) -> SongRule {
        SongRule(name: "Show the Helix switch names on the Morningstar", enabled: enabled, device: "morningstar", action: .switchLabels)
    }
    public static func backingTracksSong(channel: Int = 3, firstCC: Int = 101, enabled: Bool = true) -> SongRule {
        SongRule(name: "Open the same song in the backing tracks", enabled: enabled, device: "backingTracks",
                 action: .controlChangePerSong(first: firstCC, value: 127), channel: channel)
    }
    public static func helixPreset(channel: Int, enabled: Bool = true) -> SongRule {
        SongRule(name: "Select the song's preset", enabled: enabled, device: "helix",
                 action: .programChange(.songValue(SongValueKey.preset)), channel: channel)
    }
    public static func programChange(channel: Int = 1) -> SongRule {
        SongRule(name: "Program Change for the song", action: .programChange(.position(offset: 0)), channel: channel)
    }
    public static func customCC(channel: Int = 1) -> SongRule {
        SongRule(name: "Send a CC", action: .controlChange(number: 20, value: .fixed(127)), channel: channel)
    }
}

/// Decodes a list of rules, skipping any this version doesn't understand (a newer kind of rule)
/// instead of losing the whole list.
public struct LossyRules: Decodable {
    public var rules: [SongRule] = []
    private struct Skip: Decodable {}
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let r = try? c.decode(SongRule.self) { rules.append(r) } else { _ = try? c.decode(Skip.self) }
        }
    }
}
