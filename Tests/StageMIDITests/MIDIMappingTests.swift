import XCTest
@testable import StageMIDI

final class MIDIMappingTests: XCTestCase {
    func msg(_ status: UInt8, _ d1: Int, _ d2: Int = 0) -> MIDIMessage { MIDIMessage(status: status, data1: d1, data2: d2)! }

    func testDecoding() {
        XCTAssertEqual(msg(0xC0, 5), .programChange(channel: 1, program: 6))
        XCTAssertEqual(msg(0xB3, 20, 127), .controlChange(channel: 4, controller: 20, value: 127))
        XCTAssertEqual(msg(0x90, 60, 0), .noteOff(channel: 1, note: 60))   // note-on vel 0 = off
        XCTAssertEqual(MIDITrigger.noteName(60), "C3")
    }

    func testOnSongCompatibleDefaults() {
        let m = MIDIMapping()
        XCTAssertEqual(m.listenChannel, 1)
        XCTAssertEqual(m.resolve(msg(0x90, 1, 100)), .perform(.pageDown))     // C#-2
        XCTAssertEqual(m.resolve(msg(0x90, 0, 100)), .perform(.pageUp))       // C-2
        XCTAssertEqual(m.resolve(msg(0xB0, 2, 127)), .scroll(1))              // Breath
        XCTAssertEqual(m.resolve(msg(0xB0, 2, 0)), .scroll(0))
        XCTAssertNil(m.resolve(msg(0x91, 1, 100)))                            // channel 2 ignored
        XCTAssertEqual(m.resolve(msg(0xC0, 2)), .selectSongProgram(3))
        XCTAssertEqual(MIDITrigger(.controlChange, 2).description, "CC 2 (Breath)")
        XCTAssertEqual(MIDITrigger.noteName(1), "C#-2")
    }

    func testCCPreset() {
        let m = MIDIMapping(listenChannel: 0, bindings: MIDIMapping.ccPreset)
        XCTAssertEqual(m.resolve(msg(0xB0, 20, 127)), .perform(.pageDown))
        XCTAssertNil(m.resolve(msg(0xB0, 20, 0)))                             // release ignored
        XCTAssertEqual(m.resolve(msg(0xB0, 24, 127)), .scroll(1))
    }

    func testSongTriggersLikeOnSong() {
        let m = MIDIMapping()
        let songs: [(id: String, trigger: MIDITrigger)] = [
            ("blessed", MIDITrigger(.controlChange, 101, channel: 1)),
            ("house", MIDITrigger(.controlChange, 102, channel: 1)),
        ]
        XCTAssertEqual(m.resolve(msg(0xB0, 102, 127), songTriggers: songs), .selectSong(id: "house"))
        XCTAssertNil(m.resolve(msg(0xB0, 102, 0), songTriggers: songs))       // release
        XCTAssertNil(m.resolve(msg(0xB0, 105, 127), songTriggers: songs))     // unassigned slot
        XCTAssertEqual(MIDITrigger(learningForSong: msg(0xB0, 103, 127)), MIDITrigger(.controlChange, 103, channel: 1))
        XCTAssertNil(MIDITrigger(learningForSong: msg(0xB0, 103, 0)))
    }

    func testListenChannelOverridesTriggerChannels() {
        var m = MIDIMapping()                          // listens on channel 1
        let songs: [(id: String, trigger: MIDITrigger)] = [("blessed", MIDITrigger(.controlChange, 101, channel: 1))]
        m.listenChannel = 4                            // user switches Ableton to channel 4
        XCTAssertEqual(m.resolve(msg(0xB3, 101, 127), songTriggers: songs), .selectSong(id: "blessed"))
        XCTAssertNil(m.resolve(msg(0xB0, 101, 127), songTriggers: songs))   // channel 1 now ignored
        XCTAssertEqual(m.resolve(msg(0x93, 1, 100)), .perform(.pageDown))
        m.listenChannel = 0                            // omni: trigger's own channel applies again
        XCTAssertNil(m.resolve(msg(0xB3, 101, 127), songTriggers: songs))
        XCTAssertEqual(m.resolve(msg(0xB0, 101, 127), songTriggers: songs), .selectSong(id: "blessed"))
        XCTAssertEqual(MIDITrigger(.controlChange, 101, channel: 1).label(showChannel: false), "CC 101")
    }

