import Foundation

/// How a footswitch sets something that's on or off. `follow`: on while the switch is on (a controller value of
/// 64 or more), off when it sends 0, for switches that send on and off themselves (an MC8 switch in toggle mode).
public enum ButtonSwitch: String, Codable, CaseIterable, Sendable, Hashable {
    case on, off, toggle, follow

    /// What it should be now, given what it is and the controller's value.
    public func resolve(current: Bool, value: Int?) -> Bool {
        switch self {
        case .on: return true
        case .off: return false
        case .toggle: return !current
        case .follow: return (value ?? 127) >= 64
        }
    }
}

/// How a footswitch or pedal moves a level (dB; -90 or lower is -∞).
public enum LevelMove: Codable, Equatable, Hashable, Sendable {
    case to(Double)
    case by(Double)
    /// An expression pedal (a CC, 0–127) sweeps the fader between these two levels.
    case pedal(low: Double, high: Double)
}

/// Pan: -100 (left) … +100 (right), or a pedal sweeping left to right.
public enum PanMove: Codable, Equatable, Hashable, Sendable {
    case to(Double)
    case pedal
}

/// What a custom OSC command sends.
public enum OSCSetting: Codable, Equatable, Hashable, Sendable {
    case int(Int)
    case float(Double)
    case string(String)
    /// Flips an int between 0 and 1.
    case toggle
    /// A pedal sweeps a float between these.
    case pedal(low: Double, high: Double)
}

/// Something a footswitch or pedal does on a console. Strips are the console's own (Ch 5, Bus 3, DCA 2, Main);
/// bus, mute group, scene, snippet and cue numbers are as the console shows them.
public enum MixerAction: Codable, Equatable, Hashable, Sendable {
    /// on = muted.
    case mute(StripID, ButtonSwitch)
    case fader(StripID, LevelMove)
    /// on = sending (an input's send to a mix bus).
    case sendOn(StripID, bus: Int, ButtonSwitch)
    case send(StripID, bus: Int, LevelMove)
    case pan(StripID, PanMove)
    /// Preamp gain (or the digital trim when the input has no preamp), up or down.
    case gain(StripID, by: Double)
    /// on = the group mutes its channels.
    case muteGroup(Int, ButtonSwitch)
    /// X32: scene 0–99. X Air: snapshot 1–64.
    case scene(Int)
    /// X32 only: snippet 0–99.
    case snippet(Int)
    /// X32 only: cue 0–99.
    case cue(Int)
    /// StageCharts' mix assistant (handled by the app; no OSC).
    case assistant(ButtonSwitch)
    /// Anything else the console's OSC offers.
    case osc(address: String, value: OSCSetting)

    /// Uses the controller's value (a pedal, or a switch it follows), so every value, 0 included, counts.
    public var usesValue: Bool {
        switch self {
        case .mute(_, let s), .sendOn(_, _, let s), .muteGroup(_, let s), .assistant(let s): return s == .follow
        case .fader(_, let m), .send(_, _, let m): if case .pedal = m { return true }; return false
        case .pan(_, let m): return m == .pedal
        case .osc(_, let v): if case .pedal = v { return true }; return false
        default: return false
        }
    }

    public var strip: StripID? {
        switch self {
        case .mute(let s, _), .fader(let s, _), .sendOn(let s, _, _), .send(let s, _, _), .pan(let s, _), .gain(let s, _): return s
        default: return nil
        }
    }

    public func available(on family: MixerFamily) -> Bool {
        switch self {
        case .snippet, .cue: return family == .x32
        case .pan(let s, _): return s.kind != .dca
        case .gain(let s, _): return s.kind == .channel || (s.kind == .auxIn && family == .x32)
        case .sendOn(let s, let b, _), .send(let s, let b, _): return s.kind.isInput && (1...max(1, family.count(.bus))).contains(b)
        case .muteGroup(let n, _): return (1...family.muteGroups).contains(n)
        default:
            if let s = strip { return s.number <= family.count(s.kind) }
            return true
        }
    }

    // MARK: Turning it into OSC

