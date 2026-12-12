import Foundation
import MixerKit
import SwitcherKit
import StageMIDI
import ProPresenterKit

/// Devices AI assistants can see and (with full live control) operate through the MCP server. Each kind of device
/// describes its own commands, so a device added to StageCharts later only needs an entry in `LiveDevices.kinds`;
/// the MCP server finds it through list_devices and runs it through device_command.
struct LiveCommandSpec {
    let name: String
    let description: String
    /// Parameter → what to give.
    let params: [(String, String)]
}

@MainActor
protocol LiveDeviceKind {
    /// "mixer", "switcher", "propresenter", "midi"
    var kind: String { get }
    var title: String { get }
    /// The saved devices: name and a line about how it is now.
    func devices() -> [(name: String, status: String)]
    var commands: [LiveCommandSpec] { get }
    /// Does `command` on the device saved as `name`; returns what was asked.
    func run(_ command: String, _ args: [String: Any], on name: String, midi: MIDIController) throws -> String
    /// Where the device reports what happened (newest first), to answer with the result.
    var recent: [String] { get }
}

struct LiveDeviceError: Error { let text: String }

@MainActor
enum LiveDevices {
    static let kinds: [any LiveDeviceKind] = [MixerLiveDevices(), SwitcherLiveDevices(), ProPresenterLiveDevices(), MIDILiveDevices()]

    static func kind(_ k: String) -> (any LiveDeviceKind)? { kinds.first { $0.kind == k } }

    /// Everything, for list_devices.
    static func describe() -> String {
        var out: [String] = []
        for k in kinds {
            let list = k.devices()
            out.append("\(k.title) (kind \"\(k.kind)\"): " + (list.isEmpty ? "none set up" : ""))
            for d in list { out.append("  • \(d.name) — \(d.status)") }
            guard !list.isEmpty else { continue }
            out.append("  Commands:")
            for c in k.commands {
                let p = c.params.isEmpty ? "" : " {" + c.params.map { "\($0.0): \($0.1)" }.joined(separator: "; ") + "}"
                out.append("    – \(c.name): \(c.description)\(p)")
            }
        }
        return out.joined(separator: "\n")
    }

    // Argument helpers

    static func int(_ a: [String: Any], _ k: String) throws -> Int {
        if let n = a[k] as? Int { return n }
        if let s = a[k] as? String, let n = Int(s) { return n }
        throw LiveDeviceError(text: "\(k) is needed (a number).")
    }
    static func double(_ a: [String: Any], _ k: String) throws -> Double {
        if let n = a[k] as? Double { return n }
        if let n = a[k] as? Int { return Double(n) }
        throw LiveDeviceError(text: "\(k) is needed (a number).")
    }
    /// true / false, or nil for "toggle" (or nothing).
    static func onOff(_ a: [String: Any], _ k: String = "on") -> Bool? {
        if let b = a[k] as? Bool { return b }
        if let s = a[k] as? String { return s == "on" || s == "true" ? true : s == "off" || s == "false" ? false : nil }
        return nil
    }
    static func string(_ a: [String: Any], _ k: String) throws -> String {
        guard let s = a[k] as? String, !s.isEmpty else { throw LiveDeviceError(text: "\(k) is needed.") }
        return s
    }
}

// MARK: - Mixers (X32 / M32, X Air / MR)

struct MixerLiveDevices: LiveDeviceKind {
    let kind = "mixer"
    let title = "Mixers"
    var recent: [String] { MixerRemote.shared.recent }

    func devices() -> [(name: String, status: String)] {
        let store = MixerStore.shared
        return store.mixers.map { m in
            var s = "\(m.family.title), " + (MixerRemote.shared.isConnected(m.name) ? "connected" : "not connected yet (it connects when a command is sent)")
            if store.activeID == m.id, store.status != nil {
                let chans = (1...m.family.count(.channel)).map { StripID(.channel, $0) }
                let named = chans.compactMap { st -> String? in
                    let n = store.name(st)
                    let muted = store.isMuted(st) == true ? " (muted)" : ""
                    return n.isEmpty || n == st.label ? nil : "\(st.label) \(n)\(muted)"
                }
                if !named.isEmpty { s += "; channels: " + named.joined(separator: ", ") }
            }
            return (m.name, s)
        }
    }

