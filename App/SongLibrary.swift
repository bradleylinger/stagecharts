import Foundation
import ChordProKit
import StageMIDI
import MigrationKit
import PDFKit
#if os(iOS)
import UIKit
#endif

/// A song file on disk plus its parsed form.
struct SongFile: Identifiable {
    let id: String          // file name, stable key for settings
    let url: URL
    let raw: String
    let song: ChordProSong
}

/// Per-song performance settings (persisted).
struct SongSettings: Codable, Equatable {
    var semitones: Int = 0      // transposition from the file's original key (sets the sounding key)
    var capo: Int = 0           // capo fret; chords are shown as the shapes played with this capo
    var fontScale: Double = 1.0
    var notes: [SongNote] = []
    var tempo: Int? = nil              // the BPM we play it at (nil = use the chart's tempo)
    var midiTrigger: MIDITrigger? = nil   // message that selects this song (CC, note or program)
    var audio: SongAudio? = nil           // this song's own click and pad choices (nil = as in Settings)
    var recordingKey: String? = nil       // the key the practice recording is in (nil = the chart's key)
    var partShifts: [String: Int] = [:]   // practice part label → semitones above the recording's key it's in
    var leadVocal: Int? = nil             // console channel of the song's usual leader (last chosen in a set)
    var proPresenterName: String? = nil   // the ProPresenter presentation that is this song, when its name isn't the title
    var keySet: KeyStamp? = nil           // who last changed the key or capo, where and when ("Why this key?")
    var scrollSeconds: Int? = nil         // autoscroll: seconds from the top of the chart to the bottom (nil = worked out)
    var track: TrackOptions? = nil        // the backing track's options (the file is in Recordings/<song>/)

    init() {}

    enum CodingKeys: String, CodingKey { case semitones, capo, fontScale, notes, tempo, midiTrigger, midiProgram, audio, recordingKey, partShifts, leadVocal, proPresenterName, keySet, scrollSeconds, track }

    init(from decoder: Decoder) throws {   // tolerate settings files from older versions
        let c = try decoder.container(keyedBy: CodingKeys.self)
        semitones = try c.decodeIfPresent(Int.self, forKey: .semitones) ?? 0
        capo = try c.decodeIfPresent(Int.self, forKey: .capo) ?? 0
        fontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1.0
        notes = try c.decodeIfPresent([SongNote].self, forKey: .notes) ?? []
        tempo = try c.decodeIfPresent(Int.self, forKey: .tempo)
        midiTrigger = try c.decodeIfPresent(MIDITrigger.self, forKey: .midiTrigger)
        audio = try? c.decodeIfPresent(SongAudio.self, forKey: .audio)
        recordingKey = try? c.decodeIfPresent(String.self, forKey: .recordingKey)
        partShifts = (try? c.decodeIfPresent([String: Int].self, forKey: .partShifts)) ?? [:]
        leadVocal = try? c.decodeIfPresent(Int.self, forKey: .leadVocal)
        proPresenterName = try? c.decodeIfPresent(String.self, forKey: .proPresenterName)
        keySet = try? c.decodeIfPresent(KeyStamp.self, forKey: .keySet)
        scrollSeconds = try? c.decodeIfPresent(Int.self, forKey: .scrollSeconds)
        track = try? c.decodeIfPresent(TrackOptions.self, forKey: .track)
        if midiTrigger == nil, let p = try c.decodeIfPresent(Int.self, forKey: .midiProgram) {
            midiTrigger = MIDITrigger(.programChange, p)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(semitones, forKey: .semitones)
        try c.encode(capo, forKey: .capo)
        try c.encode(fontScale, forKey: .fontScale)
        if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
        try c.encodeIfPresent(tempo, forKey: .tempo)
        try c.encodeIfPresent(midiTrigger, forKey: .midiTrigger)
        if let audio, !audio.isDefault { try c.encode(audio, forKey: .audio) }
        try c.encodeIfPresent(recordingKey, forKey: .recordingKey)
        if !partShifts.isEmpty { try c.encode(partShifts, forKey: .partShifts) }
        try c.encodeIfPresent(leadVocal, forKey: .leadVocal)
        try c.encodeIfPresent(proPresenterName, forKey: .proPresenterName)
        try c.encodeIfPresent(keySet, forKey: .keySet)
        try c.encodeIfPresent(scrollSeconds, forKey: .scrollSeconds)
        if let track, track != TrackOptions() { try c.encode(track, forKey: .track) }
    }
}

/// Who last changed a song's (or a set's copy of a song's) key or capo, on which device and when. Saved with the
/// song, so every device can answer "why is this song in this key?".
struct KeyStamp: Codable, Hashable {
    var by: String          // the device's name
    var at: Date
    var how: String         // a ChangeSource raw value

    var source: ChangeSource { ChangeSource(rawValue: how) ?? .you }

    /// "Changed by you on Brad's iPad, Tue 9 Dec at 14:03".
    var sentence: String {
        let when = at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        return "\(source.phrase) on \(by), \(when)"
    }
}

/// What made a change to a song's key or capo.
enum ChangeSource: String {
    case you, upgrade, planningCenter, onSong, restore, mcp

