import XCTest
@testable import ChordProKit

final class ChordProHTMLTests: XCTestCase {
    let song = ChordProSong("""
    {title: Test <Song>}
    {artist: A & B}
    {key: G}

    {start_of_verse: Verse 1}
    [G]Amazing [C]grace how [G]sweet
    | [G] . . | [D] |
    {end_of_verse}

    {comment: Build}
    {soc}
    Just words here
    {eoc}
    """)

    func testEscapesAndStructure() {
        let h = ChordProHTML.fragment(song, keyLine: "Key G")
        XCTAssertTrue(h.contains("<h1>Test &lt;Song&gt;</h1>"))
        XCTAssertTrue(h.contains("A &amp; B"))
        XCTAssertTrue(h.contains("<h2>VERSE 1</h2>"))
        XCTAssertTrue(h.contains("<b>C</b><i>grace </i>"))
        XCTAssertTrue(h.contains("<b>\u{00A0}</b><i>how </i>"))
        XCTAssertTrue(h.contains("class=\"chorus\""))
        XCTAssertTrue(h.contains("Just words here"))
        XCTAssertFalse(h.contains("<script"))
    }

    func testWordsOnly() {
        let h = ChordProHTML.fragment(song, chords: false)
        XCTAssertTrue(h.contains("<div class=\"l\">Amazing grace how sweet</div>"))
        XCTAssertFalse(h.contains("<b>"))
        XCTAssertFalse(h.contains("| ."))           // bar lines are left out
    }

    func testJoinSyllables() {
        XCTAssertEqual(ChordProHTML.joinSyllables("A - mazing grace how  sweet"), "Amazing grace how sweet")
        XCTAssertEqual(ChordProHTML.joinSyllables("I have al - read - y come"), "I have already come")
        // A dash between two whole words looks the same as a split syllable, so it is joined too (rare in lyrics).
        XCTAssertEqual(ChordProHTML.joinSyllables("Then - and now"), "Thenand now")
    }

    func testSplitKeepsSpacesWithWords() {
        XCTAssertEqual(ChordProHTML.split("Amazing grace "), ["Amazing ", "grace "])
        XCTAssertEqual(ChordProHTML.split("a"), ["a"])
        XCTAssertEqual(ChordProHTML.split(""), [])
    }
}
