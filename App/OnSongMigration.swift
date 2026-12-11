import Foundation
import PDFKit
import SQLite3
import ChordProKit
import MigrationKit

/// OnSong → StageCharts, from an OnSong backup (.backup: a zip of OnSong.sqlite3 and the chart files).
/// Songs typed in OnSong become transposable ChordPro; PDF charts are read for chords (a chart with enough of them
/// becomes transposable too) or kept as the original document; Word, Pages and photos are kept as PDFs. Keys,
/// capos, sticky notes and set lists (with each song's key and capo in the set) come across. Works on the Mac and
/// iPad. Each song is tagged {x_import: onsong <id>}, so running it again only adds what's new.
struct OnSongMigration: MigrationSource {
    let id = "onsong"
    let name = "OnSong"
    let icon = "music.note.list"
    let fileDescription = "your OnSong backup (a .backup file)"
    let exportSteps = [
        "Open the Utilities menu (the gear in OnSong's menu bar) and choose Backup.",
        "Back up your library, saving the file to Files, iCloud Drive, Dropbox or Google Drive. Or use the backup OnSong already makes automatically.",
        "Here, choose that .backup file.",
    ]
    let comesAcross = [
        "Songs typed in OnSong, as charts you can transpose",
        "PDF charts (read for chords where possible, else kept as the PDF)",
        "Word, Pages and photo charts, kept as PDFs",
        "Each song's key, capo and sticky notes",
        "Set lists, with each song's key and capo in the set",
    ]
    let staysBehind = [
        "Audio, video and images linked to songs (OnSong leaves these out of backups)",
        "Drawings and highlights on charts",
        "MIDI and other per-song automation: set it up in the Rig",
    ]

    func accepts(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "backup" || url.pathExtension.lowercased() == "zip",
              let z = try? ZipArchive(url: url) else { return false }
        return z.entry("OnSong.sqlite3") != nil
    }

    // MARK: Run

    private struct Song {
        let id, title: String
        let byline, content, provider, path, ccli, key, transposedKey, notesJSON: String?
        let usefile: Bool
        let capo: Int
    }

    /// One song, ready to write.
    private enum Prepared {
        case chart(String, Kind)
        case document(pdf: Data, kind: String)
        case failed(String)
        case missing
        enum Kind { case typed, fromPDF, fromSongSelect }
    }