    /// Addresses whose current values the action needs (to toggle, nudge or find a preamp), given what's known.
    /// Read these, then ask again until nothing more is needed.
    public func reads(_ family: MixerFamily, known: [String: OSCValue]) -> [String] {
        let a = MixerAddresses(family)
        func need(_ x: String) -> [String] { known[x] == nil ? [x] : [] }
        switch self {
        case .mute(let s, .toggle): return need(a.on(s))
        case .sendOn(let s, let b, .toggle): return need(a.sendOn(s, bus: b))
        case .muteGroup(let n, .toggle): return need(a.muteGroup(n))
        case .fader(let s, .by): return need(a.fader(s))
        case .send(let s, let b, .by): return need(a.sendLevel(s, bus: b))
        case .osc(let x, .toggle): return need(x)
        case .gain(let s, _):
            guard let g = gainAddress(family, known: known) else {
                return a.headampIndexQuery(s).map(need) ?? []
            }
            return need(g.address)
        default: return []
        }
    }

    /// Where the gain lives: the preamp, or the trim when the X32 says the input has none (-1).
    private func gainAddress(_ family: MixerFamily, known: [String: OSCValue]) -> (address: String, trim: Bool)? {
        guard case .gain(let s, _) = self else { return nil }
        let a = MixerAddresses(family)
        if let h = a.fixedHeadamp(s) { return (a.headampGain(h), false) }
        guard let q = a.headampIndexQuery(s), let i = known[q]?.intValue else { return nil }
        return i >= 0 ? (a.headampGain(i), false) : (a.trim(s), true)
    }

    /// The messages to send, given current values (from `reads`) and the controller's value (0–127; nil = pressed).
    public func messages(_ family: MixerFamily, known: [String: OSCValue] = [:], value: Int? = nil) -> [OSCMessage] {
        guard available(on: family) else { return [] }
        let a = MixerAddresses(family)
        let v = Double(max(0, min(127, value ?? 127))) / 127
        func level(_ address: String, _ m: LevelMove) -> OSCMessage {
            let p: Float
            switch m {
            case .to(let db): p = MixerScale.faderPosition(db <= -90 ? nil : Float(min(10, db)))
            case .by(let d):
                let cur = known[address]?.floatValue.flatMap(MixerScale.faderDB) ?? -90
                p = MixerScale.faderPosition(Float(min(10, max(-90, Double(cur) + d))))
            case .pedal(let lo, let hi):
                let l = MixerScale.faderPosition(lo <= -90 ? nil : Float(min(10, lo)))
                let h = MixerScale.faderPosition(hi <= -90 ? nil : Float(min(10, hi)))
                p = ((l + (h - l) * Float(v)) * 1023).rounded() / 1023
            }
            return OSCMessage(address, [.float(p)])
        }
        func onOff(_ address: String, _ s: ButtonSwitch, onIsOne: Bool) -> OSCMessage {
            let raw = known[address]?.intValue ?? (onIsOne ? 0 : 1)
            let isOn = onIsOne ? raw != 0 : raw == 0
            let want = s.resolve(current: isOn, value: value)
            return OSCMessage(address, [.int(want == onIsOne ? 1 : 0)])
        }
        switch self {
        case .mute(let s, let sw): return [onOff(a.on(s), sw, onIsOne: false)]
        case .fader(let s, let m): return [level(a.fader(s), m)]
        case .sendOn(let s, let b, let sw): return [onOff(a.sendOn(s, bus: b), sw, onIsOne: true)]
        case .send(let s, let b, let m): return [level(a.sendLevel(s, bus: b), m)]
        case .pan(let s, let m):
            let p: Double
            switch m {
            case .to(let x): p = (min(100, max(-100, x)) + 100) / 200
            case .pedal: p = v
            }
            return [OSCMessage(a.base(s) + "/mix/pan", [.float(Float(p))])]
        case .gain(_, let d):
            guard let g = gainAddress(family, known: known), let cur = known[g.address]?.floatValue else { return [] }
            let p = g.trim ? MixerScale.trimPosition(MixerScale.trimDB(cur) + Float(d))
                           : MixerScale.gainPosition(MixerScale.gainDB(cur) + Float(d))
            return [OSCMessage(g.address, [.float(p)])]
        case .muteGroup(let n, let sw): return [onOff(a.muteGroup(n), sw, onIsOne: true)]
        case .scene(let n):
            return family == .x32 ? [OSCMessage("/-action/goscene", [.int(Int32(max(0, min(99, n))))])]
                                  : [OSCMessage("/-snap/load", [.int(Int32(max(1, min(64, n))))])]
        case .snippet(let n): return [OSCMessage("/-action/gosnippet", [.int(Int32(max(0, min(99, n))))])]
        case .cue(let n): return [OSCMessage("/-action/gocue", [.int(Int32(max(0, min(99, n))))])]
        case .assistant: return []
        case .osc(let address, let setting):
            let x = address.trimmingCharacters(in: .whitespaces)
            guard x.hasPrefix("/") else { return [] }
            switch setting {
            case .int(let n): return [OSCMessage(x, [.int(Int32(clamping: n))])]
            case .float(let f): return [OSCMessage(x, [.float(Float(f))])]
            case .string(let s): return [OSCMessage(x, [.string(s)])]
            case .toggle: return [OSCMessage(x, [.int((known[x]?.intValue ?? 0) == 0 ? 1 : 0)])]
            case .pedal(let lo, let hi): return [OSCMessage(x, [.float(Float(lo + (hi - lo) * v))])]
            }
        }
    }

