import Foundation
import Network

/// WebSocket frames (RFC 6455): what a client sends (masked) and reads (unmasked from a server).
public enum WebSocketFrame {
    public enum Opcode: UInt8 { case continuation = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10 }

    /// A client frame: FIN set, masked with `mask` (random per frame).
    public static func encode(_ payload: Data, opcode: Opcode, mask: [UInt8]) -> Data {
        var out = Data([0x80 | opcode.rawValue])
        let n = payload.count
        if n < 126 {
            out.append(0x80 | UInt8(n))
        } else if n <= 0xFFFF {
            out.append(0x80 | 126)
            out.append(contentsOf: [UInt8(n >> 8), UInt8(n & 0xFF)])
        } else {
            out.append(0x80 | 127)
            out.append(contentsOf: (0..<8).reversed().map { UInt8((UInt64(n) >> (UInt64($0) * 8)) & 0xFF) })
        }
        out.append(contentsOf: mask)
        out.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        return out
    }

    /// The first whole frame at the start of `buffer`, and how many bytes it took; nil until it has all arrived.
    public static func decode(_ buffer: Data) -> (fin: Bool, opcode: UInt8, payload: Data, length: Int)? {
        let b = [UInt8](buffer.prefix(14))
        guard b.count >= 2 else { return nil }
        let fin = b[0] & 0x80 != 0
        let opcode = b[0] & 0x0F
        let masked = b[1] & 0x80 != 0
        var len = UInt64(b[1] & 0x7F)
        var p = 2
        if len == 126 {
            guard b.count >= 4 else { return nil }
            len = UInt64(b[2]) << 8 | UInt64(b[3]); p = 4
        } else if len == 127 {
            guard b.count >= 10 else { return nil }
            len = (2..<10).reduce(0) { $0 << 8 | UInt64(b[$1]) }; p = 10
        }
        var mask: [UInt8] = []
        if masked {
            guard b.count >= p + 4 else { return nil }
            mask = Array(b[p..<p + 4]); p += 4
        }
        guard len < 64 << 20, buffer.count >= p + Int(len) else { return nil }      // 64 MB: more is a broken stream
        let start = buffer.startIndex + p
        var payload = buffer.subdata(in: start ..< start + Int(len))
        if masked { payload = Data(payload.enumerated().map { $0.element ^ mask[$0.offset % 4] }) }
        return (fin, opcode, payload, p + Int(len))
    }

    /// The Sec-WebSocket-Accept a server must answer `key` with.
    public static func accept(for key: String) -> String {
        Data(SHA1.hash(Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }
}

/// A text WebSocket client over a plain TCP connection. Written out rather than using URLSession or Network's
/// WebSocket support because ProPresenter 7's Remote port only accepts the handshake headers spelled exactly
/// "Sec-WebSocket-Key" / "Sec-WebSocket-Version", which this sends as written.
public final class WebSocketClient {
    public enum Event { case open, text(String), closed(String?) }

    public var onEvent: ((Event) -> Void)?

    private let host: String
    private let port: UInt16
    private let path: String
    private let queue: DispatchQueue
    private var connection: NWConnection?
    private var buffer = Data()
    private var open = false
    private var key = ""
    private var fragments = Data()
    private var closed = false

    /// Events arrive on `queue`.
    public init(host: String, port: UInt16, path: String, queue: DispatchQueue = .main) {
        self.host = host; self.port = port; self.path = path; self.queue = queue
    }

    public func connect(timeout: TimeInterval = 5) {
        guard let p = NWEndpoint.Port(rawValue: port) else { finish("bad port"); return }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout)
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: nil, tcp: tcp))
        connection = c
        c.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready: self.handshake()
            case .failed(let e): self.finish(e.localizedDescription)
            case .waiting(let e): self.finish(e.localizedDescription)
            case .cancelled: self.finish(nil)
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !self.open, !self.closed else { return }
            self.finish("no answer")
        }
    }

    public func send(_ text: String) {
        guard open, let c = connection else { return }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        c.send(content: WebSocketFrame.encode(Data(text.utf8), opcode: .text, mask: mask), completion: .contentProcessed { _ in })
    }

    public func close() {
        guard !closed else { return }
        if open, let c = connection {
            c.send(content: WebSocketFrame.encode(Data([0x03, 0xE8]), opcode: .close, mask: [1, 2, 3, 4]),
                   completion: .contentProcessed { _ in c.cancel() })
        } else {
            connection?.cancel()
        }
        finish(nil)
    }

    private func handshake() {
        key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let request = "GET \(path) HTTP/1.1\r\n"
            + "Host: \(host):\(port)\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\n"
            + "Sec-WebSocket-Version: 13\r\n\r\n"
        connection?.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
        receive()
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(data); self.process() }
            if let error { self.finish(error.localizedDescription); return }
            if done { self.finish("closed by ProPresenter"); return }
            self.receive()
        }
    }

    private func process() {
        if !open {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) ?? ""
            buffer.removeSubrange(buffer.startIndex..<end.upperBound)
            guard head.hasPrefix("HTTP/1.1 101") || head.hasPrefix("HTTP/1.0 101") else {
                finish("refused the connection (" + (head.components(separatedBy: "\r\n").first ?? "") + ")")
                return
            }
            open = true
            onEvent?(.open)
        }
        while let f = WebSocketFrame.decode(buffer) {
            buffer.removeSubrange(buffer.startIndex ..< buffer.startIndex + f.length)
            switch f.opcode {
            case 0, 1:
                fragments.append(f.payload)
                if f.fin {
                    let text = String(data: fragments, encoding: .utf8) ?? ""
                    fragments = Data()
                    onEvent?(.text(text))
                }
            case 8:
                finish("closed by ProPresenter"); return
            case 9:
                let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
                connection?.send(content: WebSocketFrame.encode(f.payload, opcode: .pong, mask: mask), completion: .contentProcessed { _ in })
            default:
                break
            }
        }
    }

    private func finish(_ why: String?) {
        guard !closed else { return }
        closed = true
        open = false
        connection?.cancel()
        onEvent?(.closed(why))
    }
}

/// SHA-1, for the WebSocket handshake only (Foundation has none, and CryptoKit's lives in "Insecure").
enum SHA1 {
    static func hash(_ data: Data) -> [UInt8] {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        msg.append(contentsOf: (0..<8).reversed().map { UInt8((bitLen >> (UInt64($0) * 8)) & 0xFF) })
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 80)
            for i in 0..<16 {
                w[i] = (0..<4).reduce(0) { $0 << 8 | UInt32(msg[chunk + i * 4 + $1]) }
            }
            for i in 16..<80 { w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotl(1) }
            var (a, b, c, d, e) = (h[0], h[1], h[2], h[3], h[4])
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32)
                switch i {
                case 0..<20: (f, k) = ((b & c) | (~b & d), 0x5A827999)
                case 20..<40: (f, k) = (b ^ c ^ d, 0x6ED9EBA1)
                case 40..<60: (f, k) = ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
                default: (f, k) = (b ^ c ^ d, 0xCA62C1D6)
                }
                let t = a.rotl(5) &+ f &+ e &+ k &+ w[i]
                (e, d, c, b, a) = (d, c, b.rotl(30), a, t)
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e
        }
        return h.flatMap { v in (0..<4).reversed().map { UInt8((v >> (UInt32($0) * 8)) & 0xFF) } }
    }
}

private extension UInt32 {
    func rotl(_ n: UInt32) -> UInt32 { (self << n) | (self >> (32 - n)) }
}
