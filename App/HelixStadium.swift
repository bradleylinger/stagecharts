import Foundation
import StageMIDI

// Helix Stadium Native (and Stadium hardware) presets.
//
// A .hsp file is the 8 bytes "rpshnosj" followed by JSON:
//   meta {name, info, device_id, device_version, date}
//   preset {flow: [Path 1, Path 2], params, snapshots[8], …}
// Each path ("flow") holds blocks keyed "b00"… with type (input, fx, amp, cab, split, join, output), path (0 = the
// main row / lane A, 1 = lane B), position (0 = input, 1–12 = blocks, 13 = output) and slot[] = [{model, params}].
// Settings are {"value": x}, plus "snapshots": [8 values] when a snapshot sets them, plus "controller" when a knob,
// switch or MIDI CC drives them:
//   {"automation": 0x0702_0000 + n}   Knob n+1 (the plugin's host automation slots)
//   {"automation": 0x0701_0000 + n}   Switch n+1
//   {"midisource": 0x0503_0000 + cc}  MIDI CC cc (Stadium Native answers on any channel; hardware on its control channel)
// An amp and its cab are two blocks pointing at each other ("linkedblock"). A split names the join ("endpoint") and
// the first lane-B block ("branch"); the join names the split and the last lane-B block. Path 1 feeds Path 2 when
// its output block is P35_OutputPath2A and Path 2's input is C63_InputNone.
// Model definitions come from Stadium Native's install: res/modeldefs/c63md-*.bin (MessagePack after "ldompgsm":
// model id → {category, params {id: {def, min, max, type}}, cablink, harness, usage}) and res/P35ModelUIDefs.json
// (names, what each is based on, stereo variants).

/// Just enough MessagePack to read Line 6's model definitions.
enum MsgPack {
    static func decode(_ data: Data) -> Any? {
        var r = Reader(bytes: [UInt8](data))
        return try? r.value()
    }

    private struct Reader {
        struct Bad: Error {}
        let bytes: [UInt8]
        var i = 0

        mutating func byte() throws -> UInt8 {
            guard i < bytes.count else { throw Bad() }
            defer { i += 1 }
            return bytes[i]
        }
        mutating func uint(_ n: Int) throws -> UInt64 {
            var x: UInt64 = 0
            for _ in 0..<n { x = x << 8 | UInt64(try byte()) }
            return x
        }
        mutating func string(_ n: Int) throws -> String {
            guard i + n <= bytes.count else { throw Bad() }
            defer { i += n }
            return String(decoding: bytes[i..<(i + n)], as: UTF8.self)
        }
        mutating func array(_ n: Int) throws -> [Any] {
            var a: [Any] = []
            a.reserveCapacity(n)
            for _ in 0..<n { a.append(try value() ?? NSNull()) }
            return a
        }
        mutating func map(_ n: Int) throws -> [String: Any] {
            var m: [String: Any] = [:]
            for _ in 0..<n {
                let k = try value()
                let v = try value()
                m[k as? String ?? "\(k ?? "")"] = v ?? NSNull()
            }
            return m
        }

        mutating func value() throws -> Any? {
            let t = try byte()
            switch t {
            case 0x00...0x7f: return Int(t)
            case 0x80...0x8f: return try map(Int(t & 0x0f))
            case 0x90...0x9f: return try array(Int(t & 0x0f))
            case 0xa0...0xbf: return try string(Int(t & 0x1f))
            case 0xe0...0xff: return Int(Int8(bitPattern: t))
            case 0xc0: return nil
            case 0xc2: return false
            case 0xc3: return true
            case 0xca: return Double(Float(bitPattern: UInt32(try uint(4))))
            case 0xcb: return Double(bitPattern: try uint(8))
            case 0xcc: return Int(try uint(1))
            case 0xcd: return Int(try uint(2))
            case 0xce: return Int(try uint(4))
            case 0xcf: return Int(truncatingIfNeeded: try uint(8))
            case 0xd0: return Int(Int8(truncatingIfNeeded: try uint(1)))
            case 0xd1: return Int(Int16(truncatingIfNeeded: try uint(2)))
            case 0xd2: return Int(Int32(truncatingIfNeeded: try uint(4)))
            case 0xd3: return Int(Int64(bitPattern: try uint(8)))
            case 0xd9: return try string(Int(try uint(1)))
            case 0xda: return try string(Int(try uint(2)))
            case 0xdb: return try string(Int(try uint(4)))
            case 0xdc: return try array(Int(try uint(2)))
            case 0xdd: return try array(Int(try uint(4)))
            case 0xde: return try map(Int(try uint(2)))
            case 0xdf: return try map(Int(try uint(4)))
            default: throw Bad()
            }
        }
    }
}

// MARK: - Catalog

/// Every model Helix Stadium Native offers, read from its install.
struct StadiumCatalog {
    struct Param {
        let id: String
        /// Default value: Double, Int or Bool.
        let def: Any
        let min: Double
        let max: Double
        /// "f" (decimal), "i" (whole number / list index) or "b" (on/off).
        let type: String
        var name: String?
        /// For list settings, the choices in order ("Normal", "Bright", "Jumped").
        var choices: [String]?
    }

    struct Model {
        let id: String
        /// amp, preamp, cab_ir_interp, distortion, dynamics, delay, reverb, modulation, filter, wah, pitch, synth, eq,
        /// volume, … (from Line 6's definitions).
        let category: String
        /// Settings in Line 6's display order.
        var params: [Param]
        /// An amp's matching cab: [(cab model, its settings)], first is the cab, second "no cab" (Stadium's dual cab).
        let cabs: [(id: String, params: JSON)]
        /// The block "harness" model (bypass, trails, sidechain settings).
        let harness: Int?
        /// DSP cost (Line 6's own figure; a path holds roughly 100).
        let usage: Double
        var name: String
        var kind: String?
        var basedOn: String?
        var about: String?
        var stereoModel: String?
        var monoModel: String?

        func param(_ id: String) -> Param? { params.first { $0.id == id } }
        var isAmp: Bool { category == "amp" || category == "preamp" }
        var isCab: Bool { category == "cab_ir_interp" }
    }

    var models: [String: Model] = [:]
    /// Harness id → its settings.
    var harnesses: [Int: [Param]] = [:]
    var version: String = ""

    static let resources = URL(fileURLWithPath: "/Library/Application Support/Line 6/Helix Stadium Native/res", isDirectory: true)
    static var installed: Bool { FileManager.default.fileExists(atPath: resources.path) }

    enum LoadError: LocalizedError {
        case notInstalled, unreadable
        var errorDescription: String? {
            switch self {
            case .notInstalled: return "Open StageCharts once on a Mac with Helix Stadium Native installed (and Google Drive sync on), so it can read Stadium's model list."
            case .unreadable: return "StageCharts couldn't read Helix Stadium Native's model list."
            }
        }
    }

    /// Categories StageCharts can place (no I/O, loops, routing or "none" models).
    static let usableCategories: Set<String> = ["amp", "preamp", "cab_ir_interp", "distortion", "dynamics", "delay",
                                                "reverb", "modulation", "filter", "wah", "pitch", "synth", "eq", "volume"]

