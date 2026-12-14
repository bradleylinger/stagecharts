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
    case turn(down: Bool)                        // page turn: followers turn a page of their own screen (1.6.3)
    case song(SetBundle.Song)                    // a library song (no set selected): send the chart itself
    case ping                                    // the leader is still there (every few seconds; 1.6.1 and later)
    case pong                                    // follower → leader: got your ping (1.6.2 and later)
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
    /// Leader: followers that are connected but haven't answered a ping for a while (not receiving).
    @Published private(set) var silentFollowers: Set<String> = []
    private var followerHeard: [String: Date] = [:]
    private var followerAnswers: Set<String> = []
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

    // Follower: what to do with the leader's set, song and scrolling (wired once by the app, not by a window:
    // a window can close, or there can be several, and the leader's changes must still land).
    var onSet: ((SetBundle) -> Void)?
    var onScroll: ((Double) -> Void)?
    var onTurn: ((_ down: Bool) -> Void)?
    var onSong: ((SetBundle.Song) -> Void)?
    /// Follower: the song the leader picked. Every window shows it (a window opened later picks it up too).
    struct LeaderSelection: Equatable { let position: Int?; let songID: String }
    @Published private(set) var leaderSelection: LeaderSelection?
    /// Leader: the last set (or library song) and selection sent, given to anyone who joins. Kept here, not read
    /// back from a window, so a device joining or rejoining gets what's actually on screen.
    private var lastSetOrSong: BandMessage?
    private var lastSelect: BandMessage?
    /// Follower: the leader we've invited and are waiting on (only one at a time, so this device never ends up
    /// joined to two leaders at once).
    private var inviting: (peer: MCPeerID, at: Date)?

    private static let serviceType = "stagecharts"     // Bonjour: _stagecharts._tcp / _udp
    private let me: MCPeerID
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var lastScrollSent = Date.distantPast
    private var pendingScroll: Double?
    private var settleScroll: DispatchWorkItem?
    private var turnUntil = Date.distantPast
    /// Follower: a page turn from the leader is animating here; positions sent around it are ignored.
    private var followerTurnUntil = Date.distantPast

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
        case .lead:
            if peers.isEmpty { return "Leading – waiting for band" }
            let lead = "Leading \(peers.count) device\(peers.count == 1 ? "" : "s")"
            return silentFollowers.isEmpty ? lead : lead + " · \(silentFollowers.count) not receiving"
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
        silentFollowers = []; followerHeard = [:]; followerAnswers = []
        leaderSelection = nil; inviting = nil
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

    /// What to do about a follower that stopped answering (Settings → Band on the leader).
    static let silentFollowerAdvice = "Still connected, but hasn't answered for over 12 seconds, so it isn't getting your song changes. On that device, check its network (turn off any VPN), then switch Band to Off and back to Follow."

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
            let now = Date()
            let silent = Set(peers.filter { p in
                answersPings(p) && now.timeIntervalSince(followerHeard[p] ?? now) > Self.silentAfter
            })
            if silent != silentFollowers { silentFollowers = silent }
        case .follow:
            let silent = leaderName.map { leaderPings($0) && Date().timeIntervalSince(lastHeard) > Self.silentAfter } ?? false
            if silent != leaderSilent { leaderSilent = silent }
        case .off: break
        }
    }

    /// Leaders from 1.6.1 on send pings; an older leader's silence means nothing.
    private func leaderPings(_ leader: String) -> Bool {
        leaderSentPing || Self.version(peerVersions[leader], atLeast: (1, 6, 1))
    }

    /// Followers from 1.6.2 on answer pings; an older follower's silence means nothing.
    private func answersPings(_ follower: String) -> Bool {
        followerAnswers.contains(follower) || Self.version(peerVersions[follower], atLeast: (1, 6, 2))
    }

    private static func version(_ s: String?, atLeast min: (Int, Int, Int)) -> Bool {
        guard let v = s?.split(separator: " ").first else { return false }
        let n = v.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return (n[0], n[1], n[2]) >= min
    }

    // MARK: Leader → followers

    func send(_ message: BandMessage, reliable: Bool = true) {
        switch message {
        case .set, .song: lastSetOrSong = message
        case .select: lastSelect = message; pendingScroll = nil; settleScroll?.cancel()   // the old song's position mustn't land on the new one
        default: break
        }
        guard role == .lead, let s = session, !s.connectedPeers.isEmpty,
              let data = try? JSONEncoder.setLists.encode(message) else { return }
        try? s.send(data, toPeers: s.connectedPeers, with: reliable ? .reliable : .unreliable)
    }

    /// Scroll updates are frequent: send at most ~12/second, always delivering the last position.
    func sendScroll(_ fraction: Double) {
        guard role == .lead, session?.connectedPeers.isEmpty == false else { return }
        // While a page turn animates here, followers are turning their own page: don't drag them along. The turn
        // can end a little later than planned (it starts a moment after it's sent), so keep holding until the chart
        // has been still briefly; otherwise its last step reaches followers and pulls them off their own page.
        guard Date() >= turnUntil else {
            pendingScroll = nil
            turnUntil = max(turnUntil, Date().addingTimeInterval(0.25))
            return
        }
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
        // Quick updates can be dropped; once scrolling settles, send where it ended up reliably.
        settleScroll?.cancel()
        let settle = DispatchWorkItem { [weak self] in
            guard let self, self.role == .lead, Date() >= self.turnUntil else { return }
            self.send(.scroll(f), reliable: true)
        }
        settleScroll = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: settle)
    }

    /// Leader: a page turn here. Followers turn a whole page of their own screen, animated.
    func sendTurn(down: Bool) {
        guard role == .lead, session?.connectedPeers.isEmpty == false else { return }
        turnUntil = Date().addingTimeInterval(PageTurn.current.duration + 0.3)
        pendingScroll = nil
        settleScroll?.cancel()
        send(.turn(down: down), reliable: true)
    }

    // MARK: Followers ← leader

    private func receive(_ data: Data, from peer: MCPeerID) {
        if role == .lead {
            // A follower answering a ping.
            guard case .pong? = try? JSONDecoder.setLists.decode(BandMessage.self, from: data) else { return }
            followerHeard[peer.displayName] = Date()
            followerAnswers.insert(peer.displayName)
            if silentFollowers.contains(peer.displayName) { silentFollowers.remove(peer.displayName) }
            return
        }
        guard role == .follow else { return }
        lastHeard = Date()
        if leaderSilent { leaderSilent = false }
        guard let message = try? JSONDecoder.setLists.decode(BandMessage.self, from: data) else { return }
        switch message {
        case .set(let bundle):
            onSet?(bundle)
            Self.log("set \(bundle.set.name) \(bundle.set.id) items \(bundle.set.items.count) songs \(bundle.songs.count)")
        case .select(let position, let songID):
            leaderSelection = LeaderSelection(position: position, songID: songID)
        // A position sent around a page turn would undo the page this device just turned on its own screen.
        case .scroll(let f): if followsScrolling, Date() >= followerTurnUntil { onScroll?(f) }
        case .turn(let down):
            if followsScrolling {
                followerTurnUntil = Date().addingTimeInterval(PageTurn.current.duration + 0.6)
                onTurn?(down)
            }
        case .song(let s): onSong?(s)
        case .ping:
            leaderSentPing = true
            answer(peer)
        case .pong: break
        }
    }

    /// Follower: tells the leader its ping arrived.
    private func answer(_ leader: MCPeerID) {
        #if DEBUG
        // Testing: -bandNoAnswerAfter N stops answering after N seconds (the leader should then flag this device).
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-bandNoAnswerAfter"), i + 1 < a.count, let n = Double(a[i + 1]),
           Date().timeIntervalSince(Self.started) > n { return }
        #endif
        guard let s = session, let data = try? JSONEncoder.setLists.encode(BandMessage.pong) else { return }
        try? s.send(data, toPeers: [leader], with: .unreliable)
    }

    private func peersChanged() {
        guard let s = session else { peers = []; return }
        peers = s.connectedPeers.map(\.displayName)
        if role == .lead {
            let now = Date()
            for p in peers where followerHeard[p] == nil { followerHeard[p] = now }   // a new follower gets the full wait
            for p in followerHeard.keys where !peers.contains(p) { followerHeard[p] = nil; followerAnswers.remove(p) }
            silentFollowers.formIntersection(peers)
        }
        if role == .follow {
            if leaderName != peers.first { lastHeard = Date(); leaderSentPing = false }   // a fresh connection gets the full wait
            leaderName = peers.first
            if leaderName != nil { inviting = nil }
            if leaderName == nil { leaderSilent = false }
        }
    }

    /// Follower: the leader dropped, or joining it failed. Look again, so any leader that's around is found anew.
    private func lookAgain() {
        guard role == .follow, session?.connectedPeers.isEmpty ?? true else { return }
        inviting = nil
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
    }

    /// Leader: back in the library, so someone joining shouldn't get the old set (the open song follows as .song).
    func leftSet() {
        if case .set? = lastSetOrSong { lastSetOrSong = nil }
    }

    /// Leader: what someone who just joined needs: the set (or library song), then the song that's open.
    private func joinMessages() -> [BandMessage] {
        [lastSetOrSong, lastSelect].compactMap { $0 }
    }

    /// Testing: -bandLog appends band events to Documents/band-log.txt.
    static func log(_ line: String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-bandLog") else { return }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("band-log.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: url, atomically: true, encoding: .utf8)
        #endif
    }
}

