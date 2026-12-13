import Foundation

/// What StageCharts knows about one switcher, built from the commands it sends: its full state when a session
/// starts (ending with "InCm"), then every change, whoever made it.
public struct ATEMState: Equatable, Sendable {
    /// Protocol 2.29: firmware 8.0.1.
    public static let v8_0_1: UInt32 = 0x0002_001d
    /// Protocol 2.30: firmware 8.1.1 (streaming and recording on the ATEM Mini Pro).
    public static let v8_1_1: UInt32 = 0x0002_001e

    public struct Input: Equatable, Sendable, Identifiable {
        public enum Kind: UInt8, Sendable {
            case external = 0, black, colorBars, colorGenerator, mediaPlayerFill, mediaPlayerKey, superSource, externalDirect
            case meOutput = 128, auxiliary, mask, multiviewer
        }
        public var id: Int
        public var longName: String
        public var shortName: String
        public var kind: Kind?
        /// Bit n: usable on M/E n+1.
        public var meAvailability: UInt8

        public func available(onME me: Int) -> Bool { meAvailability & (1 << me) != 0 }
        public var name: String { longName.isEmpty ? shortName : longName }
    }

    public struct FadeToBlack: Equatable, Sendable {
        public var fullyBlack = false
        public var inTransition = false
    }

    public struct DownstreamKey: Equatable, Sendable {
        public var onAir = false
        public var inTransition = false
    }

    public struct Macro: Equatable, Sendable {
        public var name: String
        public var description: String
        public var used: Bool
    }

    public enum Streaming: Equatable, Sendable { case idle, connecting, streaming, stopping }
    public enum Recording: Equatable, Sendable { case idle, recording, stopping }

    public struct KeyID: Hashable, Sendable {
        public var me: Int, key: Int
        public init(me: Int, key: Int) { self.me = me; self.key = key }
    }

    public var protocolVersion: UInt32 = 0
    public var productName = ""
    public var model: UInt8 = 0
    public var mixEffects = 0
    public var downstreamKeyers = 0
    /// Upstream keyers on each M/E.
    public var keyers: [Int: Int] = [:]
    public var macroCount = 0
    public var inputs: [Int: Input] = [:]
    public var program: [Int: Int] = [:]
    public var preview: [Int: Int] = [:]
    public var fadeToBlack: [Int: FadeToBlack] = [:]
    public var downstreamKeys: [Int: DownstreamKey] = [:]
    public var upstreamKeys: [KeyID: Bool] = [:]
    public var macros: [Int: Macro] = [:]
    /// The macro playing, 0-based.
    public var runningMacro: Int?
    public var macroWaiting = false
    /// nil: this switcher can't stream (it never reported a streaming state).
    public var streaming: Streaming?
    public var streamingError = false
    /// While streaming: the encoder's bitrate in bits per second and how full its upload buffer is, in percent
    /// ("SRSS", sent about once a second). A filling buffer means the internet can't keep up.
    public var streamBitrate: Int?
    public var streamCacheUsed: Int?
    /// Time on air in seconds ("SRST", the answer to `ATEMCommands.requestStreamDuration`).
    public var streamDuration: Int?
    public var recording: Recording?
    public var recordingProblem: String?
    /// The full state has arrived.
    public var initComplete = false

    public init() {}

    /// Inputs to offer on an M/E's program and preview rows: cameras and other inputs first, then black, media
    /// players and SuperSource, in the switcher's own order. Bars, colours, keys and outputs are left out.
    public func switchableInputs(me: Int) -> [Input] {
        let wanted: Set<Input.Kind> = [.external, .black, .mediaPlayerFill, .superSource, .meOutput]
        let live: Set<Int?> = [program[me], preview[me]]
        return inputs.values
            .filter { i in
                if live.contains(i.id) { return true }         // whatever is on air shows, even bars
                guard i.available(onME: me), let k = i.kind, wanted.contains(k) else { return false }
                // Another M/E's program (10020 = M/E 2), never this M/E's own outputs or a preview.
                return k != .meOutput || (i.id % 10 == 0 && i.id != 10000 + (me + 1) * 10)
            }
            .sorted { a, b in
                let ae = a.kind == .external, be = b.kind == .external
                return ae != be ? ae : a.id < b.id
            }
    }

