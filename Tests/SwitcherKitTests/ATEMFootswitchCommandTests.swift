import XCTest
@testable import SwitcherKit

final class ATEMFootswitchCommandTests: XCTestCase {
    func testTBarAuxAndStyle() {
        XCTAssertEqual(ATEMCommands.transitionPosition(me: 0, 5000), ATEMCommand("CTPs", [0, 0, 0x13, 0x88]))
        XCTAssertEqual(ATEMCommands.transitionPosition(me: 1, 20000).body, [1, 0, 0x27, 0x10], "clamped to 10000")
        XCTAssertEqual(ATEMCommands.aux(0, source: 3), ATEMCommand("CAuS", [1, 0, 0, 3]))
        XCTAssertEqual(ATEMCommands.transitionStyle(me: 0, style: 1), ATEMCommand("CTTp", [1, 0, 1, 0]))
    }
}
