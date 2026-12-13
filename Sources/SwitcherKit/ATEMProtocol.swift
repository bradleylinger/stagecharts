import Foundation

// Blackmagic ATEM switchers are controlled over UDP port 9910. Blackmagic doesn't publish the protocol (their SDK
// is Mac / Windows only); this follows the community's description of it, chiefly the MIT-licensed
// atem-connection library (github.com/Sofie-Automation/sofie-atem-connection).
//
// Every packet starts with a 12-byte header:
//   0-1  flags (top 5 bits) and the packet's length (low 11 bits)
//   2-3  session id
//   4-5  the remote packet id being acknowledged (AckReply)
//   6-7  the first packet id to resend (RetransmitRequest)
//   10-11 this packet's id (AckRequest packets, 15 bits, wrapping)
// The payload is a run of commands: 2-byte length (including the 8-byte command header), 2 unused bytes,
// a 4-character name, then the command's fields.

public struct ATEMPacketFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let ackRequest = ATEMPacketFlags(rawValue: 0x01)
    public static let newSession = ATEMPacketFlags(rawValue: 0x02)
    public static let isRetransmit = ATEMPacketFlags(rawValue: 0x04)
    public static let retransmitRequest = ATEMPacketFlags(rawValue: 0x08)
    public static let ackReply = ATEMPacketFlags(rawValue: 0x10)
}

public struct ATEMPacket: Equatable, Sendable {
    public static let port: UInt16 = 9910
    /// Packet ids are 15 bits.
    public static let idLimit = 1 << 15
    /// The largest packet ATEM Software Control sends (header included).
    public static let maxSize = 1416

    public var flags: ATEMPacketFlags
    public var session: UInt16
    public var ackID: UInt16
    public var resendFrom: UInt16
    public var packetID: UInt16
    public var payload: [UInt8]

    public init(flags: ATEMPacketFlags, session: UInt16, ackID: UInt16 = 0, resendFrom: UInt16 = 0,
                packetID: UInt16 = 0, payload: [UInt8] = []) {
        self.flags = flags; self.session = session; self.ackID = ackID
        self.resendFrom = resendFrom; self.packetID = packetID; self.payload = payload
    }

    /// The first packet a client sends: asks for a new session.
    public static let hello: [UInt8] = [0x10, 0x14, 0x53, 0xab, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3a, 0x00, 0x00,
                                        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]

    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= 12 else { return nil }
        let length = Int(bytes.u16(0) & 0x07ff)
        guard length == bytes.count else { return nil }
        flags = ATEMPacketFlags(rawValue: bytes[0] >> 3)
        session = bytes.u16(2)
        ackID = bytes.u16(4)
        resendFrom = bytes.u16(6)
        packetID = bytes.u16(10)
        payload = Array(bytes[12...])
    }

    public func encoded() -> [UInt8] {
        let length = 12 + payload.count
        var b = [UInt8](repeating: 0, count: length)
        b.put16(UInt16(flags.rawValue) << 11 | UInt16(length & 0x07ff), at: 0)
        b.put16(session, at: 2)
        b.put16(ackID, at: 4)
        b.put16(resendFrom, at: 6)
        b.put16(packetID, at: 10)
        b.replaceSubrange(12..., with: payload)
        return b
    }

    /// Whether an acknowledgement of `ack` also covers packet `id` (ids wrap at 2^15).
    public static func isCovered(ack: Int, id: Int) -> Bool {
        let tolerance = idLimit / 2
        let shortlyBefore = id < ack && id + tolerance > ack
        let shortlyAfter = id > ack && id < ack + tolerance
        let beforeWrap = id > ack + tolerance
        return id == ack || ((shortlyBefore || beforeWrap) && !shortlyAfter)
    }
}

/// One command inside a packet, e.g. "PrgI" (program input changed) or "CPgI" (change program input).
public struct ATEMCommand: Equatable, Sendable, CustomStringConvertible {
    public var name: String
    public var body: [UInt8]

    public init(_ name: String, _ body: [UInt8]) {
        self.name = name; self.body = body
    }

    public var description: String { name + " " + body.map { String(format: "%02x", $0) }.joined() }

    public static func parse(_ payload: [UInt8]) -> [ATEMCommand] {
        var out: [ATEMCommand] = []
        var i = 0
        while i + 8 <= payload.count {
            let length = Int(payload.u16(i))
            guard length >= 8, i + length <= payload.count else { break }
            let name = String(decoding: payload[(i + 4)..<(i + 8)], as: UTF8.self)
            out.append(ATEMCommand(name, Array(payload[(i + 8)..<(i + length)])))
            i += length
        }
        return out
    }

