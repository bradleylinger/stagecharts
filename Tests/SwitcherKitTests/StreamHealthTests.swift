import XCTest
@testable import SwitcherKit

final class StreamHealthTests: XCTestCase {
    private func state(_ status: UInt8, bitrate: UInt32? = nil, cache: UInt16 = 0, error: Bool = false) -> ATEMState {
        var s = ATEMState()
        s.apply(ATEMCommand("InCm", [1, 0, 0, 0]))
        s.apply(ATEMCommand("StRS", [error ? 0x80 : 0, status, 0, 0]))
        if let bitrate {
            s.apply(ATEMCommand("SRSS", [UInt8(bitrate >> 24), UInt8(bitrate >> 16 & 0xff), UInt8(bitrate >> 8 & 0xff), UInt8(bitrate & 0xff),
                                         UInt8(cache >> 8), UInt8(cache & 0xff), 0, 0]))
        }
        return s
    }

    private let live: UInt8 = 4, idle: UInt8 = 1

    func testParsesStatsAndDuration() {
        var s = state(4, bitrate: 6_000_000, cache: 12)
        XCTAssertEqual(s.streamBitrate, 6_000_000)
        XCTAssertEqual(s.streamCacheUsed, 12)
        s.apply(ATEMCommand("SRST", [1, 2, 3, 10, 0, 0, 0, 0]))
        XCTAssertEqual(s.streamDuration, 3723)
        s.apply(ATEMCommand("StRS", [0, 1, 0, 0]))
        XCTAssertNil(s.streamBitrate, "stats are cleared when the stream ends")
        XCTAssertNil(s.streamDuration)
        XCTAssertEqual(ATEMCommands.requestStreamDuration.encoded(), [0, 8, 0, 0] + Array("SRDR".utf8))
    }

    func testEndedUnlessOnPurpose() {
        var h = StreamHealth()
        let t = Date()
        h.update(state(live, bitrate: 6_000_000), connected: true, now: t)
        XCTAssertTrue(h.alerts.isEmpty)
        h.update(state(idle), connected: true, now: t + 1)
        XCTAssertEqual(h.alerts, [.ended])
        h.update(state(live, bitrate: 6_000_000), connected: true, now: t + 2)
        XCTAssertTrue(h.alerts.isEmpty, "going live again clears it")
        h.endingOnPurpose = true
        h.update(state(idle), connected: true, now: t + 3)
        XCTAssertTrue(h.alerts.isEmpty, "ended from this device")
    }

    func testLostSwitcherWhileLive() {
        var h = StreamHealth()
        let t = Date()
        h.update(nil, connected: false, now: t)
        XCTAssertTrue(h.alerts.isEmpty, "not live: nothing to lose")
        h.update(state(live, bitrate: 6_000_000), connected: true, now: t)
        h.update(nil, connected: false, now: t + 1)
        XCTAssertEqual(h.alerts, [.lostSwitcher])
        h.update(state(live, bitrate: 6_000_000), connected: true, now: t + 2)
        XCTAssertTrue(h.alerts.isEmpty)
    }

    func testLowBitrateNeedsHistoryAndTime() {
        var h = StreamHealth()
        let t = Date()
        for i in 0..<5 { h.update(state(live, bitrate: 6_000_000), connected: true, now: t + Double(i)) }
        for i in 5..<15 { h.update(state(live, bitrate: 1_000_000), connected: true, now: t + Double(i)) }
        XCTAssertTrue(h.alerts.isEmpty, "too little history to know what's usual")

        h = StreamHealth()
        for i in 0..<60 { h.update(state(live, bitrate: 6_000_000), connected: true, now: t + Double(i)) }
        for i in 60..<63 { h.update(state(live, bitrate: 2_000_000), connected: true, now: t + Double(i)) }
        XCTAssertTrue(h.alerts.isEmpty, "a dip shorter than five seconds")
        for i in 63..<68 { h.update(state(live, bitrate: 2_000_000), connected: true, now: t + Double(i)) }
        XCTAssertEqual(h.alerts, [.lowBitrate(now: 2_000_000, usual: 6_000_000)])
        for i in 68..<260 { h.update(state(live, bitrate: 2_000_000), connected: true, now: t + Double(i)) }
        XCTAssertEqual(h.alerts, [.lowBitrate(now: 2_000_000, usual: 6_000_000)], "a long drop doesn't become the usual")
        h.update(state(live, bitrate: 5_800_000), connected: true, now: t + 260)
        XCTAssertTrue(h.alerts.isEmpty, "back to normal")
        XCTAssertEqual(h.samples.count, 261)
    }

    func testBufferAndSwitcherProblem() {
        var h = StreamHealth()
        let t = Date()
        h.update(state(live, bitrate: 6_000_000, cache: 45), connected: true, now: t)
        XCTAssertEqual(h.alerts, [.bufferFilling(45)])
        h.update(state(live, bitrate: 6_000_000, cache: 20), connected: true, now: t + 1)
        XCTAssertEqual(h.alerts, [.bufferFilling(45)], "stays until it's nearly empty")
        h.update(state(live, bitrate: 6_000_000, cache: 5), connected: true, now: t + 2)
        XCTAssertTrue(h.alerts.isEmpty)
        h.update(state(live, bitrate: 6_000_000, error: true), connected: true, now: t + 3)
        XCTAssertEqual(h.alerts, [.switcherProblem])
    }
}
