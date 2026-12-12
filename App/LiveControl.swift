import SwiftUI
import Network
import StageMIDI
import ChordProKit

/// What AI assistants may do with the running app through the MCP server.
enum LiveControlMode: String, CaseIterable, Identifiable {
    case off, readOnly, full
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .readOnly: return "Read only (see what's on stage)"
        case .full: return "Full control"
        }
    }
}

/// Live control for AI assistants: a link on 127.0.0.1 only, with a token in a file only this Mac user can read (Application
/// Support/StageCharts Live.json), that the MCP server uses to ask what's on stage and — with full control — open
/// songs, do pedal actions, run the mixer, switchers, ProPresenter and MIDI devices, and send MIDI. Off unless turned on
/// in Settings → AI. Never sends SysEx.
@MainActor
final class LiveControl: ObservableObject {
    static let shared = LiveControl()

    @Published var mode: LiveControlMode = LiveControlMode(rawValue: UserDefaults.standard.string(forKey: "mcpLiveControl") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mcpLiveControl"); apply() }
    }
    /// The last thing an AI assistant asked ("stage_status at 14:03"), shown in Settings.
    @Published private(set) var lastRequest: String?
    @Published private(set) var problem: String?

    private weak var midi: MIDIController?
    private weak var library: SongLibrary?
    private var listener: NWListener?
    private var token = ""