    func testSetSlotsCC101To110() {
        var m = MIDIMapping()
        m.listenChannel = 4
        let songs: [(id: String, trigger: MIDITrigger)] = [("blessed", MIDITrigger(.controlChange, 101, channel: 1))]
        // Set of 4 loaded: CC 101-104 pick positions, 105-110 are empty slots, slots beat song triggers
        XCTAssertEqual(m.resolve(msg(0xB3, 101, 127), songTriggers: songs, setLength: 4), .selectSetPosition(1))
        XCTAssertEqual(m.resolve(msg(0xB3, 104, 127), songTriggers: songs, setLength: 4), .selectSetPosition(4))
        XCTAssertNil(m.resolve(msg(0xB3, 105, 127), songTriggers: songs, setLength: 4))
        XCTAssertNil(m.resolve(msg(0xB3, 102, 0), songTriggers: songs, setLength: 4))       // release
        // No set loaded: the song's own trigger applies
        XCTAssertEqual(m.resolve(msg(0xB3, 101, 127), songTriggers: songs, setLength: nil), .selectSong(id: "blessed"))
        m.setSlotsEnabled = false
        XCTAssertEqual(m.resolve(msg(0xB3, 101, 127), songTriggers: songs, setLength: 4), .selectSong(id: "blessed"))
        XCTAssertEqual(MIDIMapping().setSlotCC(forPosition: 10), 110)
        XCTAssertNil(MIDIMapping().setSlotCC(forPosition: 11))
    }

    func testGoToSectionForPlaybackCues() {
        var m = MIDIMapping()
        m.assign(MIDITrigger(.controlChange, 30), to: .goToSection)
        XCTAssertEqual(m.resolve(msg(0xB0, 30, 3)), .goToSection(3))
        XCTAssertNil(m.resolve(msg(0xB0, 30, 0)))
        XCTAssertNil(MIDITrigger(learning: msg(0x90, 60, 100), for: .goToSection))   // CC only
    }

    func testDecodesOlderSavedMapping() throws {
        let old = #"{"listenChannel":4,"programChangeSelectsSong":true,"bindings":{}}"#.data(using: .utf8)!
        let m = try JSONDecoder().decode(MIDIMapping.self, from: old)
        XCTAssertEqual(m.listenChannel, 4)
        XCTAssertTrue(m.setSlotsEnabled)
        XCTAssertEqual(m.setSlotFirstCC, 101)
    }

    func testLearnNoteAndDisplace() {
        var m = MIDIMapping(listenChannel: 0, bindings: MIDIMapping.ccPreset)
        // Learning a note for "next song"
        let t = MIDITrigger(learning: msg(0x95, 36, 100), for: .nextSong)!
        XCTAssertEqual(t, MIDITrigger(.note, 36, channel: 6))
        m.assign(t, to: .nextSong)
        XCTAssertEqual(m.resolve(msg(0x95, 36, 90)), .perform(.nextSong))
        XCTAssertNil(m.resolve(msg(0x94, 36, 90)))                        // wrong channel
        // Re-using CC 20 for "next section" takes it away from page down
        let displaced = m.assign(MIDITrigger(.controlChange, 20), to: .nextSection)
        XCTAssertEqual(displaced, .pageDown)
        XCTAssertNil(m.trigger(for: .pageDown))
        XCTAssertEqual(m.resolve(msg(0xB0, 20, 1)), .perform(.nextSection))
    }

    func testLearnIgnoresReleasesAndWrongTypes() {
        XCTAssertNil(MIDITrigger(learning: msg(0xB0, 20, 0), for: .pageDown))
        XCTAssertNil(MIDITrigger(learning: msg(0x80, 60), for: .pageDown))
        XCTAssertNil(MIDITrigger(learning: msg(0x90, 60, 100), for: .scrollPosition))
        XCTAssertNotNil(MIDITrigger(learning: msg(0xB0, 7, 0), for: .scrollPosition))
    }

    func testProgramBoundToActionBeatsSongSelection() {
        var m = MIDIMapping(listenChannel: 0)
        m.assign(MIDITrigger(.programChange, 100), to: .nextSong)
        XCTAssertEqual(m.resolve(msg(0xC0, 99)), .perform(.nextSong))
        XCTAssertEqual(m.resolve(msg(0xC0, 4)), .selectSongProgram(5))
    }

    func testCodableRoundTrip() throws {
        var m = MIDIMapping(listenChannel: 3)
        m.assign(MIDITrigger(.note, 40, channel: 3), to: .keyUp)
        let back = try JSONDecoder().decode(MIDIMapping.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back, m)
    }
}

