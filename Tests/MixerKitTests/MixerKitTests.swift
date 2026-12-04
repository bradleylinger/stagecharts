import XCTest
import Network
@testable import MixerKit

final class OSCTests: XCTestCase {
    func testRoundTrip() {
        let m = OSCMessage("/ch/01/config/name", [.string("Kick"), .int(-3), .float(0.75), .blob(Data([1, 2, 3, 4, 5]))])
        XCTAssertEqual(OSCMessage.decode(m.encoded()), [m])
    }

    func testEncodingMatchesTheWireFormat() {
        // Address of 16 bytes gets four NULs; the type tag ",f" gets two.
        let d = OSCMessage("/ch/01/mix/fader", [.float(0.75)]).encoded()
        XCTAssertEqual(d.count, 20 + 4 + 4)
        XCTAssertEqual(Array(d[16..<20]), [0, 0, 0, 0])
        XCTAssertEqual(Array(d[20..<24]), [UInt8(ascii: ","), UInt8(ascii: "f"), 0, 0])
        XCTAssertEqual(Array(d[24..<28]), [0x3F, 0x40, 0x00, 0x00])     // 0.75 big-endian
    }

    func testQueryHasEmptyTypeTag() {
        let d = OSCMessage("/xremote").encoded()
        XCTAssertEqual(d.count, 12 + 4)
        XCTAssertEqual(OSCMessage.decode(d), [OSCMessage("/xremote")])
    }

    func testBundle() {
        var d = Data("#bundle".utf8) + Data([0]) + Data(repeating: 0, count: 8)
        for m in [OSCMessage("/a", [.int(1)]), OSCMessage("/b", [.string("x")])] {
            let e = m.encoded()
            d += Data([0, 0, 0, UInt8(e.count)]) + e
        }
        XCTAssertEqual(OSCMessage.decode(d).map(\.address), ["/a", "/b"])
    }

    func testGarbageIsIgnored() {
        XCTAssertEqual(OSCMessage.decode(Data([1, 2, 3])), [])
        XCTAssertEqual(OSCMessage.decode(Data()), [])
    }
}

final class MixerModelTests: XCTestCase {
    func testX32Addresses() {
        let a = MixerAddresses(.x32)
        XCTAssertEqual(a.fader(StripID(.channel, 1)), "/ch/01/mix/fader")
        XCTAssertEqual(a.on(StripID(.bus, 12)), "/bus/12/mix/on")
        XCTAssertEqual(a.fader(StripID(.dca, 3)), "/dca/3/fader")
        XCTAssertEqual(a.on(StripID(.dca, 3)), "/dca/3/on")
        XCTAssertEqual(a.fader(StripID(.main, 1)), "/main/st/mix/fader")
        XCTAssertEqual(a.sendLevel(StripID(.channel, 5), bus: 3), "/ch/05/mix/03/level")
        XCTAssertEqual(a.sendOn(StripID(.auxIn, 2), bus: 10), "/auxin/02/mix/10/on")
        XCTAssertEqual(a.headampGain(32), "/headamp/032/gain")
        XCTAssertEqual(a.headampIndexQuery(StripID(.channel, 1)), "/-ha/00/index")
        XCTAssertEqual(a.headampIndexQuery(StripID(.auxIn, 1)), "/-ha/32/index")
        XCTAssertEqual(a.strip(forHeadampIndexAddress: "/-ha/31/index"), StripID(.channel, 32))
        XCTAssertEqual(a.strip(forHeadampIndexAddress: "/-ha/33/index"), StripID(.auxIn, 2))
    }

    func testXAirAddresses() {
        let a = MixerAddresses(.xair)
        XCTAssertEqual(a.fader(StripID(.bus, 3)), "/bus/3/mix/fader")
        XCTAssertEqual(a.fader(StripID(.main, 1)), "/lr/mix/fader")
        XCTAssertEqual(a.on(StripID(.fxReturn, 2)), "/rtn/2/mix/on")
        XCTAssertEqual(a.headampGain(7), "/headamp/07/gain")
        XCTAssertEqual(a.fixedHeadamp(StripID(.channel, 7)), 7)
        XCTAssertNil(a.headampIndexQuery(StripID(.channel, 1)))
        XCTAssertEqual(MixerFamily.xair.allStrips.filter { $0.kind == .matrix }, [])
    }

    func testFamilyFromModel() {
        XCTAssertEqual(MixerFamily(model: "X32RACK"), .x32)
        XCTAssertEqual(MixerFamily(model: "M32C"), .x32)
        XCTAssertEqual(MixerFamily(model: "XR18"), .xair)
        XCTAssertEqual(MixerFamily(model: "MR18"), .xair)
        XCTAssertNil(MixerFamily(model: "WING"))
    }

