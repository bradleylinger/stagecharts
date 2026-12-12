import Foundation

// Live control: talks to the running StageCharts on this Mac (a link on 127.0.0.1 only, with a token the app
// writes to a file only this user can read). The app decides what's allowed: off, read only, or full control
// (Settings → AI). Nothing here can send SysEx, so an AI assistant can't rewrite a Morningstar's banks.

enum LiveLink {
    static var infoURL: URL {
        if let env = ProcessInfo.processInfo.environment["STAGECHARTS_LIVE_INFO"], !env.isEmpty { return URL(fileURLWithPath: env) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts Live.json")
    }

    /// Sends a request to the app; returns its answer.
    static func call(_ tool: String, _ args: [String: Any]) throws -> String {
        guard let d = try? Data(contentsOf: infoURL),
              let info = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let port = info["port"] as? Int, let token = info["token"] as? String else {
            throw ToolError.message("Live control is off. To use it, open StageCharts on this Mac and choose Read only or Full control in Settings → AI → Live control.")
        }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/call")!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["tool": tool, "args": args])
        let done = DispatchSemaphore(value: 0)
        var result: Result<String, Error> = .failure(ToolError.message("StageCharts didn't answer."))
        URLSession.shared.dataTask(with: req) { data, response, error in
            defer { done.signal() }
            if error != nil {
                result = .failure(ToolError.message("StageCharts isn't running (or live control was just turned off). Open StageCharts on this Mac."))
                return
            }
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let text = json["text"] as? String ?? "No answer."
            result = (json["ok"] as? Bool == true) ? .success(text) : .failure(ToolError.message(text))
        }.resume()
        _ = done.wait(timeout: .now() + 16)
        return try result.get()
    }
}

extension Server {
    static let liveTools: [[String: Any]] = [
        tool("stage_status", "LIVE (StageCharts must be open with live control on): what's on stage now — the song, its key and capo, the section, the set and position — and the click, pad, backing track and autoscroll.",
             [:], required: [], readOnly: true),
        tool("midi_status", "LIVE: StageCharts' MIDI on this Mac — connected inputs and outputs, which message does which action (this device's MIDI mapping), and the last messages received with what they did.",
             [:], required: [], readOnly: true),
        tool("open_song", "LIVE, full control only: opens a song on stage — by its position in the loaded set, or by song id (from the set if it's in it). Followers and the stage display follow.",
             ["set_position": int("Position in the loaded set (1 = first)."), "id": str("A song's id.")], required: [], readOnly: false),
        tool("stage_action", "LIVE, full control only: does what a pedal or button would — nextSong, previousSong, pageDown, pageUp, nextSection, previousSection, keyUp, keyDown, clickStartStop, tapTempo, padOnOff, padEngage, trackStartStop, autoscroll.",
             ["action": str("One of the actions listed.")], required: ["action"], readOnly: false),
        tool("go_to_section", "LIVE, full control only: jumps the chart on stage to a section (1 = the first).",
             ["number": int("Section number, 1-based.")], required: ["number"], readOnly: false),
        tool("list_devices", "LIVE: the devices StageCharts controls — mixers (with channel names and mutes when connected), video switchers (program, preview, inputs, macros), ProPresenter (what's showing, looks, macros) and MIDI devices made from profiles — and the commands each takes for device_command.",
             [:], required: [], readOnly: true),
        tool("device_command", "LIVE, full control only: runs a command on a device from list_devices, e.g. kind \"mixer\", device \"FOH X32\", command \"mute\", args {\"strip\": \"Ch 5\", \"on\": true}; kind \"switcher\" command \"program\" args {\"input\": 2}; kind \"propresenter\" command \"next\". Returns what the device reported. During a service, check with the person first.",
             ["kind": str("mixer, switcher, propresenter or midi (list_devices has them all)."), "device": str("The device's name from list_devices."),
              "command": str("A command from list_devices for that kind."),
              "args": ["type": "object", "description": "The command's arguments, as list_devices describes."]],
             required: ["kind", "device", "command"], readOnly: false),
        tool("send_midi", "LIVE, full control only: sends MIDI from StageCharts — control change, program change, note on/off — to an output by name (from midi_status) or to StageCharts' usual outputs. No SysEx. At most 32 messages.",
             ["output": str("Output name (optional)."), "messages": ["type": "array", "items": ["type": "object", "properties": [
                "type": str("cc, program, note_on or note_off."), "channel": int("1–16."), "number": int("CC or note number, or program 1–128."),
                "value": int("CC value or note velocity (0–127).")]]]],
             required: ["messages"], readOnly: false),
    ]

    func liveCall(_ name: String, _ a: [String: Any]) throws -> String? {
        guard Self.liveTools.contains(where: { $0["name"] as? String == name }) else { return nil }
        return try LiveLink.call(name, a)
    }
}
