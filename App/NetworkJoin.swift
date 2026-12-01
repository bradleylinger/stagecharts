import Foundation
import CoreMIDI
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Joins other devices' network MIDI sessions, remembers them, and joins them again whenever StageCharts opens,
/// comes back, or the connection drops.
/// iPad: uses the app's own network session (MIDINetworkSession).
/// Mac: Audio MIDI Setup's "Session 1" lives in the system's network MIDI driver, so StageCharts edits that
/// session's participant list directly (the same list Audio MIDI Setup shows and edits).
final class NetworkJoiner: NSObject, ObservableObject {
    /// A session someone is sharing on this network (found by Bonjour).
    struct Found: Identifiable, Hashable {
        let name: String
        let service: NetService
        var id: String { name }
    }
    /// A session this device joins on its own.
    struct Remembered: Codable, Equatable {
        var name: String            // Bonjour name of the other device's session
        var address: String?        // last address it resolved to (used when Bonjour can't find it)
        var port: Int?
    }

    @Published private(set) var found: [Found] = []
    @Published private(set) var connectedNames: [String] = []
    @Published private(set) var message: String?
    @Published private(set) var joining: String?
    @Published private(set) var sessionMissing = false
    @Published var remembered: [Remembered] = NetworkJoiner.loadRemembered() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(remembered), forKey: "networkJoin.rememberedList") }
    }
    @Published var autoJoin: Bool = UserDefaults.standard.object(forKey: "networkJoin.auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoJoin, forKey: "networkJoin.auto"); if autoJoin { rejoinIfNeeded(force: true) } }
    }

    static var isAvailable: Bool { true }

    private static func loadRemembered() -> [Remembered] {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "networkJoin.rememberedList"), let list = try? JSONDecoder().decode([Remembered].self, from: data) { return list }
        // 1.3.0 stored a single session.
        if let data = d.data(forKey: "networkJoin.remembered"), let one = try? JSONDecoder().decode(Remembered.self, from: data) { return [one] }
        return []
    }

    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]
    private var resolving: [String: NetService] = [:]
    private var timer: Timer?
    private var lastAttempt: [String: Date] = [:]
    private var observers: [NSObjectProtocol] = []

    /// Starts browsing and the rejoin checks. Call once, after MIDI is set up.
    func start() {
        guard timer == nil else { return }
        browser.delegate = self
        browser.searchForServices(ofType: "_apple-midi._udp.", inDomain: "local.")
        refresh()
        let nc = NotificationCenter.default
        #if os(iOS)
        observers.append(nc.addObserver(forName: NSNotification.Name(MIDINetworkNotificationSessionDidChange), object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restartBrowsing(); self?.rejoinIfNeeded(force: true)
        })
        #endif
        // Every 15 s: if a remembered session dropped (Wi-Fi blip, computer restarted), join it again.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh(); self?.rejoinIfNeeded() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.rejoinIfNeeded(force: true) }
    }

    private func restartBrowsing() {
        browser.stop()
        services = [:]; found = []
        browser.searchForServices(ofType: "_apple-midi._udp.", inDomain: "local.")
    }

    /// Sessions this device is connected to right now.
    func refresh() {
        let names = Backend.peerNames()?.sorted()
        let missing = names == nil
        if missing != sessionMissing { sessionMissing = missing }
        if (names ?? []) != connectedNames { connectedNames = names ?? [] }
    }

    func isConnected(_ name: String) -> Bool { connectedNames.contains(name) }
    func isRemembered(_ name: String) -> Bool { remembered.contains { $0.name == name } }

    /// Joins a session found on the network and remembers it.
    func join(_ f: Found) {
        message = nil
        joining = f.name
        resolve(f.service)
    }

    private func resolve(_ service: NetService) {
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 8)
    }

    /// Joins by address (when the other device isn't listed, e.g. on another subnet).
    func join(address: String, port: Int, name: String? = nil) {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        let label = (name?.isEmpty == false ? name! : a)
        connect(Remembered(name: label, address: a, port: port), service: nil)
    }

    func leave(_ name: String) {
        Backend.remove(name)
        forget(name)
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh() }
    }

    func forget(_ name: String) { remembered.removeAll { $0.name == name } }

    private func remember(_ r: Remembered) {
        if let i = remembered.firstIndex(where: { $0.name == r.name }) { remembered[i] = r } else { remembered.append(r) }
    }

    private func connect(_ r: Remembered, service: NetService?) {
        joining = nil
        if isConnected(r.name) { remember(r); return }
        if Backend.add(r, service: service) {
            remember(r)
            message = nil
        } else if Backend.peerNames() == nil {
            message = Backend.missingSessionHelp
        } else {
            message = "Couldn't join “\(r.name)”. On that device, make sure its network session is on and “Who may connect to me” is set to Anyone."
        }
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh() }
    }

    /// Joins each remembered session that isn't connected: by Bonjour when it's listed, otherwise by its last address.
    func rejoinIfNeeded(force: Bool = false) {
        guard autoJoin else { return }
        refresh()
        guard !sessionMissing else { return }
        for r in remembered where !isConnected(r.name) && joining != r.name && resolving[r.name] == nil {
            if !force, let last = lastAttempt[r.name], Date().timeIntervalSince(last) < 14 { continue }
            lastAttempt[r.name] = Date()
            if let f = found.first(where: { $0.name == r.name }) {
                resolve(f.service)
            } else if r.address != nil, r.port != nil {
                _ = Backend.add(r, service: nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh() }
    }
}

extension NetworkJoiner: NetServiceBrowserDelegate, NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        if service.name != Backend.ownName() { services[service.name] = service }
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
        guard resolving[sender.name] != nil else { return }
        resolving[sender.name] = nil
        let address = Self.address(sender.addresses ?? [])
        connect(Remembered(name: sender.name, address: address, port: sender.port > 0 ? sender.port : nil), service: sender)
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard resolving[sender.name] != nil else { return }
        resolving[sender.name] = nil
        if joining == sender.name {
            joining = nil
            message = "Couldn't reach “\(sender.name)”. Check that this device is on the same network."
        }
    }

    /// A resolved service's address: the first non-loopback IPv4, else a non-loopback IPv6 in brackets.
    static func address(_ datas: [Data]) -> String? {
        var v6: String?
        for d in datas {
            let s: (String, Bool)? = d.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
                let fam = base.assumingMemoryBound(to: sockaddr.self).pointee.sa_family
                if fam == sa_family_t(AF_INET) {
                    var addr = base.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    return inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)).map { _ in (String(cString: buf), true) }
                }
                if fam == sa_family_t(AF_INET6) {
                    var addr = base.assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    return inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN)).map { _ in (String(cString: buf), false) }
                }
                return nil
            }
            guard let (str, isV4) = s else { continue }
            if isV4, !str.hasPrefix("127.") { return str }
            if !isV4, str != "::1", v6 == nil { v6 = str }
        }
        return v6
    }
}

