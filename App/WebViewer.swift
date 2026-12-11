import SwiftUI
import Network
import Combine
import CoreImage.CIFilterBuiltins
import ChordProKit

/// Bandmates without StageCharts (Android, Windows, a Chromebook, any phone) follow along in a web browser: this
/// device serves the song on stage on the local network, with its key, scrolling with yours, and the set list.
/// Read-only, Wi-Fi only, and only for people who have the code (it's in the QR code).
@MainActor
final class WebViewer: ObservableObject {
    static let shared = WebViewer()
    static let preferredPort: UInt16 = 8411

    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "webViewerOn") {
        didSet { UserDefaults.standard.set(enabled, forKey: "webViewerOn"); enabled ? start() : stop() }
    }
    @Published private(set) var code: String = UserDefaults.standard.string(forKey: "webViewerCode") ?? WebViewer.newCode()
    @Published private(set) var port: UInt16?
    @Published private(set) var viewers = 0
    @Published private(set) var problem: String?

    private var listener: NWListener?
    private var streams: [ObjectIdentifier: NWConnection] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var heartbeat: Timer?
    private var lastScrollSent = Date.distantPast
    private var scrollPending = false

    private init() {
        UserDefaults.standard.set(code, forKey: "webViewerCode")
        let stage = OnStage.shared
        stage.$revision.dropFirst().sink { [weak self] _ in Task { @MainActor in self?.broadcast() } }.store(in: &subscriptions)
        stage.$section.dropFirst().sink { [weak self] _ in Task { @MainActor in self?.broadcast() } }.store(in: &subscriptions)
        stage.$scroll.dropFirst().sink { [weak self] _ in Task { @MainActor in self?.scrollChanged() } }.store(in: &subscriptions)
    }

    static func newCode() -> String { String(format: "%04d", Int.random(in: 1000...9999)) }

    func newCodeNow() {
        code = Self.newCode()
        UserDefaults.standard.set(code, forKey: "webViewerCode")
        for c in streams.values { c.cancel() }      // those viewers need the new code
        streams = [:]; viewers = 0
    }

    /// Starts serving if it's turned on (at launch, and when the app comes back to the front).
    func startIfEnabled() { if enabled && listener == nil { start() } }

    // MARK: Listening

    private func start() {
        stop()
        problem = nil
        for p in [Self.preferredPort, Self.preferredPort + 1, 0] {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                let l = p == 0 ? try NWListener(using: params) : try NWListener(using: params, on: NWEndpoint.Port(rawValue: p)!)
                l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
                l.stateUpdateHandler = { [weak self, weak l] state in
                    Task { @MainActor in
                        guard let self else { return }
                        switch state {
                        case .ready: self.port = l?.port?.rawValue
                        case .failed(let e):
                            self.problem = "The web viewer stopped: \(e.localizedDescription). It starts again when StageCharts comes back to the front."
                            self.port = nil
                            self.listener = nil
                        default: break
                        }
                    }
                }
                l.start(queue: .main)
                listener = l
                break
            } catch {
                problem = "Couldn't start the web viewer: \(error.localizedDescription)"
            }
        }
        heartbeat = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sendToStreams(": still here\n\n") }
        }
    }

    func stop() {
        listener?.cancel(); listener = nil
        for c in streams.values { c.cancel() }
        streams = [:]
        viewers = 0
        port = nil
        heartbeat?.invalidate(); heartbeat = nil
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: .main)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                var b = buffer
                if let data { b.append(data) }
                if let request = WebRequest(b) {
                    self.respond(to: request, on: c)
                } else if error != nil || done || b.count > 32_768 {
                    c.cancel()
                } else {
                    self.read(c, buffer: b)
                }
            }
        }
    }

    // MARK: Answering

    private func respond(to r: WebRequest, on c: NWConnection) {
        let authorised = r.query["k"] == code || r.cookies["sc_k"] == code
        switch r.path {
        case "/":
            guard authorised else {
                send(c, status: r.query["k"] == nil ? "200 OK" : "403 Forbidden", type: "text/html; charset=utf-8",
                     body: Data(WebPages.codePage(wrong: r.query["k"] != nil).utf8))
                return
            }
            send(c, type: "text/html; charset=utf-8", body: Data(WebPages.viewer.utf8),
                 headers: ["Set-Cookie: sc_k=\(code); Path=/; Max-Age=86400; SameSite=Strict"])
        case "/events":
            guard authorised else { return send(c, status: "403 Forbidden", type: "text/plain", body: Data("Need the code".utf8)) }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: keep-alive\r\n\r\nretry: 2000\n\n"
            streams[ObjectIdentifier(c)] = c
            viewers = streams.count
            c.stateUpdateHandler = { [weak self, weak c] state in
                guard let c else { return }
                switch state {
                case .failed, .cancelled:
                    Task { @MainActor in self?.streams[ObjectIdentifier(c)] = nil; self?.viewers = self?.streams.count ?? 0 }
                default: break
                }
            }
            c.send(content: Data((head + event()).utf8), completion: .contentProcessed { _ in })
        case "/song":
            guard authorised else { return send(c, status: "403 Forbidden", type: "text/plain", body: Data()) }
            send(c, type: "text/html; charset=utf-8", body: Data(songFragment(capo: Int(r.query["capo"] ?? "") ?? 0,
                                                                         chords: r.query["chords"] != "0").utf8))
        case "/set":
            guard authorised else { return send(c, status: "403 Forbidden", type: "text/plain", body: Data()) }
            send(c, type: "text/html; charset=utf-8", body: Data(setFragment().utf8))
        case "/pdf":
            guard authorised, let url = OnStage.shared.file?.pdfURL, let data = SongLibrary.coordinatedData(url) else {
                return send(c, status: "404 Not Found", type: "text/plain", body: Data())
            }
            send(c, type: "application/pdf", body: data)
        default:
            send(c, status: "404 Not Found", type: "text/plain", body: Data("Not found".utf8))
        }
    }

    private func send(_ c: NWConnection, status: String = "200 OK", type: String, body: Data, headers: [String] = []) {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n"
        for h in headers { head += h + "\r\n" }
        c.send(content: Data((head + "\r\n").utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }

    // MARK: Following

    /// The state viewers follow, as a server-sent event.
    private func event() -> String {
        let stage = OnStage.shared
        var d: [String: Any] = ["rev": stage.revision, "scroll": (stage.scroll * 1000).rounded() / 1000]
        if let s = stage.section { d["section"] = s }
        if let f = stage.file { d["title"] = f.song.title; d["pdf"] = f.pdfURL != nil }
        if let set = stage.library?.setList(id: stage.setID), let i = set.items.firstIndex(where: { $0.id == stage.itemID }) {
            d["pos"] = "\(i + 1) of \(set.items.count)"
            d["set"] = set.name
        }
        let json = (try? JSONSerialization.data(withJSONObject: d)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "data: \(json)\n\n"
    }

    private func broadcast() { sendToStreams(event()) }

    /// Scrolling sends at most ten updates a second.
    private func scrollChanged() {
        guard !streams.isEmpty, !scrollPending else { return }
        let wait = max(0, 0.1 - Date().timeIntervalSince(lastScrollSent))
        scrollPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.scrollPending = false
            self.lastScrollSent = Date()
            self.broadcast()
        }
    }

    private func sendToStreams(_ text: String) {
        let data = Data(text.utf8)
        for c in streams.values { c.send(content: data, completion: .contentProcessed { _ in }) }
    }

    private func songFragment(capo: Int, chords: Bool) -> String {
        let stage = OnStage.shared
        guard let f = stage.file else { return "<p class=\"wait\">Waiting for the first song…</p>" }
        if f.pdfURL != nil {
            return "<h1>\(ChordProHTML.escape(f.song.title))</h1><p><a href=\"/pdf\" target=\"_blank\">Open the chart (PDF)</a></p><object data=\"/pdf\" type=\"application/pdf\" class=\"pdf\"></object>"
        }
        guard let song = stage.chart(capo: capo) else { return "" }
        var key: [String] = []
        if let k = f.song.key?.transposed(by: stage.semitones) {
            key.append("Key \(k.description)")
            if capo > 0 { key.append("capo \(capo): \(k.transposed(by: -capo).description) shapes") }
        }
        if let t = stage.library?.tempo(for: f) { key.append("\(t) BPM") }
        if let time = f.song.time { key.append(time) }
        return ChordProHTML.fragment(song, chords: chords, keyLine: key.isEmpty ? nil : key.joined(separator: " · "))
    }

    private func setFragment() -> String {
        let stage = OnStage.shared
        guard let lib = stage.library, let set = lib.setList(id: stage.setID) else { return "<p>No set list loaded.</p>" }
        var h = "<h2>\(ChordProHTML.escape(set.name))</h2><ol>"
        for item in set.items {
            let title = item.moment?.title ?? lib.song(id: item.songID)?.song.title ?? "?"
            h += "<li\(item.id == stage.itemID ? " class=\"now\"" : "")>\(ChordProHTML.escape(title))</li>"
        }
        return h + "</ol>"
    }

    // MARK: Addresses

    /// This device's addresses on the local network ("192.168.1.20").
    static func addresses() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let a = String(cString: host)
                if !a.hasPrefix("169.254"), !out.contains(a) { out.append(a) }
            }
        }
        return out
    }

    func urls() -> [String] {
        guard let port else { return [] }
        return Self.addresses().map { "http://\($0):\(port)/?k=\(code)" }
    }
}

