import Foundation
import Network

/// Talks OSC over UDP to one console. Keeps the console's change feed alive (/xremote every 8 s), paces
/// bulk queries so the console doesn't drop them, and reports whether the console is answering.
public final class MixerClient: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case connecting
        case connected(model: String, name: String)
        case noReply
        case failed(String)
    }

    public let host: String
    public let family: MixerFamily
    public let port: UInt16

    /// Called on the client's queue with each packet's messages.
    public var onMessages: (@Sendable ([OSCMessage]) -> Void)?
    public var onStatus: (@Sendable (Status) -> Void)?

    private let queue = DispatchQueue(label: "StageCharts.MixerClient")
    private var connection: NWConnection?
    private var timer: DispatchSourceTimer?
    private var startedAt = Date()
    private var lastReply: Date?
    private var status: Status = .connecting
    private var outbox: [OSCMessage] = []
    private var draining = false
    private var meters = false
    private var openedAt = Date()
    /// The connection failed or stopped receiving: open a new one on the next tick.
    private var broken = false

    public init(host: String, family: MixerFamily, port: UInt16? = nil) {
        self.host = host
        self.family = family
        self.port = port ?? family.port
    }

    deinit { connection?.cancel(); timer?.cancel() }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            startedAt = Date()
            lastReply = nil
            open()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 2, repeating: 2)
            var tick = 0
            t.setEventHandler { [weak self] in
                guard let self else { return }
                tick += 1
                let now = Date()
                let silentFor = now.timeIntervalSince(self.lastReply ?? self.startedAt)
                if silentFor > 6 { self.set(.noReply) }
                // No answer for a while, or the network dropped the connection (Wi-Fi lost, a new address, back
                // from the background): open a new one, every 10 s until the console answers again.
                if self.broken || (silentFor > 10 && now.timeIntervalSince(self.openedAt) > 10) {
                    self.open()
                    return
                }
                // Keep-alive every 8 s (the console stops sending changes after 10 s), sooner while silent.
                if tick % 4 == 0 || silentFor > 6 {
                    var m = [MixerAddresses.keepAlive]
                    if self.meters { m.append(MixerAddresses(self.family).meterSubscription) }
                    if silentFor > 6 { m.append(MixerAddresses.info) }
                    self.sendNow(m)
                }
            }
            t.resume()
            timer = t
        }
    }

    /// A new UDP connection to the console (on the client's queue). Asks who it is and for its changes.
    private func open() {
        connection?.cancel()
        broken = false
        openedAt = Date()
        guard let p = NWEndpoint.Port(rawValue: port) else { set(.failed("Bad port")); return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.connection === c else { return }
            switch state {
            case .ready:
                self.sendNow([MixerAddresses.info, MixerAddresses.keepAlive])
                if self.meters { self.sendNow([MixerAddresses(self.family).meterSubscription]) }
            case .failed(let e):
                self.set(.failed(e.localizedDescription))
                self.broken = true
            case .waiting(let e):
                self.set(.failed(e.localizedDescription))
            default: break
            }
        }
        c.start(queue: queue)
        receive(on: c)
        if draining == false, !outbox.isEmpty { drain() }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            connection?.cancel(); connection = nil
            outbox.removeAll()
            draining = false
        }
    }

    /// Ask for input meters (renewed with the keep-alive).
    public func setMeters(_ on: Bool) {
        queue.async { [self] in
            meters = on
            if on { sendNow([MixerAddresses(family).meterSubscription]) }
        }
    }

    /// Sends straight away (control changes).
    public func send(_ m: OSCMessage) { queue.async { [self] in sendNow([m]) } }

    /// Sends a batch of queries a few at a time; the consoles drop packets that arrive in a burst.
    public func query(_ ms: [OSCMessage]) {
        queue.async { [self] in
            outbox += ms
            if !draining { drain() }
        }
    }

    private func drain() {
        guard !outbox.isEmpty, connection != nil else { draining = false; return }
        draining = true
        let n = min(12, outbox.count)
        sendNow(Array(outbox.prefix(n)))
        outbox.removeFirst(n)
        queue.asyncAfter(deadline: .now() + .milliseconds(6)) { [weak self] in self?.drain() }
    }

    private func sendNow(_ ms: [OSCMessage]) {
        guard let c = connection else { return }
        for m in ms { c.send(content: m.encoded(), completion: .idempotent) }
    }

    private func receive(on c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.connection === c else { return }
            if let data, !data.isEmpty {
                let ms = OSCMessage.decode(data)
                if !ms.isEmpty {
                    self.lastReply = Date()
                    if let info = ms.first(where: { $0.address == "/xinfo" || $0.address == "/info" }) {
                        let s = info.arguments.compactMap(\.stringValue)
                        // /xinfo: ip, name, model, version.  /info: version, name, model, version.
                        self.set(.connected(model: s.count > 2 ? s[2] : "", name: s.count > 1 ? s[1] : ""))
                    } else if case .noReply = self.status { self.set(.connected(model: "", name: "")) }
                    else if case .connecting = self.status { self.set(.connected(model: "", name: "")) }
                    self.onMessages?(ms)
                }
            }
            if error == nil { self.receive(on: c) } else { self.broken = true }
        }
    }

    private func set(_ s: Status) {
        // A plain "answering again" doesn't overwrite the model and name we already know.
        if case .connected(let m, _) = s, m.isEmpty, case .connected = status { return }
        guard s != status else { return }
        status = s
        onStatus?(s)
    }
}

