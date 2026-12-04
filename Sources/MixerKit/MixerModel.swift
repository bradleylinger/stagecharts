import Foundation

/// Consoles that speak the same OSC dialect. X32/M32 (every size: full, Compact, Producer, Rack) and
/// X Air/MR (XR12, XR16, XR18, MR12, MR18) differ in port, counts and a few addresses.
public enum MixerFamily: String, Codable, CaseIterable, Identifiable, Sendable {
    case x32, xair

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .x32: return "X32 / M32"
        case .xair: return "X Air / MR (XR12, XR16, XR18, MR18)"
        }
    }
    public var port: UInt16 { self == .x32 ? 10023 : 10024 }

    /// From a console's model name ("X32", "X32RACK", "M32C", "XR18", "MR18"...).
    public init?(model: String) {
        let m = model.uppercased()
        if m.hasPrefix("X32") || m.hasPrefix("M32") { self = .x32 }
        else if m.hasPrefix("XR") || m.hasPrefix("MR") || m.hasPrefix("X18") { self = .xair }
        else { return nil }
    }

    public func count(_ kind: StripKind) -> Int {
        switch (self, kind) {
        case (.x32, .channel): return 32
        case (.x32, .auxIn): return 8
        case (.x32, .fxReturn): return 8
        case (.x32, .bus): return 16
        case (.x32, .matrix): return 6
        case (.x32, .dca): return 8
        case (.xair, .channel): return 16
        case (.xair, .auxIn): return 1
        case (.xair, .fxReturn): return 4
        case (.xair, .bus): return 6
        case (.xair, .matrix): return 0
        case (.xair, .dca): return 4
        case (_, .main): return 1
        }
    }

    /// Every strip on the console, in console order.
    public var allStrips: [StripID] {
        StripKind.allCases.flatMap { k in (0..<count(k)).map { StripID(k, $0 + 1) } }
    }

    /// The number of mute groups.
    public var muteGroups: Int { self == .x32 ? 6 : 4 }
}

public enum StripKind: String, Codable, CaseIterable, Sendable {
    case channel, auxIn, fxReturn, bus, matrix, dca, main

    public var title: String {
        switch self {
        case .channel: return "Channels"
        case .auxIn: return "Aux inputs"
        case .fxReturn: return "FX returns"
        case .bus: return "Mix buses"
        case .matrix: return "Matrices"
        case .dca: return "DCAs"
        case .main: return "Main"
        }
    }
    /// Short label shown on a strip ("Ch 5", "Bus 3").
    public var short: String {
        switch self {
        case .channel: return "Ch"
        case .auxIn: return "Aux"
        case .fxReturn: return "FX"
        case .bus: return "Bus"
        case .matrix: return "Mtx"
        case .dca: return "DCA"
        case .main: return "Main"
        }
    }
    /// Strips that feed the mix buses (they have send levels).
    public var isInput: Bool { self == .channel || self == .auxIn || self == .fxReturn }
}

public struct StripID: Hashable, Codable, Sendable, Identifiable {
    public var kind: StripKind
    public var number: Int          // 1-based; the main strip is 1
    public init(_ kind: StripKind, _ number: Int) { self.kind = kind; self.number = number }
    public var id: String { "\(kind.rawValue)\(number)" }
    public var label: String { kind == .main ? "Main" : "\(kind.short) \(number)" }
}

/// OSC addresses for one console family.
public struct MixerAddresses: Sendable {
    public let family: MixerFamily
    public init(_ family: MixerFamily) { self.family = family }

    private func two(_ n: Int) -> String { String(format: "%02d", n) }

    public func base(_ s: StripID) -> String {
        switch (family, s.kind) {
        case (.x32, .channel): return "/ch/\(two(s.number))"
        case (.x32, .auxIn): return "/auxin/\(two(s.number))"
        case (.x32, .fxReturn): return "/fxrtn/\(two(s.number))"
        case (.x32, .bus): return "/bus/\(two(s.number))"
        case (.x32, .matrix): return "/mtx/\(two(s.number))"
        case (.x32, .main): return "/main/st"
        case (.xair, .channel): return "/ch/\(two(s.number))"
        case (.xair, .auxIn): return "/rtn/aux"
        case (.xair, .fxReturn): return "/rtn/\(s.number)"
        case (.xair, .bus): return "/bus/\(s.number)"
        case (.xair, .matrix): return "/mtx/\(s.number)"       // no matrices on X Air
        case (.xair, .main): return "/lr"
        case (_, .dca): return "/dca/\(s.number)"
        }
    }

    public func fader(_ s: StripID) -> String { s.kind == .dca ? base(s) + "/fader" : base(s) + "/mix/fader" }
    /// 1 = on (unmuted), 0 = muted.
    public func on(_ s: StripID) -> String { s.kind == .dca ? base(s) + "/on" : base(s) + "/mix/on" }
    public func name(_ s: StripID) -> String { base(s) + "/config/name" }
    public func color(_ s: StripID) -> String { base(s) + "/config/color" }
    /// Send level from an input strip to mix bus `bus`.
    public func sendLevel(_ s: StripID, bus: Int) -> String { base(s) + "/mix/\(two(bus))/level" }
    /// Send on/off from an input strip to mix bus `bus`.
    public func sendOn(_ s: StripID, bus: Int) -> String { base(s) + "/mix/\(two(bus))/on" }
    /// Digital trim (X32 inputs whose source has no preamp, e.g. USB card): -18…+18 dB.
    public func trim(_ s: StripID) -> String { base(s) + "/preamp/trim" }
    public func muteGroup(_ n: Int) -> String { "/config/mute/\(n)" }

