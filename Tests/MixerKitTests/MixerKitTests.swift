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

final class AutoMixTests: XCTestCase {
    func sine(_ hz: Double, dBFS: Double, seconds: Double, rate: Double = 48000) -> [Float] {
        let a = pow(10, dBFS / 20)
        return (0..<Int(seconds * rate)).map { Float(a * sin(2 * .pi * hz * Double($0) / rate)) }
    }

    func testLoudnessOfReferenceSine() {
        // BS.1770: a 997 Hz sine at 0 dBFS reads -3.01 LUFS; at -20 dBFS, -23.01.
        for rate in [44100.0, 48000.0] {
            var m = LoudnessMeter(sampleRate: rate)
            m.process(sine(997, dBFS: 0, seconds: 4, rate: rate))
            XCTAssertEqual(m.shortTerm, -3.01, accuracy: 0.1)
            XCTAssertEqual(m.momentary, -3.01, accuracy: 0.1)
            XCTAssertEqual(m.peak, 0, accuracy: 0.1)
            var q = LoudnessMeter(sampleRate: rate)
            q.process(sine(997, dBFS: -20, seconds: 4, rate: rate))
            XCTAssertEqual(q.shortTerm, -23.01, accuracy: 0.1)
        }
        // Low frequencies count for less (high-pass in the weighting).
        var low = LoudnessMeter(sampleRate: 48000)
        low.process(sine(30, dBFS: 0, seconds: 4))
        XCTAssertLessThan(low.shortTerm, -4.5)
    }

    func testNoiseFloorTracksQuietest() {
        var m = LoudnessMeter(sampleRate: 48000)
        m.process(sine(997, dBFS: -80, seconds: 1))
        XCTAssertEqual(m.noiseFloor, -83, accuracy: 0.5, "drops to a quieter level at once")
        m.process(sine(997, dBFS: -10, seconds: 1))
        XCTAssertEqual(m.noiseFloor, -83, accuracy: 0.5, "creeps up slowly")
        XCTAssertGreaterThan(m.momentary, -15)
        var pad = LoudnessMeter(sampleRate: 48000)
        pad.process(sine(440, dBFS: -25, seconds: 30))
        XCTAssertLessThan(pad.noiseFloor, -65, "a steady pad isn't mistaken for noise")
    }

    func ch(_ role: AutoMixRole, _ input: Double, fader: Double = 0, home: Double = 0, muted: Bool = false, offset: Double = 0) -> AutoMixChannel {
        AutoMixChannel(role: role, offset: offset, momentary: input, shortTerm: input, noiseFloor: -80, muted: muted, fader: fader, home: home)
    }

    /// Runs steps until nothing moves; returns final faders.
    func settle(_ chans: [Int: AutoMixChannel], _ s: AutoMixSettings = AutoMixSettings()) -> [Int: Double] {
        var c = chans, moving: Set<Int> = []
        for _ in 0..<400 {
            let d = AutoMix.step(c, settings: s, dt: 0.1, moving: moving)
            moving = d.moving
            if d.moves.isEmpty { break }
            for (i, f) in d.moves { c[i]?.fader = f }
        }
        return c.mapValues(\.fader)
    }

    func testBalancesBandAroundLeadVocal() {
        // Lead vocal comes in quiet, guitar loud: vocal goes up, guitar down, within ±6 dB.
        var s = AutoMixSettings(); s.target = -20
        let f = settle([1: ch(.leadVocal, -27), 2: ch(.instrument, -20), 3: ch(.instrument, -24)], s)
        XCTAssertGreaterThan(f[1]!, 2)
        XCTAssertEqual(f[2]!, -6, accuracy: 0.26, "loud guitar comes down, but only as far as the range")
        for v in f.values { XCTAssertLessThanOrEqual(abs(v), 6.01) }
        // Vocal ends up leadLift above the other instrument.
        XCTAssertEqual((-27 + f[1]!) - (-24 + f[3]!), 4, accuracy: 0.6)
    }

    func testRangeAndSilentAndMutedChannelsLeftAlone() {
        var s = AutoMixSettings(); s.range = 3
        let quiet = AutoMixChannel(role: .instrument, momentary: -70, shortTerm: -70, noiseFloor: -72, fader: -5, home: -5)
        let f = settle([1: ch(.leadVocal, -45), 2: quiet, 3: ch(.instrument, -20, muted: true), 4: ch(.ignore, -10)], s)
        XCTAssertEqual(f[1]!, 3, accuracy: 0.26, "stops at the range")
        XCTAssertEqual(f[2], -5, "not playing: not raised")
        XCTAssertEqual(f[3], 0, "muted: not touched")
        XCTAssertEqual(f[4], 0, "leave alone")
    }