    func run(_ url: URL, into library: SongLibrary, progress: @escaping @MainActor (MigrationProgress) -> Void) async throws -> MigrationReport {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("onsong-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }

        // 1. Unpack.
        progress(MigrationProgress(step: "Unpacking the backup…"))
        try await Task.detached(priority: .userInitiated) {
            let z: ZipArchive
            do { z = try ZipArchive(url: url) } catch { throw Self.err("That isn't an OnSong backup (it's not a zip file).") }
            guard z.entry("OnSong.sqlite3") != nil else { throw Self.err("That zip file has no OnSong library in it (no OnSong.sqlite3).") }
            try z.extract(to: work)
        }.value

        // 2. Read the library.
        progress(MigrationProgress(step: "Reading the OnSong library…"))
        let dbURL = work.appendingPathComponent("OnSong.sqlite3")
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw Self.err("Couldn't read the OnSong library in the backup.")
        }
        defer { sqlite3_close(db) }
        let songs = Self.query(db, "select ID, title, byline, content, providerName, usefile, filepath, ccli, key, transposedKey, capo, notes from Song where deleted = 0") { r in
            Song(id: r.text(0) ?? "", title: r.text(1)?.nonEmpty ?? "Untitled", byline: r.text(2)?.nonEmpty, content: r.text(3),
                 provider: r.text(4), path: r.text(6), ccli: r.text(7)?.nonEmpty, key: r.text(8)?.nonEmpty,
                 transposedKey: r.text(9)?.nonEmpty, notesJSON: r.text(11), usefile: r.int(5) != 0, capo: r.int(10))
        }.filter { $0.id != "welcome_to_onsong" && $0.title != "Welcome To OnSong" }
        let mediaLinks = Self.query(db, "select count(distinct songID) from SongMedia") { $0.int(0) }.first ?? 0

        // What's here already: songs from an earlier run of this backup, else the same CCLI number, else the same
        // title (a library brought over before songs were tagged, or the same song added by hand).
        var byImport: [String: String] = [:], byCCLI: [String: String] = [:], byTitle: [String: String] = [:]
        for f in library.songs {
            if let tag = f.song.meta["x_import"], tag.hasPrefix("onsong ") { byImport[String(tag.dropFirst(7))] = f.id }
            if let c = f.song.ccli, byCCLI[c] == nil { byCCLI[c] = f.id }
            let t = f.song.title.lowercased()
            if byTitle[t] == nil { byTitle[t] = f.id }
        }

        // 3. Songs.
        var typed: [String] = [], fromPDF: [String] = [], fromSongSelect: [String] = [], documents: [String] = []
        var alreadyHad: [String] = [], missing: [String] = [], failed: [String] = [], flows: [String] = []
        var fileFor: [String: String] = [:]                  // OnSong song ID → StageCharts file id
        var settingsChanges: [(String, (inout SongSettings) -> Void)] = []

        for (n, s) in songs.enumerated() {
            progress(MigrationProgress(step: s.title, done: n, total: songs.count))
            if let existing = byImport[s.id] ?? s.ccli.flatMap({ byCCLI[$0] }) ?? byTitle[s.title.lowercased()] {
                fileFor[s.id] = existing; alreadyHad.append(s.title); continue
            }
            let prepared = await prepare(s, in: work)
            let tag = "{x_import: onsong \(s.id)}"
            do {
                let fileName: String
                var transposable = true
                switch prepared {
                case .missing:
                    missing.append(s.title); continue
                case .failed(let why):
                    failed.append("\(s.title) (\(why))"); continue
                case .chart(var text, let kind):
                    text = Self.adding([tag] + (s.byline.map { ["{artist: \($0)}"] } ?? []), to: text)
                    let song = ChordProSong(text)
                    fileName = library.uniqueFileName(song.title == "Untitled" ? s.title : song.title, ext: "chordpro")
                    try library.addSong(fileName: fileName, raw: text)
                    switch kind {
                    case .typed: typed.append(s.title)
                    case .fromPDF: fromPDF.append(s.title)
                    case .fromSongSelect: fromSongSelect.append(s.title)
                    }
                    if song.meta["x_flow"] != nil { flows.append(s.title) }
                case .document(let pdf, let kind):
                    // Keep the original document; a small stub carries title, artist, key and CCLI #.
                    let pdfName = library.uniqueFileName(s.title, ext: "pdf", in: library.pdfFolder)
                    var stub = ["{title: \(s.title)}", "{x_pdf: \(pdfName)}", "{x_doc: \(kind)}", tag]
                    if let a = s.byline { stub.append("{artist: \(a)}") }
                    if let k = (s.key ?? s.transposedKey).flatMap(Key.init) { stub.append("{key: \(k.description)}") }
                    if let c = s.ccli { stub.append("{ccli: \(c)}") }
                    fileName = library.uniqueFileName(s.title, ext: "chordpro")
                    try library.addSong(fileName: fileName, raw: stub.joined(separator: "\n") + "\n", pdf: (pdfName, pdf))
                    documents.append(s.title)
                    transposable = false
                }
                fileFor[s.id] = fileName

                // Key / capo: OnSong's transposedKey is the key it's played in; the capo gives the shapes.
                var semis: Int?
                if transposable, let raw = DocumentConversion.readText(library.folder.appendingPathComponent(fileName)),
                   let chartKey = ChordProSong(raw).key, let sounding = s.transposedKey.flatMap(Key.init) {
                    semis = chartKey.semitones(to: sounding)
                }
                let notes = Self.stickyNotes(from: s.notesJSON)
                let capo = s.capo
                settingsChanges.append((fileName, { st in
                    if let semis, semis != 0 { st.semitones = semis }
                    if capo > 0 { st.capo = capo }
                    if !notes.isEmpty { st.notes = notes }
                }))
            } catch {
                failed.append("\(s.title) (\(error.localizedDescription))")
            }
            if n % 10 == 0 { await Task.yield() }
        }
        progress(MigrationProgress(step: "Saving songs…", done: songs.count, total: songs.count))
        library.reload()
        library.changing(.onSong) { library.updateMany(settingsChanges) }

        // 4. Set lists (named by date when OnSong's has no name).
        progress(MigrationProgress(step: "Bringing in set lists…"))
        let items = Self.query(db, "select setID, songID, orderIndex, transposedKey, capo from SongSetItem order by setID, orderIndex") { r in
            (set: r.text(0) ?? "", song: r.text(1) ?? "", key: r.text(3)?.nonEmpty, capo: r.int(4))
        }
        let itemsBySet = Dictionary(grouping: items, by: \.set)
        let sets = Self.query(db, "select ID, title, datetime, created from SongSet") { r in
            (id: r.text(0) ?? "", title: r.text(1)?.nonEmpty, date: r.double(2) > 0 ? r.double(2) : r.double(3))
        }
        var newSets: [SetList] = []
        var skippedItems = 0
        for s in sets {
            var setItems: [SetItem] = []
            for it in itemsBySet[s.id] ?? [] {
                guard let fid = fileFor[it.song], let f = library.song(id: fid) else { skippedItems += 1; continue }
                var item = SetItem(songID: fid)
                if f.song.source.isTransposable, let k = it.key.flatMap(Key.init), let ck = f.song.key {
                    let semis = ck.semitones(to: k)
                    if semis != 0 { item.semitones = semis }
                }
                if it.capo > 0 { item.capo = it.capo }
                if item.semitones != nil || item.capo != nil { item.keySet = library.stamp(.onSong) }
                setItems.append(item)
            }
            guard !setItems.isEmpty else { continue }
            let date = Self.date(s.date)
            let name = s.title ?? date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
            newSets.append(SetList(id: Self.stableUUID(s.id), name: name, date: date, items: setItems))
        }
        let hadSets = Set(library.setLists.map(\.id))
        let updatedSets = newSets.filter { hadSets.contains($0.id) }.count
        library.replaceOrAddSets(newSets)

        // 5. What happened.
        let added = typed.count + fromPDF.count + fromSongSelect.count + documents.count
        let newSetCount = newSets.count - updatedSets
        var headline = "Brought in \(added) song\(added == 1 ? "" : "s") and \(newSetCount) set list\(newSetCount == 1 ? "" : "s") from OnSong."
        if updatedSets > 0 { headline += " Updated \(updatedSets) set list\(updatedSets == 1 ? "" : "s") brought in before." }
        var r = MigrationReport(headline: headline)
        // Every song OnSong listed is accounted for: brought in, already here, or listed below as missing or failed.
        let accounted = added + alreadyHad.count + missing.count + failed.count
        let here = songs.filter { fileFor[$0.id].map { library.song(id: $0) != nil } ?? false }.count
        r.groups.append(.init(title: "Checked", detail: "OnSong's backup lists \(songs.count) song\(songs.count == 1 ? "" : "s"): \(added) brought in, \(alreadyHad.count) already here, \(missing.count + failed.count) couldn't come across\(accounted == songs.count ? "" : " (\(songs.count - accounted) not accounted for)"). \(here) of them are in your library now. OnSong and its backup file weren't changed, and your library was backed up first (Settings → Library & sync).", tone: accounted == songs.count && here == added + alreadyHad.count ? .done : .problem))
        func group(_ title: String, _ items: [String], _ detail: String? = nil, _ tone: MigrationReport.Group.Tone = .done) {
            if !items.isEmpty { r.groups.append(.init(title: "\(title) (\(items.count))", detail: detail, items: items, tone: tone)) }
        }
        group("Typed charts, ready to transpose", typed)
        group("PDF charts converted to transposable charts", fromPDF + fromSongSelect,
              fromSongSelect.isEmpty ? nil : "\(fromSongSelect.count) came from OnSong's SongSelect integration.")
        group("Kept as the original document", documents,
              "StageCharts shows these as they are. To transpose one, open it and use Convert with AI.", .note)
        group("Already in your library (kept yours)", alreadyHad, nil, .note)
        group("Have an OnSong Flow", flows,
              "The section order is kept in the chart ({x_flow}); StageCharts plays the chart top to bottom.", .note)
        group("Missing from the backup", missing, "OnSong listed these, but their chart files weren't in the backup.", .problem)
        group("Couldn't bring in", failed, nil, .problem)
        if skippedItems > 0 {
            r.groups.append(.init(title: "Set list entries skipped", detail: "\(skippedItems) entr\(skippedItems == 1 ? "y" : "ies") pointed at songs deleted in OnSong or that didn't come across.", tone: .note))
        }
        if mediaLinks > 0 {
            r.groups.append(.init(title: "Linked media", detail: "\(mediaLinks) song\(mediaLinks == 1 ? " has" : "s have") audio or video linked in OnSong. Backups leave media out: add practice tracks in StageCharts.", tone: .note))
        }
        return r
    }

