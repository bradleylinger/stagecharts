import Foundation
import Network

/// One session with an ATEM switcher over UDP: the hello, acknowledging everything the switcher sends (in order),
/// resending what it hasn't acknowledged, and starting over when it goes quiet.
public final class ATEMClient: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case connecting
        case connected
        case noReply
        case failed(String)
    }

    public let host: String
    public let port: UInt16

    /// Called on the client's queue, at most every 50 ms, with the switcher's state.
    public var onState: (@Sendable (ATEMState) -> Void)?
    public var onStatus: (@Sendable (Status) -> Void)?

    private let queue: DispatchQueue
    private var connection: NWConnection?
    private var timer: DispatchSourceTimer?
    private var stopped = true

    private var state = ATEMState()
    private var stateDirty = false
    private var status: Status = .connecting

    private var established = false
    private var session: UInt16 = 0
    private var nextID = 1
    private var lastRemoteID = 0
    private var outOfOrder: [Int: [UInt8]] = [:]
    private var inFlight: [(id: Int, bytes: [UInt8], sent: Date, resent: Int)] = []
    private var lastHeard = Date()
    private var helloSentAt = Date.distantPast
    private var attempts = 0

    /// `host` may end in ":port" (tests run stand-in switchers on other ports).
    public init(host: String) {
        let parts = host.split(separator: ":")
        if parts.count == 2, let p = UInt16(parts[1]) {
            self.host = String(parts[0]); self.port = p
        } else {
            self.host = host; self.port = ATEMPacket.port
        }
        queue = DispatchQueue(label: "StageCharts.ATEMClient.\(host)")
    }

    deinit { connection?.cancel(); timer?.cancel() }

    public func start() {
        queue.async { [self] in
            guard stopped else { return }
            stopped = false
            attempts = 0
            restart()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.async { [self] in
            stopped = true
            timer?.cancel(); timer = nil
            connection?.cancel(); connection = nil
            established = false
            inFlight.removeAll()
        }
    }

    /// Sends commands now; dropped while not connected (the caller sees that from the status).
    public func send(_ commands: [ATEMCommand]) {
        queue.async { [self] in
            guard established, let c = connection else { return }
            for payload in ATEMCommand.payloads(commands) {
                let id = nextID
                nextID = (nextID + 1) % ATEMPacket.idLimit
                let bytes = ATEMPacket(flags: .ackRequest, session: session, packetID: UInt16(id), payload: payload).encoded()
                c.send(content: Data(bytes), completion: .idempotent)
                inFlight.append((id, bytes, Date(), 0))
            }
        }
    }

    // MARK: Session

    private func restart() {
        connection?.cancel()
        established = false
        session = 0
        nextID = 1
        lastRemoteID = 0
        outOfOrder.removeAll()
        inFlight.removeAll()
        state = ATEMState()
        stateDirty = true
        guard let p = NWEndpoint.Port(rawValue: port) else { set(.failed("Bad port")); return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c, self.connection === c else { return }
            switch s {
            case .ready: self.sendHello()
            case .failed(let e), .waiting(let e): self.set(.failed(e.localizedDescription))
            default: break
            }
        }
        c.start(queue: queue)
        receive(on: c)
        helloSentAt = Date()
        lastHeard = Date()
        if status != .noReply { set(.connecting) }
    }

    private func sendHello() {
        helloSentAt = Date()
        connection?.send(content: Data(ATEMPacket.hello), completion: .idempotent)
    }

    private func tick() {
        guard !stopped else { return }
        let now = Date()
        if established {
            if now.timeIntervalSince(lastHeard) > 5 {
                set(.noReply)
                attempts = 0
                restart()
                return
            }
            // Resend anything not acknowledged within 60 ms, and everything after it.
            if let late = inFlight.first(where: { now.timeIntervalSince($0.sent) > 0.06 }) {
                if late.resent < 10 { resend(from: late.id) } else { restart(); return }
            }
        } else {
            // No answer to the hello: try again, backing off to every 10 s.
            let wait = min(pow(2, Double(attempts)), 10)
            if now.timeIntervalSince(helloSentAt) > wait {
                attempts += 1
                if attempts >= 3 { set(.noReply) }
                restart()
            }
        }
        if stateDirty {
            stateDirty = false
            onState?(state)
        }
    }

    private func resend(from id: Int) {
        guard let start = inFlight.firstIndex(where: { $0.id == id }) else { restart(); return }
        let now = Date()
        for i in start..<inFlight.count where inFlight[i].id == id || !ATEMPacket.isCovered(ack: id, id: inFlight[i].id) {
            inFlight[i].sent = now
            inFlight[i].resent += 1
            connection?.send(content: Data(inFlight[i].bytes), completion: .idempotent)
        }
    }

    private func receive(on c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.connection === c else { return }
            if let data, !data.isEmpty, let p = ATEMPacket([UInt8](data)) { self.handle(p) }
            if error == nil { self.receive(on: c) }
        }
    }

    private func handle(_ p: ATEMPacket) {
        lastHeard = Date()
        session = p.session
        let remoteID = Int(p.packetID)

        if p.flags.contains(.newSession) {
            established = true
            attempts = 0
            lastRemoteID = remoteID
            outOfOrder.removeAll()
            ack(remoteID)
            set(.connected)
            return
        }
        guard established else { return }

        if p.flags.contains(.retransmitRequest) { resend(from: Int(p.resendFrom)) }

        if p.flags.contains(.ackRequest), remoteID < ATEMPacket.idLimit {
            let distance = (remoteID - lastRemoteID + ATEMPacket.idLimit) % ATEMPacket.idLimit
            if distance == 1 {
                lastRemoteID = remoteID
                process(p.payload)
                var next = (lastRemoteID + 1) % ATEMPacket.idLimit
                while let payload = outOfOrder.removeValue(forKey: next) {
                    lastRemoteID = next
                    process(payload)
                    next = (next + 1) % ATEMPacket.idLimit
                }
                ack(lastRemoteID)
            } else if distance > 1 && distance <= 256 {
                outOfOrder[remoteID] = p.payload        // the switcher resends the gap
            } else {
                ack(lastRemoteID)                       // a repeat of one already handled
            }
        }

        if p.flags.contains(.ackReply) {
            let acked = Int(p.ackID)
            inFlight.removeAll { ATEMPacket.isCovered(ack: acked, id: $0.id) }
        }
    }

    private func process(_ payload: [UInt8]) {
        for c in ATEMCommand.parse(payload) where state.apply(c) { stateDirty = true }
    }

    private func ack(_ id: Int) {
        let bytes = ATEMPacket(flags: .ackReply, session: session, ackID: UInt16(id)).encoded()
        connection?.send(content: Data(bytes), completion: .idempotent)
    }

    private func set(_ s: Status) {
        guard s != status else { return }
        status = s
        onStatus?(s)
    }
}