    let commands: [LiveCommandSpec] = [
        .init(name: "mute", description: "Mute or unmute a strip.", params: [("strip", "\"Ch 5\", \"Aux 1\", \"FX 2\", \"Bus 3\", \"Mtx 1\", \"DCA 2\", \"Main\" or a channel's name"), ("on", "true = muted, false = unmuted, \"toggle\"")]),
        .init(name: "fader", description: "Set a strip's fader, or move it.", params: [("strip", "as for mute"), ("db", "level in dB (−90 = off)"), ("by_db", "or: move by this many dB")]),
        .init(name: "send_on", description: "Turn an input's send to a mix bus on or off.", params: [("strip", "the input"), ("bus", "bus number"), ("on", "true / false / \"toggle\"")]),
        .init(name: "send", description: "Set an input's send level to a mix bus (monitor mixes).", params: [("strip", "the input"), ("bus", "bus number"), ("db", "level in dB"), ("by_db", "or: move by")]),
        .init(name: "pan", description: "Pan a strip.", params: [("strip", "as for mute"), ("pan", "−100 left … 100 right")]),
        .init(name: "mute_group", description: "Turn a mute group on or off.", params: [("number", "group number"), ("on", "true / false / \"toggle\"")]),
        .init(name: "scene", description: "Recall a scene (X32 0–99) or snapshot (X Air 1–64).", params: [("number", "as the console shows it")]),
        .init(name: "snippet", description: "Recall a snippet (X32).", params: [("number", "0–99")]),
        .init(name: "cue", description: "Go to a cue (X32).", params: [("number", "0–99")]),
        .init(name: "mix_assistant", description: "Start or stop StageCharts' mix assistant on this console.", params: [("on", "true / false")]),
    ]

    private func strip(_ text: String, _ m: SavedMixer) throws -> StripID {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t == "main" || t == "main lr" || t == "lr" { return StripID(.main, 1) }
        let parts = t.split(separator: " ").map(String.init)
        if parts.count == 2, let n = Int(parts[1]) {
            let kinds: [String: StripKind] = ["ch": .channel, "channel": .channel, "aux": .auxIn, "fx": .fxReturn, "bus": .bus,
                                              "mtx": .matrix, "matrix": .matrix, "dca": .dca]
            if let k = kinds[parts[0]] {
                guard (1...max(1, m.family.count(k))).contains(n) else { throw LiveDeviceError(text: "\(text) isn't on a \(m.family.title).") }
                return StripID(k, n)
            }
        }
        // A channel's name, when the console has told StageCharts its names.
        for k in StripKind.allCases {
            for n in 1...max(1, m.family.count(k)) where k != .main || n == 1 {
                let s = StripID(k, n)
                if MixerStore.shared.name(s).lowercased() == t { return s }
            }
        }
        throw LiveDeviceError(text: "No strip “\(text)”. Use Ch 5, Bus 3, DCA 2, Main…, or a channel name from list_devices.")
    }

    private func sw(_ a: [String: Any]) -> ButtonSwitch {
        LiveDevices.onOff(a).map { $0 ? .on : .off } ?? .toggle
    }

    private func level(_ a: [String: Any]) throws -> LevelMove {
        if let by = a["by_db"] as? Double ?? (a["by_db"] as? Int).map(Double.init) { return .by(by) }
        return .to(try LiveDevices.double(a, "db"))
    }