// MARK: - Platform backends

#if os(iOS)
private enum Backend {
    static let missingSessionHelp = "This iPad's network MIDI session is off."
    static func ownName() -> String { MIDINetworkSession.default().networkName }
    static func peerNames() -> [String]? { MIDINetworkSession.default().connections().map { $0.host.name } }
    static func add(_ r: NetworkJoiner.Remembered, service: NetService?) -> Bool {
        let session = MIDINetworkSession.default()
        session.isEnabled = true
        let host: MIDINetworkHost
        if let service { host = MIDINetworkHost(name: r.name, netService: service) }
        else if let a = r.address, let p = r.port { host = MIDINetworkHost(name: r.name, address: a, port: p) }
        else { return false }
        return session.addConnection(MIDINetworkConnection(host: host))
    }
    static func remove(_ name: String) {
        let session = MIDINetworkSession.default()
        for c in session.connections() where c.host.name == name { session.removeConnection(c) }
    }
}
#else
/// Audio MIDI Setup's network session: the "apple.midirtp.session" dictionary on the RTP driver's entity.
private enum Backend {
    static let missingSessionHelp = "Turn on Session 1 in Audio MIDI Setup → Window → Show MIDI Network Setup, then try again."
    static let key = "apple.midirtp.session" as CFString

    static func entity() -> MIDIEntityRef? {
        for i in 0..<MIDIGetNumberOfDevices() {
            let d = MIDIGetDevice(i)
            for j in 0..<MIDIDeviceGetNumberOfEntities(d) {
                let e = MIDIDeviceGetEntity(d, j)
                var v: Unmanaged<CFDictionary>?
                if MIDIObjectGetDictionaryProperty(e, key, &v) == noErr { v?.release(); return e }
            }
        }
        return nil
    }
    static func session() -> (MIDIEntityRef, [String: Any])? {
        guard let e = entity() else { return nil }
        var v: Unmanaged<CFDictionary>?
        guard MIDIObjectGetDictionaryProperty(e, key, &v) == noErr, let d = v?.takeRetainedValue() as? [String: Any] else { return nil }
        return (e, d)
    }
    static func peers(_ d: [String: Any]) -> [[String: Any]] { d["peers"] as? [[String: Any]] ?? [] }

