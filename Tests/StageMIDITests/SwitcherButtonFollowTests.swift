import XCTest
@testable import StageMIDI

final class SwitcherButtonFollowTests: XCTestCase {
    func testFollowAndPedal() {
        var b = SwitcherButton(switcher: "Cameras", action: .downstreamKey(key: 1, on: nil), follow: true)
        XCTAssertTrue(b.usesValue)
        XCTAssertEqual(b.action(for: 127), .downstreamKey(key: 1, on: true))
        XCTAssertEqual(b.action(for: 0), .downstreamKey(key: 1, on: false))
        b.follow = nil
        XCTAssertFalse(b.usesValue)
        XCTAssertEqual(b.action(for: 0), .downstreamKey(key: 1, on: nil))
        XCTAssertTrue(SwitcherButton(switcher: "", action: .tBar(me: 1)).usesValue)
        XCTAssertFalse(SwitcherButton(switcher: "", action: .runMacro(2), follow: true).usesValue, "a macro can't follow")
    }

    func testOldButtonsStillDecode() throws {
        let json = #"[{"id":"7C9E6679-7425-40DE-944B-E07FC1F90AE7","name":"Wide","switcher":"Cameras","action":{"runMacro":{"_0":1}}}]"#
        let b = try JSONDecoder().decode([SwitcherButton].self, from: Data(json.utf8))
        XCTAssertEqual(b.first?.action, .runMacro(1))
        XCTAssertNil(b.first?.follow)
    }
}