final class ExtraBindingTests: XCTestCase {
    /// A second control (e.g. a controller's CC) pages alongside the first (a note).
    func testSecondControlPagesAlongsideFirst() {
        var m = MIDIMapping()
        m.extraBindings[StageAction.pageDown.rawValue] = MIDITrigger(.controlChange, 80)
        m.extraBindings[StageAction.pageUp.rawValue] = MIDITrigger(.controlChange, 81)
        XCTAssertEqual(m.resolve(.controlChange(channel: 1, controller: 80, value: 127)), .perform(.pageDown))
        XCTAssertEqual(m.resolve(.controlChange(channel: 1, controller: 81, value: 127)), .perform(.pageUp))
        XCTAssertEqual(m.resolve(.noteOn(channel: 1, note: 1, velocity: 127)), .perform(.pageDown))
        XCTAssertNil(m.resolve(.controlChange(channel: 1, controller: 80, value: 0)))
    }
    /// New installs have no second controls; saved ones keep theirs.
    func testNoSecondControlsByDefault() throws {
        XCTAssertTrue(MIDIMapping().extraBindings.isEmpty)
        XCTAssertNil(MIDIMapping().resolve(.controlChange(channel: 1, controller: 80, value: 127)))
        let saved = #"{"listenChannel":1,"programChangeSelectsSong":true,"bindings":{},"extraBindings":{"pageUp":{"kind":"controlChange","number":81}}}"#
        let m = try JSONDecoder().decode(MIDIMapping.self, from: Data(saved.utf8))
        XCTAssertEqual(m.extraBindings[StageAction.pageUp.rawValue], MIDITrigger(.controlChange, 81))
    }
}

final class ScrollKnobTests: XCTestCase {
    func testKnobResolvesRawValues() {
        var m = MIDIMapping()
        m.assign(MIDITrigger(.controlChange, 3), to: .scrollKnob)
        XCTAssertEqual(m.resolve(.controlChange(channel: 1, controller: 3, value: 40)), .scrollKnob(40))
        XCTAssertEqual(m.resolve(.controlChange(channel: 1, controller: 3, value: 0)), .scrollKnob(0))   // 0 is a value, not a release
        XCTAssertEqual(m.resolve(.controlChange(channel: 1, controller: 2, value: 127)), .scroll(1))    // absolute scroll still works
    }
    func testTrackerSteps() {
        var k = KnobTracker()
        XCTAssertEqual(k.steps(for: 52), 0)       // first value is only a reference
        XCTAssertEqual(k.steps(for: 55), 3)
        XCTAssertEqual(k.steps(for: 49), -6)
        XCTAssertEqual(k.steps(for: 49), 0)
    }
    func testTrackerWrapAndEnds() {
        var k = KnobTracker()
        _ = k.steps(for: 125)
        XCTAssertEqual(k.steps(for: 1), 4)        // wrapped 125 → 1 going up
        XCTAssertEqual(k.steps(for: 126), -3)     // wrapped 1 → 126 going down
        XCTAssertEqual(k.steps(for: 127), 1)
        XCTAssertEqual(k.steps(for: 127), 1)      // held at the top: keep scrolling down
        _ = k.steps(for: 0)
        XCTAssertEqual(k.steps(for: 0), -1)       // held at the bottom: keep scrolling up
    }
    func testLearnAcceptsZeroForKnob() {
        XCTAssertNotNil(MIDITrigger(learning: .controlChange(channel: 1, controller: 3, value: 0), for: .scrollKnob))
        XCTAssertNil(MIDITrigger(learning: .noteOn(channel: 1, note: 3, velocity: 9), for: .scrollKnob))
    }
}

final class DuplicateFilterTests: XCTestCase {
    func testSameMessageOnTwoInputsIsDroppedOnce() {
        var f = DuplicateFilter()
        let m = MIDIMessage.controlChange(channel: 1, controller: 82, value: 127)
        XCTAssertFalse(f.isDuplicate(m, source: 1, at: 10.00))   // USB
        XCTAssertTrue(f.isDuplicate(m, source: 2, at: 10.03))    // same press via Bluetooth
        XCTAssertFalse(f.isDuplicate(m, source: 1, at: 11.00))   // the next real press
    }
    func testRepeatsFromOneInputPass() {
        var f = DuplicateFilter()
        let m = MIDIMessage.controlChange(channel: 1, controller: 3, value: 127)
        XCTAssertFalse(f.isDuplicate(m, source: 1, at: 1.00))
        XCTAssertFalse(f.isDuplicate(m, source: 1, at: 1.02))    // a knob held at the top
    }
    func testDifferentMessagesPass() {
        var f = DuplicateFilter()
        XCTAssertFalse(f.isDuplicate(.controlChange(channel: 1, controller: 82, value: 127), source: 1, at: 1))
        XCTAssertFalse(f.isDuplicate(.controlChange(channel: 1, controller: 80, value: 127), source: 2, at: 1.01))
    }
}

final class SongRuleTests: XCTestCase {
    private func bytes(_ r: SongRule, _ s: SongContext) -> [[UInt8]] { r.messages(for: s).map { [$0.status, $0.data1, $0.data2] } }