    var phrase: String {
        switch self {
        case .you: return "Changed by you"
        case .upgrade: return "Adjusted to keep the key the band plays in when the chart was replaced by a better version"
        case .planningCenter: return "Set from the key planned in Planning Center"
        case .onSong: return "Brought in from OnSong"
        case .restore: return "Restored from a backup"
        case .mcp: return "Changed by an AI assistant (through the Cues MCP server)"
        }
    }
}

/// Loads ChordPro files from the app's Songs folder and stores per-song settings.
@MainActor
final class SongLibrary: ObservableObject {
    @Published private(set) var songs: [SongFile] = []
    @Published private(set) var settings: [String: SongSettings] = [:]
    @Published var lastError: String?
    @Published private(set) var setLists: [SetList] = []
    /// Called after the library changes on this device (Google Drive sync listens).
    var onLocalChange: (() -> Void)?
    /// Pencil markings (see ChartInk.swift); bumped when they change so charts redraw.
    let inkCache = InkCache()
    @Published var inkRevision = 0
    /// What the key and capo changes being made now come from (stamped on the song or set item).
    private(set) var changeSource: ChangeSource = .you
    /// Set when song-settings.json or setlists.json couldn't be read: they aren't saved over until it's sorted out
    /// (a damaged or half-synced file would otherwise be replaced by an empty one, losing every key and set list).
    private(set) var unreadable: Set<String> = []

    nonisolated static let extensions: Set<String> = ["chordpro", "cho", "crd", "chopro", "pro", "txt"]

    /// Library root: this device's storage, or a folder the user picked (e.g. in Google Drive).
    @Published private(set) var base: URL
    @Published private(set) var usesCustomFolder = false
    var folder: URL { base.appendingPathComponent("Songs", isDirectory: true) }
    private var settingsURL: URL { base.appendingPathComponent("song-settings.json") }
    private var setListsURL: URL { base.appendingPathComponent("setlists.json") }
    private static let bookmarkKey = "libraryFolderBookmark"

    static var deviceBase: URL {
        let fm = FileManager.default
        #if os(macOS)
        return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts", isDirectory: true)
        #else
        // Documents is visible in the Files app and Finder file sharing.
        return fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
    }

