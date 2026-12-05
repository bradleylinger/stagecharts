import XCTest
@testable import StageMIDI

final class SwitcherRuleTests: XCTestCase {
    func testSwitcherRuleRoundTripsAndSendsNoMIDI() throws {
        let r = SongRule(name: "Lyrics on", action: .switcher(name: "Cameras", action: .downstreamKey(key: 1, on: true)), section: "Chorus")
        let back = try JSONDecoder().decode(SongRule.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
        XCTAssertTrue(r.messages(for: SongContext(position: 1)).isEmpty)
        XCTAssertEqual(r.summary, "Cameras: DSK 1 on")
        XCTAssertEqual(SongRule(name: "", action: .switcher(name: "Cameras", action: .preview(me: 2, input: 3))).summary,
                       "Cameras: input 3 to preview (M/E 2)")
    }

    func testRulesSavedBeforeSectionsStillLoad() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"PC","enabled":true,"action":{"programChange":{"_0":{"fixed":{"_0":3}}}},"channel":1}"#
        let r = try JSONDecoder().decode(SongRule.self, from: Data(old.utf8))
        XCTAssertNil(r.section)
        XCTAssertEqual(r.messages(for: SongContext()).first?.data1, 2)
    }

    func testOlderVersionSkipsSwitcherRuleButKeepsTheRest() throws {
        // A rule kind this version doesn't know is skipped, not the whole list.
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"New","enabled":true,"action":{"teleport":{}},"channel":1},"#
            + String(decoding: try JSONEncoder().encode(SongRule(name: "Macro", action: .switcher(name: "A", action: .runMacro(2)))), as: UTF8.self) + "]"
        let rules = try JSONDecoder().decode(LossyRules.self, from: Data(json.utf8)).rules
        XCTAssertEqual(rules.map(\.name), ["Macro"])
    }

    func testSectionMatching() {
        let r = SongRule(name: "", action: .switchLabels, section: " chorus ")
        XCTAssertTrue(r.matches(section: "Chorus"))
        XCTAssertTrue(r.matches(section: "Chorus 2"))
        XCTAssertFalse(r.matches(section: "Pre-Chorus"))
        XCTAssertFalse(SongRule(name: "", action: .switchLabels).matches(section: "Chorus"))
        XCTAssertFalse(SongRule(name: "", action: .switchLabels, section: "").matches(section: "Chorus"))
    }

    func testSwitcherButtonRoundTrip() throws {
        let b = SwitcherButton(name: "Wide", trigger: MIDITrigger(.controlChange, 80, channel: 1), switcher: "Cameras", action: .runMacro(1))
        XCTAssertEqual(try JSONDecoder().decode(SwitcherButton.self, from: JSONEncoder().encode(b)), b)
    }
}
