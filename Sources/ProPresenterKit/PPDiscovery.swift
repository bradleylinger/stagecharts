import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Finds ProPresenter computers on this device's local networks by asking every address (up to a /22) on the
/// remote-control port. ProPresenter 7 answers GET /version with its computer's name, which tells one computer
/// from another; ProPresenter 6 has no such page, so any answer on the port counts as "something there".
public enum PPDiscovery {
    public struct Found: Hashable, Sendable {
        public var host: String
        /// The computer's name (ProPresenter 7), nil when it didn't say.
        public var computerName: String?
    }

    public static func search(port: Int, timeout: TimeInterval = 1.2) async -> [Found] {
        let hosts = localHosts()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return await withTaskGroup(of: Found?.self) { group in
            for h in hosts {
                group.addTask {
                    guard let url = URL(string: "http://\(h):\(port)/version") else { return nil }
                    guard let (data, response) = try? await session.data(from: url) else { return nil }
                    let ok = (response as? HTTPURLResponse)?.statusCode == 200
                    return Found(host: h, computerName: ok ? computerName(data) : nil)
                }
            }
            var out: [Found] = []
            for await f in group { if let f { out.append(f) } }
            return out
        }
    }

    /// The computer's name from GET /version ({"name": …}).
    public static func computerName(_ data: Data) -> String? {
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Every other address on this device's IPv4 networks (each up to 1,022 addresses).
    static func localHosts() -> [String] {
        var out: Set<String> = []
        var ifs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifs) == 0, let first = ifs else { return [] }
        defer { freeifaddrs(first) }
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
                    for h in 1..<size where net | h != addr {
                        let v = net | h
                        out.insert("\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)")
                    }
                }
            }
            p = i.pointee.ifa_next
        }
        return Array(out)
    }
}
