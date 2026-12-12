import Foundation
import StageMIDI

// Rig planning: the rig (rig.json: devices, their numbers, the "when a song opens" rules, custom devices),
// the MIDI map notes (midi-map.json) and per-song / per-set MIDI values — all files in the library, so this works
// with StageCharts closed and syncs to every device.

extension Library {
    var rigURL: URL { base.appendingPathComponent("rig.json") }
    var mapURL: URL { base.appendingPathComponent("midi-map.json") }

    func json(_ url: URL) -> [String: Any] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    func save(_ obj: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
    }

    func rules() -> [SongRule] {
        guard let raw = json(rigURL)["rules"], let d = try? JSONSerialization.data(withJSONObject: raw) else { return [] }
        return (try? JSONDecoder().decode([SongRule].self, from: d)) ?? []
    }

    func saveRules(_ rules: [SongRule]) throws {
        var rig = json(rigURL)
        if rig["version"] == nil { rig["version"] = 1 }
        let d = try JSONEncoder().encode(rules)
        rig["rules"] = try JSONSerialization.jsonObject(with: d)
        try save(rig, to: rigURL)
    }

    /// Custom devices by their rule key ("custom:<uuid>") → (name, profile).
    func customDevices() -> [(key: String, name: String, channel: Int, output: String?, profile: DeviceProfile?)] {
        (json(rigURL)["customDevices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["id"] as? String, let name = d["name"] as? String else { return nil }
            let profile = d["profile"].flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(DeviceProfile.self, from: $0) }
            return ("custom:" + id, name, d["channel"] as? Int ?? 1, d["output"] as? String, profile)
        }
    }
}

extension Server {
    static let rigTools: [[String: Any]] = [
        tool("get_rig", "The rig StageCharts drives: its devices (Helix, Morningstar MC8, backing-track app, and devices made from profiles, with the MIDI each accepts), the \"when a song opens\" and \"when a section starts\" rules (with ids, in the order they run), names for controller messages, the MIDI map notes for each app, and any clashes (two rules sending the same message differently).",
             [:], required: [], readOnly: true),
        tool("add_rule", "Adds a rule that sends MIDI when a song opens (or, with section, when the chart reaches a section like \"Chorus\"). message: cc (number + value), cc_per_song (CC first+position−1 = value, to open a set slot in a backing-track app), program (value), guitar_eq (the song's guitar level/low/high to three CCs). value_from: fixed (value), position (set position + offset), snapshot (the song's Helix snapshot), song_value (a per-song value by key, e.g. guitarProcessor.preset). Backs the library up first.",
             ["name": str("What it does, e.g. \"Helix snapshot\"."), "device": str("Device key from get_rig (helix, morningstar, backingTracks, custom:<id>), optional."),
              "channel": int("MIDI channel 1–16."), "output": str("MIDI output name (optional; default: the network session and the StageCharts output)."),
              "section": str("Run when this section starts instead of when the song opens (optional)."),
              "message": str("cc, cc_per_song, program or guitar_eq."), "number": int("CC number (cc) or first CC (cc_per_song)."),
              "value_from": str("fixed, position, snapshot or song_value."), "value": int("The fixed value (cc / program 1–128 / cc_per_song value)."),
              "offset": int("For position: added to the set position (0 = position 1 sends 1)."), "song_value": str("For song_value: the key."),
              "ccs": ["type": "array", "items": ["type": "integer"], "description": "For guitar_eq: the three CCs (level, low, high)."]],
             required: ["name", "channel", "message"], readOnly: false),
        tool("update_rule", "Changes a rule: turn it on or off, rename it, or change its channel, output or section (\"\" for when the song opens). Backs the library up first.",
             ["id": str("The rule's id from get_rig."), "enabled": bool("On or off."), "name": str("New name."), "channel": int("MIDI channel 1–16."),
              "output": str("MIDI output name (\"\" for the default)."), "section": str("Section name (\"\" = when the song opens).")],
             required: ["id"], readOnly: false),
        tool("delete_rule", "Removes a rule. Backs the library up first.", ["id": str("The rule's id from get_rig.")], required: ["id"], readOnly: false, destructive: true),
        tool("set_song_trigger", "Gives a song its own MIDI trigger: when StageCharts receives this message, it opens the song (from the loaded set if it's in it). Clear it with clear: true. A trigger already used by another song is moved to this one. Backs the library up first.",
             ["id": str("The song's id."), "kind": str("cc, note or program."), "number": int("CC or note number, or program 1–128."),
              "channel": int("MIDI channel 1–16 (omit for any channel)."), "clear": bool("Remove the song's trigger.")],
             required: ["id"], readOnly: false),
        tool("set_set_song_values", "Sets the MIDI values one song sends in one set (they feed the song_value and snapshot rules): helix_snapshot (1–8 as the Helix shows it), and values by key (e.g. {\"guitarProcessor.preset\": 12}, as sent). Backs the library up first.",
             ["set_id": str("The set's id."), "position": int("The song's position in the set (1 = first)."), "helix_snapshot": int("Helix snapshot 1–8 (0 clears)."),
              "values": ["type": "object", "description": "Values by key; null removes one.", "additionalProperties": ["type": ["integer", "null"]]]],
             required: ["set_id", "position"], readOnly: false),
        tool("set_device_note", "Writes the setup notes for a device or app in the MIDI map (what to set on it so it answers StageCharts: channel, CCs, how to connect). Adds rows when given. Backs the library up first.",
             ["device": str("The app or device's name as it should appear, e.g. \"Helix Native\"."), "note": str("The setup notes (replaces them)."),
              "rows": ["type": "array", "description": "Optional rows to add: what each message does.", "items": ["type": "object", "properties": [
                "channel": int("1–16."), "message": str("e.g. \"CC 69\", \"Program 5\"."), "target": str("What it changes."), "detail": str("More detail.")]]]],
             required: ["device"], readOnly: false),
    ]

