import Foundation

/// A description of one model of gear, as data: what MIDI it understands (inputs) and sends (outputs), and the
/// numbers a player can change. Built-in profiles ship with the app; users can add their own `.stagedevice` files.
/// Unknown keys are ignored, so an older app can still read a newer profile.
public struct DeviceProfile: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable, CaseIterable {
        case guitarProcessor, controller, backingTracks, daw, lights, stageCharts, other
    }

    /// A number the player can change on their device (a CC their gear is mapped to).
    public struct Setting: Codable, Equatable, Identifiable {
        public var key: String
        public var title: String
        public var `default`: Int
        public var range: [Int]?            // [lo, hi]; nil = 0…127
        public var id: String { key }
        public var lo: Int { range?.first ?? 0 }
        public var hi: Int { range?.last ?? 127 }
    }

    public enum Message: String, Codable {
        case cc, programChange, note, bankAndProgram, sysex
        case learn          // a controller part: the player learns or types what it sends
        case action         // StageCharts' own action (the port id is a StageAction)
        case event          // StageCharts' own event (song opened…)
        case extra          // handled by an extra's code
    }

    /// What values a port takes: a range, or on/off.
    public struct ValueSpec: Codable, Equatable {
        public var range: [Int]?
        public var shownFrom: Int?          // 1 when the device shows 0 as "1" (snapshot 1)
        public var toggle: Bool?
        public var fixed: Int?
        public init(range: [Int]? = nil, shownFrom: Int? = nil, toggle: Bool? = nil, fixed: Int? = nil) {
            self.range = range; self.shownFrom = shownFrom; self.toggle = toggle; self.fixed = fixed
        }
        // "value": "toggle" is allowed as shorthand.
        public init(from decoder: Decoder) throws {
            if let s = try? decoder.singleValueContainer().decode(String.self) {
                self.init(toggle: s == "toggle" ? true : nil); return
            }
            if let n = try? decoder.singleValueContainer().decode(Int.self) { self.init(fixed: n); return }
            enum K: String, CodingKey { case range, shownFrom, toggle, fixed }
            let c = try decoder.container(keyedBy: K.self)
            self.init(range: try c.decodeIfPresent([Int].self, forKey: .range),
                      shownFrom: try c.decodeIfPresent(Int.self, forKey: .shownFrom),
                      toggle: try c.decodeIfPresent(Bool.self, forKey: .toggle),
                      fixed: try c.decodeIfPresent(Int.self, forKey: .fixed))
        }
    }

    /// A number written as a literal or a small expression: `69`, `"$snapshotCC"`, `"$switchFirstCC + n - 1"`.
    public struct Number: Codable, Equatable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral {
        public var text: String
        public init(integerLiteral n: Int) { text = String(n) }
        public init(stringLiteral s: String) { text = s }
        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Int.self) { text = String(n) } else { text = try c.decode(String.self) }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            if let n = Int(text) { try c.encode(n) } else { try c.encode(text) }
        }
        /// Evaluates `+` / `-` of integers, `n` (the repeat index, from 1) and `$setting` values.
        public func value(n: Int = 1, settings: [String: Int]) -> Int? {
            var total = 0, sign = 1, expectTerm = true
            for token in text.replacingOccurrences(of: "+", with: " + ").replacingOccurrences(of: "-", with: " - ")
                .split(separator: " ").map(String.init) {
                if token == "+" || token == "-" {
                    guard !expectTerm || token == "-" else { return nil }
                    sign = token == "-" ? -sign : sign
                    expectTerm = true
                    continue
                }
                let v: Int?
                if token == "n" { v = n }
                else if token.hasPrefix("$") { v = settings[String(token.dropFirst())] }
                else { v = Int(token) }
                guard expectTerm, let v else { return nil }
                total += sign * v
                sign = 1; expectTerm = false
            }
            return expectTerm ? nil : total
        }
        /// The settings this number reads.
        public var settingKeys: [String] {
            text.split(whereSeparator: { " +-".contains($0) }).filter { $0.hasPrefix("$") }.map { String($0.dropFirst()) }
        }
    }

    /// One thing a device accepts (input) or sends (output).
    public struct Port: Codable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var message: Message
        public var number: Number?
        public var value: ValueSpec?
        public var `repeat`: Int?           // Switch 1…6: one port per n
        public var labels: String?          // names per n instead of numbers ("ABCDEFGH")
        public var songValue: String?       // a per-song value this input takes ("scene", "preset", "position")
        public var extra: String?
        /// Where its numbers came from ("MIDI manual p. 212", a URL).
        public var source: String?

        /// How many of this port there are.
        public var count: Int { labels.map(\.count) ?? `repeat` ?? 1 }
        /// "Switch 3", "Switch C", or just the title.
        public func name(_ n: Int) -> String {
            guard count > 1 else { return title }
            if let labels, n >= 1, n <= labels.count { return "\(title) \(Array(labels)[n - 1])" }
            return "\(title) \(n)"
        }
    }

    public struct Verified: Codable, Equatable {
        public var source: String
        public var firmware: String?
        /// Made by Claude from the manual or the web: unchecked until the player confirms each message works.
        public var aiMade: Bool?
        /// When the player last confirmed every message works (Check this device), as yyyy-MM-dd.
        public var checkedOn: String?
        public init(source: String, firmware: String? = nil, aiMade: Bool? = nil, checkedOn: String? = nil) {
            self.source = source; self.firmware = firmware; self.aiMade = aiMade; self.checkedOn = checkedOn
        }
    }
    /// AI-made and not yet checked by the player.
    public var needsCheck: Bool { verified?.aiMade == true && verified?.checkedOn == nil }

    public var id: String
    public var name: String
    public var maker: String?
    public var kind: Kind
    public var defaultChannel: Int?
    public var settings: [Setting]
    public var inputs: [Port]
    public var outputs: [Port]
    public var extras: [String]
    public var extraSettings: [String: Int]
    public var verified: Verified?

    enum CodingKeys: String, CodingKey {
        case id, name, maker, kind, defaultChannel, settings, inputs, outputs, extras, extraSettings, verified
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        maker = try c.decodeIfPresent(String.self, forKey: .maker)
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .other
        defaultChannel = try c.decodeIfPresent(Int.self, forKey: .defaultChannel)
        settings = try c.decodeIfPresent([Setting].self, forKey: .settings) ?? []
        // A port this app doesn't understand (a newer message kind) is skipped, not fatal.
        func ports(_ key: CodingKeys) -> [Port] {
            guard var list = try? c.nestedUnkeyedContainer(forKey: key) else { return [] }
            var out: [Port] = []
            while !list.isAtEnd {
                if let p = try? list.decode(Port.self) { out.append(p) } else { _ = try? list.decode(Skip.self) }
            }
            return out
        }
        inputs = ports(.inputs)
        outputs = ports(.outputs)
        extras = try c.decodeIfPresent([String].self, forKey: .extras) ?? []
        extraSettings = try c.decodeIfPresent([String: Int].self, forKey: .extraSettings) ?? [:]
        verified = try c.decodeIfPresent(Verified.self, forKey: .verified)
    }
    private struct Skip: Decodable {}

    public static func decode(_ data: Data) throws -> DeviceProfile { try JSONDecoder().decode(DeviceProfile.self, from: data) }

    /// Defaults for every setting, overridden by `values`.
    public func settingValues(_ values: [String: Int] = [:]) -> [String: Int] {
        var s = Dictionary(uniqueKeysWithValues: settings.map { ($0.key, $0.default) })
        for (k, v) in values { s[k] = v }
        return s
    }

    public func input(_ id: String) -> Port? { inputs.first { $0.id == id } }
    public func output(_ id: String) -> Port? { outputs.first { $0.id == id } }

    /// The MIDI number of input `id` (number `n` of a repeated input) with these settings.
    public func number(input id: String, n: Int = 1, settings values: [String: Int] = [:]) -> Int? {
        input(id)?.number?.value(n: n, settings: settingValues(values))
    }

    /// The bytes input `id` sends for `value` on `channel` (1–16): empty when the input isn't plain MIDI
    /// or a number is out of range.
    public func messages(input id: String, n: Int = 1, value: Int, channel: Int,
                         settings values: [String: Int] = [:]) -> [(status: UInt8, data1: UInt8, data2: UInt8)] {
        guard let p = input(id) else { return [] }
        let ch = UInt8(max(1, min(16, channel)) - 1)
        let v = UInt8(max(0, min(127, p.value?.fixed ?? value)))
        let num = p.number?.value(n: n, settings: settingValues(values))
        switch p.message {
        case .cc:
            guard let num, (0...127).contains(num) else { return [] }
            return [(0xB0 | ch, UInt8(num), v)]
        case .note:
            guard let num, (0...127).contains(num) else { return [] }
            return [(0x90 | ch, UInt8(num), v == 0 ? 127 : v)]
        case .programChange:
            return [(0xC0 | ch, v, 0)]
        case .bankAndProgram:
            // value = bank × 128 + program
            let bank = max(0, value) / 128, program = max(0, value) % 128
            return [(0xB0 | ch, 0, UInt8(min(127, bank))), (0xC0 | ch, UInt8(program), 0)]
        case .sysex, .learn, .action, .event, .extra:
            return []
        }
    }

    /// The repeated input or output whose number reads setting `key`, and the numbers its first and last take:
    /// "Switch 1 CC: 49 (Switches 1–6 = 49–54)".
    public func span(of key: String, settings values: [String: Int] = [:]) -> (port: Port, first: Int, last: Int)? {
        guard let p = (inputs + outputs).first(where: { $0.count > 1 && ($0.number?.settingKeys.contains(key) ?? false) }),
              let a = p.number?.value(n: 1, settings: settingValues(values)),
              let b = p.number?.value(n: p.count, settings: settingValues(values)) else { return nil }
        return (p, a, b)
    }
}