    // MARK: Describing it

    /// "Mute Ch 5 on / off", with the console's names when given.
    public func summary(_ name: (StripID) -> String = { $0.label }) -> String {
        func sw(_ s: ButtonSwitch, _ on: String, _ off: String) -> String {
            switch s {
            case .on: return on
            case .off: return off
            case .toggle: return "\(on) / \(off.lowercased())"
            case .follow: return "\(on) while the switch is on"
            }
        }
        func db(_ x: Double) -> String { x <= -90 ? "-∞" : (x > 0 ? "+" : "") + String(format: "%g", x) + " dB" }
        func move(_ m: LevelMove) -> String {
            switch m {
            case .to(let x): return "to \(db(x))"
            case .by(let x): return (x >= 0 ? "up " : "down ") + String(format: "%g", abs(x)) + " dB"
            case .pedal(let lo, let hi): return "with a pedal, \(db(lo)) to \(db(hi))"
            }
        }
        switch self {
        case .mute(let s, let x): return sw(x, "Mute", "Unmute") + " " + name(s)
        case .fader(let s, let m): return "\(name(s)) fader " + move(m)
        case .sendOn(let s, let b, let x): return sw(x, "Send", "Stop sending") + " \(name(s)) to bus \(b)"
        case .send(let s, let b, let m): return "\(name(s)) send to bus \(b) " + move(m)
        case .pan(let s, .to(let x)): return "Pan \(name(s)) " + (x == 0 ? "centre" : x < 0 ? "\(Int(-x)) left" : "\(Int(x)) right")
        case .pan(let s, .pedal): return "Pan \(name(s)) with a pedal"
        case .gain(let s, let d): return "\(name(s)) gain " + (d >= 0 ? "up " : "down ") + String(format: "%g", abs(d)) + " dB"
        case .muteGroup(let n, let x): return sw(x, "Mute group \(n) on", "Mute group \(n) off")
        case .scene(let n): return "Load scene \(n)"
        case .snippet(let n): return "Load snippet \(n)"
        case .cue(let n): return "Go to cue \(n)"
        case .assistant(let x): return sw(x, "Start the mix assistant", "Stop it")
        case .osc(let a, let v):
            switch v {
            case .int(let n): return "\(a) = \(n)"
            case .float(let f): return "\(a) = \(String(format: "%g", f))"
            case .string(let s): return "\(a) = “\(s)”"
            case .toggle: return "\(a) 0 / 1"
            case .pedal(let lo, let hi): return "\(a) with a pedal, \(String(format: "%g", lo)) to \(String(format: "%g", hi))"
            }
        }
    }
}
