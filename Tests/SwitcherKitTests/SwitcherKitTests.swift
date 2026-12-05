import XCTest
@testable import SwitcherKit

final class SwitcherKitTests: XCTestCase {

    /// A real switcher's connection: every payload it sent, in order (see Fixtures/NOTICE.txt).
    private func capture(_ name: String) throws -> ATEMState {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "data"))
        var state = ATEMState()
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            for c in ATEMCommand.parse(hex(String(line))) { state.apply(c) }
        }
        return state
    }

    private func hex(_ s: String) -> [UInt8] {
        let t = Array(s.trimmingCharacters(in: .whitespaces).utf8)
        return stride(from: 0, to: t.count - 1, by: 2).compactMap { UInt8(String(decoding: t[$0...$0 + 1], as: UTF8.self), radix: 16) }
    }

    func testMiniProCapture() throws {
        let s = try capture("mini-pro-v8.2")
        XCTAssertEqual(s.productName, "ATEM Mini Pro")
        XCTAssertTrue(s.initComplete)
        XCTAssertEqual(s.mixEffects, 1)
        XCTAssertEqual(s.downstreamKeyers, 1)
        XCTAssertEqual(s.keyers[0], 1)
        let names = s.switchableInputs(me: 0).map(\.id)
        XCTAssertEqual(Array(names.prefix(4)), [1, 2, 3, 4], "the four HDMI inputs come first")
        XCTAssertTrue(names.contains(0), "black")
        XCTAssertFalse(names.contains(1000), "colour bars are left out")
        XCTAssertNotNil(s.program[0]); XCTAssertNotNil(s.preview[0])
        XCTAssertEqual(s.streaming, .idle)
        XCTAssertNotNil(s.recording)
        XCTAssertEqual(s.macroCount, 100)
        XCTAssertGreaterThanOrEqual(s.protocolVersion, ATEMState.v8_1_1)
    }

    func testTelevisionStudioCaptures() throws {
        let hd = try capture("tvshd-v8.2.0")
        XCTAssertEqual(hd.productName, "ATEM Television Studio HD")
        XCTAssertEqual(hd.mixEffects, 1)
        XCTAssertEqual(hd.downstreamKeyers, 2)
        XCTAssertNil(hd.streaming, "no built-in streaming")
        XCTAssertEqual(hd.switchableInputs(me: 0).filter { $0.kind == .external }.count, 8)

        let hd8 = try capture("tvs-hd8-v9.0")
        XCTAssertTrue(hd8.productName.hasPrefix("ATEM Television Studio HD8"), hd8.productName)
        XCTAssertTrue(hd8.initComplete)
        XCTAssertEqual(hd8.switchableInputs(me: 0).filter { $0.kind == .external }.count, 8)
    }

    func testPacketRoundTrip() throws {
        let p = ATEMPacket(flags: [.ackRequest, .ackReply], session: 0x8001, ackID: 7, packetID: 42, payload: [1, 2, 3])
        let bytes = p.encoded()
        XCTAssertEqual(bytes.count, 15)
        XCTAssertEqual(bytes[0] >> 3, 0x11)
        XCTAssertEqual(ATEMPacket(bytes), p)
        XCTAssertNil(ATEMPacket(Array(bytes.dropLast())), "length must match")
        let hello = try XCTUnwrap(ATEMPacket(ATEMPacket.hello))
        XCTAssertEqual(hello.flags, .newSession)
    }

    func testCommandEncoding() {
        XCTAssertEqual(ATEMCommands.program(me: 0, source: 3).encoded(), [0, 12, 0, 0] + Array("CPgI".utf8) + [0, 0, 0, 3])
        XCTAssertEqual(ATEMCommands.preview(me: 1, source: 1000).body, [1, 0, 0x03, 0xe8])
        XCTAssertEqual(ATEMCommands.runMacro(4).body, [0, 4, 0, 0])
        XCTAssertEqual(ATEMCommands.stopMacro().body, [0xff, 0xff, 1, 0])
        XCTAssertEqual(ATEMCommands.downstreamKeyAuto(1, protocolVersion: ATEMState.v8_1_1).body, [0, 1, 0, 0])
        XCTAssertEqual(ATEMCommands.downstreamKeyAuto(1, protocolVersion: 0x0002_001b).body, [1, 0, 0, 0])
        XCTAssertEqual(ATEMCommands.streaming(true).body, [1, 0, 0, 0])
        let cmds = [ATEMCommands.cut(me: 0), ATEMCommands.auto(me: 0)]
        XCTAssertEqual(ATEMCommand.parse(ATEMCommand.payloads(cmds)[0]), cmds)
        XCTAssertEqual(ATEMCommand.payloads(Array(repeating: ATEMCommands.cut(me: 0), count: 200), limit: 120).count, 20, "12-byte commands, ten to a packet")
    }

    func testAckCoverage() {
        XCTAssertTrue(ATEMPacket.isCovered(ack: 10, id: 10))
        XCTAssertTrue(ATEMPacket.isCovered(ack: 10, id: 5))
        XCTAssertFalse(ATEMPacket.isCovered(ack: 10, id: 11))
        XCTAssertTrue(ATEMPacket.isCovered(ack: 2, id: 32760), "before the wrap")
        XCTAssertFalse(ATEMPacket.isCovered(ack: 32760, id: 2), "after the wrap")
    }

    func testStatusBits() {
        var s = ATEMState()
        s.apply(ATEMCommand("StRS", [0, 4, 0, 0]))
        XCTAssertEqual(s.streaming, .streaming)
        s.apply(ATEMCommand("StRS", [0, 0x24, 0, 0]))
        XCTAssertEqual(s.streaming, .stopping)
        s.apply(ATEMCommand("RTMS", [0, 0x03, 0, 0]))
        XCTAssertEqual(s.recording, .recording)
        XCTAssertNil(s.recordingProblem)
        s.apply(ATEMCommand("RTMS", [0, 0x00, 0, 0]))
        XCTAssertEqual(s.recordingProblem, "No disk")
        s.apply(ATEMCommand("MRPr", [1, 0, 0, 5]))
        XCTAssertEqual(s.runningMacro, 5)
    }

    /// The whole session against a stand-in switcher on this Mac: hello, a state dump that arrives out of order,
    /// a command that gets lost once, and the reply.
    func testSessionWithStandIn() throws {
        let fake = try FakeSwitcher()
        let client = ATEMClient(host: "127.0.0.1:\(fake.port)")
        let ready = expectation(description: "state")
        let switched = expectation(description: "program changed")
        let box = StateBox()
        client.onState = { s in
            box.state = s
            if s.initComplete && s.program[0] == 1 { ready.fulfill(); box.readyDone = true }
            if box.readyDone && s.program[0] == 3 { switched.fulfill() }
        }
        client.start()
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(box.state?.productName, "Stand-in ATEM")
        XCTAssertEqual(box.state?.inputs[2]?.longName, "Camera 2")
        client.send([ATEMCommands.program(me: 0, source: 3)])
        wait(for: [switched], timeout: 5)
        XCTAssertGreaterThanOrEqual(fake.dropped, 1, "the first copy of the command was dropped and resent")
        client.stop()
        fake.close()
    }
}

