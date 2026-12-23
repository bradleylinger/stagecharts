import XCTest
@testable import ChordProKit

final class ChartCheckTests: XCTestCase {
    let chart = """
    {title: Test}
    {key: E}

    {comment: Chorus 1}
    [E]Please [G#m]celebrate me [F#m]home
    [F#/A#]And I can recall
    [A]Play me [Am/C]one more [D]song

    {comment: Chorus 2}
    [F/A#]And I can recall
    [F#/A#]whenever [(E)]home [F]end [C]and [G]so
    """

    func testUnusualChordsForTheKey() {
        let d = ChordCheck.doubtful(in: chart)
        XCTAssertEqual(d.map(\.chord), ["F/A#", "F"])
        XCTAssertEqual(d.first?.suggestion, "F#/A#")
        XCTAssertEqual(d.first?.count, 1)
        XCTAssertNil(d.last?.suggestion)
        XCTAssertTrue(ChordCheck.doubtful(in: "{title: x}\n[F]no key here").isEmpty)
        // Minor key: Am's V (E) and ♭VII (G) are fine, F#7 isn't.
        XCTAssertEqual(ChordCheck.doubtful(in: "{key: Am}\n[Am]a [E]b [G]c [F]d [F#7]e").map(\.chord), ["F#7"])
    }

    func testStampTellsEditedFromUnedited() {
        let stamped = ConversionStamp.stamped(chart)
        XCTAssertEqual(ConversionStamp.version(of: stamped), ConversionStamp.converterVersion)
        XCTAssertEqual(ConversionStamp.isUnedited(stamped), true)
        // Details (key, title, tempo) and spacing aren't hand edits of the chart.
        var details = ChordProDocument.setting("key", to: "F", in: stamped)
        details = ChordProDocument.setting("title", to: "Other", in: details).replacingOccurrences(of: "Please [G#m]", with: "Please  [G#m]")
        XCTAssertEqual(ConversionStamp.isUnedited(details), true)
        XCTAssertEqual(ConversionStamp.isUnedited(stamped.replacingOccurrences(of: "[F/A#]", with: "[F#/A#]")), false)
        XCTAssertNil(ConversionStamp.isUnedited(chart))
        XCTAssertEqual(ConversionStamp.version(of: chart), 1)
    }

    func testMergeKeepsTitleAndDetails() {
        let old = "{title: Fixed Title}\n{x_source: onsong-songselect}\n{x_original: a.pdf}\n{x_import: onsong 7}\n{ccli: 123}\n\n[C]old"
        let new = ConversionStamp.stamped("{title: Fixed Ti...}\n{x_source: chord-chart}\n{key: C}\n\n[C]new")
        let m = ConversionStamp.merged(old: old, new: new)
        let s = ChordProSong(m)
        XCTAssertEqual(s.title, "Fixed Title")
        XCTAssertEqual(s.meta["x_original"], "a.pdf")
        XCTAssertEqual(s.meta["x_import"], "onsong 7")
        XCTAssertEqual(s.ccli, "123")
        XCTAssertEqual(s.meta["x_source"], "onsong-songselect")
        XCTAssertTrue(m.contains("[C]new"))
        XCTAssertEqual(ConversionStamp.isUnedited(m), true)
    }
}