    func rigCall(_ name: String, _ a: [String: Any]) throws -> String? {
        switch name {
        case "get_rig": return getRig()
        case "add_rule": return try addRule(a)
        case "update_rule": return try updateRule(a)
        case "delete_rule": return try deleteRule(try need(a, "id"))
        case "set_song_trigger": return try setSongTrigger(a)
        case "set_set_song_values": return try setSetValues(a)
        case "set_device_note": return try setDeviceNote(a)
        default: return nil
        }
    }

    // MARK: Reading the rig

    private func deviceName(_ key: String?) -> String {
        guard let key else { return "no device" }
        switch key {
        case "helix": return "Helix"
        case "morningstar": return "Morningstar MC8"
        case "backingTracks": return "Backing-track app"
        default: return lib.customDevices().first { $0.key == key }?.name ?? key
        }
    }

    static func describe(_ v: SongRule.Value) -> String {
        switch v {
        case .fixed(let n): return "\(n)"
        case .position(let o): return o == 0 ? "the set position" : "the set position \(o > 0 ? "+" : "−") \(abs(o))"
        case .snapshot: return "the song's Helix snapshot"
        case .songValue(let k): return "the song's \(k)"
        }
    }

    func describe(_ r: SongRule) -> String {
        let what: String
        switch r.action {
        case .controlChange(let n, let v): what = "CC \(n) = \(Self.describe(v))"
        case .controlChangePerSong(let first, let v): what = "CC \(first) + (set position − 1) = \(v)"
        case .programChange(let v): what = "Program \(Self.describe(v))"
        case .guitarEQ(let ccs): what = "the guitar's level/low/high to CC \(ccs.map(String.init).joined(separator: "/"))"
        case .switchLabels: what = "the Morningstar's switch names (SysEx, done by the app)"
        case .switcher(let n, let act): what = "video switcher “\(n)”: \(act)"
        }
        let when = r.section.map { "when “\($0)” starts" } ?? "when a song opens"
        return "\(r.enabled ? "" : "[off] ")\(r.name) — \(when): \(what) · ch \(r.channel) · \(deviceName(r.device))"
            + (r.output.map { " · to “\($0)”" } ?? "") + " · id \(r.id.uuidString)"
    }

