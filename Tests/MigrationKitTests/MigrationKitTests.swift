import XCTest
import ChordProKit
@testable import MigrationKit

final class ZipArchiveTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    #if os(macOS)
    /// An archive made by macOS (deflated entries, a subfolder, a UTF-8 name) reads back byte for byte.
    func testReadsWhatDittoWrites() throws {
        let src = dir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        let big = String(repeating: "Amazing grace how sweet the sound\n", count: 2000)
        try big.write(to: src.appendingPathComponent("song.txt"), atomically: true, encoding: .utf8)
        try Data((0..<5000).map { UInt8($0 % 251) }).write(to: src.appendingPathComponent("Sub/bytes.bin"))
        try "Café".write(to: src.appendingPathComponent("Sub/Naïve – song.onsong"), atomically: true, encoding: .utf8)
        let zip = dir.appendingPathComponent("a.zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--sequesterRsrc", src.path, zip.path]
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)

        let z = try ZipArchive(url: zip)
        let song = try XCTUnwrap(z.entry("song.txt"))
        XCTAssertEqual(String(data: try z.contents(of: song), encoding: .utf8), big)
        XCTAssertEqual(try z.contents(of: XCTUnwrap(z.entry("Sub/bytes.bin"))), Data((0..<5000).map { UInt8($0 % 251) }))
        XCTAssertNotNil(z.entry("Sub/Naïve – song.onsong"))

        let out = dir.appendingPathComponent("out", isDirectory: true)
        try z.extract(to: out)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("Sub/Naïve – song.onsong"), encoding: .utf8), "Café")
    }
    #endif

    /// A stored (uncompressed) archive from another tool, and one whose entry would escape the folder.
    func testStoredEntriesAndUnsafePaths() throws {
        let ok = makeStoredZip([("a/b.txt", Data("hello".utf8)), ("c.txt", Data())])
        let z = try ZipArchive(data: ok)
        XCTAssertEqual(z.entries.map(\.path), ["a/b.txt", "c.txt"])
        XCTAssertEqual(try z.contents(of: z.entries[0]), Data("hello".utf8))
        XCTAssertEqual(try z.contents(of: z.entries[1]), Data())

        for bad in ["../evil.txt", "a/../../evil.txt", "/etc/evil"] {
            let z = try ZipArchive(data: makeStoredZip([(bad, Data("x".utf8))]))
            XCTAssertThrowsError(try z.extract(to: dir.appendingPathComponent("out", isDirectory: true)), bad)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    }

    /// A real backup, when one is given (ONSONG_BACKUP=/path): every entry reads and the database comes out whole.
    /// Nothing from it is kept in the repository.
    func testRealBackupIfGiven() throws {
        guard let path = ProcessInfo.processInfo.environment["ONSONG_BACKUP"] else { throw XCTSkip("set ONSONG_BACKUP") }
        let z = try ZipArchive(url: URL(fileURLWithPath: path))
        var bytes: UInt64 = 0
        for e in z.entries where !e.isDirectory {
            let d = try z.contents(of: e)
            XCTAssertEqual(UInt64(d.count), e.size, e.path)
            bytes += e.size
        }
        let db = try z.contents(of: XCTUnwrap(z.entry("OnSong.sqlite3")))
        XCTAssertEqual(String(data: db.prefix(15), encoding: .ascii), "SQLite format 3")
        print("REAL BACKUP: \(z.entries.count) entries, \(bytes / 1_000_000) MB")
    }

    func testNotAZip() {
        XCTAssertThrowsError(try ZipArchive(data: Data("SQLite format 3\0 and then some".utf8)))
        XCTAssertThrowsError(try ZipArchive(data: Data()))
    }

    /// A minimal zip with stored entries (method 0).
    private func makeStoredZip(_ files: [(String, Data)]) -> Data {
        var out = Data(), central = Data()
        func u16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        for (name, data) in files {
            let n = Data(name.utf8)
            let offset = out.count
            let local: [Data] = [u32(0x04034b50), u16(20), u16(0x0800), u16(0), u16(0), u16(0), u32(0),
                                 u32(data.count), u32(data.count), u16(n.count), u16(0), n, data]
            local.forEach { out.append($0) }
            let entry: [Data] = [u32(0x02014b50), u16(20), u16(20), u16(0x0800), u16(0), u16(0), u16(0), u32(0),
                                 u32(data.count), u32(data.count), u16(n.count), u16(0), u16(0), u16(0), u16(0), u32(0),
                                 u32(offset), n]
            entry.forEach { central.append($0) }
        }
        let cdOffset = out.count
        out.append(central)
        let end: [Data] = [u32(0x06054b50), u16(0), u16(0), u16(files.count), u16(files.count), u32(central.count),
                           u32(cdOffset), u16(0)]
        end.forEach { out.append($0) }
        return out
    }
}

