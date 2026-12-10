import XCTest
@testable import MixerKit

final class MixerActionsTests: XCTestCase {
    let ch5 = StripID(.channel, 5)

    func testMuteToggleAndFollow() {
        let a = MixerAction.mute(ch5, .toggle)
        XCTAssertEqual(a.reads(.x32, known: [:]), ["/ch/05/mix/on"])
        // Unmuted (on = 1) → muted.
        XCTAssertEqual(a.messages(.x32, known: ["/ch/05/mix/on": .int(1)]), [OSCMessage("/ch/05/mix/on", [.int(0)])])
        XCTAssertEqual(a.messages(.x32, known: ["/ch/05/mix/on": .int(0)]), [OSCMessage("/ch/05/mix/on", [.int(1)])])
        let f = MixerAction.mute(ch5, .follow)
        XCTAssertTrue(f.usesValue)
        XCTAssertEqual(f.messages(.x32, value: 127), [OSCMessage("/ch/05/mix/on", [.int(0)])])
        XCTAssertEqual(f.messages(.x32, value: 0), [OSCMessage("/ch/05/mix/on", [.int(1)])])
        XCTAssertEqual(MixerAction.mute(StripID(.dca, 2), .on).messages(.x32), [OSCMessage("/dca/2/on", [.int(0)])])
    }

    func testFaderMoves() {
        let addr = "/ch/05/mix/fader"
        XCTAssertEqual(MixerAction.fader(ch5, .to(0)).messages(.x32), [OSCMessage(addr, [.float(MixerScale.faderPosition(0))])])
        XCTAssertEqual(MixerAction.fader(ch5, .to(-100)).messages(.x32), [OSCMessage(addr, [.float(0)])])
        let up = MixerAction.fader(ch5, .by(3))
        XCTAssertEqual(up.reads(.x32, known: [:]), [addr])
        let moved = up.messages(.x32, known: [addr: .float(MixerScale.faderPosition(-10))]).first?.arguments.first?.floatValue
        XCTAssertEqual(Double(moved.flatMap(MixerScale.faderDB) ?? 0), -7, accuracy: 0.1)
        let pedal = MixerAction.fader(ch5, .pedal(low: -90, high: 0))
        XCTAssertTrue(pedal.usesValue)
        XCTAssertEqual(pedal.messages(.x32, value: 0), [OSCMessage(addr, [.float(0)])])
        XCTAssertEqual(pedal.messages(.x32, value: 127), [OSCMessage(addr, [.float(MixerScale.faderPosition(0))])])
    }

    func testSendsPanAndGroups() {
        XCTAssertEqual(MixerAction.send(ch5, bus: 3, .to(-5)).messages(.x32),
                       [OSCMessage("/ch/05/mix/03/level", [.float(MixerScale.faderPosition(-5))])])
        XCTAssertEqual(MixerAction.sendOn(ch5, bus: 3, .off).messages(.x32), [OSCMessage("/ch/05/mix/03/on", [.int(0)])])
        XCTAssertTrue(MixerAction.send(StripID(.bus, 1), bus: 2, .to(0)).messages(.x32).isEmpty, "buses don't send to buses")
        XCTAssertEqual(MixerAction.pan(ch5, .to(-100)).messages(.x32), [OSCMessage("/ch/05/mix/pan", [.float(0)])])
        XCTAssertEqual(MixerAction.pan(StripID(.main, 1), .pedal).messages(.xair, value: 127), [OSCMessage("/lr/mix/pan", [.float(1)])])
        XCTAssertEqual(MixerAction.muteGroup(2, .toggle).messages(.x32, known: ["/config/mute/2": .int(0)]),
                       [OSCMessage("/config/mute/2", [.int(1)])])
        XCTAssertTrue(MixerAction.muteGroup(6, .on).messages(.xair).isEmpty, "X Air has 4 mute groups")
    }

    func testScenesSnippetsCues() {
        XCTAssertEqual(MixerAction.scene(5).messages(.x32), [OSCMessage("/-action/goscene", [.int(5)])])
        XCTAssertEqual(MixerAction.scene(5).messages(.xair), [OSCMessage("/-snap/load", [.int(5)])])
        XCTAssertEqual(MixerAction.snippet(12).messages(.x32), [OSCMessage("/-action/gosnippet", [.int(12)])])
        XCTAssertTrue(MixerAction.cue(1).messages(.xair).isEmpty)
    }

    func testGainFindsPreampOrTrim() {
        let g = MixerAction.gain(ch5, by: 2)
        // X32: first which preamp feeds the channel, then its gain.
        XCTAssertEqual(g.reads(.x32, known: [:]), ["/-ha/04/index"])
        XCTAssertEqual(g.reads(.x32, known: ["/-ha/04/index": .int(36)]), ["/headamp/036/gain"])
        XCTAssertEqual(g.messages(.x32, known: ["/-ha/04/index": .int(36), "/headamp/036/gain": .float(MixerScale.gainPosition(20))]),
                       [OSCMessage("/headamp/036/gain", [.float(MixerScale.gainPosition(22))])])
        // No preamp (a USB source): the digital trim.
        XCTAssertEqual(g.reads(.x32, known: ["/-ha/04/index": .int(-1)]), ["/ch/05/preamp/trim"])
        // X Air channels have their own preamps.
        XCTAssertEqual(g.reads(.xair, known: [:]), ["/headamp/05/gain"])
    }

    func testCustomOSC() {
        XCTAssertEqual(MixerAction.osc(address: "/-stat/talk/A", value: .toggle).messages(.x32, known: ["/-stat/talk/A": .int(0)]),
                       [OSCMessage("/-stat/talk/A", [.int(1)])])
        XCTAssertEqual(MixerAction.osc(address: "/fx/1/par/01", value: .pedal(low: 0, high: 1)).messages(.x32, value: 127),
                       [OSCMessage("/fx/1/par/01", [.float(1)])])
        XCTAssertTrue(MixerAction.osc(address: "nope", value: .int(1)).messages(.x32).isEmpty)
    }

    func testCodableRoundTrip() throws {
        let all: [MixerAction] = [.mute(ch5, .follow), .fader(StripID(.main, 1), .pedal(low: -90, high: 0)), .scene(3),
                                  .osc(address: "/x", value: .string("hi")), .assistant(.toggle)]
        let back = try JSONDecoder().decode([MixerAction].self, from: JSONEncoder().encode(all))
        XCTAssertEqual(back, all)
    }
}

final class MixerSendNudgeTests: XCTestCase {
    func testSendNudge() {
        let a = MixerAction.send(StripID(.channel, 4), bus: 2, .by(-3))
        XCTAssertEqual(a.reads(.x32, known: [:]), ["/ch/04/mix/02/level"])
        XCTAssertEqual(a.reads(.x32, known: ["/ch/04/mix/02/level": .float(0.75)]), [])
        let m = a.messages(.x32, known: ["/ch/04/mix/02/level": .float(0.75)])
        XCTAssertEqual(m.count, 1)
    }
}