    public var usedMacros: [(index: Int, macro: Macro)] {
        macros.filter { $0.value.used }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    public func name(of input: Int?) -> String {
        guard let input else { return "—" }
        return inputs[input]?.name ?? "Input \(input)"
    }

    /// Updates the state from one command; false when the command isn't one StageCharts follows.
    @discardableResult
    public mutating func apply(_ c: ATEMCommand) -> Bool {
        let b = c.body
        switch c.name {
        case "_ver":
            protocolVersion = b.u32(0)
        case "_pin":
            productName = b.string(0, 40)
            model = b.u8(40)
        case "_top":
            mixEffects = Int(b.u8(0))
            downstreamKeyers = Int(b.u8(2))
        case "_MeC":
            keyers[Int(b.u8(0))] = Int(b.u8(1))
        case "_MAC":
            macroCount = Int(b.u8(0))
        case "InPr":
            guard b.count >= 36 else { return false }
            let id = Int(b.u16(0))
            inputs[id] = Input(id: id, longName: b.string(2, 20), shortName: b.string(22, 4),
                               kind: Input.Kind(rawValue: b.u8(32)), meAvailability: b.u8(35))
        case "PrgI":
            program[Int(b.u8(0))] = Int(b.u16(2))
        case "PrvI":
            preview[Int(b.u8(0))] = Int(b.u16(2))
        case "FtbS":
            fadeToBlack[Int(b.u8(0))] = FadeToBlack(fullyBlack: b.u8(1) == 1, inTransition: b.u8(2) == 1)
        case "DskS":
            downstreamKeys[Int(b.u8(0))] = DownstreamKey(onAir: b.u8(1) == 1, inTransition: b.u8(2) == 1)
        case "KeOn":
            upstreamKeys[KeyID(me: Int(b.u8(0)), key: Int(b.u8(1)))] = b.u8(2) == 1
        case "MPrp":
            let index = Int(b.u16(0))
            let nameLength = Int(b.u16(4)), descriptionLength = Int(b.u16(6))
            macros[index] = Macro(name: b.string(8, nameLength), description: b.string(8 + nameLength, descriptionLength),
                                  used: b.u8(2) != 0)
        case "MRPr":
            let running = b.u8(0) & 1 != 0
            macroWaiting = b.u8(0) & 2 != 0
            runningMacro = running ? Int(b.u16(2)) : nil
        case "StRS":
            let raw = b.u16(0)
            // Stopping is reported along with Streaming.
            if raw & (1 << 5) != 0 { streaming = .stopping }
            else if raw & (1 << 2) != 0 { streaming = .streaming }
            else if raw & (1 << 1) != 0 { streaming = .connecting }
            else { streaming = .idle }
            streamingError = raw & (1 << 4 | 1 << 15) != 0
            if streaming == .idle { streamBitrate = nil; streamCacheUsed = nil; streamDuration = nil }
        case "SRSS":
            streamBitrate = Int(b.u32(0))
            streamCacheUsed = Int(b.u16(4))
        case "SRST":
            streamDuration = Int(b.u8(0)) * 3600 + Int(b.u8(1)) * 60 + Int(b.u8(2))
        case "RTMS":
            let raw = b.u16(0)
            if raw & (1 << 7) != 0 { recording = .stopping }
            else if raw & 1 != 0 { recording = .recording }
            else { recording = .idle }
            if raw & (1 << 2) != 0 { recordingProblem = "Disk full" }
            else if raw & (1 << 3) != 0 { recordingProblem = "Disk error" }
            else if raw & (1 << 4) != 0 { recordingProblem = "Disk not formatted" }
            else if raw & (1 << 5) != 0 { recordingProblem = "Dropping frames" }
            else if raw & (1 << 15) != 0 { recordingProblem = "Recording problem" }
            else if raw & (1 << 1) == 0 { recordingProblem = "No disk" }
            else { recordingProblem = nil }
        case "InCm":
            initComplete = true
        default:
            return false
        }
        return true
    }
}