    /// Stadium Native's own model definitions on this Mac (the full version's, not the free tier's).
    static var installedFiles: (defs: URL, ui: URL)? {
        let dir = resources.appendingPathComponent("modeldefs")
        guard let file = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
            .filter({ $0.hasPrefix("c63md") && $0.hasSuffix(".bin") }).sorted().last else { return nil }
        return (dir.appendingPathComponent(file), resources.appendingPathComponent("P35ModelUIDefs.json"))
    }

    /// Copies in the player's library (the Helix folder syncs, so an iPad can design for Stadium too).
    static func libraryFiles(in helixFolder: URL) -> (defs: URL, ui: URL) {
        (helixFolder.appendingPathComponent("stadium-models.bin"), helixFolder.appendingPathComponent("stadium-models.json"))
    }

    /// From Stadium Native's install when it's on this Mac (refreshing the library's copy), else from the library.
    static func load(in helixFolder: URL) throws -> StadiumCatalog {
        let fm = FileManager.default
        let lib = libraryFiles(in: helixFolder)
        if let inst = installedFiles {
            for (from, to) in [(inst.defs, lib.defs), (inst.ui, lib.ui)] {
                let a = (try? fm.attributesOfItem(atPath: from.path))?[.size] as? Int
                let b = (try? fm.attributesOfItem(atPath: to.path))?[.size] as? Int
                guard a != b else { continue }
                try? fm.createDirectory(at: helixFolder, withIntermediateDirectories: true)
                try? fm.removeItem(at: to)
                try? fm.copyItem(at: from, to: to)
            }
            return try load(defs: inst.defs, ui: inst.ui)
        }
        guard fm.fileExists(atPath: lib.defs.path) else { throw LoadError.notInstalled }
        return try load(defs: lib.defs, ui: lib.ui)
    }

    static func load(defs defsURL: URL, ui uiURL: URL) throws -> StadiumCatalog {
        guard let data = try? Data(contentsOf: defsURL),
              let m = data.range(of: Data("ldompgsm".utf8)),
              let defs = MsgPack.decode(data.subdata(in: m.upperBound..<data.endIndex)) as? JSON else { throw LoadError.unreadable }
        var ui: JSON = [:]
        if let d = try? Data(contentsOf: uiURL), let j = try? JSONSerialization.jsonObject(with: d) as? JSON { ui = j }
        // The version: the JSON header before the MessagePack ({"id":["0x00260100"],"ver":"0x…","pbn":…}).
        let header = String(decoding: data[data.startIndex..<m.lowerBound], as: UTF8.self)

        var cat = StadiumCatalog()
        cat.version = header.trimmingCharacters(in: .whitespacesAndNewlines)
        func params(_ d: JSON, ui u: JSON?) -> [Param] {
            let raw = d["params"] as? JSON ?? [:]
            let order = (u?["params"] as? [JSON] ?? []).compactMap { $0["id"] as? String }
            let uiParams = Dictionary((u?["params"] as? [JSON] ?? []).compactMap { p in (p["id"] as? String).map { ($0, p) } },
                                      uniquingKeysWith: { a, _ in a })
            let keys = order.filter { raw[$0] != nil } + raw.keys.filter { !order.contains($0) }.sorted()
            return keys.compactMap { k in
                guard let p = raw[k] as? JSON, let def = p["def"] else { return nil }
                func n(_ x: Any?) -> Double {
                    if let b = x as? Bool { return b ? 1 : 0 }
                    return (x as? NSNumber)?.doubleValue ?? 0
                }
                var param = Param(id: k, def: def, min: n(p["min"]), max: n(p["max"]), type: p["type"] as? String ?? "f")
                param.name = uiParams[k]?["name"] as? String
                param.choices = uiParams[k]?["display_tag"] as? [String]
                return param
            }
        }
        for (id, v) in defs {
            guard let d = v as? JSON, let category = d["category"] as? String else { continue }
            if category == "harness" || id.contains("Harness") {
                if let n = d["id"] as? Int { cat.harnesses[n] = params(d, ui: nil) }
                continue
            }
            guard usableCategories.contains(category) else { continue }
            let u = ui[id] as? JSON
            let cabs: [(id: String, params: JSON)] = (d["cablink"] as? [JSON] ?? []).compactMap { c in
                guard let cid = c["id"] as? String else { return nil }
                return (cid, c["params"] as? JSON ?? [:])
            }
            var model = Model(id: id, category: category, params: params(d, ui: u), cabs: cabs,
                              harness: d["harness"] as? Int, usage: (d["usage"] as? NSNumber)?.doubleValue ?? 0,
                              name: u?["name"] as? String ?? id)
            model.kind = u?["class"] as? String
            model.basedOn = u?["based"] as? String
            model.about = u?["description"] as? String
            model.stereoModel = u?["stereo_model"] as? String
            cat.models[id] = model
        }
        // Stereo variants share their mono model's name and description.
        for (id, m) in cat.models {
            guard let s = m.stereoModel, var st = cat.models[s] else { continue }
            st.monoModel = id
            if ui[s] == nil { st.name = m.name; st.kind = m.kind; st.basedOn = m.basedOn; st.about = m.about }
            cat.models[s] = st
        }
        return cat
    }

    /// The model for the chosen channel count: "…Mono" ↔ "…Stereo".
    func variant(_ id: String, stereo: Bool?) -> String {
        guard let m = models[id], let stereo else { return id }
        if stereo, let s = m.stereoModel, models[s] != nil { return s }
        if !stereo, let mono = m.monoModel, models[mono] != nil { return mono }
        return id
    }

    /// One line per model for the AI designer: id, name, what it is, settings with default and range.
    /// Stereo variants are left out (the designer picks stereo with the block's "stereo" flag).
    var promptText: String {
        models.values.filter { $0.monoModel == nil && $0.id != "HD2_CabMicIr_NoCab" }
            .sorted { ($0.category, $0.id) < ($1.category, $1.id) }
            .map { m in
                let settings = m.params.map { p -> String in
                    if p.type == "b" { return "\(p.id)=\((p.def as? Bool) == true ? 1 : 0) (on/off)" }
                    let d = (p.def as? NSNumber)?.doubleValue ?? 0
                    if let c = p.choices, c.count > 1, p.type == "i" {
                        return "\(p.id)=\(Int(d)) (\(c.enumerated().map { "\($0.offset) \($0.element)" }.joined(separator: ", ")))"
                    }
                    return "\(p.id)=\(HelixCatalog.short(d)) [\(HelixCatalog.short(p.min))…\(HelixCatalog.short(p.max))]\(p.type == "i" ? " int" : "")"
                }
                var kind = m.category + (m.kind.map { ", \($0)" } ?? "")
                if m.stereoModel != nil { kind += ", mono or stereo" }
                var what = ""
                if let b = m.basedOn, !b.isEmpty { what += " Based on \(b)." }
                if let a = m.about, !a.isEmpty { what += " \(a)" }
                if let c = m.cabs.first?.id { what += " Its cab: \(c)." }
                if m.category == "preamp" { what += " Needs a cab after it." }
                return "\(m.id) (\(m.name)) — \(kind), DSP \(HelixCatalog.short(m.usage)).\(what) Settings: "
                    + settings.joined(separator: ", ")
            }.joined(separator: "\n")
    }
}

