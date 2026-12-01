import Foundation
import CoreMIDI
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Lets the iPad join a computer's network MIDI session itself (instead of the computer connecting it in
/// Audio MIDI Setup), remember it, and join it again whenever StageCharts opens or comes back.
/// On the Mac, Audio MIDI Setup owns the network session, so this is iPad-only.
final class NetworkJoiner: NSObject, ObservableObject {
    /// A session someone is sharing on this network (found by Bonjour).
    struct Found: Identifiable, Hashable {
        let name: String
        let service: NetService
        var id: String { name }
    }
    /// The session the iPad joins on its own.
    struct Remembered: Codable, Equatable {
        var name: String            // Bonjour name, e.g. "Session 1" on the Mac (shown in Audio MIDI Setup as the Mac's name)
        var address: String?        // last address it resolved to (used when Bonjour can't find it)
        var port: Int?
    }

    @Published private(set) var found: [Found] = []
    @Published private(set) var connectedNames: [String] = []
    @Published private(set) var message: String?
    @Published private(set) var joining: String?
    @Published var remembered: Remembered? = UserDefaults.standard.data(forKey: "networkJoin.remembered")
        .flatMap { try? JSONDecoder().decode(Remembered.self, from: $0) } {
        didSet { UserDefaults.standard.set(remembered.flatMap { try? JSONEncoder().encode($0) }, forKey: "networkJoin.remembered") }
    }
    @Published var autoJoin: Bool = UserDefaults.standard.object(forKey: "networkJoin.auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoJoin, forKey: "networkJoin.auto"); if autoJoin { rejoinIfNeeded() } }
    }

    static var isAvailable: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]
    private var resolving: NetService?
    private var timer: Timer?
    private var lastAttempt = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    /// Starts browsing and the rejoin checks. Call once, after the network session is enabled.
    func start() {
        guard Self.isAvailable, timer == nil else { return }
        browser.delegate = self
        browser.searchForServices(ofType: "_apple-midi._udp.", inDomain: "local.")
        refresh()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSNotification.Name(MIDINetworkNotificationSessionDidChange), object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        #if os(iOS)
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restartBrowsing(); self?.rejoinIfNeeded(force: true)
        })
        #endif
        // Every 15 s: if the remembered session dropped (Wi-Fi blip, Mac restarted), join it again.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh(); self?.rejoinIfNeeded() }
    }

    private func restartBrowsing() {
        browser.stop()
        services = [:]; found = []
        browser.searchForServices(ofType: "_apple-midi._udp.", inDomain: "local.")
    }

    /// Sessions this device is connected to right now.
    func refresh() {
        let names = MIDINetworkSession.default().connections().map { $0.host.name }.sorted()
        if names != connectedNames { connectedNames = names }
    }

    func isConnected(_ name: String) -> Bool { connectedNames.contains(name) }

    /// Joins a session found on the network and remembers it.
    func join(_ f: Found) {
        message = nil
        joining = f.name
        resolving = f.service
        f.service.delegate = self
        f.service.resolve(withTimeout: 8)
    }

    /// Joins by address (when the computer isn't listed, e.g. on another subnet).
    func join(address: String, port: Int, name: String? = nil) {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        let label = (name?.isEmpty == false ? name! : a)
        let host = MIDINetworkHost(name: label, address: a, port: port)
        connect(host, remember: Remembered(name: label, address: a, port: port))
    }

    func leave(_ name: String) {
        let session = MIDINetworkSession.default()
        for c in session.connections() where c.host.name == name { session.removeConnection(c) }
        if remembered?.name == name { remembered = nil }
        refresh()
    }

    func forget() { remembered = nil }

    private func connect(_ host: MIDINetworkHost, remember: Remembered) {
        let session = MIDINetworkSession.default()
        session.isEnabled = true
        if session.connections().contains(where: { $0.host.name == host.name }) {
            remembered = remember; joining = nil; refresh(); return
        }
        let ok = session.addConnection(MIDINetworkConnection(host: host))
        joining = nil
        if ok {
            remembered = remember
            message = nil
        } else {
            message = "Couldn't join “\(remember.name)”. On the computer, set Audio MIDI Setup → MIDI Network Setup → “Who may connect to me” to Anyone."
        }
        refresh()
    }

    /// Joins the remembered session if it isn't connected: by Bonjour when it's listed, otherwise by its last address.
    func rejoinIfNeeded(force: Bool = false) {
        guard Self.isAvailable, autoJoin, let r = remembered, !isConnected(r.name), joining == nil else { return }
        if !force && Date().timeIntervalSince(lastAttempt) < 14 { return }
        lastAttempt = Date()
        if let f = found.first(where: { $0.name == r.name }) {
            join(f)
        } else if let a = r.address, let p = r.port {
            let session = MIDINetworkSession.default()
            session.isEnabled = true
            _ = session.addConnection(MIDINetworkConnection(host: MIDINetworkHost(name: r.name, address: a, port: p)))
            refresh()
        }
    }

    private func ownName() -> String { MIDINetworkSession.default().networkName }
}