/// Finds ATEM switchers on this device's networks by sending the session hello to every address on each
/// local subnet (up to /22) and keeping those that answer, then asking each for its name.
public enum ATEMDiscovery {
    public struct Found: Hashable, Sendable, Identifiable {
        public var host: String
        public var product: String
        public var id: String { host }
    }

    public static func search(timeout: TimeInterval = 1.5) async -> [Found] {
        let hosts = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: probe(timeout: timeout)) }
        }
        return await withTaskGroup(of: Found.self) { group in
            for h in hosts { group.addTask { Found(host: h, product: await productName(h)) } }
            var out: [Found] = []
            for await f in group { out.append(f) }
            return out.sorted { $0.host.compare($1.host, options: .numeric) == .orderedAscending }
        }
    }

    /// Opens a short session to read the switcher's model name.
    private static func productName(_ host: String) async -> String {
        let client = ATEMClient(host: host)
        let name: String = await withCheckedContinuation { cont in
            let once = Once()
            client.onState = { s in if !s.productName.isEmpty, once.take() { cont.resume(returning: s.productName) } }
            client.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if once.take() { cont.resume(returning: "ATEM switcher") } }
        }
        client.stop()
        return name
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    private static func probe(timeout: TimeInterval) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var targets: [UInt32] = []          // host byte order
        var ifs: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifs) == 0, let first = ifs {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let i = p {
                let flags = Int32(i.pointee.ifa_flags)
                if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                   let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), let m = i.pointee.ifa_netmask {
                    let addr = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                    let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                    let size = ~mask
                    if size > 1 && size <= 1023 {
                        let net = addr & mask
                        for h in 1..<size { targets.append(net | h) }
                    }
                }
                p = i.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        for t in Set(targets) {
            var sa = sockaddr_in()
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = ATEMPacket.port.bigEndian
            sa.sin_addr.s_addr = t.bigEndian
            _ = withUnsafePointer(to: &sa) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, ATEMPacket.hello, ATEMPacket.hello.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var found: Set<String> = []
        let deadline = Date().addingTimeInterval(timeout)
        var buf = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0, let p = ATEMPacket(Array(buf[0..<n])), p.flags.contains(.newSession) else { continue }
            found.insert(String(cString: inet_ntoa(from.sin_addr)))
        }
        return Array(found)
    }
}