private final class StateBox: @unchecked Sendable {
    var state: ATEMState?
    var readyDone = false
}

/// Answers like a switcher: the hello, a three-packet state dump (sent 1, 3, 2), acks, and PrgI for CPgI.
/// Drops the first command packet it gets so the client has to resend it.
private final class FakeSwitcher: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    var dropped = 0
    private var running = true
    private var nextID = 1
    private let session: UInt16 = 0x8123

    init() throws {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        fd = s
        port = UInt16(bigEndian: addr.sin_port)
        Thread { [self] in loop() }.start()
    }

    func close() { running = false }

    private func input(_ id: Int, _ name: String) -> ATEMCommand {
        var b = [UInt8](repeating: 0, count: 36)
        b[0] = UInt8(id >> 8); b[1] = UInt8(id & 0xff)
        let n = Array(name.utf8); b.replaceSubrange(2..<(2 + n.count), with: n)
        b[35] = 1
        return ATEMCommand("InPr", b)
    }

    private func loop() {
        var buf = [UInt8](repeating: 0, count: 2048)
        while running {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
            guard n > 0, let p = ATEMPacket(Array(buf[0..<n])) else { continue }
            if p.flags.contains(.newSession) {
                send(ATEMPacket(flags: .newSession, session: 0x53ab, payload: [2, 0, 0, 0, 0, 0, 0, 0]), to: from)
                var pin = [UInt8](repeating: 0, count: 44)
                let name = Array("Stand-in ATEM".utf8); pin.replaceSubrange(0..<name.count, with: name)
                let dump: [[ATEMCommand]] = [
                    [ATEMCommand("_ver", [0, 2, 0, 0x1e]), ATEMCommand("_pin", pin), ATEMCommand("_top", [1, 4, 1, 0])],
                    [input(1, "Camera 1"), input(2, "Camera 2"), input(3, "Camera 3")],
                    [ATEMCommand("PrgI", [0, 0, 0, 1]), ATEMCommand("PrvI", [0, 0, 0, 2]), ATEMCommand("InCm", [1, 0, 0, 0])],
                ]
                let packets = dump.map { cmds -> ATEMPacket in
                    defer { nextID += 1 }
                    return ATEMPacket(flags: .ackRequest, session: session, packetID: UInt16(nextID), payload: cmds.flatMap { $0.encoded() })
                }
                for i in [0, 2, 1] { send(packets[i], to: from) }
                continue
            }
            if p.flags.contains(.ackRequest) {
                if dropped == 0 { dropped += 1; continue }
                send(ATEMPacket(flags: .ackReply, session: session, ackID: p.packetID), to: from)
                for c in ATEMCommand.parse(p.payload) where c.name == "CPgI" {
                    send(ATEMPacket(flags: .ackRequest, session: session, packetID: UInt16(nextID),
                                    payload: ATEMCommand("PrgI", c.body).encoded()), to: from)
                    nextID += 1
                }
            }
        }
        Darwin.close(fd)
    }

    private func send(_ p: ATEMPacket, to: sockaddr_in) {
        var to = to
        let bytes = p.encoded()
        _ = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }
}