    func testHelixSnapshotMatchesTodaysMessage() {
        let r = SongRuleTemplates.helixSnapshot(channel: 2)
        XCTAssertEqual(bytes(r, SongContext(position: 3, snapshot: 4)), [[0xB1, 69, 4]])   // CC 69 = 4 on ch 2
        XCTAssertEqual(bytes(r, SongContext(position: 3)), [])                             // no snapshot: nothing
    }
    func testGuitarEQSendsThreeCCs() {
        let r = SongRuleTemplates.helixGuitar(channel: 2)
        XCTAssertEqual(bytes(r, SongContext(guitar: [64, 56, 69])), [[0xB1, 14, 64], [0xB1, 15, 56], [0xB1, 16, 69]])
        XCTAssertEqual(bytes(r, SongContext()), [])
    }
    func testBackingTracksPerSong() {
        let r = SongRuleTemplates.backingTracksSong()
        XCTAssertEqual(bytes(r, SongContext(position: 1)), [[0xB2, 101, 127]])
        XCTAssertEqual(bytes(r, SongContext(position: 6)), [[0xB2, 106, 127]])
        XCTAssertEqual(bytes(r, SongContext(position: 40)), [])                            // past CC 127
        XCTAssertEqual(bytes(r, SongContext()), [])                                        // not in a set
    }
    func testProgramChangeAndDisabled() {
        var r = SongRuleTemplates.programChange(channel: 5)
        XCTAssertEqual(bytes(r, SongContext(position: 2)), [[0xC4, 1, 0]])
        r.enabled = false
        XCTAssertEqual(bytes(r, SongContext(position: 2)), [])
        XCTAssertEqual(bytes(SongRuleTemplates.morningstarLabels(), SongContext(position: 1)), [])
    }
    func testRulesRoundTripThroughJSON() throws {
        let rules = [SongRuleTemplates.helixSnapshot(channel: 2), SongRuleTemplates.helixGuitar(channel: 2),
                     SongRuleTemplates.morningstarLabels(), SongRuleTemplates.backingTracksSong(), SongRuleTemplates.customCC()]
        let back = try JSONDecoder().decode([SongRule].self, from: JSONEncoder().encode(rules))
        XCTAssertEqual(back, rules)
    }
}

final class SongValueTests: XCTestCase {
    func testSnapshotIsTheGuitarProcessorScene() {
        let song = SongContext(position: 2, snapshot: 3)
        XCTAssertEqual(song.value(SongValueKey.scene), 3)
        let r = SongRuleTemplates.helixSnapshot(channel: 2)
        XCTAssertEqual(r.messages(for: song).map { [$0.status, $0.data1, $0.data2] }, [[0xB1, 69, 3]])
        // The same from the role-keyed table alone.
        let byRole = SongContext(values: [SongValueKey.scene: 3])
        XCTAssertEqual(r.messages(for: byRole).map { [$0.status, $0.data1, $0.data2] }, [[0xB1, 69, 3]])
        XCTAssertEqual(r.songValueKey, SongValueKey.scene)
    }

    func testPresetProgramChange() {
        let r = SongRuleTemplates.helixPreset(channel: 1)
        XCTAssertEqual(r.messages(for: SongContext(values: [SongValueKey.preset: 11])).map { [$0.status, $0.data1] }, [[0xC0, 11]])
        XCTAssertTrue(r.messages(for: SongContext(values: [SongValueKey.preset: 128])).isEmpty)
        XCTAssertTrue(r.messages(for: SongContext()).isEmpty)
        XCTAssertEqual(r.summary, "Program = song's preset, ch 1")
        XCTAssertTrue(r.sameKind(as: SongRuleTemplates.helixPreset(channel: 2)))
        XCTAssertFalse(r.sameKind(as: SongRuleTemplates.helixSnapshot(channel: 1)))
    }

    func testFixedProgramChangeUnchanged() {
        let r = SongRule(name: "PC", action: .programChange(.fixed(5)), channel: 1)
        XCTAssertEqual(r.messages(for: SongContext()).map { $0.data1 }, [4])
    }

    func testUnknownRuleIsSkipped() throws {
        let known = try JSONEncoder().encode(SongRuleTemplates.helixSnapshot(channel: 1))
        let json = "[" + String(decoding: known, as: UTF8.self) + #", {"id":"8C062219-9F8D-4452-83D4-EBFFCCD7E72E","name":"x","enabled":true,"channel":1,"action":{"teleport":{}}}]"#
        let r = try JSONDecoder().decode(LossyRules.self, from: Data(json.utf8))
        XCTAssertEqual(r.rules.count, 1)
    }
}