// MARK: - Delegates (called on background queues → hop to main)

extension BandSync: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            self.peersChanged()
            if state == .notConnected { self.lookAgain() }
            if state == .connected, self.role == .lead, let s = self.session {
                for m in self.joinMessages() {
                    if let data = try? JSONEncoder.setLists.encode(m) { try? s.send(data, toPeers: [peerID], with: .reliable) }
                }
            }
        }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.receive(data, from: peerID) }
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
        #if DEBUG
        // Testing: -bandLeader NAME joins only that leader (other leaders may be on the network).
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-bandLeader"), i + 1 < args.count, peerID.displayName != args[i + 1] { return }
        #endif
        let version = info?["version"]
        Task { @MainActor in
            guard self.role == .follow, let s = self.session, s.connectedPeers.isEmpty else { return }
            // One leader at a time: inviting a second would join both into one session (two leaders, mixed-up songs).
            if let i = self.inviting, Date().timeIntervalSince(i.at) < 16 { return }
            self.inviting = (peerID, Date())
            if let version { self.peerVersions[peerID.displayName] = version }
            browser.invitePeer(peerID, to: s, withContext: Self.appVersion.data(using: .utf8), timeout: 15)
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in self.peersChanged() }
    }
}

extension BandSync.LeaderSelection {
    /// What to select on this device: the set entry at the leader's position (or the first one with that song),
    /// else the song in the library.
    @MainActor func selectionID(in library: SongLibrary) -> String? {
        let setID = UUID(uuidString: UserDefaults.standard.string(forKey: "activeSetID") ?? "")
        let items = setID.flatMap { library.setList(id: $0)?.items } ?? []
        if let p = position, items.indices.contains(p - 1), items[p - 1].songID == songID {
            return "item:" + items[p - 1].id.uuidString
        }
        if let item = items.first(where: { $0.songID == songID }) { return "item:" + item.id.uuidString }
        return library.song(id: songID) != nil ? songID : nil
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