    init() {
        base = Self.deviceBase
        if let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: url.path) {
                _ = url.startAccessingSecurityScopedResource()     // held for the app's lifetime
                base = url
                usesCustomFolder = true
                if stale, let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey) }
            }
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !usesCustomFolder { seedSamplesIfEmpty() }
        reloadAll()
    }

    /// When each part of the library was last read or written here (to notice changes made by something else, like
    /// Claude through the MCP server): settings, set lists, the Songs folder.
    private var stamps: [String] = ["", "", ""]

    private func modified(_ u: URL) -> String {
        ((try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970).map { "\($0)" } ?? "-"
    }

    /// Re-reads what changed on disk since it was read here (called when the app comes to the front).
    func reloadIfChangedOnDisk() {
        var changed = false
        if modified(settingsURL) != stamps[0] { loadSettings(); stamps[0] = modified(settingsURL); changed = true }
        if modified(setListsURL) != stamps[1] { loadSetLists(); stamps[1] = modified(setListsURL); changed = true }
        if modified(folder) != stamps[2] { reload(); changed = true }
        if changed { onLocalChange?() }       // Google Drive sync passes the change on
    }

    /// Re-reads songs, settings and set lists (e.g. after another device changed the shared folder).
    func reloadAll() {
        defer { stamps[0] = modified(settingsURL); stamps[1] = modified(setListsURL) }
        inkCache.value = [:]
        inkRevision += 1
        loadSettings()
        loadSetLists()
        reload()
    }

    /// Display name of the library location.
    var locationName: String {
        usesCustomFolder ? base.lastPathComponent : "On this device"
    }

    /// Moves the library into `url` (a folder picked by the user, e.g. in Google Drive). If that folder
    /// already holds a library, the two are merged: songs and documents missing on either side are
    /// added, set lists and settings are combined (the shared folder wins where both have an entry).
    func useFolder(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else {
            throw CocoaError(.fileReadNoPermission)
        }
        LibraryBackups.shared.backUpNow(reason: "Before moving the library to “\(url.lastPathComponent)”")
        let fm = FileManager.default
        let target = url.appendingPathComponent("Songs", isDirectory: true)
        let targetPDF = target.appendingPathComponent("PDF", isDirectory: true)
        try fm.createDirectory(at: targetPDF, withIntermediateDirectories: true)
        func copyMissing(from src: URL, to dst: URL) {
            for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] {
                let s = src.appendingPathComponent(name), d = dst.appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: s.path, isDirectory: &isDir), !isDir.boolValue,
                      !fm.fileExists(atPath: d.path) else { continue }
                try? fm.copyItem(at: s, to: d)
            }
        }
        copyMissing(from: folder, to: target)
        copyMissing(from: pdfFolder, to: targetPDF)
        let targetInk = url.appendingPathComponent("Ink", isDirectory: true)
        try? fm.createDirectory(at: targetInk, withIntermediateDirectories: true)
        copyMissing(from: inkFolder, to: targetInk)
        let targetHelix = url.appendingPathComponent("Helix", isDirectory: true)
        try? fm.createDirectory(at: targetHelix, withIntermediateDirectories: true)
        copyMissing(from: helixFolder, to: targetHelix)

        // Merge settings and set lists (shared folder wins on conflicts).
        let mySettings = settings, mySets = setLists
        let theirSettings = Self.coordinatedData(url.appendingPathComponent("song-settings.json"))
            .flatMap { try? JSONDecoder().decode([String: SongSettings].self, from: $0) } ?? [:]
        let theirSets = Self.coordinatedData(url.appendingPathComponent("setlists.json"))
            .flatMap { try? JSONDecoder.setLists.decode([SetList].self, from: $0) } ?? []

        UserDefaults.standard.set(try url.bookmarkData(), forKey: Self.bookmarkKey)
        if usesCustomFolder { base.stopAccessingSecurityScopedResource() }
        base = url
        usesCustomFolder = true

        settings = mySettings.merging(theirSettings) { _, theirs in theirs }
        saveSettings()
        var byID = Dictionary(mySets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in theirSets { byID[s.id] = s }
        setLists = byID.values.sorted { $0.date > $1.date }
        saveSetLists()
        reload()
    }

    /// Brings the library from a shared folder onto this device (merging), then uses device storage.
    /// Used when switching from a Drive-for-Desktop folder to built-in Google Drive sync.
    func moveToDeviceStorage() {
        guard usesCustomFolder else { return }
        LibraryBackups.shared.backUpNow(reason: "Before moving the library onto this device")
        let fm = FileManager.default
        let dest = Self.deviceBase.appendingPathComponent("Songs", isDirectory: true)
        let destPDF = dest.appendingPathComponent("PDF", isDirectory: true)
        let destInk = Self.deviceBase.appendingPathComponent("Ink", isDirectory: true)
        let destHelix = Self.deviceBase.appendingPathComponent("Helix", isDirectory: true)
        for d in [destPDF, destInk, destHelix] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        for (src, dst) in [(folder, dest), (pdfFolder, destPDF), (inkFolder, destInk), (helixFolder, destHelix)] {
            for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] {
                let s = src.appendingPathComponent(name), d = dst.appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: s.path, isDirectory: &isDir), !isDir.boolValue else { continue }
                if let data = Self.coordinatedData(s), (try? Data(contentsOf: d)) != data { try? data.write(to: d, options: .atomic) }
            }
        }
        let mySettings = settings, mySets = setLists
        useDeviceStorage()
        settings = settings.merging(mySettings) { _, mine in mine }
        saveSettings()
        var byID = Dictionary(setLists.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in mySets { byID[s.id] = s }
        setLists = byID.values.sorted { $0.date > $1.date }
        saveSetLists()
        reload()
    }

    /// Switches back to this device's own storage (the shared folder is left untouched).
    func useDeviceStorage() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        if usesCustomFolder { base.stopAccessingSecurityScopedResource() }
        base = Self.deviceBase
        usesCustomFolder = false
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        reloadAll()
    }

    // MARK: Songs

    func reload() {
        defer { stamps[2] = modified(folder) }
        if !checkedEarlierOriginals {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.linkEarlierOriginals() }
        }
        let fm = FileManager.default
        var urls: [URL] = []
        Self.coordinate(readingAt: folder) { u in
            urls = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
        }
        // iCloud Drive may keep only a placeholder (".Name.chordpro.icloud") on this device; use the real
        // name — reading it below downloads it.
        urls = urls.map { u in
            let n = u.lastPathComponent
            guard n.hasPrefix("."), n.hasSuffix(".icloud") else { return u }
            return u.deletingLastPathComponent().appendingPathComponent(String(n.dropFirst().dropLast(7)))
        }
        songs = urls
            .filter { Self.extensions.contains($0.pathExtension.lowercased()) }
            .compactMap { url in
                guard let raw = Self.readText(url) else { return nil }
                return SongFile(id: url.lastPathComponent, url: url, raw: raw, song: ChordProSong(raw))
            }
            .sorted { $0.song.title.localizedCaseInsensitiveCompare($1.song.title) == .orderedAscending }
    }

    func song(id: String?) -> SongFile? {
        guard let id else { return nil }
        return songs.first { $0.id == id }
    }

    /// Songs that have their own MIDI trigger.
    var songTriggers: [(id: String, trigger: MIDITrigger)] {
        songs.compactMap { f in settings(for: f.id).midiTrigger.map { (f.id, $0) } }
    }

    /// Gives `trigger` to one song (clearing it from any other song). nil clears the song's trigger.
    func setTrigger(_ trigger: MIDITrigger?, for id: String) {
        if let trigger {
            for other in songs where other.id != id && settings(for: other.id).midiTrigger == trigger {
                update(other.id) { $0.midiTrigger = nil }
            }
        }
        update(id) { $0.midiTrigger = trigger }
    }

    /// Clears a trigger from every song (used when an action claims it).
    func releaseTrigger(_ trigger: MIDITrigger) {
        for f in songs where settings(for: f.id).midiTrigger == trigger { update(f.id) { $0.midiTrigger = nil } }
    }

    /// Program Change fallback: the song at that list position (1-based).
    func song(atPosition n: Int) -> SongFile? {
        songs.indices.contains(n - 1) ? songs[n - 1] : nil
    }

    /// Copies picked files into the library (replacing same-named files).
    /// Imports charts. A SongSelect ChordPro file for a song you already have from a PDF (same CCLI #)
    /// upgrades that song in place; a PDF never replaces a ChordPro version.
    /// Returns a short summary. `silent` = don't show the import alert (automatic imports use a toast).
    @discardableResult
    func importFiles(_ urls: [URL], silent: Bool = false, announceAdded: Bool = false) -> String? {
        var failures: [String] = [], upgraded: [String] = [], keptChordPro: [String] = [], alreadyHave: [String] = []
        var added: [String] = [], replaced: [String] = [], documents: [String] = []
        var backedUp = false
        var toRead: [String] = [], checkChords: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let ext = url.pathExtension.lowercased()
                if ext == "stageset" { try importSetBundle(url); continue }

                let fileTitle = url.deletingPathExtension().lastPathComponent
                var raw: String
                var name: String
                var original: Data?          // a converted PDF: kept beside the chart so it can be shown and converted again
                // Text only here (quick); a PDF without text is read from its page pictures afterwards, in the background.
                if ext == "pdf", let doc = PDFDocument(url: url), var chart = PDFChordSheetImporter.chart(from: doc, readImages: false) {
                    // A chords-over-lyrics chart (SongSelect, PraiseCharts…): transposable, with the PDF kept as its original.
                    chart = PraiseChartsTitle.completed(chart, fileName: fileTitle)
                    raw = chart
                    let title = ChordProSong(raw).title
                    name = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-") + ".chordpro"
                    original = Self.coordinatedData(url) ?? (try? Data(contentsOf: url))
                } else if ["doc", "docx", "rtf", "rtfd"].contains(ext), let text = DocumentConversion.documentText(url),
                          let chart = Self.chartFromText(text, title: fileTitle) {
                    // A Word / RTF chart with chords over the words: transposable, with the document kept as its original.
                    raw = chart
                    if case let (pdf?, kind, _) = DocumentConversion.pdf(from: url) {
                        let docName = uniqueFileName(ChordProSong(raw).title, ext: "pdf", in: pdfFolder)
                        try? FileManager.default.createDirectory(at: pdfFolder, withIntermediateDirectories: true)
                        if Self.coordinatedWrite(pdf, to: pdfFolder.appendingPathComponent(docName)) {
                            raw = ChordProDocument.setting("x_original", to: docName, in: raw)
                            raw = ChordProDocument.setting("x_original_doc", to: kind, in: raw)
                        }
                    }
                    name = uniqueFileName(ChordProSong(raw).title, ext: "chordpro")
                } else if ext == "pdf" || DocumentConversion.documentExtensions.contains(ext) {
                    // Any other PDF (a lead sheet, a PraiseCharts chart), Word, Pages or a photo: kept as the
                    // document and shown as it is. Convert with AI on the song can make it transposable.
                    let made = ext == "pdf" ? (Self.coordinatedData(url) ?? (try? Data(contentsOf: url)), "PDF", nil) : DocumentConversion.pdf(from: url)
                    guard let pdf = made.0 else {
                        throw NSError(domain: "StageCharts", code: 1, userInfo: [NSLocalizedDescriptionKey: made.2 ?? "couldn't read it"])
                    }
                    if let same = songs.first(where: { $0.song.title.caseInsensitiveCompare(fileTitle) == .orderedSame
                        && $0.pdfURL.flatMap { Self.coordinatedData($0) } == pdf }) {
                        alreadyHave.append(same.song.title); continue
                    }
                    let pdfName = uniqueFileName(fileTitle, ext: "pdf", in: pdfFolder)
                    let songName = uniqueFileName(fileTitle, ext: "chordpro")
                    try addSong(fileName: songName,
                                raw: "{title: \(fileTitle)}\n{x_pdf: \(pdfName)}\n{x_doc: \(made.1)}\n", pdf: (pdfName, pdf))
                    documents.append(fileTitle)
                    toRead.append(songName)
                    continue
                } else {
                    guard let text = Self.readText(url) else { throw CocoaError(.fileReadCorruptFile) }
                    // ChordPro as it is; chords written over the words (Ultimate Guitar, a text file) become ChordPro.
                    raw = Self.looksLikeChordPro(text) ? text : (Self.chartFromText(text, title: fileTitle) ?? Self.wordsOnly(text, title: fileTitle))
                    name = url.lastPathComponent
                    // SongSelect saves ChordPro as .txt or without an extension; normalise.
                    if url.pathExtension.isEmpty || ext != "chordpro" { name = (name as NSString).deletingPathExtension + ".chordpro" }
                }

                let incoming = ChordProSong(raw)
                if let ccli = incoming.ccli, let existing = songs.first(where: { $0.song.ccli == ccli }) {
                    let (old, new) = (existing.song.source.rank, incoming.source.rank)
                    if new > old {                          // better version (e.g. ChordPro over PDF): upgrade in place
                        if let original { raw = attachingOriginal(original, to: raw) }
                        try upgrade(existing, to: raw)
                        upgraded.append(incoming.title)
                    } else if new < old {                   // never downgrade
                        keptChordPro.append(incoming.title)
                    } else if existing.raw != raw {         // same kind: keep what's in the library
                        alreadyHave.append(incoming.title)
                    }
                    continue
                }
                let target = folder.appendingPathComponent(name)
                if let old = Self.readText(target) {
                    if Self.withoutOriginal(old) == raw { alreadyHave.append(incoming.title); continue }
                    // A file with this name is here already, with other words in it: it's replaced (that's how an
                    // edited chart comes back in), but only after a backup, so the old one can be had back.
                    if !backedUp { LibraryBackups.shared.backUpNow(reason: "Before importing over songs already in the library"); backedUp = true }
                    if let original { raw = attachingOriginal(original, to: raw, reusing: ChordProSong(old).originalFile) }
                    try write(raw, to: target)
                    replaced.append(incoming.title)
                    continue
                }
                if let original { raw = attachingOriginal(original, to: raw) }
                try write(raw, to: target)
                added.append(incoming.title)
                if original != nil, case let d = ChordCheck.doubtful(in: raw), !d.isEmpty {
                    checkChords.append("\(incoming.title) (\(d.map(\.chord).joined(separator: ", ")))")
                }
            } catch {
                failures.append("\(url.lastPathComponent) (\(error.localizedDescription))")
            }
        }
        reload()
        var report: [String] = []
        if !upgraded.isEmpty { report.append("Upgraded to a better version (set lists, notes, MIDI and keys kept): " + upgraded.joined(separator: ", ")) }
        if !keptChordPro.isEmpty { report.append("Kept your better version of: " + keptChordPro.joined(separator: ", ")) }
        if !documents.isEmpty { report.append("Kept as the original document for now: " + documents.joined(separator: ", ") + ". Cues is reading them on this device to turn them into charts you can transpose.") }
        if !checkChords.isEmpty { report.append("Converted, with chords that look unusual for the key (open the song and tap Edit chart to check them): " + checkChords.joined(separator: "; ")) }
        if !replaced.isEmpty { report.append("Replaced with the file you chose (the old version is in the song's history): " + replaced.joined(separator: ", ")) }
        if !alreadyHave.isEmpty { report.append("Already in your library (kept yours): " + alreadyHave.joined(separator: ", ")) }
        if !failures.isEmpty { report.append("Couldn't import: " + failures.joined(separator: ", ")) }
        if !added.isEmpty && announceAdded { report.insert("Added: " + added.joined(separator: ", "), at: 0) }
        if !silent { lastError = report.isEmpty ? nil : report.joined(separator: "\n\n") }
        if !toRead.isEmpty { readPDFOnlySongs(toRead) }
        if !added.isEmpty && !announceAdded { report.insert("Added: " + added.joined(separator: ", "), at: 0) }
        return report.isEmpty ? nil : report.joined(separator: "\n")
    }

    /// True for ChordPro (or OnSong's bracket format): a {directive} or a [chord] in the words.
    nonisolated static func looksLikeChordPro(_ text: String) -> Bool {
        text.range(of: #"\{[a-zA-Z_]+[:}]"#, options: .regularExpression) != nil
            || text.range(of: #"\[[A-G][#b♯♭]?[^\]\s]{0,8}\]"#, options: .regularExpression) != nil
    }

    /// Text with chords on the lines above the words, as ChordPro; nil when fewer than six chords are found.
    nonisolated static func chartFromText(_ text: String, title: String) -> String? {
        let chart = OnSongText.chordPro(text, title: title, source: "text")
        let chords = ChordProSong(chart).sections.flatMap(\.lines).reduce(0) { n, l in
            if case .lyrics(let segs) = l { return n + segs.filter { $0.chord != nil }.count }; return n }
        return chords >= 6 ? chart : nil
    }

    /// Words with no chords: a chart of just the lyrics.
    nonisolated static func wordsOnly(_ text: String, title: String) -> String {
        OnSongText.chordPro(text, title: title, source: "text")
    }

    /// Our BPM for a song (nil = chart tempo); the time signature is saved in the chart itself.
    func setTempoAndTime(_ id: String, ourTempo: Int?, time: String?) {
        update(id) { $0.tempo = ourTempo }
        guard let f = song(id: id), time != f.song.time else { return }
        try? write(ChordProDocument.setting("time", to: time, in: f.raw), to: f.url)
        reload()
    }

    /// The BPM we play a song at: our setting, else the chart's.
    func tempo(for file: SongFile) -> Int? {
        settings(for: file.id).tempo ?? file.song.tempo.flatMap { Int($0) }
    }

    /// Saves a chart converted by AI: replaces `existing` (or a lower-ranked song with the same CCLI #)
    /// in place, keeping set lists, keys, capos, notes and MIDI; otherwise adds it. Returns the song id.
    @discardableResult
    /// `original`: the document the chart was made from when it isn't already in the library; it's copied
    /// next to the PDF-only files so the original can still be viewed.
    func saveAIChart(_ raw: String, replacing existing: SongFile?, original: URL? = nil) throws -> String {
        var raw = raw
        if let existing, let file = existing.song.pdfFile ?? existing.song.originalFile {
            raw = ChordProDocument.setting("x_original", to: file, in: raw)
            raw = ChordProDocument.setting("x_original_doc", to: existing.song.documentKind ?? existing.song.originalKind ?? "PDF", in: raw)
        } else if let original {
            try? FileManager.default.createDirectory(at: pdfFolder, withIntermediateDirectories: true)
            let title = ChordProSong(raw).title
            let ext = original.pathExtension.lowercased()
            let name = uniqueFileName(title.isEmpty ? original.deletingPathExtension().lastPathComponent : title,
                                      ext: ext.isEmpty ? "pdf" : ext, in: pdfFolder)
            if let data = Self.coordinatedData(original) ?? (try? Data(contentsOf: original)),
               Self.coordinatedWrite(data, to: pdfFolder.appendingPathComponent(name)) {
                raw = ChordProDocument.setting("x_original", to: name, in: raw)
                let picked = original.lastPathComponent
                let kind = picked.hasPrefix("Chart photo") ? "Image" : picked.hasPrefix("Scanned chart") ? "scanned PDF"
                    : ext == "pdf" ? "PDF" : "Image"
                raw = ChordProDocument.setting("x_original_doc", to: kind, in: raw)
            }
        }
        let incoming = ChordProSong(raw)
        let target = existing ?? incoming.ccli.flatMap { c in
            songs.first { $0.song.ccli == c && $0.song.source.rank < incoming.source.rank }
        }
        if let target {
            try upgrade(target, to: raw)
            reload()
            return target.id
        }
        let name = uniqueFileName(incoming.title.isEmpty ? "Untitled" : incoming.title, ext: "chordpro")
        try write(raw, to: folder.appendingPathComponent(name))
        reload()
        return name
    }

    /// Replaces a converted-from-PDF chart with a ChordPro chart, keeping the same file (so set lists,
    /// MIDI triggers and notes still point at it) and the same sounding keys everywhere.
    private func upgrade(_ existing: SongFile, to raw: String) throws {
        var raw = raw
        let incoming = ChordProSong(raw)
        // Keep tempo / time signature you'd set if the new file doesn't have them.
        if incoming.tempo == nil, let t = existing.song.tempo { raw = ChordProDocument.setting("tempo", to: t, in: raw) }
        if incoming.time == nil, let t = existing.song.time { raw = ChordProDocument.setting("time", to: t, in: raw) }
        try write(raw, to: existing.url)
        let oldKey = existing.song.key, newKey = ChordProSong(raw).key
        guard let oldKey, let newKey, oldKey.root != newKey.root else { return }
        let delta = newKey.semitones(to: oldKey)        // keep: newOriginal + new = oldOriginal + old
        func adjust(_ v: Int) -> Int { var x = (v + delta) % 12; if x > 6 { x -= 12 }; if x < -5 { x += 12 }; return x }
        changing(.upgrade) {
            update(existing.id) { $0.semitones = adjust($0.semitones) }
            for set in setLists {
                for item in set.items where item.songID == existing.id {
                    updateItem(set: set.id, item: item.id) { $0.semitones = adjust($0.semitones ?? 0) }
                }
            }
        }
    }

    private func write(_ text: String, to url: URL) throws {
        guard let data = text.data(using: .utf8) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        defer { onLocalChange?() }
        guard Self.coordinatedWrite(data, to: url) else {
            throw NSError(domain: "StageCharts", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "couldn't save to \(url.deletingLastPathComponent().path) – is the library folder available?"])
        }
    }

    /// Folder holding original documents of PDF-only songs.
    var pdfFolder: URL { folder.appendingPathComponent("PDF", isDirectory: true) }

    /// A file name in Songs/ (or Songs/PDF/) that isn't taken yet: "Title.ext", "Title (2).ext"… Compared without
    /// case: an iPad's disk tells "God Of This City" from "God of This City", but a Mac's and Google Drive don't, so
    /// two such files would collide once the library syncs.
    func uniqueFileName(_ title: String, ext: String, in dir: URL? = nil) -> String {
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let dir = dir ?? folder
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).map { $0.lowercased() })
        var name = "\(safe).\(ext)", n = 2
        while taken.contains(name.lowercased()) || FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) {
            name = "\(safe) (\(n)).\(ext)"; n += 1
        }
        return name
    }

    /// Adds a song (ChordPro text, or a PDF-only stub with its document). Call reload() afterwards.
    func addSong(fileName: String, raw: String, pdf: (name: String, data: Data)? = nil) throws {
        if let pdf {
            try FileManager.default.createDirectory(at: pdfFolder, withIntermediateDirectories: true)
            guard Self.coordinatedWrite(pdf.data, to: pdfFolder.appendingPathComponent(pdf.name)) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        try write(raw, to: folder.appendingPathComponent(fileName))
    }

    /// Applies many settings changes with a single save.
    func updateMany(_ changes: [(String, (inout SongSettings) -> Void)]) {
        for (id, change) in changes {
            var s = settings(for: id)
            let before = (s.semitones, s.capo)
            change(&s)
            if before != (s.semitones, s.capo) { s.keySet = stamp() }
            settings[id] = s
        }
        saveSettings()
    }

    /// Adds or replaces many set lists with a single save.
    func replaceOrAddSets(_ sets: [SetList]) {
        for set in sets {
            if let i = setLists.firstIndex(where: { $0.id == set.id }) { setLists[i] = set } else { setLists.append(set) }
        }
        setLists.sort { $0.date > $1.date }
        saveSetLists()
    }

    /// Keeps a copy of imported PDFs next to the library (fallback / reference).
    /// Saves the document a chart was converted from in Songs/PDF/ and points the chart at it ({x_original}), so it
    /// can be shown beside the chart and converted again later. `reusing`: the name an earlier copy has (replaced).
    func attachingOriginal(_ data: Data, kind: String = "PDF", ext: String = "pdf", to raw: String, reusing: String? = nil) -> String {
        try? FileManager.default.createDirectory(at: pdfFolder, withIntermediateDirectories: true)
        let title = ChordProSong(raw).title
        let name = reusing ?? uniqueFileName(title.isEmpty ? "Untitled" : title, ext: ext, in: pdfFolder)
        guard Self.coordinatedWrite(data, to: pdfFolder.appendingPathComponent(name)) else { return raw }
        return ChordProDocument.setting("x_original_doc", to: kind, in: ChordProDocument.setting("x_original", to: name, in: raw))
    }

    /// A chart's text without its {x_original…} lines (to tell whether a re-imported PDF made the same chart).
    nonisolated static func withoutOriginal(_ raw: String) -> String {
        raw.components(separatedBy: "\n").filter { !$0.hasPrefix("{x_original:") && !$0.hasPrefix("{x_original_doc:") }
            .joined(separator: "\n")
    }

    /// Before 1.16, PDFs converted on import were copied to "Original PDFs" without a link to their chart. Links each
    /// one to its chart (same title, converted from a PDF, no original yet) so it can be shown and converted again.
    /// Runs once per device; nothing is deleted.
    private var checkedEarlierOriginals = false
    func linkEarlierOriginals() {
        let key = "linkedEarlierOriginalPDFs"
        guard !checkedEarlierOriginals, !UserDefaults.standard.bool(forKey: key) else { return }
        checkedEarlierOriginals = true
        let dir = base.appendingPathComponent("Original PDFs", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var linked = 0
        for url in files where url.pathExtension.lowercased() == "pdf" {
            guard let doc = PDFDocument(url: url), let chart = PDFChordSheetImporter.chart(from: doc, readImages: false),
                  let data = Self.coordinatedData(url) else { continue }
            let title = ChordProSong(PraiseChartsTitle.completed(chart, fileName: url.deletingPathExtension().lastPathComponent)).title
            guard let f = songs.first(where: {
                $0.song.originalFile == nil && $0.song.pdfFile == nil
                    && ["chord-chart", "songselect-pdf"].contains($0.song.meta["x_source"] ?? "")
                    && $0.song.title.caseInsensitiveCompare(title) == .orderedSame
            }) else { continue }
            if (try? write(attachingOriginal(data, to: f.raw), to: f.url)) != nil { linked += 1 }
        }
        UserDefaults.standard.set(true, forKey: key)
        if linked > 0 { reload() }
    }

    /// PDF-only songs that the AI could try converting (their PDF couldn't be read as a chart on this device).
    @Published var aiOffer: [String] = []

    /// Reads PDF-only songs just imported as charts, off the main thread (a PDF without text is read from its page
    /// pictures, a second or two a page). Each one that reads well becomes a transposable chart in place; the rest
    /// are offered to the AI when there's a key.
    func readPDFOnlySongs(_ ids: [String]) {
        Task { @MainActor in
            var read: [String] = [], left: [String] = []
            for id in ids {
                guard let f = song(id: id), let pdf = f.pdfURL, pdf.pathExtension.lowercased() == "pdf" else { continue }
                let old = f.raw
                let made: String? = await Task.detached(priority: .userInitiated) {
                    guard let data = SongLibrary.coordinatedData(pdf), let doc = PDFDocument(data: data),
                          let chart = PDFChordSheetImporter.chart(from: doc) else { return nil }
                    return ConversionStamp.merged(old: old, new: chart)
                }.value
                if let made, let f = song(id: id), (try? saveAIChart(made, replacing: f)) != nil { read.append(f.song.title) }
                else { left.append(id) }
            }
            if !read.isEmpty {
                let note = "Read \(read.count) PDF\(read.count == 1 ? "" : "s") as chart\(read.count == 1 ? "" : "s") you can transpose: "
                    + read.joined(separator: ", ") + ". Check \(read.count == 1 ? "it" : "them") against the original (Show original under the chart)."
                lastError = (lastError.map { $0 + "\n\n" } ?? "") + note
            }
            if AIKey.isSet && !left.isEmpty { aiOffer = left }
        }
    }

    /// Saves a chart edited by hand (Edit chart), after a backup so the earlier version can be had back.
    func saveEditedChart(_ file: SongFile, raw: String) throws {
        LibraryBackups.shared.backUpNow(reason: "Before editing “\(file.song.title)”")
        try write(raw.hasSuffix("\n") ? raw : raw + "\n", to: file.url)
        reload()
    }

    func delete(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        LibraryBackups.shared.backUpNow(reason: ids.count == 1 ? "Before deleting “\(song(id: ids[0])?.song.title ?? ids[0])”" : "Before deleting \(ids.count) songs")
        for id in ids {
            if let s = song(id: id) { try? FileManager.default.removeItem(at: s.url) }
            settings[id] = nil
        }
        saveSettings()
        reload()
    }

    // MARK: Settings

    func settings(for id: String) -> SongSettings { settings[id] ?? SongSettings() }

    func update(_ id: String, _ change: (inout SongSettings) -> Void) {
        var s = settings(for: id)
        let before = (s.semitones, s.capo)
        change(&s)
        if before != (s.semitones, s.capo) { s.keySet = stamp() }
        settings[id] = s
        saveSettings()
    }

    // MARK: Who changed the key

    /// This device's name, for "changed by you on …".
    static var deviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "a Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    /// A record of a key or capo change made now.
    func stamp(_ source: ChangeSource? = nil) -> KeyStamp {
        KeyStamp(by: Self.deviceName, at: Date(), how: (source ?? changeSource).rawValue)
    }

    /// Runs `body` with its key and capo changes recorded as coming from `source`.
    func changing<T>(_ source: ChangeSource, _ body: () throws -> T) rethrows -> T {
        let was = changeSource
        changeSource = source
        defer { changeSource = was }
        return try body()
    }

    private func loadSettings() {
        guard let data = Self.coordinatedData(settingsURL) else { settings = [:]; unreadable.remove("song-settings.json"); return }
        if let decoded = try? JSONDecoder().decode([String: SongSettings].self, from: data) {
            settings = decoded
            unreadable.remove("song-settings.json")
            return
        }
        recoverUnreadable("song-settings.json", data: data) { d in
            guard let decoded = try? JSONDecoder().decode([String: SongSettings].self, from: d) else { return false }
            settings = decoded
            return true
        }
    }

    /// A library file that can't be read: it's kept aside, the newest backup's copy is used if there is one, and the
    /// file isn't written over until something replaces it (a sync, a restore, or a change once the backup's is in).
    private func recoverUnreadable(_ name: String, data: Data, use: (Data) -> Bool) {
        let aside = LibraryBackups.keepAside(data, name: name)
        if let backup = LibraryBackups.shared.newestCopy(of: name), use(backup) {
            unreadable.remove(name)
            lastError = "Cues couldn't read \(name) (it may have been damaged or only partly synced), so it used the copy from the latest automatic backup. The unreadable file was kept in \(aside?.lastPathComponent ?? "the backups folder")."
            return
        }
        unreadable.insert(name)
        lastError = "Cues couldn't read \(name) (it may have been damaged or only partly synced). It hasn't been written over: restore a backup in Settings → Library & sync, or sync again."
    }

    private func saveSettings() {
        guard !unreadable.contains("song-settings.json") else { return }
        if let data = try? JSONEncoder().encode(settings) { Self.coordinatedWrite(data, to: settingsURL) }
        stamps[0] = modified(settingsURL)
        onLocalChange?()
    }

    // MARK: Set lists

    func setList(id: UUID?) -> SetList? { setLists.first { $0.id == id } }

    @discardableResult
    func createSet(name: String, date: Date? = Date(), songIDs: [String] = []) -> SetList {
        var set = SetList(name: name, date: date ?? Date(), items: songIDs.map { SetItem(songID: $0) })
        if date == nil { set.undated = true }
        setLists.append(set)
        setLists.sort { $0.date > $1.date }
        saveSetLists()
        return set
    }

    func updateSet(_ id: UUID, _ change: (inout SetList) -> Void) {
        guard let i = setLists.firstIndex(where: { $0.id == id }) else { return }
        change(&setLists[i])
        saveSetLists()
    }

    /// Renames a set and sets or clears its service date (keeps the list in date order).
    func setDetails(_ id: UUID, name: String, date: Date?) {
        guard let i = setLists.firstIndex(where: { $0.id == id }) else { return }
        setLists[i].name = name
        if let date { setLists[i].date = date; setLists[i].undated = nil } else { setLists[i].undated = true }
        setLists.sort { $0.date > $1.date }
        saveSetLists()
    }

    func updateItem(set setID: UUID, item itemID: UUID, _ change: (inout SetItem) -> Void) {
        let stamp = stamp()
        updateSet(setID) { set in
            guard let i = set.items.firstIndex(where: { $0.id == itemID }) else { return }
            let before = (set.items[i].semitones, set.items[i].capo)
            change(&set.items[i])
            if before != (set.items[i].semitones, set.items[i].capo) { set.items[i].keySet = stamp }
        }
    }

    /// Adds a set, or replaces the existing set with the same id (re-sent from another device).
    func replaceOrAddSet(_ set: SetList) {
        if let i = setLists.firstIndex(where: { $0.id == set.id }) { setLists[i] = set } else { setLists.append(set) }
        setLists.sort { $0.date > $1.date }
        saveSetLists()
    }

    func deleteSet(_ id: UUID) {
        LibraryBackups.shared.backUpNow(reason: "Before deleting the set list “\(setList(id: id)?.name ?? "")”")
        setLists.removeAll { $0.id == id }
        saveSetLists()
    }

    private func loadSetLists() {
        guard let data = Self.coordinatedData(setListsURL) else { setLists = []; unreadable.remove("setlists.json"); return }
        if let decoded = try? JSONDecoder.setLists.decode([SetList].self, from: data) {
            setLists = decoded
            unreadable.remove("setlists.json")
            return
        }
        recoverUnreadable("setlists.json", data: data) { d in
            guard let decoded = try? JSONDecoder.setLists.decode([SetList].self, from: d) else { return false }
            setLists = decoded
            return true
        }
    }

    private func saveSetLists() {
        guard !unreadable.contains("setlists.json") else { return }
        if let data = try? JSONEncoder.setLists.encode(setLists) { Self.coordinatedWrite(data, to: setListsURL) }
        stamps[1] = modified(setListsURL)
        onLocalChange?()
    }

    // MARK: Helpers

    private func seedSamplesIfEmpty() {
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        guard existing.isEmpty, let resources = Bundle.main.resourceURL,
              let bundled = try? fm.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil) else { return }
        for url in bundled where Self.extensions.contains(url.pathExtension.lowercased()) {
            try? fm.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        }
    }

    // MARK: Coordinated file access (lets cloud providers like Google Drive download/upload safely)

    nonisolated static func coordinate(readingAt url: URL, _ body: (URL) -> Void) {
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error, byAccessor: body)
        if error != nil { body(url) }
    }

    /// iCloud placeholder for a file that hasn't been downloaded to this device yet.
    nonisolated static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
    }

    nonisolated static func coordinatedData(_ url: URL) -> Data? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            guard fm.fileExists(atPath: placeholder(for: url).path) else { return nil }
            try? fm.startDownloadingUbiquitousItem(at: url)   // coordinated read below waits for it
        }
        var data: Data?
        coordinate(readingAt: url) { data = try? Data(contentsOf: $0) }
        return data
    }

    @discardableResult
    nonisolated static func coordinatedWrite(_ data: Data, to url: URL) -> Bool {
        var error: NSError?
        var ok = false
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { u in
            ok = (try? data.write(to: u, options: .atomic)) != nil
        }
        if !ok { ok = (try? data.write(to: url, options: .atomic)) != nil }
        return ok
    }

    nonisolated static func readText(_ url: URL) -> String? {
        guard let data = coordinatedData(url) else { return nil }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }
}