    static var infoURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("StageCharts Live.json")
    }

    func attach(midi: MIDIController, library: SongLibrary) {
        self.midi = midi; self.library = library
        apply()
    }

    private func apply() {
        if mode == .off { stop() } else if listener == nil { start() } else { writeInfo() }
    }

    private func start() {
        problem = nil
        token = (0..<4).map { _ in UUID().uuidString.replacingOccurrences(of: "-", with: "") }.joined()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let l = try? NWListener(using: params) else { problem = "Couldn't start live control."; return }
        l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
        l.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready: self.writeInfo()
                case .failed(let e): self.problem = "Live control stopped: \(e.localizedDescription)"; self.listener = nil
                default: break
                }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func stop() {
        listener?.cancel(); listener = nil
        try? FileManager.default.removeItem(at: Self.infoURL)
    }

    private func writeInfo() {
        guard let port = listener?.port?.rawValue else { return }
        let info: [String: Any] = ["port": Int(port), "token": token, "mode": mode.rawValue]
        guard let d = try? JSONSerialization.data(withJSONObject: info) else { return }
        let url = Self.infoURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: d, attributes: [.posixPermissions: 0o600])
    }

    // MARK: Requests

    private func accept(_ c: NWConnection) {
        c.start(queue: .main)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                var b = buffer
                if let data { b.append(data) }
                if let (headers, body) = Self.split(b) {
                    let length = headers["content-length"].flatMap(Int.init) ?? 0
                    if body.count >= length { self.answer(headers: headers, body: body.prefix(length), on: c); return }
                }
                if error != nil || done || b.count > 1_000_000 { c.cancel() } else { self.read(c, b) }
            }
        }
    }

    private static func split(_ d: Data) -> ([String: String], Data)? {
        guard let end = d.range(of: Data("\r\n\r\n".utf8)), let head = String(data: d[..<end.lowerBound], encoding: .utf8) else { return nil }
        var h: [String: String] = [:]
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            if let i = line.firstIndex(of: ":") { h[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) }
        }
        return (h, d[end.upperBound...])
    }

    private func answer(headers: [String: String], body: Data, on c: NWConnection) {
        var reply: [String: Any]
        if headers["authorization"] != "Bearer \(token)" || token.isEmpty {
            reply = ["ok": false, "text": "Not allowed."]
        } else if let req = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let tool = req["tool"] as? String {
            lastRequest = "\(tool) at \(Date().formatted(date: .omitted, time: .shortened))"
            Task {
                var reply: [String: Any]
                do { reply = ["ok": true, "text": try await handle(tool, req["args"] as? [String: Any] ?? [:])] }
                catch {
                    reply = ["ok": false, "text": (error as? LiveError)?.text ?? (error as? LiveDeviceError)?.text ?? error.localizedDescription]
                }
                send(reply, on: c)
            }
            return
        } else {
            reply = ["ok": false, "text": "Bad request."]
        }
        send(reply, on: c)
    }

    private func send(_ reply: [String: Any], on c: NWConnection) {
        let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in c.cancel() })
    }

    struct LiveError: Error { let text: String }

    private func handle(_ tool: String, _ a: [String: Any]) async throws -> String {
        guard let midi, let library else { throw LiveError(text: "StageCharts is still starting.") }
        guard mode != .off else { throw LiveError(text: "Live control is off in StageCharts (Settings → AI → Live control).") }
        let changes = ["open_song", "stage_action", "go_to_section", "send_midi", "device_command"]
        if changes.contains(tool) && mode != .full {
            throw LiveError(text: "StageCharts lets AI assistants look but not change anything (Read only). To allow changes, choose Full control in StageCharts → Settings → AI → Live control.")
        }
        switch tool {
        case "stage_status": return stageStatus(midi, library)
        case "midi_status": return midiStatus(midi)
        case "list_devices": return LiveDevices.describe()
        case "device_command":
            let kindName = (a["kind"] as? String ?? "").lowercased()
            guard let kind = LiveDevices.kind(kindName) else {
                throw LiveError(text: "kind is one of: " + LiveDevices.kinds.map(\.kind).joined(separator: ", "))
            }
            guard let device = a["device"] as? String, !device.isEmpty, let command = a["command"] as? String else {
                throw LiveError(text: "device (its name from list_devices) and command are needed.")
            }
            let before = kind.recent.first
            let asked = try kind.run(command, a["args"] as? [String: Any] ?? [:], on: device, midi: midi)
            // Wait a moment for the device to say how it went (it connects first if it wasn't connected).
            for _ in 0..<24 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if kind.recent.first != before { break }
            }
            let news = kind.recent.prefix { $0 != before }
            return news.isEmpty ? "Sent: \(asked)." : news.reversed().joined(separator: "\n")
        case "open_song":
            if let n = a["set_position"] as? Int {
                guard let set = library.setList(id: OnStage.shared.setID ?? UUID(uuidString: UserDefaults.standard.string(forKey: "activeSetID") ?? "")),
                      set.items.indices.contains(n - 1) else { throw LiveError(text: "There's no song \(n) in the loaded set.") }
                midi.send(.selectSetPosition(n))
                let item = set.items[n - 1]
                return "Opened \(n). \(item.moment?.title ?? library.song(id: item.songID)?.song.title ?? "") in “\(set.name)”."
            }
            guard let id = a["id"] as? String, let f = library.song(id: id) else { throw LiveError(text: "Give set_position, or the id of a song in the library.") }
            midi.send(.selectSong(id))
            return "Opened \(f.song.title)."
        case "stage_action":
            let actions: [String: MIDIAction] = ["nextSong": .nextSong, "previousSong": .previousSong, "pageDown": .pageDown, "pageUp": .pageUp,
                                                 "nextSection": .nextSection, "previousSection": .previousSection, "keyUp": .keyUp, "keyDown": .keyDown,
                                                 "clickStartStop": .clickStartStop, "tapTempo": .tapTempo, "padOnOff": .padOnOff, "padEngage": .padEngage,
                                                 "trackStartStop": .trackStartStop, "autoscroll": .autoscroll]
            guard let name = a["action"] as? String, let action = actions[name] else {
                throw LiveError(text: "action is one of: " + actions.keys.sorted().joined(separator: ", "))
            }
            midi.send(action)
            return "Done: \(action.label)."
        case "go_to_section":
            guard let n = a["number"] as? Int, n >= 1 else { throw LiveError(text: "number is the section, 1 = the first.") }
            midi.send(.goToSection(n))
            return "Went to section \(n)."
        case "send_midi":
            guard let list = a["messages"] as? [[String: Any]], !list.isEmpty, list.count <= 32 else { throw LiveError(text: "Send 1 to 32 messages.") }
            var msgs: [(status: UInt8, data1: UInt8, data2: UInt8)] = []
            for m in list {
                guard let ch = m["channel"] as? Int, (1...16).contains(ch), let n = m["number"] as? Int else { throw LiveError(text: "Each message needs channel 1–16 and number.") }
                let c = UInt8(ch - 1), v = UInt8(max(0, min(127, m["value"] as? Int ?? 100)))
                switch m["type"] as? String {
                case "cc": guard (0...127).contains(n) else { throw LiveError(text: "CC is 0–127.") }; msgs.append((0xB0 | c, UInt8(n), v))
                case "program": guard (1...128).contains(n) else { throw LiveError(text: "Program is 1–128.") }; msgs.append((0xC0 | c, UInt8(n - 1), 0))
                case "note_on": guard (0...127).contains(n) else { throw LiveError(text: "Note is 0–127.") }; msgs.append((0x90 | c, UInt8(n), v))
                case "note_off": guard (0...127).contains(n) else { throw LiveError(text: "Note is 0–127.") }; msgs.append((0x80 | c, UInt8(n), 0))
                default: throw LiveError(text: "type is cc, program, note_on or note_off (no SysEx).")
                }
            }
            let output = (a["output"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let output, !midi.outputs.contains(where: { $0.name == output }) {
                throw LiveError(text: "No output called “\(output)”. Outputs: " + midi.outputs.map(\.name).joined(separator: ", "))
            }
            midi.send(msgs, output: output, label: "AI assistant")
            return "Sent \(msgs.count) message\(msgs.count == 1 ? "" : "s") to \(output ?? "StageCharts' usual outputs (network session and the StageCharts output)")."
        default:
            throw LiveError(text: "Unknown request \(tool).")
        }
    }

    private func stageStatus(_ midi: MIDIController, _ library: SongLibrary) -> String {
        let stage = OnStage.shared
        var out: [String] = []
        if let f = stage.file {
            var s = "On stage: \(f.song.title)"
            if let k = f.song.key { s += " in \(k.transposed(by: stage.semitones).description)" }
            if stage.capo > 0 { s += ", capo \(stage.capo)" }
            if let i = stage.section, let chart = stage.chart(), chart.sections.indices.contains(i) {
                s += " — section \(i + 1)" + (chart.sections[i].label.map { " (\($0))" } ?? "")
            }
            s += String(format: ", %.0f%% down the chart", stage.scroll * 100)
            out.append(s)
            if let set = library.setList(id: stage.setID), let i = set.items.firstIndex(where: { $0.id == stage.itemID }) {
                out.append("Set: “\(set.name)”, song \(i + 1) of \(set.items.count)" + (i + 1 < set.items.count ? "; next: " + (set.items[i + 1].moment?.title ?? library.song(id: set.items[i + 1].songID)?.song.title ?? "?") : "; it's the last"))
            }
        } else {
            out.append("Nothing on stage yet (no chart open in Perform).")
        }
        let a = midi.audio
        out.append("Click: " + (a.running ? String(format: "running at %.0f BPM, %d beats", a.bpm, a.beatsPerBar) : "off")
                   + " · Pad: " + (a.padOn ? "on" + (a.padKey.map { " in \($0.description)" } ?? "") : "off")
                   + " · Backing track: " + (a.trackPlaying ? String(format: "playing (%.0f of %.0f s)", a.trackClock.position, a.trackDuration) : a.trackReady ? "ready" : "none"))
        if let id = stage.songID, AutoScroller.shared.isRunning(id) { out.append("Autoscroll: on (whole chart in \(Int(AutoScroller.shared.seconds)) s)") }
        if WebViewer.shared.enabled { out.append("Web viewers following: \(WebViewer.shared.viewers)") }
        return out.joined(separator: "\n")
    }

    private func midiStatus(_ midi: MIDIController) -> String {
        var out: [String] = []
        out.append("Inputs: " + (midi.sourceNames.isEmpty ? "none" : midi.sourceNames.joined(separator: ", ")))
        out.append("Outputs: " + (midi.outputs.isEmpty ? "none" : midi.outputs.map(\.name).joined(separator: ", ")))
        let m = midi.mapping
        out.append("Listening on " + (m.listenChannel == 0 ? "any channel" : "channel \(m.listenChannel)") + (m.programChangeSelectsSong ? "; Program Change opens the song at that position" : ""))
        out.append("This device's MIDI mapping:")
        for action in StageAction.allCases {
            let t = [m.bindings[action.rawValue], m.extraBindings[action.rawValue]].compactMap { $0?.description }
            if !t.isEmpty { out.append("  • \(action.title): \(t.joined(separator: " or "))") }
        }
        if m.setSlotsEnabled { out.append("  • Set songs 1–\(m.setSlotCount): CC \(m.setSlotFirstCC)–\(m.setSlotFirstCC + m.setSlotCount - 1)") }
        if !midi.log.isEmpty {
            out.append("Last messages received:")
            for e in midi.log.prefix(15) {
                out.append("  • \(e.time.formatted(date: .omitted, time: .standard)) \(e.message)" + (e.result.map { " → \($0)" } ?? " (did nothing)"))
            }
        }
        return out.joined(separator: "\n")
    }
}