    func run(_ command: String, _ a: [String: Any], on name: String, midi: MIDIController) throws -> String {
        guard let m = MixerRemote.shared.mixer(named: name) else { throw LiveDeviceError(text: "No mixer named “\(name)”.") }
        let action: MixerAction
        switch command {
        case "mute": action = .mute(try strip(try LiveDevices.string(a, "strip"), m), sw(a))
        case "fader": action = .fader(try strip(try LiveDevices.string(a, "strip"), m), try level(a))
        case "send_on": action = .sendOn(try strip(try LiveDevices.string(a, "strip"), m), bus: try LiveDevices.int(a, "bus"), sw(a))
        case "send": action = .send(try strip(try LiveDevices.string(a, "strip"), m), bus: try LiveDevices.int(a, "bus"), try level(a))
        case "pan": action = .pan(try strip(try LiveDevices.string(a, "strip"), m), .to(max(-100, min(100, try LiveDevices.double(a, "pan")))))
        case "mute_group": action = .muteGroup(try LiveDevices.int(a, "number"), sw(a))
        case "scene": action = .scene(try LiveDevices.int(a, "number"))
        case "snippet": action = .snippet(try LiveDevices.int(a, "number"))
        case "cue": action = .cue(try LiveDevices.int(a, "number"))
        case "mix_assistant": action = .assistant(LiveDevices.onOff(a) == false ? .off : .on)
        default: throw LiveDeviceError(text: "Mixers do: " + commands.map(\.name).joined(separator: ", "))
        }
        guard action.available(on: m.family) else { throw LiveDeviceError(text: "A \(m.family.title) can't do \(command).") }
        MixerRemote.shared.perform(action, on: name, manual: false, label: "AI assistant")
        return "\(name): \(command)"
    }
}

// MARK: - Video switchers (ATEM)

struct SwitcherLiveDevices: LiveDeviceKind {
    let kind = "switcher"
    let title = "Video switchers"
    var recent: [String] { SwitcherStore.shared.recent }

    func devices() -> [(name: String, status: String)] {
        let store = SwitcherStore.shared
        return store.switchers.map { s in
            var line = store.statusText(s.id)
            if let st = store.state(s.id), store.isConnected(s.id) {
                line += "; program \(st.name(of: st.program[0])), preview \(st.name(of: st.preview[0]))"
                let inputs = st.switchableInputs(me: 0).map { "\($0.id) \($0.name)" }
                if !inputs.isEmpty { line += "; inputs: " + inputs.joined(separator: ", ") }
                let macros = st.usedMacros.map { "\($0.index + 1) \($0.macro.name)" }
                if !macros.isEmpty { line += "; macros: " + macros.joined(separator: ", ") }
            } else {
                line += " (it connects when a command is sent)"
            }
            return (s.name, line)
        }
    }

    let commands: [LiveCommandSpec] = [
        .init(name: "program", description: "Put an input on program (live).", params: [("input", "input number or name"), ("me", "M/E, default 1")]),
        .init(name: "preview", description: "Put an input on preview.", params: [("input", "input number or name"), ("me", "M/E, default 1")]),
        .init(name: "cut", description: "Cut preview to program.", params: [("me", "M/E, default 1")]),
        .init(name: "auto", description: "Auto transition preview to program.", params: [("me", "M/E, default 1")]),
        .init(name: "fade_to_black", description: "Fade to black, or back.", params: [("me", "M/E, default 1")]),
        .init(name: "macro", description: "Run a macro.", params: [("number", "macro number (1 = first)")]),
        .init(name: "stop_macro", description: "Stop the running macro.", params: []),
        .init(name: "upstream_key", description: "Turn an upstream key on or off.", params: [("key", "key number (1 = first)"), ("on", "true / false / \"toggle\""), ("me", "M/E, default 1")]),
        .init(name: "downstream_key", description: "Mix a downstream key on or off (lyrics, logo).", params: [("key", "DSK number (1 = first)"), ("on", "true / false / \"toggle\""), ("cut", "true to cut instead of mix")]),
        .init(name: "aux", description: "Put an input on an aux output.", params: [("output", "aux output (1 = first)"), ("input", "input number or name")]),
        .init(name: "transition_style", description: "Set the next transition's style.", params: [("style", "mix, dip, wipe, dve or stinger"), ("me", "M/E, default 1")]),
        .init(name: "streaming", description: "Start or stop the switcher's own stream.", params: [("on", "true / false")]),
        .init(name: "recording", description: "Start or stop the switcher's own recording.", params: [("on", "true / false")]),
    ]

