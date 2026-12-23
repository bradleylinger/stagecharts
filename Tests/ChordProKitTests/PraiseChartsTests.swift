import XCTest
@testable import ChordProKit

final class PraiseChartsTests: XCTestCase {
    func testTitleCompletedFromFileName() {
        let file = "O_Come_All_Ye_Faithful_His_Name_Shall_Be_Passion_Melo..._Chord_Chart_-_C_-_2_Column_Layout"
        XCTAssertEqual(PraiseChartsTitle.complete("O Come All Ye Faithful (His Name Shal...", fileName: file, artist: "Passion / Melodie Malone"),
                       "O Come All Ye Faithful (His Name Shall Be)")
        // Without the artist only the cut word is finished.
        XCTAssertEqual(PraiseChartsTitle.complete("O Come All Ye Faithful (His Name Shal...", fileName: file, artist: nil),
                       "O Come All Ye Faithful (His Name Shall)")
        // A leading upload number is ignored; a title that isn't cut is left alone; another file name doesn't match.
        XCTAssertEqual(PraiseChartsTitle.complete("O Come All Ye Faithful (His Name Shal...", fileName: "01005785-" + file, artist: "Passion"),
                       "O Come All Ye Faithful (His Name Shall Be)")
        XCTAssertNil(PraiseChartsTitle.complete("Holy Forever", fileName: file, artist: nil))
        XCTAssertNil(PraiseChartsTitle.complete("Way Maker...", fileName: file, artist: nil))
    }

    func testCompletedSetsTheTitleDirective() {
        let cho = "{title: O Come All Ye Faithful (His Name Shal...}\n{artist: Passion / Melodie Malone}\n"
        let out = PraiseChartsTitle.completed(cho, fileName: "O_Come_All_Ye_Faithful_His_Name_Shall_Be_Passion_Melo..._Chord_Chart_-_C_-_2_Column_Layout")
        XCTAssertEqual(ChordProSong(out).title, "O Come All Ye Faithful (His Name Shall Be)")
    }

    func testHeaderArtistWithoutWebsiteOrPage() {
        XCTAssertEqual(ChordSheetLayout.artist("www.praisecharts.com/75675"), "")
        XCTAssertEqual(ChordSheetLayout.artist("Passion / Melodie Malone   Page 1 of 2"), "Passion / Melodie Malone")
        XCTAssertEqual(ChordSheetLayout.artist("Chris Tomlin"), "Chris Tomlin")
    }

    /// Chords in plain (not bold) type, a little smaller than the words, as PraiseCharts sets them.
    func testRelaxedChordsBySize() {
        func row(_ text: String, y: CGFloat, size: CGFloat, x0: CGFloat = 72) -> [PDFGlyph] {
            var x = x0
            return text.compactMap { ch -> PDFGlyph? in
                defer { x += ch == " " ? size * 0.6 : size * 0.55 }
                return ch == " " ? nil : PDFGlyph(char: ch, rect: CGRect(x: x, y: y, width: size * 0.5, height: size), bold: false, size: size)
            }
        }
        var g: [PDFGlyph] = []
        g += row("Song", y: 740, size: 26)
        g += row("Verse 1", y: 700, size: 10)
        g += row("C       G/B", y: 686, size: 9.2)
        g += row("Joyful and triumphant", y: 675, size: 10)
        g += row("C", y: 661, size: 9.2)
        g += row("O come let us adore Him", y: 650, size: 10)
        g += row("Am7     G", y: 636, size: 9.2)
        g += row("O come ye to Bethlehem", y: 625, size: 10)
        g += row("F    G", y: 611, size: 9.2)
        g += row("Born the King of Angels", y: 600, size: 10)
        let cho = ChordSheetLayout.chordPro(pages: [g], relaxed: true)
        XCTAssertTrue(cho.contains("[C]Joyful"), cho)
        XCTAssertTrue(cho.contains("[C]O come let us adore Him"), cho)    // a lone "C" in chord size
    }

    func testWordsThatStartWithANoteAreNotChords() {
        for word in ["End", "Ending", "Amen", "Bend", "Each", "Do", "Gone"] where word != "Do" {
            XCTAssertNil(Transposer.transposeChord(word, by: 2, preferFlats: false), word)
        }
        for chord in ["E", "Esus", "B(4)", "F#/A#", "Cmaj7", "Am7b5", "C6/9", "Dsus4/F#", "Gadd9", "Bbm(maj7)", "Cmi7",
                      "Cma7", "C°7", "Cø", "E7#9", "Csus2sus4", "C2(no3)", "C7alt", "Ab-7", "C+", "C*"] {
            XCTAssertNotNil(Transposer.transposeChord(chord, by: 2, preferFlats: false), chord)
        }
    }

    func testSectionLabelsWithRepeatsAndEndings() {
        for label in ["End", "Ending", "Bridge (4x)", "Chorus x2", "Tag 3x", "Final Chorus", "Pre Chorus", "Post-Chorus",
                      "Outro:", "Verse 1/2", "Instrumental (repeat)", "Bridge [x4]"] {
            XCTAssertTrue(ChordProSong.looksLikeSectionLabel(label), label)
        }
        for line in ["The end of the road", "Bridge over troubled water", "Endless"] {
            XCTAssertFalse(ChordProSong.looksLikeSectionLabel(line), line)
        }
        XCTAssertEqual(ChordSheetLayout.labelCase("BRIDGE (4X)"), "Bridge (4x)")
        XCTAssertEqual(ChordSheetLayout.labelCase("Chorus x2"), "Chorus x2")
    }
}
