import Foundation
import MultipeerConnectivity
#if os(iOS)
import UIKit
#endif

/// What the leader sends to followers.
enum BandMessage: Codable {
    case set(SetBundle)                          // the set list and its charts (sent on join and on changes)
    case select(position: Int?, songID: String)  // song changed (position in set, or a library song)
    case scroll(Double)                          // 0...1 of the chart
    case song(SetBundle.Song)                    // a library song (no set selected): send the chart itself
    case ping                                    // the leader is still there (every few seconds; 1.6.1 and later)
}

/// Band follow mode over the local network (Wi-Fi / peer-to-peer) using MultipeerConnectivity.
/// One iPad leads; followers mirror its set list, song changes and scrolling.
@MainActor
final class BandSync: NSObject, ObservableObject {
    enum Role: String, CaseIterable, Identifiable {
        case off, lead, follow
        var id: String { rawValue }
        var title: String {
            switch self { case .off: return "Off"; case .lead: return "Lead"; case .follow: return "Follow" }
        }
    }

    @Published var role: Role = .off { didSet { if role != oldValue { restart() } } }
    @Published private(set) var peers: [String] = []
    @Published private(set) var leaderName: String?
    /// App versions of the other devices, by device name (followers send theirs when joining; the leader advertises its own).
    @Published private(set) var peerVersions: [String: String] = [:]
    /// Follower: connected, but nothing has come from the leader lately (its pings stopped), so song changes
    /// probably aren't arriving either, e.g. a VPN on this device is in the way.
    @Published private(set) var leaderSilent = false
    private var lastHeard = Date()
    private var leaderSentPing = false
    private var heartbeat: Task<Void, Never>?
    private static let pingEvery: UInt64 = 3_000_000_000
    private static let silentAfter: TimeInterval = 12
    private static let started = Date()
    /// "1.0.14 (72)" – this device's StageCharts version.
    static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
    /// " · 1.0.14 (72)", or a warning when it differs from this device.
    func versionNote(for peer: String) -> String {
        guard let v = peerVersions[peer] else { return "" }
        return v == Self.appVersion ? " · \(v)" : " · \(v) (this device: \(Self.appVersion))"
    }
    /// Follower: also follow the leader's scrolling (off = scroll yourself; songs still follow).
    @Published var followsScrolling: Bool = UserDefaults.standard.object(forKey: "followScrolling") as? Bool ?? true {
        didSet { UserDefaults.standard.set(followsScrolling, forKey: "followScrolling") }
    }

    // Follower callbacks (wired by ContentView)
    var onSet: ((SetBundle) -> Void)?
    var onSelect: ((Int?, String) -> Void)?
    var onScroll: ((Double) -> Void)?
    var onSong: ((SetBundle.Song) -> Void)?
    /// Leader: current state to send to someone who just joined.
    var snapshot: (() -> [BandMessage])?

    private static let serviceType = "stagecharts"     // Bonjour: _stagecharts._tcp / _udp
    private let me: MCPeerID
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var lastScrollSent = Date.distantPast
    private var pendingScroll: Double?

    override init() {
        #if os(iOS)
        let name = UIDevice.current.name
        #else
        let name = Host.current().localizedName ?? "Mac"
        #endif
        me = MCPeerID(displayName: String(name.prefix(60)))
        super.init()
        role = Role(rawValue: UserDefaults.standard.string(forKey: "bandRole") ?? "") ?? .off
        restart()
    }

    var statusText: String {
        switch role {
        case .off: return "Off"
        case .lead: return peers.isEmpty ? "Leading – waiting for band" : "Leading \(peers.count) device\(peers.count == 1 ? "" : "s")"
        case .follow:
            guard let leader = leaderName else { return "Looking for a leader…" }
            if leaderSilent { return "\(leader): not hearing from it" }
            return "Following \(leader)" + versionNote(for: leader)
        }
    }

