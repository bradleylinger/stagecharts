import SwiftUI
import WebKit

// Production → Stream: the church's public live stream, as viewers get it (YouTube, Facebook, the church's
// website…), with its real delay. It catches what the switcher can't see: no sound on YouTube, a frozen
// picture after the platform, the wrong event live. The link is kept on this device.

struct StreamViewerSection: View {
    @AppStorage("stream.viewerLink") private var link = ""
    @State private var editing = ""
    #if DEBUG
    @State private var showing = ProcessInfo.processInfo.arguments.contains("-showViewer")     // testing
    #else
    @State private var showing = false
    #endif
    @State private var reloads = 0

    private var url: URL? {
        let t = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return URL(string: t.contains("://") ? t : "https://" + t)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("What viewers see").font(.title3.weight(.semibold))
                Spacer()
                if url != nil {
                    Toggle("Show", isOn: $showing).labelsHidden().toggleStyle(.switch)
                }
            }
            if let url {
                if showing {
                    StreamWebView(url: url, reloads: reloads)
                        .frame(height: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack {
                        Button { reloads += 1 } label: { Label("Reload", systemImage: "arrow.clockwise") }
                        Link(destination: url) { Label("Open in browser", systemImage: "safari") }
                        Spacer()
                        Button("Change link") { editing = link; link = "" }
                    }
                    .buttonStyle(.bordered)
                    Text("Viewers are usually 10 to 30 seconds behind the switcher.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(url.absoluteString).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text("Turn on to watch and listen to the live stream as viewers get it.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Paste the link viewers use, like your YouTube channel's live page (youtube.com/@yourchurch/live) or Facebook page.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    TextField("Live stream link", text: $editing)
                        .textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        #endif
                        .onSubmit(save)
                    Button("Save", action: save).buttonStyle(.bordered)
                        .disabled(editing.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private func save() {
        let t = editing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        link = t
        showing = true
    }
}

private struct StreamWebView {
    let url: URL
    let reloads: Int

    final class Coordinator { var reloads = 0; var url: URL? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWebView(_ c: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        #endif
        let web = WKWebView(frame: .zero, configuration: config)
        web.load(URLRequest(url: url))
        c.url = url; c.reloads = reloads
        return web
    }

    func update(_ web: WKWebView, _ c: Coordinator) {
        if c.url != url { c.url = url; web.load(URLRequest(url: url)) }
        if c.reloads != reloads { c.reloads = reloads; web.reload() }
    }
}

#if os(macOS)
extension StreamWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateNSView(_ web: WKWebView, context: Context) { update(web, context.coordinator) }
}
#else
extension StreamWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ web: WKWebView, context: Context) { update(web, context.coordinator) }
}
#endif