    /// Reads one song's chart: typed text, or its file (converted off the main thread where it can be).
    private func prepare(_ s: Song, in work: URL) async -> Prepared {
        if !s.usefile {
            guard let text = s.content, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed("no chart") }
            return .chart(chart(fromText: text, s), .typed)
        }
        guard let path = s.path?.nonEmpty else { return .failed("no chart file") }
        guard let file = Self.locate(path, in: work) else { return .missing }
        let ext = file.pathExtension.lowercased()

        if DocumentConversion.chartTextExtensions.contains(ext) {
            guard let text = DocumentConversion.readText(file) else { return .failed("couldn't read .\(ext)") }
            return .chart(chart(fromText: text, s), .typed)
        }
        let (pdf, kindName, why) = await MainActor.run { DocumentConversion.pdf(from: file) }
        guard let pdf else { return .failed(why ?? "couldn't read .\(ext)") }
        var kind = kindName
        if s.provider == "PraiseCharts" || path.localizedCaseInsensitiveContains("Chord Chart") { kind = "PraiseCharts" }

        // Enough chords read from the PDF: a transposable chart (SongSelect's layout first, then any chords-over-lyrics).
        let fromSongSelect = s.provider == "SongSelect"
        let converted: String? = await Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(data: pdf) else { return nil }
            for relaxed in [false, true] {
                guard let text = try? PDFChordSheetImporter.chordPro(from: doc, relaxed: relaxed) else { continue }
                let song = ChordProSong(text)
                let chords = song.sections.flatMap(\.lines).reduce(0) { n, l in
                    if case .lyrics(let segs) = l { return n + segs.filter { $0.chord != nil }.count }; return n }
                guard chords >= 6 else { continue }
                if fromSongSelect { return text.replacingOccurrences(of: "{x_source: songselect-pdf}", with: "{x_source: onsong-songselect}") }
                return relaxed ? text.replacingOccurrences(of: "{x_source: songselect-pdf}", with: "{x_source: chord-chart}") : text
            }
            return nil
        }.value
        if var text = converted {
            if ChordProSong(text).title == "Untitled" { text = text.replacingOccurrences(of: "{title: Untitled}", with: "{title: \(s.title)}") }
            return .chart(text, fromSongSelect ? .fromSongSelect : .fromPDF)
        }
        return .document(pdf: pdf, kind: kind)
    }

    private func chart(fromText text: String, _ s: Song) -> String {
        OnSongText.chordPro(text, title: s.title, artist: s.byline, key: (s.key ?? s.transposedKey).flatMap(Key.init),
                            ccli: s.ccli, source: "onsong")
    }

    // MARK: Helpers

    /// Puts directives right after the chart's header (before its first blank line), skipping ones it has.
    nonisolated static func adding(_ directives: [String], to text: String) -> String {
        let song = ChordProSong(text)
        let new = directives.filter { d in
            guard let name = d.dropFirst().split(separator: ":").first.map(String.init) else { return true }
            return song.meta[name] == nil && !(name == "artist" && !song.artists.isEmpty)
        }
        guard !new.isEmpty else { return text }
        if let r = text.range(of: "\n\n") {
            var t = text
            t.insert(contentsOf: "\n" + new.joined(separator: "\n"), at: r.lowerBound)
            return t
        }
        return text + (text.hasSuffix("\n") ? "" : "\n") + new.joined(separator: "\n") + "\n"
    }

    /// Finds a chart file in the backup, tolerating OnSong's "name.docx.pdf" exports, subfolders, and differences
    /// in apostrophes, spacing and case.
    nonisolated static func locate(_ path: String, in dir: URL) -> URL? {
        let fm = FileManager.default
        for candidate in [path, path + ".pdf", (path as NSString).lastPathComponent, (path as NSString).lastPathComponent + ".pdf"] {
            let u = dir.appendingPathComponent(candidate)
            if fm.fileExists(atPath: u.path) { return u }
        }
        func norm(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
                .replacingOccurrences(of: "_", with: "'").components(separatedBy: .whitespaces).joined()
        }
        let leaf = (path as NSString).lastPathComponent
        let want = norm(leaf), wantPDF = norm(leaf + ".pdf")
        guard let all = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return nil }
        for case let u as URL in all {
            let n = norm(u.lastPathComponent)
            if n == want || n == wantPDF { return u }
        }
        return nil
    }

    /// OnSong dates: seconds since 1970, or since 2001 (Core Data) in some versions.
    nonisolated static func date(_ t: Double) -> Date {
        guard t > 0 else { return Date() }
        return t < 700_000_000 ? Date(timeIntervalSinceReferenceDate: t) : Date(timeIntervalSince1970: t)
    }

    nonisolated static func err(_ m: String) -> NSError {
        NSError(domain: "OnSongMigration", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }

    /// OnSong's set ID as a UUID (it usually is one), so bringing the same backup in again replaces its sets rather
    /// than adding copies.
    nonisolated static func stableUUID(_ s: String) -> UUID {
        if let u = UUID(uuidString: s) { return u }
        var bytes = [UInt8](repeating: 0, count: 16)
        for (i, b) in s.utf8.enumerated() { bytes[i % 16] = bytes[i % 16] &* 31 &+ b }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// OnSong stores sticky notes as JSON annotations ({"$class":"OSAnnotationNote","contents":"c5",…}).
    nonisolated static func stickyNotes(from json: String?) -> [SongNote] {
        guard let data = json?.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let anns = obj["annotations"] as? [[String: Any]] else { return [] }
        return anns.compactMap { a in
            guard (a["$class"] as? String) == "OSAnnotationNote",
                  let text = (a["contents"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return SongNote(section: nil, text: text)
        }
    }

    // MARK: SQLite

    struct Row {
        let stmt: OpaquePointer?
        func text(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_double(stmt, i)) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    }

    /// Rows of `sql`; none if the table or column doesn't exist in this OnSong version.
    nonisolated static func query<T>(_ db: OpaquePointer?, _ sql: String, _ map: (Row) -> T) -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(map(Row(stmt: stmt))) }
        return out
    }
}

private extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