    private func input(_ a: [String: Any], _ name: String) throws -> Int {
        if let n = a["input"] as? Int { return n }
        if let s = a["input"] as? String {
            if let n = Int(s) { return n }
            let store = SwitcherStore.shared
            if let sw = store.switchers.first(where: { $0.name == name }), let st = store.state(sw.id),
               let i = st.inputs.values.first(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame || $0.shortName.caseInsensitiveCompare(s) == .orderedSame }) {
                return i.id
            }
            throw LiveDeviceError(text: "No input called “\(s)” (list_devices shows the inputs while the switcher is connected).")
        }
        throw LiveDeviceError(text: "input is needed (number or name).")
    }

    func run(_ command: String, _ a: [String: Any], on name: String, midi: MIDIController) throws -> String {
        guard SwitcherStore.shared.switchers.contains(where: { $0.name == name }) else { throw LiveDeviceError(text: "No switcher named “\(name)”.") }
        let me = (a["me"] as? Int) ?? 1
        let action: SwitcherAction
        switch command {
        case "program": action = .program(me: me, input: try input(a, name))
        case "preview": action = .preview(me: me, input: try input(a, name))
        case "cut": action = .cut(me: me)
        case "auto": action = .auto(me: me)
        case "fade_to_black": action = .fadeToBlack(me: me)
        case "macro": action = .runMacro(try LiveDevices.int(a, "number"))
        case "stop_macro": action = .stopMacro
        case "upstream_key": action = .upstreamKey(me: me, key: try LiveDevices.int(a, "key"), on: LiveDevices.onOff(a))
        case "downstream_key":
            let k = try LiveDevices.int(a, "key")
            action = (a["cut"] as? Bool == true) ? .downstreamKeyCut(key: k, on: LiveDevices.onOff(a)) : .downstreamKey(key: k, on: LiveDevices.onOff(a))
        case "aux": action = .aux(output: try LiveDevices.int(a, "output"), input: try input(a, name))
        case "transition_style":
            let s = (a["style"] as? String ?? "").lowercased()
            guard let i = SwitcherAction.styleNames.firstIndex(where: { $0.lowercased() == s }) else { throw LiveDeviceError(text: "style is mix, dip, wipe, dve or stinger.") }
            action = .transitionStyle(me: me, style: i)
        case "streaming": action = .streaming(on: LiveDevices.onOff(a))
        case "recording": action = .recording(on: LiveDevices.onOff(a))
        default: throw LiveDeviceError(text: "Switchers do: " + commands.map(\.name).joined(separator: ", "))
        }
        SwitcherStore.shared.perform(action, on: name, manual: false, label: "AI assistant")
        return "\(name): \(action.summary)"
    }
}

// MARK: - ProPresenter

struct ProPresenterLiveDevices: LiveDeviceKind {
    let kind = "propresenter"
    let title = "ProPresenter"
    var recent: [String] { ProPresenterStore.shared.recent }

    func devices() -> [(name: String, status: String)] {
        let store = ProPresenterStore.shared
        return store.computers.map { c in
            var s = store.statusText(c.id)
            if let st = store.live.statuses[c.id], let p = st.presentation {
                s += "; showing “\(p.name)”" + (st.groupName.map { " — \($0)" } ?? "") + (st.slideIndex.map { ", slide \($0 + 1)" } ?? "")
            }
            let items = store.items(c.id)
            if !items.looks.isEmpty { s += "; looks: " + items.looks.map(\.name).joined(separator: ", ") }
            if !items.macros.isEmpty { s += "; macros: " + items.macros.map(\.name).joined(separator: ", ") }
            return (c.name, s)
        }
    }