// MARK: - Building a preset

enum StadiumBuilder {
    static let magic = Data("rpshnosj".utf8)
    static let deviceID = 2_490_624            // Helix Stadium Native (0x260100)
    static let positions = 12                  // blocks per lane
    static let knobSource = 0x0702_0000
    static let switchSource = 0x0701_0000
    static let midiSource = 0x0503_0000
    static let snapshotCount = 8
    /// Per path: Line 6's hardware limits (Native enforces them unless "Hardware Compatibility" is off).
    static let maxAmpsPerPath = 2, maxCabsPerPath = 4

    typealias Result = HelixBuilder.Result

    /// Knobs and switches: the plugin's automation slots (driven by host MIDI mappings, e.g. Ableton's), or
    /// MIDI CCs stored in the preset (no host mapping needed; also work on Stadium hardware).
    enum ControlMode: String { case automation, midi }

    /// One block as placed: which path (flow), row (0 main / lane A, 1 lane B), position and key.
    private struct Place { var flow: Int; var path: Int; var position: Int; var key: String }

    static func key(path: Int, position: Int) -> String { String(format: "b%02d", path == 0 ? position : 14 + position) }

    /// The .hsp file contents.
    static func fileData(_ preset: JSON) throws -> Data {
        magic + (try JSONSerialization.data(withJSONObject: preset, options: [.sortedKeys]))
    }

    static func read(_ data: Data) -> JSON? {
        guard data.starts(with: magic) else { return nil }
        return try? JSONSerialization.jsonObject(with: data.dropFirst(magic.count)) as? JSON
    }

    /// What StageCharts adds and how it lays out a preset (Settings → Helix).
    struct Options {
        var twoPaths = true
        var outputLevel = 0.0
        var controlMode = ControlMode.automation
        var volumePedal = false
        var guitarBlock = false
        var knobs = 3
        var switches = 4
        var roles: [Int: KnobRole] = [:]
        var secondAtClaude = false
        var evenLevels = true

        static var current: Options {
            let d = UserDefaults.standard
            var o = Options()
            o.twoPaths = HelixBuilder.twoDSP
            o.outputLevel = HelixBuilder.outputLevel
            o.controlMode = ControlMode(rawValue: d.string(forKey: "stadiumControls") ?? "") ?? .automation
            o.roles = HelixControls.roles
            o.volumePedal = o.roles.values.contains(.volume)
            o.secondAtClaude = HelixControls.layout == .claude
            o.guitarBlock = d.object(forKey: "helixGuitarBlock") as? Bool ?? true
            o.knobs = d.object(forKey: "helixKnobs") as? Int ?? 3
            o.switches = d.object(forKey: "helixSwitches") as? Int ?? 4
            o.evenLevels = HelixBuilder.evenLevels
            return o
        }
    }

    /// With MIDI CC controls: the CC each knob and switch answers to, the same numbers the player's controller and
    /// StageCharts already send (Knob n = CC n, Knobs 14–16 = CC 14–16, Switch n = CC 48 + n).
    /// MIDI CC for Knob n, from the Helix profile with this rig's numbers (Knobs 14–16 = the guitar EQ CCs).
    static func cc(knob n: Int) -> Int {
        let ids = [14: "guitarLevel", 15: "guitarLow", 16: "guitarHigh"]
        return helixProfile.number(input: ids[n] ?? "knob", n: n, settings: helixSettings) ?? n
    }
    /// MIDI CC for Switch n (Switch 1 default CC 49).
    static func cc(switch n: Int) -> Int { helixProfile.number(input: "switch", n: n, settings: helixSettings) ?? 48 + n }

    private static var helixProfile: DeviceProfile { BuiltInProfiles.profile(BuiltInProfiles.helixStadium)! }
    /// This rig's Helix numbers (mirrored from rig.json, so any thread can read them).
    private static var helixSettings: [String: Int] {
        let d = UserDefaults.standard
        var s: [String: Int] = [:]
        if let v = d.object(forKey: "helixSwitchFirstCC") as? Int { s["switchFirstCC"] = v }
        if let g = d.array(forKey: "helixGuitarCCs") as? [Int] {
            for (i, key) in ["guitarLevelCC", "guitarLowCC", "guitarHighCC"].enumerated() where g.indices.contains(i) { s[key] = g[i] }
        }
        return s
    }

    static let volumeModel = "HD2_VolPanVolMono"
    /// The guitar EQ StageCharts puts first: level and low/high shelves on Knobs 14–16, like Helix Native's.
    static let guitarModel = "HX2_EQParametricMono"
    static let guitarKnobs: [(knob: Int, param: String, name: String)] = [(14, "Level", "level"), (15, "LowShelfGain", "low"),
                                                                          (16, "HighShelfGain", "high")]
    static func isAddedBlock(_ id: String) -> Bool { id.hasPrefix("HD2_VolPanVol") || id.hasPrefix("HX2_EQParametric") }

