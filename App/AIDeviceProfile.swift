import SwiftUI
import UniformTypeIdentifiers
import StageMIDI

/// "Make a device with AI": Claude reads the gear's MIDI manual (a PDF the player attaches, a link, or what it finds
/// on the web) and drafts a profile, citing a source for every message. The draft opens in the profile editor and
/// stays marked "AI-made, unchecked" until the player runs Check this device.
enum AIDeviceProfile {
    static let system = """
    You turn a piece of music gear's MIDI documentation into a device profile for StageCharts, a chord-chart app \
    that sends MIDI to the player's gear when a song opens and names the controls on their MIDI controller.

    Report only MIDI messages the gear RECEIVES (inputs) that the documentation states, with the exact numbers \
    it gives, and the controls a MIDI controller HAS (outputs). Rules:
    - Every input needs `source`: the manual's page or section, or the URL it came from. If you can't point to a \
    source for a message, leave the message out. Never guess a CC number.
    - Only CC, Program Change and Note messages. Never SysEx, and nothing that saves, writes, deletes, resets or \
    changes the device's settings or presets: only selecting, recalling, switching and controlling.
    - songValue: "scene" for a message that recalls a scene/snapshot within a preset (the value picks which), \
    "preset" for selecting a preset by number (usually Program Change), "position" for a backing-track or \
    setlist app where CC (first + n − 1) opens item n, otherwise "none".
    - value: give `fixed` when the message needs one value to act (e.g. 127 to trigger), else `low`/`high` for \
    the range the documentation gives (0–127 when it doesn't say). For a scene select, low/high are the values \
    for the first and last scene.
    - Numbers are 0–127 as sent on the wire. Program Change `number` is null.
    - kind: guitarProcessor (amp/effects modellers), controller (foot controllers that send MIDI), backingTracks, \
    daw (DAWs and plug-in hosts), lights, other.
    - outputs only for controllers: each kind of control and how many (switches, expression inputs), with \
    `labels` when the device names them by letters (e.g. "ABCDEFGH").
    - Keep titles short and plain ("Scene select", "Tuner on/off"). At most 24 inputs: the ones a player would \
    use on stage first.
    - `notes`: one or two sentences on anything the player must set on the device first (its MIDI channel, \
    enabling MIDI CC receive) and what you couldn't confirm.
    """

    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false,
        "required": ["name", "maker", "kind", "defaultChannel", "inputs", "outputs", "sources", "notes"],
        "properties": [
            "name": ["type": "string"],
            "maker": ["type": "string"],
            "kind": ["type": "string", "enum": ["guitarProcessor", "controller", "backingTracks", "daw", "lights", "other"]],
            "defaultChannel": ["type": ["integer", "null"]],
            "notes": ["type": "string"],
            "sources": ["type": "array", "items": ["type": "string"]],
            "inputs": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["title", "message", "number", "songValue", "count", "fixed", "low", "high", "source"],
                "properties": [
                    "title": ["type": "string"],
                    "message": ["type": "string", "enum": ["cc", "programChange", "note"]],
                    "number": ["type": ["integer", "null"]],
                    "songValue": ["type": "string", "enum": ["none", "scene", "preset", "position"]],
                    "count": ["type": ["integer", "null"]],
                    "fixed": ["type": ["integer", "null"]],
                    "low": ["type": ["integer", "null"]],
                    "high": ["type": ["integer", "null"]],
                    "source": ["type": "string"],
                ],
            ]],
            "outputs": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["title", "count", "labels"],
                "properties": ["title": ["type": "string"], "count": ["type": "integer"], "labels": ["type": ["string", "null"]]],
            ]],
        ],
    ]

    /// Asks Claude for a profile; `manual` is a PDF the player attached, `link` a page to read.
    static func make(gear: String, manual: Data?, link: String, model: String = Claude.model) async throws -> (DeviceProfile, String) {
        var text = "<gear>\n\(gear)\n</gear>\n"
        if !link.isEmpty { text += "\n<manual_link>\n\(link)\n</manual_link>\n" }
        text += manual == nil
            ? "\nFind the gear's official MIDI documentation on the web (the maker's manual or MIDI implementation chart) and use it."
            : "\nThe attached PDF is the gear's manual: use it first."
        var content: [[String: Any]] = []
        if let manual {
            content.append(["type": "document", "source": ["type": "base64", "media_type": "application/pdf",
                                                           "data": manual.base64EncodedString()]])
        }
        content.append(["type": "text", "text": text])
        let reply = try await Claude.ask(system: system, content: content, effort: "high", schema: schema, maxTokens: 16000,
                                         model: model,
                                         tools: [["type": "web_search_20260209", "name": "web_search", "max_uses": 6],
                                                 ["type": "web_fetch_20260209", "name": "web_fetch", "max_uses": 6]])
        guard let data = reply.data(using: .utf8), let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw AIError.api("Claude's answer wasn't a device profile. Try again.") }
        return (try profile(from: json), json["notes"] as? String ?? "")
    }

    /// Claude's answer → a StageCharts profile, marked AI-made and unchecked.
    static func profile(from j: [String: Any]) throws -> DeviceProfile {
        var inputs: [[String: Any]] = []
        for (i, x) in (j["inputs"] as? [[String: Any]] ?? []).enumerated() {
            guard let title = x["title"] as? String, let message = x["message"] as? String,
                  let source = x["source"] as? String, !source.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var p: [String: Any] = ["id": "in\(i + 1)", "title": title, "message": message, "source": source]
            let number = x["number"] as? Int
            if message != "programChange" {
                guard let number, (0...127).contains(number) else { continue }
                p["number"] = number
            }
            let song = x["songValue"] as? String ?? "none"
            if song == "position" {
                guard let number else { continue }
                let count = max(1, min(128 - number, x["count"] as? Int ?? 32))
                p["number"] = "\(number) + n - 1"
                p["repeat"] = count
                p["songValue"] = "position"
            } else if song != "none" {
                p["songValue"] = song
            }
            var value: [String: Any] = [:]
            if let f = x["fixed"] as? Int { value["fixed"] = max(0, min(127, f)) }
            else if let lo = x["low"] as? Int, let hi = x["high"] as? Int { value["range"] = [max(0, lo), min(127, hi)] }
            if !value.isEmpty { p["value"] = value }
            inputs.append(p)
        }
        let outputs: [[String: Any]] = (j["outputs"] as? [[String: Any]] ?? []).compactMap { x in
            guard let title = x["title"] as? String, let count = x["count"] as? Int, count >= 1 else { return nil }
            var p: [String: Any] = ["id": "out" + title.filter(\.isLetter).lowercased(), "title": title,
                                    "message": "learn", "repeat": min(count, 64)]
            if let l = x["labels"] as? String, l.count == count { p["labels"] = l.uppercased() }
            return p
        }
        let sources = (j["sources"] as? [String] ?? []).prefix(3).joined(separator: "; ")
        var profile: [String: Any] = [
            "id": "user.ai." + UUID().uuidString.lowercased(),
            "name": j["name"] as? String ?? "New device",
            "kind": j["kind"] as? String ?? "other",
            "inputs": inputs, "outputs": outputs,
            "verified": ["source": "AI-made from " + (sources.isEmpty ? "the web" : sources), "aiMade": true],
        ]
        if let m = j["maker"] as? String, !m.isEmpty { profile["maker"] = m }
        if let c = j["defaultChannel"] as? Int, (1...16).contains(c) { profile["defaultChannel"] = c }
        return try DeviceProfile.decode(JSONSerialization.data(withJSONObject: profile))
    }
}

