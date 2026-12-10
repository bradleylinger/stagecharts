import XCTest
@testable import MixerKit

final class VoiceModesTests: XCTestCase {
    private func feed(_ m: inout VoiceModes, _ readings: [(Double, Double)], channel: Int = 1) {
        for (i, r) in readings.enumerated() { m.add(.init(time: Double(i) * 0.75, speech: r.0, singing: r.1), for: channel) }
    }

    func testTalkingAfterAFewSecondsOfSpeech() {
        var m = VoiceModes()
        feed(&m, [(0.9, 0), (0.95, 0)])
        XCTAssertFalse(m.talking.contains(1), "two readings aren't enough")
        feed(&m, [(0.97, 0)])
        XCTAssertTrue(m.talking.contains(1))
        XCTAssertEqual(m.role(.vocal, channel: 1), .speech)
        XCTAssertEqual(m.role(.leadVocal, channel: 1), .speech)
        XCTAssertEqual(m.role(.instrument, channel: 1), .instrument, "only vocal mics switch")
    }

    func testASpokenLineInASongDoesntSwitch() {
        var m = VoiceModes()
        feed(&m, [(0.02, 0.8), (0.9, 0.1), (0.8, 0.2), (0.03, 0.7), (0.9, 0.1), (0.02, 0.8)])
        XCTAssertFalse(m.talking.contains(1))
    }

    func testPausesDontSwitchBackButSingingDoes() {
        var m = VoiceModes()
        feed(&m, [(0.9, 0), (0.9, 0), (0.9, 0)])
        feed(&m, [(0.05, 0), (0.05, 0), (0.05, 0), (0.9, 0)])           // a pause between sentences
        XCTAssertTrue(m.talking.contains(1))
        feed(&m, [(0.02, 0.7), (0.03, 0.8), (0.02, 0.6)])               // singing again
        XCTAssertFalse(m.talking.contains(1))
    }

    func testStopsAfterLongSilence() {
        var m = VoiceModes()
        feed(&m, [(0.9, 0), (0.9, 0), (0.9, 0)] + Array(repeating: (0.01, 0.0), count: 8))
        XCTAssertFalse(m.talking.contains(1))
    }
}