    /// A preamp's gain. X32: 0-31 local, 32-79 AES50 A, 80-127 AES50 B. X Air: 1-16.
    public func headampGain(_ index: Int) -> String {
        family == .x32 ? String(format: "/headamp/%03d/gain", index) : "/headamp/\(two(index))/gain"
    }
    /// X32: which preamp feeds channel/aux strip (0-based: 0-31 channels, 32-39 aux ins). Answers -1 for none.
    public func headampIndexQuery(_ s: StripID) -> String? {
        guard family == .x32 else { return nil }
        switch s.kind {
        case .channel: return "/-ha/\(two(s.number - 1))/index"
        case .auxIn: return "/-ha/\(two(s.number + 31))/index"
        default: return nil
        }
    }
    /// X Air: channels 1-16 have their own preamps 1-16.
    public func fixedHeadamp(_ s: StripID) -> Int? {
        family == .xair && s.kind == .channel ? s.number : nil
    }

    /// The strip a "/-ha/NN/index" reply is about.
    public func strip(forHeadampIndexAddress a: String) -> StripID? {
        let parts = a.split(separator: "/")
        guard parts.count == 3, parts[0] == "-ha", let n = Int(parts[1]) else { return nil }
        return n < 32 ? StripID(.channel, n + 1) : n < 40 ? StripID(.auxIn, n - 31) : nil
    }

    /// The query and keep-alive messages. Consoles push changes made elsewhere for 10 s after /xremote.
    public static let keepAlive = OSCMessage("/xremote")
    public static let info = OSCMessage("/xinfo")

    /// Subscribe to input meters for 10 s.
    public var meterSubscription: OSCMessage {
        OSCMessage("/meters", [.string("/meters/1")])
    }
}

// MARK: Value conversions

public enum MixerScale {
    /// Fader position 0…1 → dB (the Behringer four-segment curve). 0 is -∞ (nil).
    public static func faderDB(_ f: Float) -> Float? {
        let f = min(max(f, 0), 1)
        switch f {
        case 0: return nil
        case 0.5...: return f * 40 - 30
        case 0.25..<0.5: return f * 80 - 50
        case 0.0625..<0.25: return f * 160 - 70
        default: return f * 480 - 90
        }
    }

    /// dB → fader position 0…1, rounded to the console's 1024 steps. nil (-∞) → 0.
    public static func faderPosition(_ db: Float?) -> Float {
        guard let db else { return 0 }
        let f: Float
        if db >= 10 { f = 1 }
        else if db >= -10 { f = (db + 30) / 40 }
        else if db >= -30 { f = (db + 50) / 80 }
        else if db >= -60 { f = (db + 70) / 160 }
        else if db >= -90 { f = (db + 90) / 480 }
        else { f = 0 }
        return (f * 1023).rounded() / 1023
    }

    /// "-10.0", "+3.5", "-∞".
    public static func faderText(_ f: Float) -> String {
        guard let db = faderDB(f) else { return "-∞" }
        return dbText(db)
    }

    public static func dbText(_ db: Float) -> String {
        let r = (db * 10).rounded() / 10
        return (r > 0 ? "+" : "") + String(format: "%.1f", r)
    }

    /// Preamp gain: 0…1 ↔ -12…+60 dB in 0.5 dB steps.
    public static let gainRange: ClosedRange<Float> = -12...60
    public static func gainDB(_ f: Float) -> Float { -12 + min(max(f, 0), 1) * 72 }
    public static func gainPosition(_ db: Float) -> Float {
        let stepped = ((min(max(db, -12), 60)) * 2).rounded() / 2
        return (stepped + 12) / 72
    }

    /// Digital trim: 0…1 ↔ -18…+18 dB in 0.25 dB steps.
    public static let trimRange: ClosedRange<Float> = -18...18
    public static func trimDB(_ f: Float) -> Float { -18 + min(max(f, 0), 1) * 36 }
    public static func trimPosition(_ db: Float) -> Float {
        let stepped = ((min(max(db, -18), 18)) * 4).rounded() / 4
        return (stepped + 18) / 36
    }

    /// Meter blob → levels in dBFS, by index.
    /// X32: int32 count (little-endian), then that many little-endian floats, linear (1.0 = 0 dBFS).
    /// X Air: int32 count, then little-endian int16 values in 1/256 dB.
    public static func meters(_ blob: Data, family: MixerFamily) -> [Float] {
        let b = [UInt8](blob)
        guard b.count >= 4 else { return [] }
        let n = Int(UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24)
        var out: [Float] = []
        switch family {
        case .x32:
            var i = 4
            while out.count < n, i + 4 <= b.count {
                let bits = UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
                let lin = Float(bitPattern: bits)
                out.append(lin > 0 ? max(-90, 20 * log10(lin)) : -90)
                i += 4
            }
        case .xair:
            var i = 4
            while out.count < n, i + 2 <= b.count {
                let raw = Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8)
                out.append(max(-90, Float(raw) / 256))
                i += 2
            }
        }
        return out
    }

    /// Where a strip's input level sits in the /meters/1 list (inputs only).
    public static func meterIndex(_ s: StripID, family: MixerFamily) -> Int? {
        switch (family, s.kind) {
        case (.x32, .channel): return s.number - 1
        case (.x32, .auxIn): return 31 + s.number
        case (.xair, .channel): return s.number - 1
        case (.xair, .auxIn): return 16
        default: return nil
        }
    }
}

/// The console's 16 strip colours (0-7 normal, 8-15 inverted).
public enum MixerColor {
    public static func name(_ code: Int) -> String {
        ["off", "red", "green", "yellow", "blue", "magenta", "cyan", "white"][code & 7]
    }
}