    func getRig() -> String {
        let rig = lib.json(lib.rigURL)
        var out: [String] = []
        let kinds = rig["devices"] as? [String] ?? []
        out.append("Devices: " + (kinds.isEmpty ? "none of the built-in ones" : kinds.map { deviceName($0) }.joined(separator: ", ")))
        if kinds.contains("helix"), let h = rig["helix"] as? [String: Any] {
            out.append("  Helix: ch \(h["channel"] ?? 1), snapshots on CC \(h["snapshotCC"] ?? 69), guitar CCs \((h["guitarCCs"] as? [Int] ?? [14, 15, 16]).map(String.init).joined(separator: "/")), switches from CC \(h["switchFirstCC"] ?? 49) (\(h["target"] ?? "native"))")
        }
        if kinds.contains("morningstar"), let m = rig["morningstar"] as? [String: Any] {
            out.append("  Morningstar: bank “\(m["bankName"] ?? "StageCharts")”, switch presets \(m["switchPresets"] ?? "ABCDEF"). (AI assistants can't write to the MC8: SysEx stays with StageCharts.)")
        }
        if kinds.contains("backingTracks"), let b = rig["backingTracks"] as? [String: Any] {
            out.append("  Backing tracks: “\(b["name"] ?? "Playback")” ch \(b["channel"] ?? 3), set slots from CC \(b["firstCC"] ?? 101)")
        }
        for d in lib.customDevices() {
            out.append("  \(d.name) (\(d.key)) · ch \(d.channel)" + (d.output.map { " · on “\($0)”" } ?? ""))
            for p in d.profile?.inputs ?? [] where p.message != .action && p.message != .event {
                var s = "    • \(p.title): \(p.message.rawValue)"
                if let n = p.number { s += " \(n)" }
                if let sv = p.songValue { s += " (per-song value “\(sv)”)" }
                out.append(s)
            }
        }
        let rules = lib.rules()
        out.append("\nRules (in order): " + (rules.isEmpty ? "none" : ""))
        out += rules.map { "  " + describe($0) }
        // Clashes: the same CC on the same channel and output from two rules that send different values.
        var seen: [String: SongRule] = [:], clashes: [String] = []
        for r in rules where r.enabled {
            guard case .controlChange(let n, let v) = r.action else { continue }
            let k = "\(r.channel)|\(n)|\(r.output ?? "")|\(r.section ?? "")"
            if let o = seen[k], case .controlChange(_, let ov) = o.action, ov != v {
                clashes.append("“\(o.name)” and “\(r.name)” both send CC \(n) on ch \(r.channel)\(r.section.map { " at “\($0)”" } ?? "") with different values")
            }
            seen[k] = r
        }
        if !clashes.isEmpty { out.append("\nPossible clashes:"); out += clashes.map { "  • " + $0 } }
        if let names = rig["controlNames"] as? [String: String], !names.isEmpty {
            out.append("\nNames for controller messages: " + names.map { "\($0.key) = \($0.value)" }.sorted().joined(separator: ", "))
        }
        let apps = lib.json(lib.mapURL)["apps"] as? [[String: Any]] ?? []
        if !apps.isEmpty {
            out.append("\nMIDI map notes:")
            for a in apps {
                out.append("  \(a["name"] as? String ?? "?")" + ((a["note"] as? String).map { $0.isEmpty ? "" : ": \($0)" } ?? ""))
                for r in a["rows"] as? [[String: Any]] ?? [] {
                    out.append("    • ch \(r["channel"] ?? "?") \(r["message"] ?? "") → \(r["target"] ?? "")" + ((r["detail"] as? String).map { $0.isEmpty ? "" : " (\($0))" } ?? ""))
                }
            }
        }
        out.append("\nThe MIDI mapping (which pedal or controller message does which StageCharts action) is kept on each device: ask for it with midi_status (live control).")
        return out.joined(separator: "\n")
    }

    // MARK: Changing the rig

    private func value(_ a: [String: Any]) throws -> SongRule.Value {
        switch a["value_from"] as? String ?? "fixed" {
        case "fixed":
            guard let v = a["value"] as? Int else { throw ToolError.message("value is needed for a fixed value.") }
            return .fixed(v)
        case "position": return .position(offset: a["offset"] as? Int ?? 0)
        case "snapshot": return .snapshot
        case "song_value":
            guard let k = a["song_value"] as? String, !k.isEmpty else { throw ToolError.message("song_value needs its key.") }
            return .songValue(k)
        default: throw ToolError.message("value_from is fixed, position, snapshot or song_value.")
        }
    }

