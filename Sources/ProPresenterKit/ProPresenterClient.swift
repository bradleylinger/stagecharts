import Foundation

/// A connection to one ProPresenter: works out how to talk to it (7.9+ API, or the Remote connection as 7 or 6),
/// keeps up with what's on screen, runs commands, and reconnects by itself. Use it from the main thread; its
/// callbacks arrive there.
public final class ProPresenterClient {
    public enum State: Equatable {
        case connecting
        case connected(PPFlavor, version: String)
        case failed(String)
        case stopped
    }

    public var onState: ((State) -> Void)?
    public var onStatus: ((PPStatus) -> Void)?
    public var onItems: ((_ looks: [PPItem], _ macros: [PPItem]) -> Void)?
    /// Each command as sent ("GET /v1/trigger/next", or the Remote message), for the activity log and tests.
    public var onSent: ((String) -> Void)?
    /// Every Remote message received (for diagnosing what a real ProPresenter says).
    public var onReceived: ((String) -> Void)?

    public private(set) var state: State = .stopped { didSet { if state != oldValue { onState?(state) } } }
    public private(set) var status = PPStatus() { didSet { if status != oldValue { onStatus?(status) } } }
    public private(set) var looks: [PPItem] = []
    public private(set) var macros: [PPItem] = []

    public let host: String
    public let port: Int
    private let password: String
    private let flavor: PPFlavor

    private var socket: WebSocketClient?
    private var remoteProtocol = 701
    /// Seen to be ProPresenter 6 (with "Work it out"): later reconnects skip the 7 attempt.
    private var foundSix = false
    private var firstRefusal: String?
    private var session: URLSession?
    private var stream: URLSessionDataTask?
    private var streamBuffer = Data()
    private let streamDelegate = StreamDelegate()
    private var running = false
    private var generation = 0
    private var retryDelay: TimeInterval = 2
    /// Remote: answers being waited for, and the presentation the last slide change was in.
    private var pendingLibrary: [([PPItem]) -> Void] = []
    private var pendingDetails: [String: [(PPPresentation?) -> Void]] = [:]
    private var triggerPath: String?