    static func build(_ design: HelixDesign, catalog: StadiumCatalog, songCount: Int,
                      options o: Options = .init()) throws -> Result {
        var warnings: [String] = []
        let twoPaths = o.twoPaths, outputLevel = o.outputLevel, controlMode = o.controlMode

        // StageCharts' own blocks first: the guitar EQ, then the volume pedal.
        var design = design
        var volumeIndex: Int?, guitarIndex: Int?
        if o.volumePedal, catalog.models[volumeModel] != nil {
            design = design.withBlockFirst(volumeModel); volumeIndex = 0
        }
        if o.guitarBlock, catalog.models[guitarModel] != nil {
            design = design.withBlockFirst(guitarModel, why: "Matches your guitar (set by StageCharts)",
                                           settings: [.init(param: "LowShelfFreq", value: 150), .init(param: "HighShelfFreq", value: 3000),
                                                      .init(param: "LowShelfGain", value: 0), .init(param: "HighShelfGain", value: 0),
                                                      .init(param: "Level", value: 0)],
                                           stereo: false, replacing: false)
            guitarIndex = 0
            volumeIndex = volumeIndex.map { $0 + 1 }
        }

        // Models StageCharts can place, mono/stereo as asked.
        typealias Kept = (index: Int, model: StadiumCatalog.Model, block: HelixDesign.Block)
        var kept: [Kept] = []
        for (i, b) in design.blocks.enumerated() {
            let id = catalog.variant(b.model, stereo: b.stereo)
            guard let m = catalog.models[id] else { warnings.append("Left out \(b.model): Helix Stadium doesn't have it."); continue }
            kept.append((i, m, b))
        }
        guard !kept.isEmpty else { throw HelixError.bad("None of the design's blocks exist in Helix Stadium.") }

        // Width of a block: an amp with its cab takes two positions.
        func width(_ k: Kept) -> Int { k.model.isAmp && !k.model.cabs.isEmpty ? 2 : 1 }

        // Series before the split, lane A, lane B, series after the merge.
        var pre: [Kept] = [], laneA: [Kept] = [], laneB: [Kept] = [], post: [Kept] = []
        var seenLane = false
        for k in kept {
            switch k.block.lane {
            case "A": laneA.append(k); seenLane = true
            case "B": laneB.append(k); seenLane = true
            default: if seenLane { post.append(k) } else { pre.append(k) }
            }
        }
        if laneB.isEmpty { pre += laneA + post; laneA = []; post = [] }
        let split = !laneB.isEmpty

        // Two paths: pedals before the first amp on Path 1, the amp onward on Path 2. An amp inside the split takes
        // the whole split (and everything after) to Path 2.
        // With no amp, the split (if any) goes to Path 2 and everything else stays on Path 1.
        var path1 = pre, path2Pre: [Kept] = []
        let second: (Kept) -> Bool
        if o.secondAtClaude, let s = design.secondStart { second = { $0.index >= s } } else { second = { $0.model.isAmp } }
        if twoPaths, let a = pre.firstIndex(where: second) {
            path1 = Array(pre[..<a]); path2Pre = Array(pre[a...])
        }

        // Fit: Path 1 holds path1 (and the rest too when Path 2 is unused); the last path holds the rest.
        func span(_ list: [Kept]) -> Int { list.reduce(0) { $0 + width($1) } }
        let useTwo = twoPaths && (!path2Pre.isEmpty || split)
        func splitSpan() -> Int { split ? 2 + max(span(laneA), span(laneB)) : 0 }
        func lastPathSpan() -> Int { (useTwo ? span(path2Pre) : span(path1)) + splitSpan() + span(post) }
        while lastPathSpan() > positions {
            let dropped: Kept
            if !post.isEmpty { dropped = post.removeLast() }
            else if span(laneA) >= span(laneB), !laneA.isEmpty { dropped = laneA.removeLast() }
            else if !laneB.isEmpty { dropped = laneB.removeLast() }
            else if useTwo, !path2Pre.isEmpty { dropped = path2Pre.removeLast() }
            else { dropped = path1.removeLast() }
            warnings.append("Left out \(dropped.model.name): a path holds \(positions) blocks.")
        }
        while useTwo && span(path1) > positions {
            let d = path1.removeLast()
            warnings.append("Left out \(d.model.name): a path holds \(positions) blocks.")
        }
        // Place every block.
        var flows: [JSON] = [[:], [:]]
        var place: [Int: Place] = [:]                // design block index → where
        var cabPlace: [Int: Place] = [:]             // design block index → its linked cab
        var ampsPerFlow = [0, 0], cabsPerFlow = [0, 0], usage = [0.0, 0.0]

        func placeBlock(_ k: Kept, flow f: Int, path: Int, at pos: Int) -> Int {
            let p = Place(flow: f, path: path, position: pos, key: key(path: path, position: pos))
            place[k.index] = p
            usage[f] += k.model.usage
            if k.model.isAmp { ampsPerFlow[f] += 1 }
            if k.model.isCab { cabsPerFlow[f] += 1 }
            if width(k) == 2 {
                cabPlace[k.index] = Place(flow: f, path: path, position: pos + 1, key: key(path: path, position: pos + 1))
                cabsPerFlow[f] += 1
                return pos + 2
            }
            return pos + 1
        }

        var pos = 1
        for k in path1 { pos = placeBlock(k, flow: 0, path: 0, at: pos) }
        let lastFlow = useTwo ? 1 : 0
        if useTwo { pos = 1 }
        for k in (useTwo ? path2Pre : []) { pos = placeBlock(k, flow: 1, path: 0, at: pos) }
        var splitKey: String?, joinKey: String?, splitPos = 0, joinPos = 0
        let doSplit = split && !laneB.isEmpty
        if doSplit {
            splitPos = pos
            splitKey = key(path: 0, position: splitPos)
            var a = splitPos + 1, b = splitPos + 1
            for k in laneA { a = placeBlock(k, flow: lastFlow, path: 0, at: a) }
            for k in laneB { b = placeBlock(k, flow: lastFlow, path: 1, at: b) }
            joinPos = max(a, b)
            joinKey = key(path: 0, position: joinPos)
            pos = joinPos + 1
        } else {
            for k in laneA + laneB { pos = placeBlock(k, flow: lastFlow, path: 0, at: pos) }
        }
        for k in post { pos = placeBlock(k, flow: lastFlow, path: 0, at: pos) }

        for f in 0..<2 {
            if ampsPerFlow[f] > maxAmpsPerPath { warnings.append("Path \(f + 1) has \(ampsPerFlow[f]) amps; Helix Stadium allows \(maxAmpsPerPath).") }
            if cabsPerFlow[f] > maxCabsPerPath { warnings.append("Path \(f + 1) has \(cabsPerFlow[f]) cabs; Helix Stadium allows \(maxCabsPerPath).") }
            if usage[f] > 100 { warnings.append("Path \(f + 1) may be over its DSP limit (about \(Int(usage[f]))%).") }
        }

        // Snapshots: which ones exist, and which songs use them.
        let snaps = Array(design.snapshots.prefix(snapshotCount))
        let snapCount = max(snaps.count, 1)
        func perSnapshot<T>(_ f: (Int) -> T?) -> [Any] {
            (0..<snapshotCount).map { s in s < snaps.count ? (f(s).map { $0 as Any } ?? NSNull()) : NSNull() }
        }

        // Typed values, clamped to the model's limits.
        func typed(_ x: Double, _ p: StadiumCatalog.Param) -> Any {
            switch p.type {
            case "b": return x >= 0.5
            case "i": return Int(min(max(x, p.min), p.max).rounded())
            default: return min(max(x, p.min), p.max)
            }
        }
        func defaults(_ ps: [StadiumCatalog.Param]) -> JSON {
            var out: JSON = [:]
            for p in ps { out[p.id] = ["value": p.def] }
            return out
        }
        func harness(_ m: StadiumCatalog.Model) -> JSON {
            var h: JSON = ["@enabled": ["value": true]]
            if let n = m.harness, let ps = catalog.harnesses[n] { h["params"] = defaults(ps) }
            return h
        }
        func slot(_ model: String, params: Any) -> JSON {
            ["@enabled": ["value": true], "clonecid": 0, "clonehash": NSNull(), "model": model, "params": params, "version": 0]
        }
        func blockShell(type: String, place p: Place, slots: [JSON], harness h: JSON) -> JSON {
            ["@enabled": ["value": true], "favorite": 0, "harness": h, "path": p.path, "position": p.position,
             "slot": slots, "type": type]
        }

        // Settings snapshots change (a knob can't also ride those).
        var snapshotParams: [Int: Set<String>] = [:]
        for s in snaps { for st in s.settings { snapshotParams[st.block, default: []].insert(st.param) } }

        // Even out levels: an HD2 amp's loudest channel volume (block or any snapshot) comes up to the target, the
        // others scaled with it. (Agoura amps' levels are in dB and Line 6 balances their defaults.)
        var levelScale: [Int: Double] = [:]          // design block index → factor for its ChVol
        if o.evenLevels {
            for k in kept where k.model.isAmp && place[k.index] != nil {
                guard let p = HelixBuilder.channelVolumeParams.compactMap({ k.model.param($0) }).first else { continue }
                let base = k.block.settings.last { $0.param == p.id }?.value ?? ((p.def as? NSNumber)?.doubleValue ?? 0)
                let snapVals = snaps.flatMap { $0.settings.filter { $0.block == k.index && $0.param == p.id }.map(\.value) }
                let peak = ([base] + snapVals).max() ?? 0
                if peak > 0, peak < HelixBuilder.levelTarget { levelScale[k.index] = HelixBuilder.levelTarget / peak }
            }
        }
        func scaled(_ x: Double, block: Int, param: String) -> Double {
            guard let f = levelScale[block], HelixBuilder.channelVolumeParams.contains(param) else { return x }
            return Swift.min(x * f, 1)
        }

        // Live controls per block: param → controller. Knobs 14–16 = guitar EQ, Knob 1 = volume pedal, Knob 2 =
        // drive (Settings → Helix), then the designer's knobs and switches.
        var controllers: [Int: [String: JSON]] = [:]
        var controlLines: [String] = []
        var usedKnobs = Set<Int>(), usedSwitches = Set<Int>()
        func name(_ bi: Int) -> String { kept.first { $0.index == bi }?.model.name ?? "block" }
        func assign(knob n: Int, block bi: Int, param: StadiumCatalog.Param, lo: Double, hi: Double, note: String = "") {
            var ctl: JSON = controlMode == .midi ? ["midisource": midiSource + cc(knob: n)] : ["automation": knobSource + (n - 1)]
            let a = min(max(Swift.min(lo, hi), param.min), param.max), b = min(max(Swift.max(lo, hi), param.min), param.max)
            ctl["min"] = typed(a, param); ctl["max"] = typed(b, param)
            controllers[bi, default: [:]][param.id] = ctl
            usedKnobs.insert(n)
            let what = controlMode == .midi ? "Knob \(n) (CC \(cc(knob: n)))" : "Knob \(n)"
            controlLines.append("\(what): \(name(bi)) \(param.name ?? param.id) (\(HelixCatalog.short(a))–\(HelixCatalog.short(b)))\(note)")
        }
        func assign(switch n: Int, block bi: Int) {
            var ctl: JSON = controlMode == .midi ? ["midisource": midiSource + cc(switch: n)] : ["automation": switchSource + (n - 1)]
            ctl["min"] = false; ctl["max"] = true
            controllers[bi, default: [:]]["@enabled"] = ctl
            usedSwitches.insert(n)
            let what = controlMode == .midi ? "Switch \(n) (CC \(cc(switch: n)))" : "Switch \(n)"
            controlLines.append("\(what): \(name(bi)) on/off")
        }
        func model(_ bi: Int) -> StadiumCatalog.Model? { kept.first { $0.index == bi && place[bi] != nil }?.model }

        if let gi = guitarIndex, let m = model(gi) {
            for g in guitarKnobs { if let p = m.param(g.param) { assign(knob: g.knob, block: gi, param: p, lo: -HelixBuilder.guitarRange, hi: HelixBuilder.guitarRange, note: " — set by StageCharts for your guitar") } }
        }
        let aiKnobs = HelixBuilder.lastAIKnob(o.knobs, guitarBlock: guitarIndex != nil)
        let roles = o.roles.filter { $0.key <= aiKnobs }
        let volumeKnob = roles.first { $0.value == .volume }?.key ?? 1
        if let vi = volumeIndex, o.knobs >= volumeKnob, let p = model(vi)?.param("Pedal") {
            assign(knob: volumeKnob, block: vi, param: p, lo: 0, hi: 1, note: " — your volume pedal")
        }
        for c in design.controls ?? [] {
            guard let m = model(c.block) else { continue }
            if c.kind == "switch" {
                guard o.switches >= 1, (1...o.switches).contains(c.number), !usedSwitches.contains(c.number),
                      controllers[c.block]?["@enabled"] == nil else { continue }
                assign(switch: c.number, block: c.block)
            } else {
                guard aiKnobs >= 1, (1...aiKnobs).contains(c.number), !usedKnobs.contains(c.number),
                      let p = m.param(c.param), p.type != "b" else { continue }
                if let r = roles[c.number], !r.fits(stadium: m.category) {
                    warnings.append("Knob \(c.number) is \(r.note), so it wasn't put on \(m.name) \(p.name ?? p.id)."); continue
                }
                if snapshotParams[c.block]?.contains(p.id) == true {
                    warnings.append("Knob \(c.number) left unassigned: \(m.name) \(p.name ?? p.id) changes with snapshots."); continue
                }
                assign(knob: c.number, block: c.block, param: p, lo: c.min, hi: c.max)
            }
        }
        for (n, role) in roles.sorted(by: { $0.key < $1.key }) where role != .volume && !usedKnobs.contains(n) {
            let pick = kept.lazy.compactMap { k -> (Int, StadiumCatalog.Param)? in
                guard role.fits(stadium: k.model.category), place[k.index] != nil,
                      controllers[k.index].map({ c in role.params.contains { c[$0] != nil } }) != true,
                      let p = role.params.lazy.compactMap({ k.model.param($0) }).first(where: { snapshotParams[k.index]?.contains($0.id) != true })
                else { return nil }
                return (k.index, p)
            }.first
            if let (bi, p) = pick { assign(knob: n, block: bi, param: p, lo: p.min, hi: p.max, note: " — \(role.note)") }
            else if role != .wah { warnings.append("Nothing in this preset fits Knob \(n) (\(role.note)), so it does nothing.") }
        }
        for k in kept where k.model.category == "wah" && place[k.index] != nil && controllers[k.index]?["Pedal"] == nil {
            warnings.append("\(k.model.name) has no knob on its Pedal, so it stays parked where it is.")
        }
        controlLines.sort { a, b in
            let ka = a.hasPrefix("Knob"), kb = b.hasPrefix("Knob")
            return ka != kb ? ka : a.localizedStandardCompare(b) == .orderedAscending
        }

        // Blocks.
        for k in kept {
            guard let p = place[k.index] else { continue }
            var params = defaults(k.model.params)
            for s in k.block.settings {
                guard let mp = k.model.param(s.param) else {
                    warnings.append("\(k.model.name): ignored unknown setting \(s.param)."); continue
                }
                params[s.param] = ["value": typed(scaled(s.value, block: k.index, param: s.param), mp)]
            }
            if levelScale[k.index] != nil, let p = HelixBuilder.channelVolumeParams.compactMap({ k.model.param($0) }).first,
               !k.block.settings.contains(where: { $0.param == p.id }) {
                params[p.id] = ["value": typed(scaled((p.def as? NSNumber)?.doubleValue ?? 0, block: k.index, param: p.id), p)]
            }
            // Snapshot values: every setting a snapshot changes gets all valid snapshots' values.
            let changed = Set(snaps.flatMap { $0.settings.filter { $0.block == k.index }.map(\.param) })
            for param in changed {
                guard let mp = k.model.param(param) else { continue }
                var entry = params[param] as? JSON ?? ["value": mp.def]
                let base = entry["value"] as Any
                entry["snapshots"] = perSnapshot { s -> Any? in
                    snaps[s].settings.last { $0.block == k.index && $0.param == param }
                        .map { typed(scaled($0.value, block: k.index, param: param), mp) } ?? base
                }
                if let first = (entry["snapshots"] as? [Any])?.first, !(first is NSNull) { entry["value"] = first }
                params[param] = entry
            }
            for (param, ctl) in controllers[k.index] ?? [:] where param != "@enabled" {
                var entry = params[param] as? JSON ?? [:]
                entry["controller"] = ctl
                params[param] = entry
            }
            let type: String = k.model.isAmp ? "amp" : (k.model.isCab ? "cab" : "fx")
            var slots: [JSON]
            if k.model.isCab {
                slots = [slot(k.model.id, params: params), slot("HD2_CabMicIr_NoCab", params: NSNull())]
            } else {
                slots = [slot(k.model.id, params: params)]
            }
            var block = blockShell(type: type, place: p, slots: slots, harness: harness(k.model))
            var enabled: JSON = ["value": snaps.first?.enabled[safe: k.index] ?? true]
            enabled["snapshots"] = perSnapshot { s in snaps[s].enabled[safe: k.index] ?? true }
            if let ctl = controllers[k.index]?["@enabled"] { enabled["controller"] = ctl }
            block["@enabled"] = enabled

            // The amp's cab, as its own linked block.
            if let cp = cabPlace[k.index] {
                let cabID = k.block.cab.flatMap { catalog.models[$0]?.isCab == true ? $0 : nil } ?? k.model.cabs[0].id
                var cabParams: JSON = [:]
                if let cm = catalog.models[cabID] {
                    cabParams = defaults(cm.params)
                    if cabID == k.model.cabs[0].id {
                        for (pk, pv) in k.model.cabs[0].params { cabParams[pk] = ["value": pv] }
                    }
                }
                var cab = blockShell(type: "cab", place: cp,
                                     slots: [slot(cabID, params: cabParams), slot("HD2_CabMicIr_NoCab", params: NSNull())],
                                     harness: catalog.models[cabID].map(harness) ?? ["@enabled": ["value": true]])
                cab["linkedblock"] = ["block": p.key, "flow": p.flow]
                cab["@enabled"] = ["value": true, "snapshots": perSnapshot { _ in true }]
                block["linkedblock"] = ["block": cp.key, "flow": cp.flow]
                flows[cp.flow][cp.key] = cab
            }
            flows[p.flow][p.key] = block
        }

        // Split and merge.
        if doSplit, let sk = splitKey, let jk = joinKey {
            let f = lastFlow
            let firstB = laneB.first.flatMap { place[$0.index]?.key }
            let lastB = laneB.last.flatMap { cabPlace[$0.index]?.key ?? place[$0.index]?.key }
            var s = blockShell(type: "split", place: Place(flow: f, path: 0, position: splitPos, key: sk),
                               slots: [slot("P35_AppDSPSplitY", params: ["BalanceA": ["value": 0.5], "BalanceB": ["value": 0.5],
                                                                          "enable": ["value": true]])],
                               harness: ["@enabled": ["value": true], "params": ["bypass": ["value": false]]])
            s["@enabled"] = ["value": true, "snapshots": perSnapshot { _ in true }]
            s["endpoint"] = jk
            if let firstB { s["branch"] = firstB }
            let pth = design.paths
            var j = blockShell(type: "join", place: Place(flow: f, path: 0, position: joinPos, key: jk),
                               slots: [slot("P35_AppDSPJoin", params: [
                                   "A Level": ["value": min(max(pth?.levelA ?? 0, -60), 12)],
                                   "A Pan": ["value": min(max(pth?.panA ?? 0.5, 0), 1)],
                                   "B Level": ["value": min(max(pth?.levelB ?? 0, -60), 12)],
                                   "B Pan": ["value": min(max(pth?.panB ?? 0.5, 0), 1)],
                                   "B Polarity": ["value": pth?.invertB ?? false],
                                   "Level": ["value": 0.0]])],
                               harness: ["@enabled": ["value": true], "params": ["bypass": ["value": false]]])
            j["endpoint"] = sk
            if let lastB { j["branch"] = lastB }
            flows[f][sk] = s
            flows[f][jk] = j
        }

        // Inputs and outputs.
        func io(_ type: String, _ model: String, _ params: JSON, position: Int, endpoint: String) -> JSON {
            ["@enabled": ["value": true], "endpoint": endpoint, "favorite": 0, "harness": ["@enabled": ["value": true]],
             "path": 0, "position": position, "slot": [["@enabled": ["value": true], "clonecid": 0, "model": model,
                                                         "params": params, "version": 0] as JSON], "type": type]
        }
        let inputParams: JSON = ["Trim": ["value": 0.0], "decay": ["value": 0.1], "noiseGate": ["value": false],
                                 "threshold": ["value": -48.0]]
        func outputParams(_ gain: Double) -> JSON { ["gain": ["value": min(max(gain, -120), 20)], "pan": ["value": 0.5]] }
        flows[0]["b00"] = io("input", "C63_InputHost", inputParams, position: 0, endpoint: "b13")
        flows[0]["b13"] = io("output", useTwo ? "P35_OutputPath2A" : "C63_OutputHost",
                             outputParams(useTwo ? 0 : outputLevel), position: 13, endpoint: "b00")
        flows[1]["b00"] = io("input", "C63_InputNone", inputParams, position: 0, endpoint: "b13")
        flows[1]["b13"] = io("output", "C63_OutputHost", outputParams(useTwo ? outputLevel : 0), position: 13, endpoint: "b00")
        for f in 0..<2 { flows[f]["@enabled"] = ["value": true] }

        // Snapshots and songs.
        var songSnapshots: [Int: Int] = [:]
        for s in design.songs where s.song >= 0 && s.song < songCount && s.snapshot >= 0 && s.snapshot < snapCount {
            songSnapshots[s.song] = s.snapshot
        }
        let names = (0..<snapCount).map { s in
            HelixBuilder.clean(s < snaps.count ? snaps[s].name : "Snapshot \(s + 1)", max: 16)
        }
        let snapshotList: [JSON] = (0..<snapshotCount).map { s in
            ["color": "auto", "name": s < names.count ? names[s] : "SNAPSHOT \(s + 1)", "source": 0,
             "tempo": (s < snaps.count ? snaps[s].tempo : nil) ?? 120, "valid": s < snapCount]
        }

        let preset: JSON = [
            "meta": ["date": 0, "device_id": deviceID, "device_version": 0,
                     "name": HelixBuilder.clean(design.name, max: 32), "info": String(design.summary.prefix(1000))],
            "preset": ["cursor": ["flow": 0, "path": 0, "position": 1],
                       "flow": flows,
                       "params": ["activesnapshot": 0, "tempo": snaps.first?.tempo ?? 120],
                       "snapshots": snapshotList],
        ]
        let placedNames = kept.filter { place[$0.index] != nil }.map { $0.model.name }
        return Result(preset: preset, warnings: warnings, songSnapshots: songSnapshots, blocks: placedNames,
                      snapshotNames: names, controls: controlLines)
    }