    func testFaderCurve() {
        XCTAssertNil(MixerScale.faderDB(0))
        XCTAssertEqual(MixerScale.faderDB(0.75)!, 0, accuracy: 0.001)
        XCTAssertEqual(MixerScale.faderDB(1)!, 10, accuracy: 0.001)
        XCTAssertEqual(MixerScale.faderDB(0.5)!, -10, accuracy: 0.001)
        XCTAssertEqual(MixerScale.faderDB(0.25)!, -30, accuracy: 0.001)
        XCTAssertEqual(MixerScale.faderDB(0.0625)!, -60, accuracy: 0.001)
        for db: Float in [-80, -45, -20, -5, 0, 4.5, 10] {
            XCTAssertEqual(MixerScale.faderDB(MixerScale.faderPosition(db))!, db, accuracy: 0.3, "\(db)")
        }
        XCTAssertEqual(MixerScale.faderPosition(nil), 0)
        XCTAssertEqual(MixerScale.faderText(0), "-∞")
        XCTAssertEqual(MixerScale.faderText(0.75), "0.0")
    }

    func testGainAndTrim() {
        XCTAssertEqual(MixerScale.gainDB(0), -12)
        XCTAssertEqual(MixerScale.gainDB(1), 60)
        XCTAssertEqual(MixerScale.gainDB(MixerScale.gainPosition(30.3)), 30.5, accuracy: 0.001)
        XCTAssertEqual(MixerScale.gainPosition(100), 1)
        XCTAssertEqual(MixerScale.trimDB(0.5), 0)
        XCTAssertEqual(MixerScale.trimDB(MixerScale.trimPosition(-3.1)), -3, accuracy: 0.001)
    }

    func testMeters() {
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24)] }
        let x32 = Data(le32(3) + le32(Float(1).bitPattern) + le32(Float(0.1).bitPattern) + le32(0))
        let m = MixerScale.meters(x32, family: .x32)
        XCTAssertEqual(m.count, 3)
        XCTAssertEqual(m[0], 0, accuracy: 0.01)
        XCTAssertEqual(m[1], -20, accuracy: 0.01)
        XCTAssertEqual(m[2], -90)
        let xair = Data(le32(2) + [0x00, 0xEC] + [0x00, 0x00])      // -20 dB (0xEC00 = -5120 / 256), 0 dB
        XCTAssertEqual(MixerScale.meters(xair, family: .xair), [-20, 0])
    }
}

/// The client against a console stand-in listening on a local port.
final class MixerClientTests: XCTestCase {
    final class FakeConsole: @unchecked Sendable {
        let listener: NWListener
        var values: [String: OSCValue] = ["/ch/01/mix/fader": .float(0.75)]
        var received: [String] = []
        let lock = NSLock()
        init() throws {
            listener = try NWListener(using: .udp, on: .any)
            listener.newConnectionHandler = { [unowned self] c in
                c.start(queue: .global())
                self.receive(c)
            }
            listener.start(queue: .global())
        }
        var port: UInt16? { listener.port?.rawValue }
        func receive(_ c: NWConnection) {
            c.receiveMessage { [unowned self] data, _, _, error in
                for m in OSCMessage.decode(data ?? Data()) {
                    lock.lock(); received.append(m.address); lock.unlock()
                    var reply: OSCMessage?
                    if m.address == "/xinfo" {
                        reply = OSCMessage("/xinfo", [.string("127.0.0.1"), .string("Test Desk"), .string("X32"), .string("4.06")])
                    } else if m.arguments.isEmpty, let v = values[m.address] {
                        reply = OSCMessage(m.address, [v])
                    } else if let v = m.arguments.first {
                        lock.lock(); values[m.address] = v; lock.unlock()
                    }
                    if let reply { c.send(content: reply.encoded(), completion: .idempotent) }
                }
                if error == nil { self.receive(c) }
            }
        }
    }

    func testConnectsQueriesAndSets() throws {
        let console = try FakeConsole()
        let deadline = Date().addingTimeInterval(3)
        while console.port == nil || console.port == 0, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        let port = try XCTUnwrap(console.port)

        let client = MixerClient(host: "127.0.0.1", family: .x32, port: port)
        let connected = expectation(description: "connected")
        let gotFader = expectation(description: "fader")
        client.onStatus = { s in if case .connected(let model, let name) = s, model == "X32", name == "Test Desk" { connected.fulfill() } }
        client.onMessages = { ms in
            if ms.contains(where: { $0.address == "/ch/01/mix/fader" && $0.arguments.first?.floatValue == 0.75 }) { gotFader.fulfill() }
        }
        client.start()
        wait(for: [connected], timeout: 3)
        client.query([OSCMessage("/ch/01/mix/fader")])
        wait(for: [gotFader], timeout: 3)

        client.send(OSCMessage("/ch/01/mix/on", [.int(0)]))
        let until = Date().addingTimeInterval(2)
        while Date() < until {
            console.lock.lock(); let v = console.values["/ch/01/mix/on"]; console.lock.unlock()
            if v != nil { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        console.lock.lock(); defer { console.lock.unlock() }
        XCTAssertEqual(console.values["/ch/01/mix/on"], .int(0))
        XCTAssertTrue(console.received.contains("/xremote"))
        client.stop()
        console.listener.cancel()
    }
}
