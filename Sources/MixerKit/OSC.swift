import Foundation

/// One OSC argument. Behringer/Midas consoles use int32, float32, string and blob.
public enum OSCValue: Equatable, Sendable {
    case int(Int32)
    case float(Float)
    case string(String)
    case blob(Data)

    var tag: Character {
        switch self {
        case .int: return "i"
        case .float: return "f"
        case .string: return "s"
        case .blob: return "b"
        }
    }

    public var floatValue: Float? {
        switch self {
        case .float(let f): return f
        case .int(let i): return Float(i)
        default: return nil
        }
    }
    public var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .float(let f): return Int(f)
        default: return nil
        }
    }
    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }
    public var blobValue: Data? {
        if case .blob(let d) = self { return d }
        return nil
    }
}

/// An OSC message: an address and its arguments. With no arguments, the consoles treat it as a query
/// and answer with the current value.
public struct OSCMessage: Equatable, Sendable {
    public var address: String
    public var arguments: [OSCValue]

    public init(_ address: String, _ arguments: [OSCValue] = []) {
        self.address = address
        self.arguments = arguments
    }

    public func encoded() -> Data {
        var d = Data()
        Self.appendString(address, to: &d)
        Self.appendString("," + String(arguments.map(\.tag)), to: &d)
        for a in arguments {
            switch a {
            case .int(let i): Self.appendUInt32(UInt32(bitPattern: i), to: &d)
            case .float(let f): Self.appendUInt32(f.bitPattern, to: &d)
            case .string(let s): Self.appendString(s, to: &d)
            case .blob(let b):
                Self.appendUInt32(UInt32(b.count), to: &d)
                d.append(b)
                d.append(contentsOf: [UInt8](repeating: 0, count: (4 - b.count % 4) % 4))
            }
        }
        return d
    }

    /// Decodes a packet. A bundle ("#bundle") gives every message inside it.
    public static func decode(_ data: Data) -> [OSCMessage] {
        let bytes = [UInt8](data)
        if bytes.starts(with: Array("#bundle".utf8)) {
            var r = Reader(bytes: bytes, at: 16)       // "#bundle\0" + 8-byte time tag
            var out: [OSCMessage] = []
            while let size = r.uint32(), size > 0, let chunk = r.bytes(Int(size)) {
                out += decode(Data(chunk))
            }
            return out
        }
        var r = Reader(bytes: bytes, at: 0)
        guard let address = r.string(), address.hasPrefix("/") else { return [] }
        guard let tags = r.string(), tags.hasPrefix(",") else { return [OSCMessage(address)] }
        var args: [OSCValue] = []
        for t in tags.dropFirst() {
            switch t {
            case "i": guard let v = r.uint32() else { return [] }; args.append(.int(Int32(bitPattern: v)))
            case "f": guard let v = r.uint32() else { return [] }; args.append(.float(Float(bitPattern: v)))
            case "s": guard let v = r.string() else { return [] }; args.append(.string(v))
            case "b":
                guard let n = r.uint32(), let b = r.bytes(Int(n)) else { return [] }
                r.skipPadding(Int(n))
                args.append(.blob(Data(b)))
            default: return [OSCMessage(address, args)]        // a type we don't read: keep what we have
            }
        }
        return [OSCMessage(address, args)]
    }

    private static func appendString(_ s: String, to d: inout Data) {
        let u = Array(s.utf8)
        d.append(contentsOf: u)
        d.append(contentsOf: [UInt8](repeating: 0, count: 4 - u.count % 4))   // always at least one NUL
    }
    private static func appendUInt32(_ v: UInt32, to d: inout Data) {
        d.append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)])
    }

    private struct Reader {
        let bytes: [UInt8]
        var at: Int
        mutating func uint32() -> UInt32? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            return UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
        }
        mutating func string() -> String? {
            guard at < bytes.count, let end = bytes[at...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: bytes[at..<end], as: UTF8.self)
            at = end + 1
            at += (4 - at % 4) % 4
            return s
        }
        mutating func bytes(_ n: Int) -> ArraySlice<UInt8>? {
            guard n >= 0, at + n <= bytes.count else { return nil }
            defer { at += n }
            return bytes[at..<at + n]
        }
        mutating func skipPadding(_ n: Int) { at += (4 - n % 4) % 4 }
    }
}