    public func encoded() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 8)
        b.put16(UInt16(8 + body.count), at: 0)
        let n = Array(name.utf8.prefix(4))
        b.replaceSubrange(4..<(4 + n.count), with: n)
        return b + body
    }

    /// Packs commands into packet payloads no bigger than `limit` bytes.
    public static func payloads(_ commands: [ATEMCommand], limit: Int = ATEMPacket.maxSize - 12) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var current: [UInt8] = []
        for c in commands {
            let e = c.encoded()
            if !current.isEmpty && current.count + e.count > limit { out.append(current); current = [] }
            current += e
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

/// Commands StageCharts sends.
public enum ATEMCommands {
    public static func program(me: Int, source: Int) -> ATEMCommand { input("CPgI", me: me, source: source) }
    public static func preview(me: Int, source: Int) -> ATEMCommand { input("CPvI", me: me, source: source) }
    public static func cut(me: Int) -> ATEMCommand { ATEMCommand("DCut", [UInt8(me), 0, 0, 0]) }
    public static func auto(me: Int) -> ATEMCommand { ATEMCommand("DAut", [UInt8(me), 0, 0, 0]) }
    /// Fades to black, or back up from black.
    public static func fadeToBlack(me: Int) -> ATEMCommand { ATEMCommand("FtbA", [UInt8(me), 0, 0, 0]) }

    /// Cuts a downstream key on or off air.
    public static func downstreamKey(_ key: Int, onAir: Bool) -> ATEMCommand {
        ATEMCommand("CDsL", [UInt8(key), onAir ? 1 : 0, 0, 0])
    }
    /// Mixes a downstream key on or off at its own rate. Protocol 2.29 (firmware 8.0.1) added a mask byte first.
    public static func downstreamKeyAuto(_ key: Int, protocolVersion: UInt32) -> ATEMCommand {
        protocolVersion >= ATEMState.v8_0_1 ? ATEMCommand("DDsA", [0, UInt8(key), 0, 0]) : ATEMCommand("DDsA", [UInt8(key), 0, 0, 0])
    }
    /// Cuts an upstream key on or off air straight away (not with the next transition).
    public static func upstreamKey(me: Int, key: Int, onAir: Bool) -> ATEMCommand {
        ATEMCommand("CKOn", [UInt8(me), UInt8(key), onAir ? 1 : 0, 0])
    }

    /// The T-bar's position, 0…10000 (a full transition at either end).
    public static func transitionPosition(me: Int, _ position: Int) -> ATEMCommand {
        var b: [UInt8] = [UInt8(me), 0, 0, 0]
        b.put16(UInt16(max(0, min(10000, position))), at: 2)
        return ATEMCommand("CTPs", b)
    }
    /// An aux output's source (0-based output).
    public static func aux(_ output: Int, source: Int) -> ATEMCommand {
        var b: [UInt8] = [1, UInt8(output), 0, 0]
        b.put16(UInt16(source), at: 2)
        return ATEMCommand("CAuS", b)
    }
    /// The next transition's style (0 mix, 1 dip, 2 wipe, 3 DVE, 4 stinger).
    public static func transitionStyle(me: Int, style: Int) -> ATEMCommand {
        ATEMCommand("CTTp", [1, UInt8(me), UInt8(style), 0])
    }

    /// Macro numbers are 0-based here (Macro 1 = 0).
    public static func runMacro(_ index: Int) -> ATEMCommand {
        var b: [UInt8] = [0, 0, 0, 0]
        b.put16(UInt16(index), at: 0)
        return ATEMCommand("MAct", b)
    }
    public static func stopMacro() -> ATEMCommand { ATEMCommand("MAct", [0xff, 0xff, 1, 0]) }
    public static func continueMacro() -> ATEMCommand { ATEMCommand("MAct", [0xff, 0xff, 4, 0]) }

    /// Starts or stops the built-in stream (ATEM Mini Pro and newer).
    public static func streaming(_ on: Bool) -> ATEMCommand { ATEMCommand("StrR", [on ? 1 : 0, 0, 0, 0]) }
    /// Asks for the stream's time on air (answered with "SRST"). Only reads; changes nothing.
    public static let requestStreamDuration = ATEMCommand("SRDR", [])
    /// Starts or stops recording to USB disk.
    public static func recording(_ on: Bool) -> ATEMCommand { ATEMCommand("RcTM", [on ? 1 : 0, 0, 0, 0]) }

    private static func input(_ name: String, me: Int, source: Int) -> ATEMCommand {
        var b: [UInt8] = [UInt8(me), 0, 0, 0]
        b.put16(UInt16(source), at: 2)
        return ATEMCommand(name, b)
    }
}

// MARK: - Byte helpers

extension Array where Element == UInt8 {
    func u8(_ i: Int) -> UInt8 { i < count ? self[i] : 0 }
    func u16(_ i: Int) -> UInt16 { i + 1 < count ? UInt16(self[i]) << 8 | UInt16(self[i + 1]) : 0 }
    func u32(_ i: Int) -> UInt32 { i + 3 < count ? UInt32(u16(i)) << 16 | UInt32(u16(i + 2)) : 0 }
    /// A NUL-terminated UTF-8 string in a fixed field.
    func string(_ i: Int, _ length: Int) -> String {
        guard i < count else { return "" }
        let field = self[i..<Swift.min(count, i + length)]
        let end = field.firstIndex(of: 0) ?? field.endIndex
        return String(decoding: field[..<end], as: UTF8.self)
    }
    mutating func put16(_ v: UInt16, at i: Int) {
        self[i] = UInt8(v >> 8); self[i + 1] = UInt8(v & 0xff)
    }
}