    func addRule(_ a: [String: Any]) throws -> String {
        let name = try need(a, "name")
        guard let ch = a["channel"] as? Int, (1...16).contains(ch) else { throw ToolError.message("channel must be 1–16.") }
        let action: SongRule.Action
        switch try need(a, "message") {
        case "cc":
            guard let n = a["number"] as? Int, (0...127).contains(n) else { throw ToolError.message("number must be a CC 0–127.") }
            action = .controlChange(number: n, value: try value(a))
        case "cc_per_song":
            guard let n = a["number"] as? Int, let v = a["value"] as? Int else { throw ToolError.message("cc_per_song needs number (first CC) and value.") }
            action = .controlChangePerSong(first: n, value: v)
        case "program": action = .programChange(try value(a))
        case "guitar_eq":
            guard let ccs = a["ccs"] as? [Int], ccs.count == 3 else { throw ToolError.message("guitar_eq needs three CCs.") }
            action = .guitarEQ(ccs: ccs)
        default: throw ToolError.message("message is cc, cc_per_song, program or guitar_eq.")
        }
        let section = (a["section"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let output = (a["output"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let rule = SongRule(name: name, device: (a["device"] as? String).flatMap { $0.isEmpty ? nil : $0 }, action: action,
                            channel: ch, output: output, section: section)
        try backUpForTools("Before an AI assistant added the rule “\(name)”")
        try lib.saveRules(lib.rules() + [rule])
        return "Added: " + describe(rule) + "\nStageCharts picks it up when it's next brought to the front."
    }

    func updateRule(_ a: [String: Any]) throws -> String {
        let id = try need(a, "id")
        var rules = lib.rules()
        guard let i = rules.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }) else { throw ToolError.message("No rule with id \(id).") }
        if let e = a["enabled"] as? Bool { rules[i].enabled = e }
        if let n = a["name"] as? String, !n.isEmpty { rules[i].name = n }
        if let c = a["channel"] as? Int { guard (1...16).contains(c) else { throw ToolError.message("channel must be 1–16.") }; rules[i].channel = c }
        if let o = a["output"] as? String { rules[i].output = o.isEmpty ? nil : o }
        if let s = a["section"] as? String { rules[i].section = s.isEmpty ? nil : s }
        try backUpForTools("Before an AI assistant changed the rule “\(rules[i].name)”")
        try lib.saveRules(rules)
        return "Now: " + describe(rules[i])
    }

    func deleteRule(_ id: String) throws -> String {
        var rules = lib.rules()
        guard let i = rules.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }) else { throw ToolError.message("No rule with id \(id).") }
        let r = rules.remove(at: i)
        try backUpForTools("Before an AI assistant removed the rule “\(r.name)”")
        try lib.saveRules(rules)
        return "Removed “\(r.name)”. (It's in the backup made just before, if you want it back.)"
    }

    func setSongTrigger(_ a: [String: Any]) throws -> String {
        let id = try need(a, "id")
        guard let song = lib.songs().first(where: { $0.id == id }) else { throw ToolError.message("No song with id \(id).") }
        var all = lib.settings()
        var st = all[id] ?? ["semitones": 0, "capo": 0, "fontScale": 1.0]
        var note = ""
        if a["clear"] as? Bool == true {
            st["midiTrigger"] = nil
        } else {
            let kind: String
            switch try need(a, "kind") {
            case "cc": kind = "controlChange"
            case "note": kind = "note"
            case "program": kind = "programChange"
            default: throw ToolError.message("kind is cc, note or program.")
            }
            guard let n = a["number"] as? Int, kind == "programChange" ? (1...128).contains(n) : (0...127).contains(n) else {
                throw ToolError.message(kind == "programChange" ? "number must be a program 1–128." : "number must be 0–127.")
            }
            var t: [String: Any] = ["kind": kind, "number": n]
            if let c = a["channel"] as? Int { guard (1...16).contains(c) else { throw ToolError.message("channel must be 1–16.") }; t["channel"] = c }
            // One song per trigger: take it from any other song.
            for (other, var s) in all where other != id {
                if let ot = s["midiTrigger"] as? [String: Any], ot["kind"] as? String == kind, ot["number"] as? Int == n,
                   (ot["channel"] as? Int) == (t["channel"] as? Int) {
                    s["midiTrigger"] = nil; all[other] = s
                    note = " (taken from \(lib.songs().first { $0.id == other }?.song.title ?? other))"
                }
            }
            st["midiTrigger"] = t
        }
        try backUpForTools("Before an AI assistant changed the MIDI trigger of “\(song.song.title)”")
        all[id] = st
        try lib.saveSettings(all)
        if let t = st["midiTrigger"] as? [String: Any] {
            let kindName = ["controlChange": "CC", "note": "Note", "programChange": "Program"][t["kind"] as? String ?? ""] ?? ""
            return "\(song.song.title) now opens on \(kindName) \(t["number"]!)\((t["channel"] as? Int).map { " ch \($0)" } ?? " (any channel)")\(note)."
        }
        return "\(song.song.title) has no MIDI trigger now."
    }