    static func save(_ preset: JSON, name: String, in folder: URL, replacing: String? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = HelixBuilder.clean(name, max: 32).replacingOccurrences(of: "/", with: "-")
        var url = folder.appendingPathComponent(replacing ?? "\(base).hsp")
        if replacing == nil {
            var n = 2
            // A Helix Native preset of the same name would share its history file, so skip those names too.
            func taken(_ u: URL) -> Bool {
                FileManager.default.fileExists(atPath: u.path)
                    || FileManager.default.fileExists(atPath: HelixHistory.url(for: u.lastPathComponent, in: folder).path)
            }
            while taken(url) { url = folder.appendingPathComponent("\(base) \(n).hsp"); n += 1 }
        }
        try fileData(preset).write(to: url, options: .atomic)
        return url
    }
}


// MARK: - Reading a preset back

enum StadiumImport {
    /// Turns a .hsp (one StageCharts made, possibly edited in Stadium Native) back into a design, so the next change
    /// builds on the player's edits. StageCharts' own guitar EQ and volume pedal at the front are left out (it adds
    /// them again when building). `previous` supplies what a .hsp doesn't hold: songs, each block's "why".
    static func design(from preset: JSON, catalog: StadiumCatalog, previous: HelixDesign?) -> HelixImport.Result? {
        guard let p = preset["preset"] as? JSON, let flows = p["flow"] as? [JSON] else { return nil }
        var notes: [String] = []

        // Blocks in signal order: Path 1 then Path 2; in each, series before the split, lane A, lane B, after the merge.
        struct Found { var flow: Int; var key: String; var block: JSON; var lane: String; var order: Int }
        var found: [Found] = []
        var paths: HelixDesign.Paths?
        var usedSplit = false
        for (f, flow) in flows.enumerated() {
            let blocks = flow.compactMap { k, v -> (String, JSON)? in (v as? JSON).map { (k, $0) } }
            let split = blocks.first { $0.1["type"] as? String == "split" }
            let join = blocks.first { $0.1["type"] as? String == "join" }
            let splitAt = split?.1["position"] as? Int ?? 99, joinAt = join?.1["position"] as? Int ?? 99
            let keep = split != nil && join != nil && !usedSplit
            if split != nil && usedSplit { notes.append("Both paths had a split; the second one's lanes are read as one chain.") }
            if keep, let j = join?.1, let jp = ((j["slot"] as? [JSON])?.first?["params"] as? JSON) {
                func n(_ k: String, _ d: Double) -> Double { ((jp[k] as? JSON)?["value"]).flatMap(HelixCatalog.number) ?? d }
                paths = .init(levelA: n("A Level", 0), panA: n("A Pan", 0.5), levelB: n("B Level", 0), panB: n("B Pan", 0.5),
                              invertB: ((jp["B Polarity"] as? JSON)?["value"] as? Bool) ?? false)
                usedSplit = true
            }
            for (k, b) in blocks {
                guard let type = b["type"] as? String, ["fx", "amp", "cab"].contains(type),
                      let pos = b["position"] as? Int else { continue }
                // A cab linked to an amp comes with the amp.
                if type == "cab", let link = b["linkedblock"] as? JSON, let lb = link["block"] as? String,
                   ((flows[safe: link["flow"] as? Int ?? f]?[lb] as? JSON)?["type"] as? String) == "amp" { continue }
                let path = b["path"] as? Int ?? 0
                var lane = "series", order = pos
                if keep, pos > splitAt, pos < joinAt { lane = path == 1 ? "B" : "A"; order = 100 + (path == 1 ? 50 : 0) + pos }
                else if keep, pos > joinAt { order = 300 + pos }
                found.append(.init(flow: f, key: k, block: b, lane: lane, order: f * 1000 + order))
            }
        }
        found.sort { $0.order < $1.order }
        // StageCharts' guitar EQ and volume pedal at the very front.
        while let first = found.first, first.flow == 0,
              let m = ((first.block["slot"] as? [JSON])?.first?["model"] as? String), StadiumBuilder.isAddedBlock(m),
              found.prefix(2).contains(where: { $0.key == first.key }) {
            found.removeFirst()
        }

        var index: [String: Int] = [:]           // "0.b02" → design block index
        var blocks: [HelixDesign.Block] = []
        var params: [Int: JSON] = [:]
        for f in found {
            guard let slot = (f.block["slot"] as? [JSON])?.first, let id = slot["model"] as? String else { continue }
            let mono = catalog.models[id]?.monoModel
            guard let model = catalog.models[id] else { notes.append("Left out \(id): it isn't in Stadium's model list."); continue }
            let ps = slot["params"] as? JSON ?? [:]
            var settings: [HelixDesign.Setting] = []
            for p in model.params {
                guard let v = (ps[p.id] as? JSON)?["value"] else { continue }
                let x: Double? = HelixCatalog.isBool(v) ? ((v as? Bool) == true ? 1 : 0) : HelixCatalog.number(v)
                let d: Double? = HelixCatalog.isBool(p.def) ? ((p.def as? Bool) == true ? 1 : 0) : HelixCatalog.number(p.def)
                if let x, d == nil || abs(d! - x) > 1e-6 { settings.append(.init(param: p.id, value: x)) }
            }
            var cab: String?
            if let link = f.block["linkedblock"] as? JSON, let lb = link["block"] as? String,
               let cb = flows[safe: link["flow"] as? Int ?? f.flow]?[lb] as? JSON,
               let cm = (cb["slot"] as? [JSON])?.first?["model"] as? String, cm != model.cabs.first?.id { cab = cm }
            let why = previous?.blocks.first { $0.model == id || $0.model == mono }?.why
            index["\(f.flow).\(f.key)"] = blocks.count
            params[blocks.count] = ps
            blocks.append(.init(model: mono ?? id, settings: settings, why: why, cab: cab, lane: f.lane,
                                stereo: mono != nil ? true : (model.stereoModel != nil ? false : nil)))
        }
        guard !blocks.isEmpty else { return nil }

        // Snapshots: on/off and snapshot values, per valid snapshot.
        let list = (p["snapshots"] as? [JSON] ?? [])
        let valid = list.enumerated().filter { $0.element["valid"] as? Bool == true }.map(\.offset)
        var snapshots: [HelixDesign.Snapshot] = []
        for si in (valid.isEmpty ? [0] : valid) {
            var enabled = Array(repeating: true, count: blocks.count)
            var settings: [HelixDesign.SnapshotSetting] = []
            for f in found {
                guard let bi = index["\(f.flow).\(f.key)"] else { continue }
                let e = f.block["@enabled"] as? JSON
                if let s = (e?["snapshots"] as? [Any])?[safe: si] as? Bool { enabled[bi] = s }
                else if let v = e?["value"] as? Bool { enabled[bi] = v }
                for (param, entry) in params[bi] ?? [:] {
                    guard let snaps = (entry as? JSON)?["snapshots"] as? [Any], let v = snaps[safe: si], !(v is NSNull) else { continue }
                    let x: Double? = HelixCatalog.isBool(v) ? ((v as? Bool) == true ? 1 : 0) : HelixCatalog.number(v)
                    if let x { settings.append(.init(block: bi, param: param, value: x)) }
                }
            }
            settings.sort { ($0.block, $0.param) < ($1.block, $1.param) }
            let s = list[safe: si]
            snapshots.append(.init(name: s?["name"] as? String ?? "Snapshot \(si + 1)",
                                   tempo: (s?["tempo"]).flatMap(HelixCatalog.number), enabled: enabled, settings: settings))
        }

        // Live controls: automation Knobs/Switches and MIDI CCs (read back as the knob/switch with that CC).
        var controls: [HelixDesign.Control] = []
        func control(_ c: JSON) -> (switchNo: Int?, knobNo: Int?) {
            if let a = c["automation"] as? Int {
                if a & 0xFFFF_0000 == StadiumBuilder.switchSource { return (a & 0xFFFF + 1, nil) }
                if a & 0xFFFF_0000 == StadiumBuilder.knobSource { return (nil, a & 0xFFFF + 1) }
            }
            if let m = c["midisource"] as? Int, m & 0xFFFF_0000 == StadiumBuilder.midiSource {
                let cc = m & 0xFFFF
                if cc > 48 && cc <= 64 { return (cc - 48, nil) }
                if cc >= 1 && cc <= 16 { return (nil, cc) }
            }
            return (nil, nil)
        }
        for f in found {
            guard let bi = index["\(f.flow).\(f.key)"] else { continue }
            if let c = (f.block["@enabled"] as? JSON)?["controller"] as? JSON, let n = control(c).switchNo {
                controls.append(.init(kind: "switch", number: n, block: bi, param: "", min: 0, max: 1))
            }
            for (param, entry) in params[bi] ?? [:] {
                guard let c = (entry as? JSON)?["controller"] as? JSON, let n = control(c).knobNo else { continue }
                // StageCharts' own knobs (volume pedal, guitar EQ, drive) are added again when building.
                if n >= 14 { continue }
                controls.append(.init(kind: "knob", number: n, block: bi, param: param,
                                      min: c["min"].flatMap(HelixCatalog.number) ?? 0, max: c["max"].flatMap(HelixCatalog.number) ?? 1))
            }
        }

        let meta = preset["meta"] as? JSON ?? [:]
        let design = HelixDesign(name: meta["name"] as? String ?? previous?.name ?? "Imported",
                                 blocks: blocks, snapshots: snapshots,
                                 songs: (previous?.songs ?? []).filter { $0.snapshot < snapshots.count },
                                 summary: previous?.summary ?? "", paths: paths, controls: controls)
        return HelixImport.Result(design: design, notes: notes)
    }