/// One HTTP request (only what the viewer needs): its path, query and cookies. Nil until the headers are complete.
struct WebRequest {
    var method: String
    var path: String
    var query: [String: String] = [:]
    var cookies: [String: String] = [:]

    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        method = String(parts[0])
        let target = String(parts[1])
        let comps = URLComponents(string: target)
        path = comps?.path.isEmpty == false ? comps!.path : "/"
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        for line in lines.dropFirst() where line.lowercased().hasPrefix("cookie:") {
            for pair in line.dropFirst(7).split(separator: ";") {
                let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { cookies[kv[0]] = kv[1] }
            }
        }
    }
}

// MARK: - The pages

enum WebPages {
    static func codePage(wrong: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>StageCharts</title><style>body{font:18px -apple-system,system-ui,sans-serif;background:#111;color:#eee;display:flex;min-height:90vh;align-items:center;justify-content:center}
        form{text-align:center}input{font-size:28px;width:6em;text-align:center;padding:8px;border-radius:8px;border:0}button{font-size:20px;padding:10px 24px;margin-top:14px;border-radius:8px;border:0;background:#3b82f6;color:#fff}.bad{color:#f87171}</style></head>
        <body><form method="get" action="/"><h2>StageCharts</h2><p>Enter the code shown on the band leader's StageCharts<br>(Settings → Band on the web).</p>
        \(wrong ? "<p class=\"bad\">That code isn't right.</p>" : "")
        <input name="k" inputmode="numeric" autofocus autocomplete="off"><br><button>Follow along</button></form></body></html>
        """
    }

    static let viewer = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>StageCharts</title>
    <style>
    :root{--size:20px}
    body{margin:0;font-family:-apple-system,system-ui,Roboto,sans-serif;background:#fff;color:#111;font-size:var(--size)}
    body.dark{background:#000;color:#f2f2f2}
    #bar{position:sticky;top:0;z-index:2;display:flex;flex-wrap:wrap;gap:6px;align-items:center;padding:6px 10px;background:#f2f2f2;border-bottom:1px solid #ccc;font-size:15px}
    body.dark #bar{background:#1c1c1e;border-color:#333}
    #bar button,#bar select{font-size:15px;padding:5px 9px;border-radius:7px;border:1px solid #bbb;background:#fff;color:#111}
    body.dark #bar button,body.dark #bar select{background:#2c2c2e;color:#eee;border-color:#444}
    #bar .on{background:#3b82f6!important;color:#fff!important;border-color:#3b82f6!important}
    #status{margin-left:auto;font-size:13px;opacity:.75}
    #chart{padding:12px 18px 60vh}
    h1{font-size:1.6em;margin:.2em 0}.by{opacity:.7}.meta{font-weight:700;margin:.3em 0 1em}
    h2{font-size:1em;letter-spacing:.04em;margin:1.2em 0 .3em}h3{font-size:.9em;margin:.6em 0 .2em}
    section{margin-bottom:.6em}section.chorus{border-left:3px solid #999;padding-left:.6em}
    .l{line-height:1.35;margin:.15em 0 .15em 1em;white-space:pre-wrap}
    .l.c{white-space:normal}.w{display:inline-flex;flex-direction:column;vertical-align:bottom}
    .w b{color:#c2410c;font-weight:700;min-height:1.2em;padding-right:.35em}body.dark .w b{color:#fbbf24}
    .w i{font-style:normal;white-space:pre}
    .note{font-style:italic;opacity:.7;margin:.2em 0 .2em 1em}.gap{height:.5em}
    .pdf{width:100%;height:80vh;border:0}
    #set{display:none;padding:8px 18px;border-bottom:1px solid #ccc;font-size:16px}#set .now{font-weight:700;color:#3b82f6}
    </style></head><body>
    <div id="bar">
      <select id="capo" title="Capo">
        <option value="0">No capo</option><option value="1">Capo 1</option><option value="2">Capo 2</option><option value="3">Capo 3</option>
        <option value="4">Capo 4</option><option value="5">Capo 5</option><option value="6">Capo 6</option><option value="7">Capo 7</option>
      </select>
      <button id="smaller">A−</button><button id="bigger">A+</button>
      <button id="chords">Chords</button><button id="follow">Follow</button><button id="dark">Dark</button><button id="setbtn">Set</button>
      <span id="status">Connecting…</span>
    </div>
    <div id="set"></div>
    <div id="chart"><p>Waiting for the band leader…</p></div>
    <script>
    const ls = localStorage;
    const st = {capo: +(ls.scCapo||0), size: +(ls.scSize||20), chords: ls.scChords !== '0', follow: ls.scFollow !== '0', dark: ls.scDark === '1'};
    let rev = -1, lastScroll = 0, setOpen = false;
    const $ = id => document.getElementById(id);
    function save(){ ls.scCapo = st.capo; ls.scSize = st.size; ls.scChords = st.chords ? '1' : '0'; ls.scFollow = st.follow ? '1' : '0'; ls.scDark = st.dark ? '1' : '0'; }
    function paint(){
      document.documentElement.style.setProperty('--size', st.size + 'px');
      document.body.classList.toggle('dark', st.dark);
      $('chords').classList.toggle('on', st.chords); $('follow').classList.toggle('on', st.follow); $('dark').classList.toggle('on', st.dark);
      $('capo').value = st.capo;
    }
    function load(){
      fetch('/song?capo=' + st.capo + '&chords=' + (st.chords ? 1 : 0), {credentials: 'same-origin'})
        .then(r => r.text()).then(h => { $('chart').innerHTML = h; if (st.follow) go(lastScroll, false); });
      if (setOpen) loadSet();
    }
    function loadSet(){ fetch('/set', {credentials: 'same-origin'}).then(r => r.text()).then(h => { $('set').innerHTML = h; }); }
    function go(f, smooth){
      const max = document.documentElement.scrollHeight - innerHeight;
      if (max > 0) window.scrollTo({top: max * f, behavior: smooth ? 'smooth' : 'auto'});
    }
    $('capo').onchange = e => { st.capo = +e.target.value; save(); load(); };
    $('smaller').onclick = () => { st.size = Math.max(12, st.size - 2); save(); paint(); };
    $('bigger').onclick = () => { st.size = Math.min(48, st.size + 2); save(); paint(); };
    $('chords').onclick = () => { st.chords = !st.chords; save(); paint(); load(); };
    $('follow').onclick = () => { st.follow = !st.follow; save(); paint(); if (st.follow) go(lastScroll, true); };
    $('dark').onclick = () => { st.dark = !st.dark; save(); paint(); };
    $('setbtn').onclick = () => { setOpen = !setOpen; $('set').style.display = setOpen ? 'block' : 'none'; $('setbtn').classList.toggle('on', setOpen); if (setOpen) loadSet(); };
    paint();
    function connect(){
      const es = new EventSource('/events');
      es.onopen = () => { $('status').textContent = 'Following'; };
      es.onmessage = e => {
        const s = JSON.parse(e.data);
        $('status').textContent = (s.pos ? s.pos + ' · ' : '') + (s.title || 'Following');
        if (s.rev !== rev) { rev = s.rev; load(); }
        lastScroll = s.scroll || 0;
        if (st.follow) go(lastScroll, true);
      };
      es.onerror = () => { $('status').textContent = 'Reconnecting…'; };
    }
    connect();
    </script></body></html>
    """
}

// MARK: - Settings → Band on the web

@available(iOS 18, macOS 14, *)
struct WebViewerSettingsSections: View {
    @ObservedObject private var web = WebViewer.shared

    var body: some View {
        Section {
            Toggle("Let bandmates follow in a web browser", isOn: $web.enabled)
            if web.enabled {
                if let p = web.problem { Text(p).foregroundStyle(.red) }
                let urls = web.urls()
                if urls.isEmpty {
                    Text(web.port == nil ? "Starting…" : "This device isn't on a Wi-Fi or wired network.").foregroundStyle(.secondary)
                }
                ForEach(urls, id: \.self) { u in
                    VStack(alignment: .leading, spacing: 8) {
                        if let qr = Self.qr(u) {
                            Image(decorative: qr, scale: 1).interpolation(.none).resizable().frame(width: 180, height: 180)
                        }
                        Text(u).font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                LabeledContent("Code", value: web.code)
                LabeledContent("Following now", value: "\(web.viewers)")
                Button("New code (disconnects everyone)") { web.newCodeNow() }
            }
        } header: {
            Text("Band on the web")
        } footer: {
            Text("For bandmates without StageCharts — Android phones and tablets, Windows laptops, Chromebooks. On the same Wi-Fi, they scan the code above with their camera (or type the address) and see the song you're on, in the set's key, scrolling with yours. Each can choose a capo, text size, dark mode and chords or words only, and see the set list. They can't change anything. Only people with the code can see it; a new code disconnects everyone. On iPad and iPhone it works while StageCharts is on screen (or while the click, pad or a track is playing).")
        }
    }

    static func qr(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let img = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else { return nil }
        return CIContext().createCGImage(img, from: img.extent)
    }
}