    func testSpeechOverMusicDucksTheBand() {
        var s = AutoMixSettings(); s.range = 12
        let f = settle([1: ch(.speech, -25), 2: ch(.instrument, -25), 3: ch(.leadVocal, -25)], s)
        XCTAssertGreaterThan((-25 + f[1]!) - (-25 + f[2]!), 9, "band sits well under the voice")
        XCTAssertEqual(-25 + f[1]!, -20, accuracy: 1.6)
    }

    func testPausesDontPump() {
        let s = AutoMixSettings()
        // The speaker pauses for 2 s: still counts as speaking (band stays down), and their fader isn't ridden up.
        var speaker = ch(.speech, -90, fader: 2, home: 0); speaker.quietFor = 2
        let d = AutoMix.step([1: speaker, 2: ch(.instrument, -25)], settings: s, dt: 0.1)
        XCTAssertTrue(d.playing.contains(1))
        XCTAssertNil(d.moves[1])
        XCTAssertLessThan(d.moves[2] ?? 0, 0, "band keeps ducking under the voice")
        speaker.quietFor = 6
        let later = AutoMix.step([1: speaker, 2: ch(.instrument, -25)], settings: s, dt: 0.1)
        XCTAssertFalse(later.playing.contains(1))
    }

    func testMovesAreSlowAndCutsFaster() {
        let s = AutoMixSettings()
        let up = AutoMix.step([1: ch(.instrument, -40)], settings: s, dt: 0.1)
        XCTAssertEqual(up.moves[1]!, 0.1, accuracy: 0.001)
        let down = AutoMix.step([1: ch(.instrument, -5)], settings: s, dt: 0.1)
        XCTAssertEqual(down.moves[1]!, -0.2, accuracy: 0.001)
        let within = AutoMix.step([1: ch(.instrument, -21)], settings: s, dt: 0.1)
        XCTAssertNil(within.moves[1], "inside the dead band")
    }
}

final class RoomLevelTests: XCTestCase {
    /// A-weighting matches the standard table (IEC 61672) within a fraction of a dB across the band.
    func testAWeightingResponse() {
        for rate in [44100.0, 48000.0] {
            let a = Biquad.aWeighting(sampleRate: rate)
            func db(_ f: Double) -> Double { 20 * log10(Biquad.magnitude(a, at: f, sampleRate: rate)) }
            XCTAssertEqual(db(1000), 0, accuracy: 0.01)
            XCTAssertEqual(db(31.5), -39.4, accuracy: 0.5)
            XCTAssertEqual(db(100), -19.1, accuracy: 0.3)
            XCTAssertEqual(db(250), -8.6, accuracy: 0.3)
            XCTAssertEqual(db(4000), 1.0, accuracy: 0.3)
            XCTAssertEqual(db(8000), -1.1, accuracy: 0.8)
        }
    }

    func testMeterReadsSineLevel() {
        let rate = 48000.0
        var m = RoomLevelMeter(sampleRate: rate)
        let amp = pow(10, -20.0 / 20)              // -20 dBFS sine at 1 kHz
        let samples = (0..<Int(rate * 4)).map { Float(amp * sin(2 * .pi * 1000 * Double($0) / rate)) }
        m.process(samples)
        XCTAssertEqual(m.fast, -20, accuracy: 0.2)
        XCTAssertEqual(m.average, -20, accuracy: 0.2)
        // Low rumble reads far quieter on A.
        var low = RoomLevelMeter(sampleRate: rate)
        low.process((0..<Int(rate * 2)).map { Float(amp * sin(2 * .pi * 50 * Double($0) / rate)) })
        XCTAssertLessThan(low.fast, -45)
    }

    func testLimiterPullsDownAndRecovers() {
        var s = RoomLimitSettings(); s.limit = 92; s.maxCut = 6
        var l = RoomLimiter(settings: s)
        var fader = 0.0
        // Too loud: down at 0.5 dB/s, never past the max cut.
        for _ in 0..<200 { if let m = l.step(level: 97, fader: fader, home: 0, dt: 0.1).move { fader = m } }
        XCTAssertEqual(fader, -6, accuracy: 0.01)
        XCTAssertEqual(l.step(level: 97, fader: fader, home: 0, dt: 0.1).state, .atMostCut)
        // Just under the limit: hold where it is.
        for _ in 0..<200 { XCTAssertNil(l.step(level: 91, fader: fader, home: 0, dt: 0.1).move) }
        // Well under for a while: back up, slowly, but never above where you set it.
        for _ in 0..<79 { XCTAssertNil(l.step(level: 80, fader: fader, home: 0, dt: 0.1).move) }
        for _ in 0..<400 { if let m = l.step(level: 80, fader: fader, home: 0, dt: 0.1).move { fader = m } }
        XCTAssertEqual(fader, 0, accuracy: 0.01)
        XCTAssertEqual(l.step(level: 80, fader: fader, home: 0, dt: 0.1).state, .under)
    }
}
