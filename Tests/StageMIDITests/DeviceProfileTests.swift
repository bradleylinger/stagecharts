import XCTest
@testable import StageMIDI

final class DeviceProfileTests: XCTestCase {
    func testBuiltInsDecode() {
        let ids = Set(BuiltInProfiles.all.map(\.id))
        XCTAssertEqual(ids, [BuiltInProfiles.helixNative, BuiltInProfiles.helixStadium, BuiltInProfiles.mc8,
                             BuiltInProfiles.playback, BuiltInProfiles.stageCharts])
    }

    func testNumbers() {
        let s = ["a": 49, "b": 3]
        XCTAssertEqual(DeviceProfile.Number("$a + n - 1").value(n: 3, settings: s), 51)
        XCTAssertEqual(DeviceProfile.Number("$a+n-1").value(n: 1, settings: s), 49)
        XCTAssertEqual(DeviceProfile.Number(69).value(settings: s), 69)
        XCTAssertEqual(DeviceProfile.Number("-1 + $b").value(settings: s), 2)
        XCTAssertNil(DeviceProfile.Number("$missing").value(settings: s))
        XCTAssertNil(DeviceProfile.Number("49 +").value(settings: s))
        XCTAssertEqual(DeviceProfile.Number("$a + n - 1").settingKeys, ["a"])
    }

    /// The same bytes StageCharts 1.1 sends: snapshot CC 69, guitar CC 14–16, switches CC 49–54.
    func testHelixMatchesToday() throws {
        let h = try XCTUnwrap(BuiltInProfiles.profile(BuiltInProfiles.helixNative))
        let snap = h.messages(input: "scene", value: 2, channel: 2)
        XCTAssertEqual(snap.map { [$0.status, $0.data1, $0.data2] }, [[0xB1, 69, 2]])
        XCTAssertEqual((1...6).compactMap { h.number(input: "switch", n: $0) }, [49, 50, 51, 52, 53, 54])
        XCTAssertEqual(h.number(input: "guitarLow"), 15)
        // A player who mapped Switch 1 to CC 80 and snapshots to CC 70.
        XCTAssertEqual(h.number(input: "switch", n: 6, settings: ["switchFirstCC": 80]), 85)
        XCTAssertEqual(h.messages(input: "scene", value: 0, channel: 1, settings: ["snapshotCC": 70]).first?.data1, 70)
        let span = try XCTUnwrap(h.span(of: "switchFirstCC"))
        XCTAssertEqual([span.first, span.last], [49, 54])
    }

    func testPlaybackSongCC() throws {
        let p = try XCTUnwrap(BuiltInProfiles.profile(BuiltInProfiles.playback))
        let m = p.messages(input: "song", n: 3, value: 0, channel: 3)
        XCTAssertEqual(m.map { [$0.status, $0.data1, $0.data2] }, [[0xB2, 103, 127]])
        XCTAssertTrue(p.messages(input: "song", n: 30, value: 0, channel: 3).isEmpty)    // CC 130 doesn't exist
    }

    func testControllerAndStageCharts() throws {
        let mc8 = try XCTUnwrap(BuiltInProfiles.profile(BuiltInProfiles.mc8))
        XCTAssertEqual(mc8.output("switch")?.count, 24)
        XCTAssertEqual(mc8.output("switch")?.name(1), "Switch A")
        XCTAssertEqual(mc8.extraSettings["morningstar.sysexModel"], 4)
        let sc = try XCTUnwrap(BuiltInProfiles.profile(BuiltInProfiles.stageCharts))
        // Every StageCharts action is an input of the StageCharts device.
        XCTAssertEqual(Set(sc.inputs.map(\.id)), Set(StageAction.allCases.map(\.rawValue)))
    }

    func testTolerantDecoding() throws {
        let json = """
        { "id": "x", "name": "X", "kind": "somethingNew", "futureKey": 1,
          "inputs": [ { "id": "a", "title": "A", "message": "cc", "number": 7, "value": "toggle" },
                      { "id": "b", "title": "B", "message": "hologram" } ] }
        """
        let p = try DeviceProfile.decode(Data(json.utf8))
        XCTAssertEqual(p.kind, .other)
        XCTAssertEqual(p.inputs.map(\.id), ["a"])
        XCTAssertEqual(p.input("a")?.value?.toggle, true)
        XCTAssertEqual(p.messages(input: "a", value: 127, channel: 1).first?.data1, 7)
    }

    func testBankAndProgram() throws {
        let json = #"{ "id": "y", "name": "Y", "inputs": [ { "id": "preset", "title": "Preset", "message": "bankAndProgram" } ] }"#
        let p = try DeviceProfile.decode(Data(json.utf8))
        let m = p.messages(input: "preset", value: 130, channel: 1)
        XCTAssertEqual(m.map { [$0.status, $0.data1, $0.data2] }, [[0xB0, 0, 1], [0xC0, 2, 0]])
    }

    /// Custom devices keep their profile inside rig.json, so a profile must survive encoding unchanged.
    func testProfilesRoundTrip() throws {
        for p in BuiltInProfiles.all {
            let back = try DeviceProfile.decode(JSONEncoder().encode(p))
            XCTAssertEqual(back, p, p.id)
            XCTAssertEqual(back.messages(input: "scene", value: 1, channel: 1).map { $0.data1 },
                           p.messages(input: "scene", value: 1, channel: 1).map { $0.data1 })
        }
    }

    /// A player's own profile, as the editor makes it: scene on CC 34, preset by Program Change, songs from CC 101.
    func testHandMadeProfile() throws {
        let json = """
        { "id": "user.qc", "name": "Quad Cortex", "kind": "guitarProcessor", "defaultChannel": 1,
          "inputs": [ { "id": "in1", "title": "Scene", "message": "cc", "number": 34, "songValue": "scene" },
                      { "id": "in2", "title": "Preset", "message": "programChange", "songValue": "preset" },
                      { "id": "in3", "title": "Song", "message": "cc", "number": "101 + n - 1", "repeat": 32, "songValue": "position", "value": { "fixed": 127 } } ] }
        """
        let p = try DeviceProfile.decode(Data(json.utf8))
        XCTAssertEqual(p.messages(input: "in1", value: 2, channel: 1).map { [$0.status, $0.data1, $0.data2] }, [[0xB0, 34, 2]])
        XCTAssertEqual(p.number(input: "in3", n: 4), 104)
        XCTAssertEqual(try DeviceProfile.decode(JSONEncoder().encode(p)), p)
    }
}
