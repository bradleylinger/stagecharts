import SwiftUI
#if os(macOS)

/// Settings → Claude (MCP), Mac only: connects Claude Desktop or Claude Code to this library through the MCP server
/// that comes with StageCharts (Contents/MacOS/stagecharts-mcp).
@available(macOS 14, *)
struct ClaudeMCPSections: View {
    @EnvironmentObject var library: SongLibrary
    @State private var copied: String?

    private var serverPath: String? {
        Bundle.main.url(forAuxiliaryExecutable: "stagecharts-mcp")?.path
    }

    private var desktopJSON: String {
        let p = serverPath ?? "/Applications/StageCharts.app/Contents/MacOS/stagecharts-mcp"
        return """
        {
          "mcpServers": {
            "stagecharts": { "command": "\(p)" }
          }
        }
        """
    }

    private var codeCommand: String {
        "claude mcp add stagecharts -- \"\(serverPath ?? "/Applications/StageCharts.app/Contents/MacOS/stagecharts-mcp")\""
    }

    var body: some View {
        Section {
            Text("Claude can look through your songs and set lists, plan a set in good keys, add a chart you paste in, set keys and tempos, list what you haven't played lately, and make your CCLI report. It works on this Mac's library (\(library.locationName)) even when StageCharts is closed.")
            if serverPath == nil {
                Text("This build doesn't include the server (it comes with the release version of StageCharts).").foregroundStyle(.orange)
            }
        } header: {
            Text("Claude (MCP)")
        }
        Section {
            Text("Add this to Claude Desktop's settings: Claude → Settings → Developer → Edit Config, then restart Claude.")
            Text(desktopJSON).font(.callout.monospaced()).textSelection(.enabled)
            Button(copied == "desktop" ? "Copied" : "Copy", systemImage: "doc.on.doc") { copy(desktopJSON, "desktop") }
        } header: {
            Text("Claude Desktop")
        } footer: {
            Text("If the file already has other servers, add the \"stagecharts\" line inside its \"mcpServers\".")
        }
        Section {
            Text("Run this once in Terminal:")
            Text(codeCommand).font(.callout.monospaced()).textSelection(.enabled)
            Button(copied == "code" ? "Copied" : "Copy", systemImage: "doc.on.doc") { copy(codeCommand, "code") }
        } header: {
            Text("Claude Code")
        }
        Section {
            Text("Every change Claude makes backs the library up first (Settings → Library & sync → Automatic backups), and key changes say they came from Claude (Why this key?). Changes show here when you come back to StageCharts, and sync to your other devices. Charts you ask about are sent to Claude, like anything else you share with it.")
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
