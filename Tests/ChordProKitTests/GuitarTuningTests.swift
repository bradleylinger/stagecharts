import XCTest
@testable import ChordProKit

final class GuitarTuningTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(GuitarTuning.parse("DADGAD")?.name, "DADGAD")
        XCTAssertEqual(GuitarTuning.parse("D A D G A D")?.name, "DADGAD")
        XCTAssertEqual(GuitarTuning.parse("dadgad")?.notes, [38, 45, 50, 55, 57, 62])
        XCTAssertEqual(GuitarTuning.parse("Drop D")?.notes, [38, 45, 50, 55, 59, 64])
        XCTAssertEqual(GuitarTuning.parse("open g")?.name, "Open G")
        XCTAssertEqual(GuitarTuning.parse("DGDGBD")?.name, "Open G")
        XCTAssertEqual(GuitarTuning.parse("Eb")?.name, "Half step down")
        XCTAssertEqual(GuitarTuning.parse("Eb Ab Db Gb Bb Eb")?.name, "Half step down")
        XCTAssertEqual(GuitarTuning.parse("EADGBE")?.isStandard, true)
        XCTAssertEqual(GuitarTuning.parse("C G D G B D")?.name, "CGDGBD")
        XCTAssertEqual(GuitarTuning.parse("C G D G B D")?.notes, [36, 43, 50, 55, 59, 62])
        XCTAssertNil(GuitarTuning.parse("banana"))
        XCTAssertNil(GuitarTuning.parse("DADG"))
    }

    /// Every shape plays exactly the chord's notes, with the bass lowest.
    func check(_ chord: String, _ t: GuitarTuning) -> [GuitarFingering] {
        let c = ChordSpelling.parse(chord)!
        let fs = Guitar.fingerings(for: c, tuning: t)
        XCTAssertFalse(fs.isEmpty, "\(chord) in \(t.name)")
        for f in fs {
            let played = f.frets.indices.filter { f.frets[$0] >= 0 }
            let notes = played.map { (t.notes[$0] + f.frets[$0]) % 12 }
            XCTAssertTrue(Set(notes).isSubset(of: Set(c.pitchClasses)), "\(chord) \(f.tab) in \(t.name)")
            XCTAssertEqual(notes.first, c.bass ?? c.root, "\(chord) \(f.tab) bass in \(t.name)")
        }
        return fs
    }

    func testAlternateTuningShapes() {
        let dadgad = GuitarTuning.parse("DADGAD")!
        for t in GuitarTuning.presets {
            for chord in ["D", "G", "A", "Bm", "Em", "C", "F#m", "Dsus4", "G/B", "Asus4", "D/F#", "Em7"] { _ = check(chord, t) }
        }
        let d = check("D", dadgad), g = check("G", dadgad), a = check("A", dadgad), bm = check("Bm", dadgad)
        for (n, fs) in [("D", d), ("G", g), ("A", a), ("Bm", bm)] {
            print("DADGAD", n.padding(toLength: 4, withPad: " ", startingAt: 0), fs.prefix(4).map(\.tab).joined(separator: "  "))
        }
        // DADGAD favours open strings: the first D shape rings at least three of them.
        XCTAssertGreaterThanOrEqual(d[0].frets.filter { $0 == 0 }.count, 3)
        let openG = GuitarTuning.parse("Open G")!
        XCTAssertEqual(check("G", openG).first?.tab, "x00000")   // root in the bass, so the low D is muted
        // Standard tuning is unchanged.
        XCTAssertEqual(Guitar.fingerings(for: ChordSpelling.parse("D")!).first?.tab, "xx0232")
    }
}