    func setSetValues(_ a: [String: Any]) throws -> String {
        let setID = try need(a, "set_id")
        guard let pos = a["position"] as? Int else { throw ToolError.message("position is needed (1 = first).") }
        var sets = lib.sets()
        guard let si = sets.firstIndex(where: { ($0["id"] as? String)?.caseInsensitiveCompare(setID) == .orderedSame }) else { throw ToolError.message("No set with id \(setID).") }
        var items = sets[si]["items"] as? [[String: Any]] ?? []
        guard items.indices.contains(pos - 1) else { throw ToolError.message("The set has \(items.count) entries.") }
        var item = items[pos - 1]
        guard item["moment"] == nil else { throw ToolError.message("Entry \(pos) is a moment, not a song.") }
        var done: [String] = []
        if let snap = a["helix_snapshot"] as? Int {
            guard (0...8).contains(snap) else { throw ToolError.message("helix_snapshot is 1–8 (0 clears).") }
            item["helixSnapshot"] = snap == 0 ? nil : snap - 1
            done.append(snap == 0 ? "no snapshot" : "snapshot \(snap)")
        }
        if let vals = a["values"] as? [String: Any] {
            var v = item["values"] as? [String: Int] ?? [:]
            for (k, x) in vals {
                if let n = x as? Int { v[k] = n; done.append("\(k) = \(n)") } else { v[k] = nil; done.append("\(k) cleared") }
            }
            item["values"] = v.isEmpty ? nil : v
        }
        guard !done.isEmpty else { return "Nothing to change." }
        try backUpForTools("Before an AI assistant changed values in “\(sets[si]["name"] as? String ?? "a set")”")
        items[pos - 1] = item
        sets[si]["items"] = items
        try lib.saveSets(sets)
        let title = lib.songs().first { $0.id == item["songID"] as? String }?.song.title ?? "Song \(pos)"
        return "\(title) in “\(sets[si]["name"] as? String ?? "")”: " + done.joined(separator: ", ") + "."
    }

    func setDeviceNote(_ a: [String: Any]) throws -> String {
        let name = try need(a, "device")
        var map = lib.json(lib.mapURL)
        var apps = map["apps"] as? [[String: Any]] ?? []
        var i = apps.firstIndex { ($0["name"] as? String)?.caseInsensitiveCompare(name) == .orderedSame }
        if i == nil { apps.append(["id": UUID().uuidString, "name": name, "note": "", "rows": []]); i = apps.count - 1 }
        if let note = a["note"] as? String { apps[i!]["note"] = note }
        var rows = apps[i!]["rows"] as? [[String: Any]] ?? []
        for r in a["rows"] as? [[String: Any]] ?? [] {
            rows.append(["id": UUID().uuidString, "channel": r["channel"] as? Int ?? 1, "message": r["message"] as? String ?? "",
                         "target": r["target"] as? String ?? "", "detail": r["detail"] as? String ?? ""])
        }
        apps[i!]["rows"] = rows
        map["apps"] = apps
        try backUpForTools("Before an AI assistant changed the MIDI map notes for “\(name)”")
        try lib.save(map, to: lib.mapURL)
        return "Saved the notes for \(name) (\(rows.count) row\(rows.count == 1 ? "" : "s")). They show in StageCharts under Rig → MIDI map."
    }
}