    static func ownName() -> String { session()?.1["dns-sd-name"] as? String ?? Host.current().localizedName ?? "" }
    static func peerNames() -> [String]? { session().map { peers($0.1).compactMap { $0["name"] as? String } } }

    static func add(_ r: NetworkJoiner.Remembered, service: NetService?) -> Bool {
        guard var (e, d) = session(), let a = r.address, let p = r.port else { return false }
        var list = peers(d)
        if list.contains(where: { ($0["name"] as? String) == r.name }) { return true }
        list.append(["name": r.name, "address": a.contains(":") ? "[\(a)]:\(p)" : "\(a):\(p)"])
        d["peers"] = list
        return MIDIObjectSetDictionaryProperty(e, key, d as CFDictionary) == noErr
    }
    static func remove(_ name: String) {
        guard var (e, d) = session() else { return }
        d["peers"] = peers(d).filter { ($0["name"] as? String) != name }
        MIDIObjectSetDictionaryProperty(e, key, d as CFDictionary)
    }
}
#endif

/// Settings → MIDI ports & routes: join a computer's network session from the iPad.
struct NetworkJoinSection: View {
    @ObservedObject var joiner: NetworkJoiner
    @State private var address = ""
    @State private var port = "5004"

    #if os(iOS)
    private let footer = "Tap Join next to the computer running Ableton or Playback. StageCharts remembers it and joins again whenever it opens, comes back to the front, or the connection drops. On the computer, Audio MIDI Setup → MIDI Network Setup → Session 1 must be on, with “Who may connect to me” set to Anyone. If the computer isn't listed (different network or subnet), use Join by address with the IP shown in its Network settings; the port is 5004 unless you changed it."
    #else
    private let footer = "Joins devices to this Mac's Session 1 (the same list as Audio MIDI Setup → MIDI Network Setup → Participants). Tap Join next to Playback's computer or an iPad; StageCharts remembers it and joins it again at launch or whenever the connection drops. Something you connected in Audio MIDI Setup shows here too: tap Remember to have it rejoined automatically. If a device isn't listed (different network or subnet), use Join by address; the port is usually 5004."
    #endif

    /// Everything to show: found on the network, connected, or remembered.
    private var names: [String] {
        var out = joiner.found.map(\.name)
        for n in joiner.connectedNames + joiner.remembered.map(\.name) where !out.contains(n) { out.append(n) }
        return out
    }

    var body: some View {
        Section {
            if joiner.sessionMissing {
                Text("Session 1 isn't on. Turn it on in Audio MIDI Setup → Window → Show MIDI Network Setup.").foregroundStyle(.orange)
            } else if names.isEmpty {
                Text("Looking for devices sharing a network session…").foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { n in row(n) }
            Toggle("Join remembered devices automatically", isOn: $joiner.autoJoin)
            DisclosureGroup("Join by address") {
                TextField("IP address", text: $address)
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
            Text("Join network sessions")
        } footer: {
            Text(footer)
        }
        .onAppear { joiner.refresh() }
    }

    @ViewBuilder private func row(_ n: String) -> some View {
        let f = joiner.found.first { $0.name == n }
        let connected = joiner.isConnected(n), remembered = joiner.isRemembered(n)
        let last = joiner.remembered.first { $0.name == n }?.address
        HStack {
            VStack(alignment: .leading) {
                Text(n)
                if remembered {
                    Text((joiner.autoJoin ? "Remembered · joins automatically" : "Remembered")
                         + (f == nil && !connected ? " · not found on this network" + (last.map { " (last at \($0))" } ?? "") : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if connected {
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                if !remembered, let f { Button("Remember") { joiner.join(f) }.buttonStyle(.borderless) }
                Button("Leave") { joiner.leave(n) }.buttonStyle(.borderless)
            } else if joiner.joining == n {
                ProgressView().controlSize(.small)
            } else {
                if let f { Button("Join") { joiner.join(f) }.buttonStyle(.borderless) }
                if remembered { Button("Forget") { joiner.forget(n) }.buttonStyle(.borderless) }
            }
        }
    }
}