final class OnSongTextTests: XCTestCase {
    /// OnSong's own sample: title, byline, metadata, "Verse 1:" sections, inline chords.
    func testHeaderAndInlineChords() {
        let text = """
        Welcome To OnSong
        OnSong Team
        Key: C
        Tempo: 85
        Time: 4/4

        Verse 1:
        to get [C]started with OnSong, [F]tap "Songs"
        you can [C]use this to manage your [G]music

        Pre Chorus:
        [Am]la la
        """
        let out = OnSongText.chordPro(text)
        let song = ChordProSong(out)
        XCTAssertEqual(song.title, "Welcome To OnSong")
        XCTAssertEqual(song.artists, ["OnSong Team"])
        XCTAssertEqual(song.key, Key("C"))
        XCTAssertEqual(song.tempo, "85")
        XCTAssertEqual(song.time, "4/4")
        XCTAssertTrue(out.contains("{comment: Verse 1}"), out)
        XCTAssertTrue(out.contains("{comment: Pre Chorus}"), out)
        XCTAssertTrue(out.contains("to get [C]started with OnSong, [F]tap"), out)
    }

    /// A title, a blank line, then chords written above the lyrics: no artist; the chords land in the line.
    func testChordsOverLyrics() {
        let text = """
        Blessed Assurance

        Verse 1
                   D       G        D
        Blessed assurance, Jesus is mine
        """
        let (h, _) = OnSongText.split(text)
        XCTAssertEqual(h.title, "Blessed Assurance")
        XCTAssertNil(h.artist)
        let out = OnSongText.chordPro(text, key: Key("D"))
        XCTAssertTrue(out.contains("Blessed ass[D]urance, [G]Jesus is [D]mine"), out)   // D over "-sur-", as written
        XCTAssertFalse(out.contains("\n\n\n"), out)
        XCTAssertEqual(ChordProSong(out).key, Key("D"))
    }

    /// Metadata after a blank line, capo and flow kept, the database's CCLI used when the text has none.
    func testMetadataAfterBlankAndExtras() {
        let text = """
        Great Is Thy Faithfulness

        Key: D
        Capo: 2
        Flow: V1 C V2 C
        Keywords: hymn

        Verse 1:
        [D]Great is Thy [G]faithfulness
        """
        let out = OnSongText.chordPro(text, ccli: "18723", source: "onsong")
        let song = ChordProSong(out)
        XCTAssertEqual(song.title, "Great Is Thy Faithfulness")
        XCTAssertEqual(song.key, Key("D"))
        XCTAssertEqual(song.ccli, "18723")
        XCTAssertTrue(out.contains("{capo: 2}"), out)
        XCTAssertTrue(out.contains("{x_flow: V1 C V2 C}"), out)
        XCTAssertTrue(out.contains("{x_keywords: hymn}"), out)
        XCTAssertTrue(out.contains("{x_source: onsong}"), out)
        XCTAssertFalse(out.contains("Key: D"), "metadata isn't left in the lyrics")
    }

    /// ChordPro tags in an OnSong chart, and a lyric ending in a colon mid-verse stays a lyric.
    func testChordProTagsAndColonLyric() {
        let text = """
        {title: How Great}
        {artist: Someone}
        {key: G}

        {start_of_chorus}
        [G]Then sings my [C]soul, and I say:
        How great Thou art
        {end_of_chorus}
        """
        let out = OnSongText.chordPro(text)
        let song = ChordProSong(out)
        XCTAssertEqual(song.title, "How Great")
        XCTAssertEqual(song.artists, ["Someone"])
        XCTAssertEqual(song.key, Key("G"))
        XCTAssertTrue(out.contains("{start_of_chorus}"), out)
        XCTAssertTrue(out.contains("and I say:"), out)
        XCTAssertFalse(out.contains("{comment: [G]"), out)
    }

    /// Real OnSong charts, when a folder of them is given (ONSONG_TEXTS=/dir of .txt): each converts with a title,
    /// sections and its chords (lyric-only sheets have none), no metadata left in the lyrics, and the ChordPro is written next to it (.chordpro) for reading. Nothing from it is kept in the repository.
    func testRealChartsIfGiven() throws {
        guard let dir = ProcessInfo.processInfo.environment["ONSONG_TEXTS"] else { throw XCTSkip("set ONSONG_TEXTS") }
        let url = URL(fileURLWithPath: dir)
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).filter { $0.pathExtension == "txt" }
        XCTAssertFalse(files.isEmpty)
        for f in files {
            let out = OnSongText.chordPro(try String(contentsOf: f, encoding: .utf8), title: f.deletingPathExtension().lastPathComponent)
            let song = ChordProSong(out)
            let source = try String(contentsOf: f, encoding: .utf8)
            let chords = song.sections.flatMap(\.lines).reduce(0) { n, l in
                if case .lyrics(let segs) = l { return n + segs.filter { $0.chord != nil }.count }; return n }
            if source.contains("[") { XCTAssertGreaterThan(chords, 6, f.lastPathComponent) }     // lyric-only sheets have none
            XCTAssertNotEqual(song.title, "Untitled", f.lastPathComponent)
            XCTAssertFalse(song.sections.isEmpty, f.lastPathComponent)
            for meta in ["CCLI:", "Copyright:", "Key:", "Tempo:"] {
                XCTAssertFalse(out.contains("\n" + meta), "\(f.lastPathComponent): \(meta) left in the lyrics")
            }
            try out.write(to: f.deletingPathExtension().appendingPathExtension("chordpro"), atomically: true, encoding: .utf8)
        }
    }

    /// The database's title fills in for a chart that starts straight into the song.
    func testNoTitleLine() {
        let out = OnSongText.chordPro("Verse:\n[A]Hallelujah", title: "Hallelujah")
        XCTAssertEqual(ChordProSong(out).title, "Hallelujah")
        XCTAssertTrue(out.contains("{comment: Verse}"), out)
    }
}