    /// The names a .hsp gives its snapshots (valid ones, in order).
    static func snapshotNames(_ preset: JSON) -> [String] {
        let list = (preset["preset"] as? JSON)?["snapshots"] as? [JSON] ?? []
        return list.prefix { $0["valid"] as? Bool == true }.compactMap { $0["name"] as? String }
    }

    /// What a .hsp put on Switches 1–6 (block names; "" = unassigned), for MC8 labels.
    static func switchNames(_ preset: JSON, catalog: StadiumCatalog?) -> [String] {
        var names = Array(repeating: "", count: 6)
        for flow in (preset["preset"] as? JSON)?["flow"] as? [JSON] ?? [] {
            for (_, v) in flow {
                guard let b = v as? JSON, let c = (b["@enabled"] as? JSON)?["controller"] as? JSON,
                      let id = (b["slot"] as? [JSON])?.first?["model"] as? String else { continue }
                var n: Int?
                if let a = c["automation"] as? Int, a & 0xFFFF_0000 == StadiumBuilder.switchSource { n = a & 0xFFFF + 1 }
                if let m = c["midisource"] as? Int, m & 0xFFFF_0000 == StadiumBuilder.midiSource, (49...54).contains(m & 0xFFFF) {
                    n = (m & 0xFFFF) - 48
                }
                if let n, (1...6).contains(n) { names[n - 1] = catalog?.models[id]?.name ?? HelixCatalog.displayName(id) }
            }
        }
        return names
    }
}