extension NetworkJoiner: NetServiceBrowserDelegate, NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        if service.name != ownName() { services[service.name] = service }
        if !moreComing { publish() }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services[service.name] = nil
        if !moreComing { publish() }
    }
    private func publish() {
        found = services.values.map { Found(name: $0.name, service: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        rejoinIfNeeded(force: true)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender == resolving else { return }
        resolving = nil
        let address = Self.ipv4(sender.addresses ?? [])
        let host = MIDINetworkHost(name: sender.name, netService: sender)
        connect(host, remember: Remembered(name: sender.name, address: address, port: sender.port > 0 ? sender.port : nil))
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard sender == resolving else { return }
        resolving = nil
        joining = nil
        message = "Couldn't reach “\(sender.name)”. Check that this iPad is on the same Wi-Fi as the computer."
    }

    /// The first non-loopback IPv4 address in a resolved service's address list (fallback for joining without Bonjour).
    static func ipv4(_ datas: [Data]) -> String? {
        for d in datas {
            let s: String? = d.withUnsafeBytes { raw in
                guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self), sa.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
                var addr = raw.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                return inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)).map { _ in String(cString: buf) }
            }
            if let s, !s.hasPrefix("127.") { return s }
        }
        return nil
    }
}

/// Settings → MIDI ports & routes: join a computer's network session from the iPad.
struct NetworkJoinSection: View {
    @ObservedObject var joiner: NetworkJoiner
    @State private var address = ""
    @State private var port = "5004"

    var body: some View {
        Section {
            if joiner.found.isEmpty {
                Text("Looking for computers sharing a network session…").foregroundStyle(.secondary)
            }
            ForEach(joiner.found) { f in
                HStack {
                    VStack(alignment: .leading) {
                        Text(f.name)
                        if joiner.remembered?.name == f.name {
                            Text(joiner.autoJoin ? "Remembered · joins automatically" : "Remembered").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if joiner.isConnected(f.name) {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                        Button("Leave") { joiner.leave(f.name) }.buttonStyle(.borderless)
                    } else if joiner.joining == f.name {
                        ProgressView()
                    } else {
                        Button("Join") { joiner.join(f) }.buttonStyle(.borderless)
                    }
                }
            }
            // Connected by address, or remembered but not listed right now.
            ForEach(joiner.connectedNames.filter { n in !joiner.found.contains(where: { $0.name == n }) }, id: \.self) { n in
                HStack {
                    Text(n)
                    Spacer()
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Leave") { joiner.leave(n) }.buttonStyle(.borderless)
                }
            }
            if let r = joiner.remembered, !joiner.isConnected(r.name), !joiner.found.contains(where: { $0.name == r.name }) {
                HStack {
                    VStack(alignment: .leading) {
                        Text(r.name)
                        Text("Remembered · not found on this network" + (r.address.map { " (last at \($0))" } ?? "")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Forget") { joiner.forget() }.buttonStyle(.borderless)
                }
            }
            Toggle("Join the remembered computer automatically", isOn: $joiner.autoJoin)
            DisclosureGroup("Join by address") {
                TextField("Computer's IP address", text: $address)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                TextField("Port", text: $port)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                Button("Join") { joiner.join(address: address, port: Int(port) ?? 5004) }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let m = joiner.message {
                Text(m).font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("Join a computer's network session")
        } footer: {
            Text("Tap Join next to the computer running Ableton or Playback. StageCharts remembers it and joins again whenever it opens, comes back to the front, or the connection drops. On the computer, Audio MIDI Setup → MIDI Network Setup → Session 1 must be on, with “Who may connect to me” set to Anyone. If the computer isn't listed (different network or subnet), use Join by address with the IP shown in its Network settings; the port is 5004 unless you changed it.")
        }
        .onAppear { joiner.refresh() }
    }
}