/// Finds consoles on the local network: broadcasts /xinfo on both ports and collects the answers.
/// iOS needs the multicast networking entitlement for this.
public enum MixerDiscovery {
    public struct Found: Hashable, Sendable, Identifiable {
        public var host: String
        public var name: String
        public var model: String
        public var family: MixerFamily
        public var id: String { host + ":" + family.rawValue }
    }

    public static func search(timeout: TimeInterval = 1.5) async -> [Found] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: searchBlocking(timeout: timeout)) }
        }
    }

    private static func searchBlocking(timeout: TimeInterval) -> [Found] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let packet = [UInt8](MixerAddresses.info.encoded())
        var targets: Set<UInt32> = [INADDR_BROADCAST]
        var ifs: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifs) == 0, let first = ifs {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let i = p {
                let flags = Int32(i.pointee.ifa_flags)
                if flags & IFF_BROADCAST != 0, flags & IFF_UP != 0,
                   let a = i.pointee.ifa_dstaddr, a.pointee.sa_family == UInt8(AF_INET) {
                    a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { targets.insert($0.pointee.sin_addr.s_addr) }
                }
                p = i.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        for t in targets {
            for port in MixerFamily.allCases.map(\.port) {
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                addr.sin_addr.s_addr = t == INADDR_BROADCAST ? INADDR_BROADCAST : t
                _ = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var found: [String: Found] = [:]
        let deadline = Date().addingTimeInterval(timeout)
        var buf = [UInt8](repeating: 0, count: 1500)
        while Date() < deadline {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            for m in OSCMessage.decode(Data(buf[0..<n])) where m.address == "/xinfo" {
                let s = m.arguments.compactMap(\.stringValue)
                guard s.count >= 3 else { continue }
                let port = UInt16(bigEndian: from.sin_port)
                let family = MixerFamily(model: s[2]) ?? (port == MixerFamily.xair.port ? .xair : .x32)
                // A console can answer more than one broadcast: key on the address it reports.
                let host = String(cString: inet_ntoa(from.sin_addr))
                let key = (s[0].isEmpty ? host : s[0]) + family.rawValue
                if found[key] == nil || host != "127.0.0.1" {
                    found[key] = Found(host: host, name: s[1], model: s[2], family: family)
                }
            }
        }
        return found.values.sorted { $0.name < $1.name }
    }
}