// MARK: - Stadium Native's presets folder (Mac)

/// On a Mac with Helix Stadium Native, StageCharts keeps its presets in Stadium Native's own preset list
/// (Documents/Line 6/Helix Stadium Native/Presets/StageCharts), so a preset designed on any device shows up there.
enum StadiumPresets {
    static var folder: URL? {
        #if os(macOS)
        guard StadiumCatalog.installed else { return nil }
        let docs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        return docs.appendingPathComponent("Line 6/Helix Stadium Native/Presets/StageCharts", isDirectory: true)
        #else
        return nil
        #endif
    }

    /// The copy of a library preset in Stadium Native's list.
    static func copy(of file: String) -> URL? { folder?.appendingPathComponent(file) }

    /// Copies library presets that are new or newer into Stadium Native's list. A copy the player saved over in
    /// Stadium Native (newer than the library's) is left alone.
    @discardableResult
    static func sync(from helixFolder: URL) -> Int {
        guard let dest = folder else { return 0 }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: helixFolder.path)) ?? []).filter { $0.hasSuffix(".hsp") }
        guard !files.isEmpty else { return 0 }
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        func modified(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        var copied = 0
        for f in files {
            let from = helixFolder.appendingPathComponent(f), to = dest.appendingPathComponent(f)
            guard let a = modified(from) else { continue }
            if let b = modified(to), b >= a.addingTimeInterval(-2) { continue }
            try? fm.removeItem(at: to)
            if (try? fm.copyItem(at: from, to: to)) != nil { copied += 1 }
        }
        return copied
    }

    /// Stadium Native's copy was saved after the library's version (the player edited it there).
    static func editedInStadium(_ file: String, since: Date) -> Bool {
        guard let u = copy(of: file),
              let d = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date else { return false }
        return d.timeIntervalSince(since) > 10
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Which Helix StageCharts makes new presets for (Settings → Helix). A saved preset keeps its own kind (.hlx / .hsp).
enum HelixTarget: String {
    case native, stadium
    static var current: HelixTarget {
        HelixTarget(rawValue: UserDefaults.standard.string(forKey: "helixTarget") ?? "") ?? .native
    }
}
