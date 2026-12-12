import SwiftUI
#if os(macOS)

/// Settings → AI, Mac only: connects AI assistant apps to this library through the MCP server that comes with
/// StageCharts (Contents/MacOS/stagecharts-mcp), and how much they may do live.
@available(macOS 14, *)
struct AIAssistantSections: View {
    @EnvironmentObject var library: SongLibrary
    @ObservedObject private var live = LiveControl.shared
    @State private var copied: String?

    private var serverPath: String? {
        Bundle.main.url(forAuxiliaryExecutable: "stagecharts-mcp")?.path
    }

    private var path: String { serverPath ?? "/Applications/StageCharts.app/Contents/MacOS/stagecharts-mcp" }

    private var configJSON: String {
        """
        {
          "mcpServers": {
            "stagecharts": { "command": "\(path)" }
          }
        }
        """
    }

    var body: some View {
        Section {
            Text("AI assistant apps that support MCP (the Model Context Protocol) can work with your library: look through songs and set lists, plan a set in good keys, add a chart you paste in, set keys and tempos, list what you haven't played lately, make your CCLI report, and plan your rig — explain and add song-open rules, set each song's MIDI values and triggers, and write setup notes for your gear. It works on this Mac's library (\(library.locationName)) even when StageCharts is closed.")
            if serverPath == nil {
                Text("This build doesn't include the server (it comes with the release version of StageCharts).").foregroundStyle(.orange)
            }
        } header: {
            Text("AI assistants (MCP)")
        }
        Section {
            Text("In your AI app's MCP settings, add a server that runs this command:")
            Text(path).font(.callout.monospaced()).textSelection(.enabled)
            Button(copied == "path" ? "Copied" : "Copy the command", systemImage: "doc.on.doc") { copy(path, "path") }
            Text("Apps that use an mcpServers configuration file take this:")
            Text(configJSON).font(.callout.monospaced()).textSelection(.enabled)
            Button(copied == "json" ? "Copied" : "Copy the configuration", systemImage: "doc.on.doc") { copy(configJSON, "json") }
        } header: {
            Text("Connect an AI app")
        } footer: {
            Text("If the configuration file already has other servers, add the \"stagecharts\" line inside its \"mcpServers\". Restart the AI app afterwards.")
        }
        Section {
            Picker("Live control", selection: $live.mode) {
                ForEach(LiveControlMode.allCases) { Text($0.title).tag($0) }
            }
            if let r = live.lastRequest { LabeledContent("Last request", value: r) }
            if let p = live.problem { Text(p).foregroundStyle(.red) }
        } header: {
            Text("Live control (while StageCharts is open)")
        } footer: {
            Text("Planning works any time, and every change is backed up first. Live control is about the stage right now. Read only lets an AI assistant see what's on stage, your MIDI connections, mapping and recent messages, and your mixers, video switchers and ProPresenter. Full control also lets it open songs, do what your pedals do (next song, page turns, click, pad, track, autoscroll), go to a section, work your mixer, video switchers and ProPresenter, use devices you've added, and send MIDI. It never sends SysEx, so it can't rewrite a Morningstar's banks. Leave it Off or Read only during services if you'd rather nothing changes by mistake; most AI apps also ask you before each action unless you've allowed it.")
        }
        Section {
            Text("Every change an AI assistant makes backs the library up first (Settings → Library & sync → Automatic backups), and key changes say where they came from (Why this key?). Changes show here when you come back to StageCharts, and sync to your other devices. Charts it reads are sent to the AI service, like anything else you share with it.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func copy(_ s: String, _ which: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = which
    }
}
#endif