/// The sheet: name the gear, attach its manual or a link, and let Claude draft the profile.
@available(iOS 18, macOS 14, *)
struct AIDeviceMakerView: View {
    let onMade: (DeviceProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var gear = ""
    @State private var link = ""
    @State private var manual: (name: String, data: Data)?
    @State private var picking = false
    @State private var working = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Gear", text: $gear, prompt: Text("e.g. Boss GT-1000, Kemper Profiler"))
                    Button(manual.map { "Manual: \($0.name)" } ?? "Attach its MIDI manual (PDF)…", systemImage: "doc") { picking = true }
                    TextField("Or a link to it", text: $link, prompt: Text("https://…"))
                        .autocorrectionDisabled()
                } footer: {
                    Text("Claude reads the manual (or looks for it on the web) and drafts what the device understands, with the page or link behind every number. Anything it can't find a source for is left out. Nothing that writes to the device (saving, resetting) is included. Uses your Claude API key from Settings → SongSelect & AI.")
                }
                if working {
                    Section { HStack { ProgressView(); Text("Reading the manual… this can take a minute or two.") } }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .formStyle(.grouped)
            .navigationTitle("Make a device with AI")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { task?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make") { make() }
                        .disabled(working || gear.trimmingCharacters(in: .whitespaces).isEmpty || AIKey.value == nil)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url) {
                    if d.count > 30_000_000 { error = "That PDF is over 30 MB: attach just the MIDI chapter, or give a link." }
                    else { manual = (url.lastPathComponent, d); error = nil }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 320)
        #endif
    }

    private func make() {
        working = true; error = nil
        task = Task {
            do {
                let (p, _) = try await AIDeviceProfile.make(gear: gear, manual: manual?.data, link: link.trimmingCharacters(in: .whitespaces))
                if p.inputs.isEmpty && p.outputs.isEmpty {
                    error = "Claude couldn't find MIDI documentation it could cite for that gear. Attach its manual and try again."
                } else {
                    onMade(p); dismiss()
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            working = false
        }
    }
}