    let commands: [LiveCommandSpec] = [
        .init(name: "next", description: "Next slide.", params: []),
        .init(name: "previous", description: "Previous slide.", params: []),
        .init(name: "clear", description: "Clear a layer.", params: [("layer", "all, slide, media, props, messages or audio")]),
        .init(name: "stage_message", description: "Show a message on the stage display.", params: [("text", "the message")]),
        .init(name: "hide_stage_message", description: "Hide the stage message.", params: []),
        .init(name: "look", description: "Change to a look (ProPresenter 7).", params: [("name", "the look's name")]),
        .init(name: "macro", description: "Run a macro (ProPresenter 7).", params: [("name", "the macro's name")]),
    ]

    func run(_ command: String, _ a: [String: Any], on name: String, midi: MIDIController) throws -> String {
        guard ProPresenterStore.shared.computer(named: name) != nil else { throw LiveDeviceError(text: "No ProPresenter named “\(name)”.") }
        let c: PPCommand
        switch command {
        case "next": c = .next
        case "previous": c = .previous
        case "clear":
            guard let l = PPClearLayer(rawValue: (a["layer"] as? String ?? "all").lowercased()) else { throw LiveDeviceError(text: "layer is all, slide, media, props, messages or audio.") }
            c = .clear(l)
        case "stage_message": c = .stageMessage(try LiveDevices.string(a, "text"))
        case "hide_stage_message": c = .hideStageMessage
        case "look": c = .look(try LiveDevices.string(a, "name"))
        case "macro": c = .macro(try LiveDevices.string(a, "name"))
        default: throw LiveDeviceError(text: "ProPresenter does: " + commands.map(\.name).joined(separator: ", "))
        }
        ProPresenterStore.shared.perform(c, on: name, label: "AI assistant")
        return "\(name): \(c.summary)"
    }
}

// MARK: - MIDI devices made from profiles (Rig → Add device), and any added later the same way

struct MIDILiveDevices: LiveDeviceKind {
    let kind = "midi"
    let title = "MIDI devices (from profiles)"
    var recent: [String] { [] }

    private var custom: [CustomDevice] { RigStore.shared.profile.customDevices }

    func devices() -> [(name: String, status: String)] {
        custom.map { d in
            let inputs = d.profile.inputs.filter(Self.sendable).map { p -> String in
                var s = "\(p.id) (\(p.title)"
                if p.count > 1 { s += ", n 1–\(p.count)" }
                return s + ")"
            }
            return (d.name, "ch \(d.channel)" + (d.output.map { " on “\($0)”" } ?? "") + "; inputs: " + inputs.joined(separator: ", "))
        }
    }

    static func sendable(_ p: DeviceProfile.Port) -> Bool {
        [.cc, .programChange, .note, .bankAndProgram].contains(p.message)
    }

    let commands: [LiveCommandSpec] = [
        .init(name: "send", description: "Send one of the device's inputs (from its profile).", params: [("input", "the input's id from list_devices"), ("value", "the value to send (0–127, or as the input describes)"), ("n", "which one, for inputs with several (1 = first)")]),
    ]

    func run(_ command: String, _ a: [String: Any], on name: String, midi: MIDIController) throws -> String {
        guard command == "send" else { throw LiveDeviceError(text: "MIDI devices do: send") }
        guard let d = custom.first(where: { $0.name == name }) else { throw LiveDeviceError(text: "No MIDI device named “\(name)”.") }
        let id = try LiveDevices.string(a, "input")
        guard let p = d.profile.inputs.first(where: { $0.id == id }) else { throw LiveDeviceError(text: "\(name) has no input “\(id)”.") }
        guard Self.sendable(p) else { throw LiveDeviceError(text: "“\(p.title)” isn't something StageCharts sends for an AI assistant (no SysEx).") }
        let msgs = d.profile.messages(input: id, n: (a["n"] as? Int) ?? 1, value: (a["value"] as? Int) ?? 127, channel: d.channel, settings: d.settings)
        guard !msgs.isEmpty else { throw LiveDeviceError(text: "That value isn't one \(p.title) takes.") }
        midi.send(msgs, output: d.output, label: "AI assistant → \(name)")
        return "\(name): \(p.title)"
    }
}