    private func restart() {
        UserDefaults.standard.set(role.rawValue, forKey: "bandRole")
        advertiser?.stopAdvertisingPeer(); advertiser = nil
        browser?.stopBrowsingForPeers(); browser = nil
        session?.disconnect(); session = nil
        peers = []; leaderName = nil; leaderSilent = false
        heartbeat?.cancel(); heartbeat = nil
        guard role != .off else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.pingEvery)
                self?.beat()
            }
        }

        let s = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        session = s
        switch role {
        case .lead:
            let a = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["role": "lead", "version": Self.appVersion], serviceType: Self.serviceType)
            a.delegate = self
            a.startAdvertisingPeer()
            advertiser = a
        case .follow:
            let b = MCNearbyServiceBrowser(peer: me, serviceType: Self.serviceType)
            b.delegate = self
            b.startBrowsingForPeers()
            browser = b
        case .off: break
        }
    }

    /// What to do when the leader has gone quiet (Settings → Band).
    static let silentAdvice = "Connected to the leader, but nothing has arrived from it for over 12 seconds, so its song changes won't either. Check this device's network: a VPN on it often blocks this. Then switch to Off and back to Follow."

    /// Leader: tells followers it's still there. Follower: notices when the leader has gone quiet.
    private func beat() {
        switch role {
        case .lead:
            #if DEBUG
            // Testing: -bandQuietAfter N stops the pings after N seconds (a follower should then warn).
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-bandQuietAfter"), i + 1 < a.count, let n = Double(a[i + 1]),
               Date().timeIntervalSince(Self.started) > n { return }
            #endif
            send(.ping, reliable: false)
        case .follow:
            let silent = leaderName.map { leaderPings($0) && Date().timeIntervalSince(lastHeard) > Self.silentAfter } ?? false
            if silent != leaderSilent { leaderSilent = silent }
        case .off: break
        }
    }

    /// Leaders from 1.6.1 on send pings; an older leader's silence means nothing.
    private func leaderPings(_ leader: String) -> Bool {
        if leaderSentPing { return true }
        guard let v = peerVersions[leader]?.split(separator: " ").first else { return false }
        let n = v.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return (n[0], n[1], n[2]) >= (1, 6, 1)
    }

    // MARK: Leader → followers

    func send(_ message: BandMessage, reliable: Bool = true) {
        guard role == .lead, let s = session, !s.connectedPeers.isEmpty,
              let data = try? JSONEncoder.setLists.encode(message) else { return }
        try? s.send(data, toPeers: s.connectedPeers, with: reliable ? .reliable : .unreliable)
    }

    /// Scroll updates are frequent: send at most ~12/second, always delivering the last position.
    func sendScroll(_ fraction: Double) {
        guard role == .lead, session?.connectedPeers.isEmpty == false else { return }
        pendingScroll = fraction
        let wait = 0.08 - Date().timeIntervalSince(lastScrollSent)
        if wait <= 0 { flushScroll() }
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.flushScroll() }
        }
    }

    private func flushScroll() {
        guard let f = pendingScroll else { return }
        pendingScroll = nil
        lastScrollSent = Date()
        send(.scroll(f), reliable: false)
    }

    // MARK: Followers ← leader

    private func receive(_ data: Data) {
        guard role == .follow else { return }
        lastHeard = Date()
        if leaderSilent { leaderSilent = false }
        guard let message = try? JSONDecoder.setLists.decode(BandMessage.self, from: data) else { return }
        switch message {
        case .set(let bundle): onSet?(bundle)
        case .select(let position, let songID): onSelect?(position, songID)
        case .scroll(let f): if followsScrolling { onScroll?(f) }
        case .song(let s): onSong?(s)
        case .ping: leaderSentPing = true
        }
    }

    private func peersChanged() {
        guard let s = session else { peers = []; return }
        peers = s.connectedPeers.map(\.displayName)
        if role == .follow {
            if leaderName != peers.first { lastHeard = Date(); leaderSentPing = false }   // a fresh connection gets the full wait
            leaderName = peers.first
            if leaderName == nil { leaderSilent = false }
        }
    }
}

// MARK: - Delegates (called on background queues → hop to main)

extension BandSync: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            self.peersChanged()
            if state == .connected, self.role == .lead, let msgs = self.snapshot?(),
               let s = self.session {
                for m in msgs {
                    if let data = try? JSONEncoder.setLists.encode(m) { try? s.send(data, toPeers: [peerID], with: .reliable) }
                }
            }
        }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.receive(data) }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension BandSync: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let version = context.flatMap { String(data: $0, encoding: .utf8) }
        Task { @MainActor in
            if let version { self.peerVersions[peerID.displayName] = version }
            invitationHandler(self.role == .lead, self.session)      // leader accepts band members
        }
    }
}

extension BandSync: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        guard info?["role"] == "lead" else { return }
        let version = info?["version"]
        Task { @MainActor in
            guard self.role == .follow, let s = self.session, s.connectedPeers.isEmpty else { return }
            if let version { self.peerVersions[peerID.displayName] = version }
            browser.invitePeer(peerID, to: s, withContext: Self.appVersion.data(using: .utf8), timeout: 15)
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in self.peersChanged() }
    }
}

/// Capo chosen on a following device. The leader's key comes through, but its capo doesn't:
/// each band member sets their own, kept on that device only (not synced, not overwritten by the leader).
enum FollowerCapo {
    static let storageKey = "followerCapos"
    static func all(_ raw: String) -> [String: Int] {
        (try? JSONDecoder().decode([String: Int].self, from: Data(raw.utf8))) ?? [:]
    }
    static func capo(for songID: String, in raw: String) -> Int { all(raw)[songID] ?? 0 }
    static func setting(_ v: Int, for songID: String, in raw: String) -> String {
        var d = all(raw)
        d[songID] = v == 0 ? nil : v
        return String(data: (try? JSONEncoder().encode(d)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }
}