    public init(host: String, port: Int, password: String, flavor: PPFlavor) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.password = password
        self.flavor = flavor
    }

    public func start() {
        guard !running else { return }
        running = true
        connect()
    }

    public func stop() {
        running = false
        generation += 1
        teardown()
        state = .stopped
    }

    public var isConnected: Bool { if case .connected = state { return true }; return false }

    public var connectedFlavor: PPFlavor? { if case .connected(let f, _) = state { return f }; return nil }

    /// Sends `c`. False when it can't go: not connected, or this version can't do it (looks and macros need 7;
    /// a look or macro this ProPresenter doesn't have).
    @discardableResult
    public func perform(_ c: PPCommand) -> Bool {
        switch connectedFlavor {
        case .api:
            let reqs = PPAPI.requests(for: c, looks: looks, macros: macros)
            for r in reqs { send(r) { _, _ in } }
            return !reqs.isEmpty
        case .remote6, .remote7:
            let msgs = PPRemote.messages(for: c, pro7: connectedFlavor == .remote7, looks: looks, macros: macros)
            for m in msgs { socket?.send(m); onSent?(m) }
            return !msgs.isEmpty
        default:
            return false
        }
    }

    // MARK: Connecting

    private func connect() {
        guard running else { return }
        generation += 1
        teardown()
        state = .connecting
        switch flavor {
        case .auto, .api:
            let g = generation
            send(PPAPI.version, timeout: 3) { [weak self] data, code in
                guard let self, self.running, g == self.generation else { return }
                if code == 200, let data, let v = PPAPI.versionText(data) {
                    self.startAPI(version: v)
                } else if self.flavor == .api {
                    self.fail(code == 404 ? "Network is off in ProPresenter (Settings → Network)" : "No answer from ProPresenter at \(self.host):\(self.port)")
                } else {
                    // Once it's shown itself to be a 6, go straight to 6's protocol (it's slow with extra connections).
                    self.remoteProtocol = self.foundSix ? 600 : 701
                    self.startRemote()
                }
            }
        case .remote7:
            remoteProtocol = 701
            startRemote()
        case .remote6:
            remoteProtocol = 600
            startRemote()
        }
    }

    private func teardown() {
        let library = pendingLibrary, details = pendingDetails
        pendingLibrary = []; pendingDetails = [:]
        library.forEach { $0([]) }
        details.values.flatMap { $0 }.forEach { $0(nil) }
        socket?.onEvent = nil
        socket?.close()
        socket = nil
        stream?.cancel()
        stream = nil
        session?.invalidateAndCancel()
        session = nil
        streamBuffer = Data()
    }

    private func fail(_ why: String) {
        teardown()
        state = .failed(why)
        status = PPStatus()
        guard running else { return }
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self, self.running, g == self.generation else { return }
            self.connect()
        }
        retryDelay = min(retryDelay * 1.5, 15)
    }

    // MARK: Finding and showing presentations (StageCharts leading)

    /// Every presentation ProPresenter has (libraries, and playlists for ones that only live there, like Planning
    /// Center's): id (UUID; the file for the Remote connection) and name. Empty if it can't say.
    public func loadPresentations(done: @escaping ([PPItem]) -> Void) {
        switch connectedFlavor {
        case .api:
            let g = generation
            var found: [PPItem] = []
            var waiting = 2
            func finish() {
                waiting -= 1
                guard waiting == 0, g == generation else { return }
                var seen = Set<String>()
                done(found.filter { seen.insert($0.id).inserted })
            }
            func each(_ list: PPAPI.Request, ids: @escaping (Data) -> [String], item: @escaping (String) -> PPAPI.Request,
                      items: @escaping (Data) -> [PPItem]) {
                send(list) { [weak self] d, code in
                    guard let self, code == 200, let d else { finish(); return }
                    let all = ids(d)
                    guard !all.isEmpty else { finish(); return }
                    var left = all.count
                    for id in all {
                        self.send(item(id)) { d, code in
                            if code == 200, let d { found += items(d) }
                            left -= 1
                            if left == 0 { finish() }
                        }
                    }
                }
            }
            each(PPAPI.libraries, ids: PPAPI.libraryIDs, item: PPAPI.library, items: PPAPI.libraryItems)
            each(PPAPI.playlists, ids: PPAPI.playlistIDs, item: PPAPI.playlist, items: PPAPI.playlistItems)
        case .remote6, .remote7:
            pendingLibrary.append(done)
            if pendingLibrary.count == 1 { socket?.send(PPRemote.libraryRequest) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.pendingLibrary.isEmpty else { return }
                let waiting = self.pendingLibrary
                self.pendingLibrary = []
                waiting.forEach { $0([]) }
            }
        default:
            done([])
        }
    }

    /// Presentation `id`'s sections and slides (nil if it can't say).
    public func details(of id: String, done: @escaping (PPPresentation?) -> Void) {
        switch connectedFlavor {
        case .api:
            send(PPAPI.details(id)) { d, code in
                done(code == 200 ? d.flatMap { try? JSONSerialization.jsonObject(with: $0) }.flatMap(PPAPI.presentation) : nil)
            }
        case .remote6, .remote7:
            pendingDetails[id, default: []].append(done)
            socket?.send(PPRemote.presentationRequest(path: id))
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let waiting = self?.pendingDetails.removeValue(forKey: id) else { return }
                waiting.forEach { $0(nil) }
            }
        default:
            done(nil)
        }
    }

    /// Puts slide `index` (in the arrangement) of presentation `id` on screen.
    public func show(presentation id: String, slide index: Int) {
        switch connectedFlavor {
        case .api:
            send(PPAPI.show(id, slide: index)) { _, _ in }
        case .remote6, .remote7:
            let m = PPRemote.show(path: id, slide: index)
            socket?.send(m)
            onSent?(m)
        default:
            break
        }
    }

    /// Selects presentation `id` in ProPresenter, ready, without changing what's on screen (7.9 and later; the
    /// Remote connection has no way to, so it waits for the first section).
    public func ready(presentation id: String) {
        if connectedFlavor == .api { send(PPAPI.focus(id)) { _, _ in } }
    }

    private func connected(_ f: PPFlavor, _ version: String) {
        retryDelay = 2
        state = .connected(f, version: version)
    }

    // MARK: ProPresenter 7.9+ API

    private var baseURL: URL? { URL(string: "http://\(host):\(port)") }

    private func startAPI(version: String) {
        connected(.api, version)
        let g = generation
        send(PPAPI.looks) { [weak self] d, code in
            guard let self, g == self.generation, code == 200, let d else { return }
            self.looks = PPAPI.items(d); self.onItems?(self.looks, self.macros)
        }
        send(PPAPI.macros) { [weak self] d, code in
            guard let self, g == self.generation, code == 200, let d else { return }
            self.macros = PPAPI.items(d); self.onItems?(self.looks, self.macros)
        }
        send(PPAPI.currentPresentation) { [weak self] d, code in
            guard let self, g == self.generation, code == 200, let d,
                  let obj = try? JSONSerialization.jsonObject(with: d) else { return }
            if let p = PPAPI.presentation(obj) { self.status.presentation = p }
        }
        openStream()
    }

    /// The status stream: ProPresenter keeps the response open and writes a line each time something changes.
    private func openStream() {
        guard let base = baseURL, let url = URL(string: PPAPI.statusStream.path, relativeTo: base) else { return }
        let g = generation
        streamDelegate.onData = { [weak self] d in
            guard let self, g == self.generation else { return }
            self.streamBuffer.append(d)
            let (objects, rest) = PPAPI.splitStream(self.streamBuffer)
            self.streamBuffer = rest
            for o in objects { if let u = PPAPI.update(o) { self.apply(u) } }
        }
        streamDelegate.onEnd = { [weak self] error in
            guard let self, g == self.generation, self.running else { return }
            self.fail(error.map { "Lost ProPresenter (\($0.localizedDescription))" } ?? "ProPresenter closed the connection")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60 * 60 * 24      // the stream stays open; silence isn't a failure
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        let s = URLSession(configuration: config, delegate: streamDelegate, delegateQueue: .main)
        session = s
        var req = URLRequest(url: url)
        req.httpMethod = PPAPI.statusStream.method
        req.httpBody = PPAPI.statusStream.body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let t = s.dataTask(with: req)
        stream = t
        t.resume()
    }

    private func apply(_ u: PPAPI.Update) {
        switch u {
        case .presentation(let p):
            status.presentation = p
        case .slideIndex(let i, let id):
            status.slideIndex = i
            if let id, id != status.presentation?.id { refreshPresentation() }
        case .slideText(let current, let next):
            status.currentText = current
            status.nextText = next
        }
    }

    private func refreshPresentation() {
        let g = generation
        send(PPAPI.currentPresentation) { [weak self] d, code in
            guard let self, g == self.generation, code == 200, let d, let obj = try? JSONSerialization.jsonObject(with: d) else { return }
            self.status.presentation = PPAPI.presentation(obj)
        }
    }

    private func send(_ r: PPAPI.Request, timeout: TimeInterval = 5, done: @escaping (Data?, Int?) -> Void) {
        guard let base = baseURL, let url = URL(string: r.path, relativeTo: base) else { done(nil, nil); return }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = r.method
        if let b = r.body { req.httpBody = b; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if r.path.hasPrefix("/v1/trigger") || r.path.contains("/clear/") || r.path.hasPrefix("/v1/stage") || r.path.hasSuffix("/trigger") || r.path.hasSuffix("/focus") {
            onSent?("\(r.method) \(r.path)")
        }
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let code = (resp as? HTTPURLResponse)?.statusCode
            DispatchQueue.main.async { done(data, code) }
        }.resume()
    }

    // MARK: Remote connection (ProPresenter 6, and 7 before the API)

    private func startRemote() {
        let ws = WebSocketClient(host: host, port: UInt16(clamping: port), path: "/remote")
        socket = ws
        let g = generation
        ws.onEvent = { [weak self] e in
            guard let self, g == self.generation else { return }
            switch e {
            case .open:
                ws.send(PPRemote.authenticate(protocol: self.remoteProtocol, password: self.password))
            case .text(let t):
                self.onReceived?(t)
                if let ev = PPRemote.parse(t) { self.handle(ev, ws) }
            case .closed(let why):
                if self.isConnected || self.state == .connecting {
                    self.fail(why.map { "ProPresenter: \($0)" } ?? "No answer from ProPresenter at \(self.host):\(self.port)")
                }
            }
        }
        ws.connect()
    }

    private func handle(_ e: PPRemote.Event, _ ws: WebSocketClient) {
        switch e {
        case .authenticated(let ok, let error, let version):
            if ok, remoteProtocol >= 700, version == nil, flavor == .auto {
                // ProPresenter 6 accepts 7's protocol too (seen with 6.5.3), but only 7 says its version: talk to it
                // as the 6 it is.
                foundSix = true
                remoteProtocol = 600
                socket?.onEvent = nil
                socket?.close()
                startRemote()
            } else if ok {
                let f: PPFlavor = remoteProtocol >= 700 ? .remote7 : .remote6
                connected(f, version.map { "ProPresenter \($0)" } ?? (f == .remote6 ? "ProPresenter 6" : "ProPresenter 7"))
                ws.send(PPRemote.presentationCurrent)
                ws.send(PPRemote.slideIndexRequest)
                if f == .remote7 { ws.send(PPRemote.looksRequest); ws.send(PPRemote.macrosRequest) }
            } else if flavor == .auto, remoteProtocol == 701, !(error ?? "").localizedCaseInsensitiveContains("password") {
                // Not 7's protocol: try again as 6. (6.5.3 takes 701 and checks the password; an older 6 may not.)
                firstRefusal = error
                remoteProtocol = 600
                socket?.onEvent = nil
                socket?.close()
                startRemote()
            } else {
                running = false             // a wrong password won't fix itself: don't keep knocking
                teardown()
                // Refused as 6 too, for being out of date: it's a 7 that turned down 701 for another reason.
                let why = (error ?? "").localizedCaseInsensitiveContains("protocol") ? (firstRefusal ?? error) : error
                state = .failed(why.map { "ProPresenter said: \($0)" } ?? "ProPresenter refused the password (Settings → Network → Remote)")
            }
        case .presentation(let p):
            // An answer to details(of:) comes back like what's on screen (7.4.2 calls both presentationCurrent):
            // only the one for the slide showing is status.
            if let waiting = pendingDetails.removeValue(forKey: p.id) {
                waiting.forEach { $0(p) }
                if p.id != triggerPath, status.presentation != nil { break }
            }
            status.presentation = p
        case .slideIndex(let i, let path):
            status.slideIndex = i
            status.currentText = nil
            if let path, !path.isEmpty { triggerPath = path }
            if let path, !path.isEmpty, path != status.presentation?.id { ws.send(PPRemote.presentationRequest(path: path)) }
        case .library(let paths):
            let items = paths.map { PPItem(id: $0, name: PPRemote.name(ofPath: $0)) }
            let waiting = pendingLibrary
            pendingLibrary = []
            waiting.forEach { $0(items) }
        case .looks(let l):
            looks = l; onItems?(looks, macros)
        case .macros(let m):
            macros = m; onItems?(looks, macros)
        case .other:
            break
        }
    }
}

/// Feeds the status stream's bytes to the client as they arrive.
private final class StreamDelegate: NSObject, URLSessionDataDelegate {
    var onData: ((Data) -> Void)?
    var onEnd: ((Error?) -> Void)?

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { onData?(data) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if (error as? URLError)?.code == .cancelled { return }
        onEnd?(error)
    }
}
