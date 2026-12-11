import SwiftUI
import CryptoKit
import ChordProKit

// MARK: - Backups

/// One automatic backup of the library.
struct LibraryBackup: Identifiable, Codable, Hashable {
    var id: String              // its folder's name
    var date: Date
    var reason: String          // "Daily", "Before deleting 3 songs"…
    var songs: Int
    var sets: Int
    var device: String
    /// What the library's files were (paths, sizes, dates), so an unchanged library isn't backed up again.
    var fingerprint: String = ""
}

/// Copies of the library kept on this device: every day it's used, and before anything that changes a lot at once
/// (restoring, moving from another app, deleting songs, importing over songs, moving the library, bringing in
/// another device's changes). They're outside the library folder, so they aren't synced or shown in Files. On the
/// same disk the copies are APFS clones, so an unchanged chart takes no extra space.
@MainActor
final class LibraryBackups: ObservableObject {
    static let shared = LibraryBackups()

    @Published private(set) var list: [LibraryBackup] = []
    @Published var message: String?
    private weak var library: SongLibrary?
    private var dailyRunning = false

    /// Files at the library's top level, and folders whose files are backed up.
    nonisolated static let files = ["song-settings.json", "setlists.json", RigMIDIMap.fileName, RigProfile.fileName]
    nonisolated static let folders = ["Songs", "Songs/PDF", "Ink", "Helix"]

    nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts Backups", isDirectory: true)
    }

    func attach(_ library: SongLibrary) {
        self.library = library
        refresh()
    }

    func refresh() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        list = dirs.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("backup.json"))).flatMap { try? JSONDecoder().decode(LibraryBackup.self, from: $0) }
        }
        .sorted { $0.date > $1.date }
    }

    func folder(_ b: LibraryBackup) -> URL { Self.root.appendingPathComponent(b.id, isDirectory: true) }

    // MARK: Making backups

    /// Backs the library up now (on this thread: callers are about to change it). Skipped when nothing has
    /// changed since the newest backup, unless `force`.
    @discardableResult
    func backUpNow(reason: String, force: Bool = false) -> LibraryBackup? {
        guard let library else { return nil }
        do {
            let b = try Self.make(base: library.base, reason: reason, newest: force ? nil : list.first, device: SongLibrary.deviceName)
            if b != nil { prune(); refresh() }
            return b
        } catch {
            message = "Couldn't back up the library: \(error.localizedDescription)"
            return nil
        }
    }

    /// Backs up unless the newest backup is younger than `seconds` (several changes in a row need only one).
    func backUpIfOlder(than seconds: TimeInterval, reason: String) {
        if let newest = list.first, Date().timeIntervalSince(newest.date) < seconds { return }
        backUpNow(reason: reason)
    }

    /// The daily backup, made off the main thread when the newest one is from another day.
    func dailyIfNeeded() {
        guard let library, !dailyRunning else { return }
        if let newest = list.first, Calendar.current.isDateInToday(newest.date) { return }
        dailyRunning = true
        let base = library.base, newest = list.first, device = SongLibrary.deviceName
        Task {
            let result = await Task.detached(priority: .utility) { try? Self.make(base: base, reason: "Daily", newest: newest, device: device) }.value
            dailyRunning = false
            if result != nil { prune(); refresh() }
        }
    }

    /// Copies the library into a new backup folder. Nil when it's the same as `newest`.
    nonisolated static func make(base: URL, reason: String, newest: LibraryBackup?, device: String) throws -> LibraryBackup? {
        let fm = FileManager.default
        var entries: [(rel: String, url: URL)] = []
        for name in files where fm.fileExists(atPath: base.appendingPathComponent(name).path) {
            entries.append((name, base.appendingPathComponent(name)))
        }
        for dir in folders {
            let d = base.appendingPathComponent(dir, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: d.path)) ?? [] where !name.hasPrefix(".") {
                let u = d.appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue { entries.append((dir + "/" + name, u)) }
            }
        }
        let print = fingerprint(entries.map(\.url), rels: entries.map(\.rel))
        if let newest, newest.fingerprint == print { return nil }

        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var id = df.string(from: Date()), n = 2
        while fm.fileExists(atPath: root.appendingPathComponent(id).path) { id = df.string(from: Date()) + " (\(n))"; n += 1 }
        let dest = root.appendingPathComponent(id, isDirectory: true)
        for dir in folders { try fm.createDirectory(at: dest.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true) }
        var copied: [String] = []
        for e in entries {
            let to = dest.appendingPathComponent(e.rel)
            // A clone where the disk allows (same volume); a coordinated read for cloud folders.
            if (try? fm.copyItem(at: e.url, to: to)) == nil {
                guard let data = SongLibrary.coordinatedData(e.url) else { continue }
                try data.write(to: to)
            }
            copied.append(e.rel)
        }
        let songs = copied.filter { $0.hasPrefix("Songs/") && !$0.hasPrefix("Songs/PDF/")
            && SongLibrary.extensions.contains(($0 as NSString).pathExtension.lowercased()) }.count
        let sets = (try? Data(contentsOf: dest.appendingPathComponent("setlists.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] }?.count ?? 0
        let b = LibraryBackup(id: id, date: Date(), reason: reason, songs: songs, sets: sets,
                              device: device, fingerprint: print)
        try JSONEncoder().encode(b).write(to: dest.appendingPathComponent("backup.json"), options: .atomic)
        return b
    }

    nonisolated private static func fingerprint(_ urls: [URL], rels: [String]) -> String {
        var s = ""
        for (u, rel) in zip(urls, rels) {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            s += "\(rel)|\(v?.fileSize ?? -1)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)\n"
        }
        return Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Keeps every backup from the last two days, then the newest of each day for a month, then the newest of each
    /// week for six months (and always the ten newest).
    private func prune() {
        let all = ((try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []).compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("backup.json"))).flatMap { try? JSONDecoder().decode(LibraryBackup.self, from: $0) }
        }.sorted { $0.date > $1.date }
        let cal = Calendar.current, now = Date()
        var keptDays = Set<DateComponents>(), keptWeeks = Set<DateComponents>()
        for (i, b) in all.enumerated() {
            let age = now.timeIntervalSince(b.date)
            var keep = i < 10 || age < 2 * 86_400
            if !keep, age < 31 * 86_400 {
                keep = keptDays.insert(cal.dateComponents([.year, .month, .day], from: b.date)).inserted
            } else if !keep, age < 183 * 86_400 {
                keep = keptWeeks.insert(cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: b.date)).inserted
            }
            if !keep { try? FileManager.default.removeItem(at: folder(b)) }
        }
    }

    // MARK: Damaged files

    /// The newest backup's copy of a top-level library file (song-settings.json…).
    func newestCopy(of name: String) -> Data? {
        if list.isEmpty { refresh() }
        for b in list {
            if let d = try? Data(contentsOf: folder(b).appendingPathComponent(name)) { return d }
        }
        return nil
    }

    /// Keeps an unreadable library file next to the backups ("song-settings unreadable 2026-12-10 14.03.json").
    @discardableResult
    nonisolated static func keepAside(_ data: Data, name: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = (name as NSString).deletingPathExtension
        let url = root.appendingPathComponent("\(stem) unreadable \(df.string(from: Date())).json")
        return (try? data.write(to: url)) != nil ? url : nil
    }

    // MARK: Restoring

    /// Puts the whole library back as it was in `b`. The library as it is now is backed up first, so this can be
    /// undone by restoring that backup. Other devices syncing the library get the restored version.
    func restore(_ b: LibraryBackup) throws {
        guard let library else { return }
        let when = b.date.formatted(date: .abbreviated, time: .shortened)
        backUpNow(reason: "Before restoring the backup from \(when)", force: true)
        let fm = FileManager.default
        let src = folder(b), base = library.base
        for name in Self.files {
            let from = src.appendingPathComponent(name), to = base.appendingPathComponent(name)
            if let data = try? Data(contentsOf: from) {
                if SongLibrary.coordinatedData(to) != data, !SongLibrary.coordinatedWrite(data, to: to) { throw CocoaError(.fileWriteUnknown) }
            } else if fm.fileExists(atPath: to.path) {
                try? fm.removeItem(at: to)
            }
        }
        for dir in Self.folders {
            let from = src.appendingPathComponent(dir, isDirectory: true), to = base.appendingPathComponent(dir, isDirectory: true)
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            let theirs = Set(((try? fm.contentsOfDirectory(atPath: from.path)) ?? []).filter { !$0.hasPrefix(".") && !Self.isFolder(from.appendingPathComponent($0)) })
            for name in (try? fm.contentsOfDirectory(atPath: to.path)) ?? [] where !name.hasPrefix(".") && !theirs.contains(name) {
                if !Self.isFolder(to.appendingPathComponent(name)) { try? fm.removeItem(at: to.appendingPathComponent(name)) }
            }
            for name in theirs {
                guard let data = try? Data(contentsOf: from.appendingPathComponent(name)) else { continue }
                let target = to.appendingPathComponent(name)
                if SongLibrary.coordinatedData(target) != data { SongLibrary.coordinatedWrite(data, to: target) }
            }
        }
        library.reloadAll()
        RigStore.shared.reload()
        library.onLocalChange?()
        message = "Restored the library from \(when). The library as it was just before is the newest backup, if you want it back."
    }

    nonisolated private static func isFolder(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    /// One song in a backup: its chart, settings (key, capo, tempo, notes) and markings.
    struct SongVersion: Identifiable {
        var backup: LibraryBackup
        var raw: String?
        var settings: SongSettings?
        var ink: Data?
        var id: String { backup.id }
    }

    /// The song as it was in each backup, newest first, keeping only those that differ from the next newer one
    /// (and from the library now).
    func versions(of songID: String) async -> [SongVersion] {
        guard let library else { return [] }
        let backups = list, nowRaw = library.song(id: songID)?.raw, nowSettings = library.settings[songID]
        let inkName = InkLayer.song(songID).fileName
        let nowInk = SongLibrary.coordinatedData(library.inkFolder.appendingPathComponent(inkName))
        let roots = backups.map(folder)
        return await Task.detached(priority: .userInitiated) {
            var out: [SongVersion] = []
            var last = (raw: nowRaw, settings: nowSettings, ink: nowInk)
            for (b, dir) in zip(backups, roots) {
                let raw = (try? Data(contentsOf: dir.appendingPathComponent("Songs/" + songID))).flatMap { String(data: $0, encoding: .utf8) }
                let settings = (try? Data(contentsOf: dir.appendingPathComponent("song-settings.json")))
                    .flatMap { try? JSONDecoder().decode([String: SongSettings].self, from: $0) }?[songID]
                let ink = try? Data(contentsOf: dir.appendingPathComponent("Ink/" + inkName))
                guard raw != nil || settings != nil else { continue }
                if raw == last.raw, settings == last.settings, ink == last.ink { continue }
                out.append(SongVersion(backup: b, raw: raw, settings: settings, ink: ink))
                last = (raw, settings, ink)
            }
            return out
        }.value
    }

    /// Puts one song back as it was in a backup: its chart, key, capo, tempo, notes and markings (set lists are
    /// left as they are). The library is backed up first.
    func restore(_ v: SongVersion, songID: String) {
        guard let library else { return }
        let title = library.song(id: songID)?.song.title ?? songID
        backUpNow(reason: "Before restoring “\(title)”", force: true)
        if let raw = v.raw, let data = raw.data(using: .utf8) {
            SongLibrary.coordinatedWrite(data, to: library.folder.appendingPathComponent(songID))
            // Its document, for a song kept as a PDF.
            if let pdf = ChordProSong(raw).pdfFile {
                let from = folder(v.backup).appendingPathComponent("Songs/PDF/" + pdf)
                let to = library.pdfFolder.appendingPathComponent(pdf)
                if let d = try? Data(contentsOf: from), SongLibrary.coordinatedData(to) != d { SongLibrary.coordinatedWrite(d, to: to) }
            }
        }
        let inkURL = library.inkFolder.appendingPathComponent(InkLayer.song(songID).fileName)
        if let ink = v.ink {
            try? FileManager.default.createDirectory(at: library.inkFolder, withIntermediateDirectories: true)
            SongLibrary.coordinatedWrite(ink, to: inkURL)
        } else {
            try? FileManager.default.removeItem(at: inkURL)
        }
        library.changing(.restore) {
            library.update(songID) { s in
                let keepStamp = s.keySet
                s = v.settings ?? SongSettings()
                s.keySet = keepStamp        // update() stamps it as restored if the key or capo changed
            }
        }
        library.reloadAll()
        library.onLocalChange?()
        message = "Restored “\(title)” as it was on \(v.backup.date.formatted(date: .abbreviated, time: .shortened))."
    }
}

// MARK: - Settings → Library & sync

/// The backup list, Back up now, and restoring.
struct BackupsSection: View {
    @ObservedObject private var backups = LibraryBackups.shared
    @State private var showAll = false
    @State private var restoring: LibraryBackup?
    @State private var error: String?

    var body: some View {
        Section {
            if backups.list.isEmpty {
                Text("No backups yet. The first one is made today.").foregroundStyle(.secondary)
            }
            ForEach(showAll ? backups.list : Array(backups.list.prefix(5))) { b in
                Button { restoring = b } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.primary)
                        Text("\(b.reason) · \(b.songs) song\(b.songs == 1 ? "" : "s") · \(b.sets) set list\(b.sets == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if backups.list.count > 5 {
                Button(showAll ? "Show fewer" : "Show all \(backups.list.count)") { showAll.toggle() }
            }
            Button("Back up now", systemImage: "externaldrive.badge.plus") {
                if backups.backUpNow(reason: "Backed up by you", force: true) != nil { backups.message = "Backed up." }
            }
            if let m = error ?? backups.message { Text(m).font(.callout).foregroundStyle(error == nil ? Color.secondary : Color.red) }
        } header: {
            Text("Automatic backups")
        } footer: {
            Text("StageCharts backs up your library each day you use it, and before anything that changes a lot at once: restoring, moving from another app, deleting songs, importing over songs, moving the library, or bringing in changes from your other devices. Backups stay on this device (they aren't synced or shown in Files). Restoring backs up the library first, so a restore can be undone. To get back one song, open it and choose “Why this key?” in its key menu, then Song history.")
        }
        .onAppear { backups.refresh() }
        .confirmationDialog(restoring.map { "Restore the library from \($0.date.formatted(date: .abbreviated, time: .shortened))?" } ?? "",
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            titleVisibility: .visible) {
            Button("Restore", role: .destructive) {
                guard let b = restoring else { return }
                do { try backups.restore(b); error = nil } catch { self.error = "Couldn't restore: \(error.localizedDescription)" }
            }
        } message: {
            Text("Songs, set lists, keys, notes, markings and your rig go back to how they were then. The library as it is now is backed up first. Other devices syncing this library get the restored version too.")
        }
    }
}

// MARK: - Why this key? / Song history

/// Explains where a song's key and capo come from, and who last changed them.
struct KeyExplainerSheet: View {
    @EnvironmentObject var library: SongLibrary
    @EnvironmentObject var band: BandSync
    let file: SongFile
    var setID: UUID? = nil
    var itemID: UUID? = nil
    @Environment(\.dismiss) private var dismiss

    private var settings: SongSettings { library.settings(for: file.id) }
    private var setList: SetList? { library.setList(id: setID) }
    private var item: SetItem? { setList?.items.first { $0.id == itemID } }

    var body: some View {
        NavigationStack {
            Form {
                Section("The chart") {
                    if let k = file.song.key {
                        Text("The chart is written in \(k.description) (its {key: \(k.description)} line).")
                    } else if file.song.source.isTransposable {
                        Text("The chart doesn't say what key it's in, so StageCharts never guesses one: it shows the chords as they're written.")
                    } else {
                        Text("This song is kept as its original document, so it's shown exactly as written.")
                    }
                }
                Section("Your library") {
                    Text(keyLine(semitones: settings.semitones, capo: settings.capo, whereText: "Everywhere it isn't set for a set, it plays"))
                    stampLine(settings.keySet, changed: settings.semitones != 0 || settings.capo != 0)
                }
                if let setList, let item {
                    Section("In “\(setList.name)”") {
                        if item.semitones == nil && item.capo == nil {
                            Text("This set uses the song's usual key and capo.")
                        } else {
                            Text(keyLine(semitones: item.semitones ?? settings.semitones, capo: item.capo ?? settings.capo,
                                         whereText: "In this set it plays"))
                            stampLine(item.keySet, changed: true)
                        }
                    }
                }
                if band.role == .follow {
                    Section { Text("You're following the band leader: the key comes from their set. Your capo is your own.") }
                }
                let played = library.performances(of: file.id)
                if !played.isEmpty {
                    Section("Played (\(played.count))") {
                        ForEach(played.prefix(12)) { p in
                            LabeledContent(p.setName, value: p.date.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                }
                Section {
                    NavigationLink("Song history") { SongHistoryView(file: file) }
                } footer: {
                    Text("StageCharts never changes a key on its own. A key changes only when someone picks one (here or on a device sharing this library), when Planning Center's planned key comes in, when a chart is replaced by a better version (the key the band hears stays the same), or when a backup is restored. Song history has the song as it was in each automatic backup.")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Why this key?")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }

    private func keyLine(semitones: Int, capo: Int, whereText: String) -> String {
        var s: String
        if let k = file.song.key {
            let now = k.transposed(by: semitones)
            s = semitones == 0 ? "\(whereText) in the chart's key, \(k.description)." :
                "\(whereText) in \(now.description), \(abs(semitones)) half step\(abs(semitones) == 1 ? "" : "s") \(semitones > 0 ? "up" : "down") from the chart."
            if capo > 0 { s += " Capo \(capo): you play \(now.transposed(by: -capo).description) shapes." }
        } else {
            s = semitones == 0 ? "\(whereText) as written." : "\(whereText) \(abs(semitones)) half step\(abs(semitones) == 1 ? "" : "s") \(semitones > 0 ? "up" : "down") from the chart."
            if capo > 0 { s += " Capo \(capo)." }
        }
        return s
    }

    @ViewBuilder private func stampLine(_ stamp: KeyStamp?, changed: Bool) -> some View {
        if let stamp {
            Label(stamp.sentence + ".", systemImage: "clock.arrow.circlepath").font(.callout).foregroundStyle(.secondary)
        } else if changed {
            Text("Changed before StageCharts kept track of who changes keys.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// The song as it was in each automatic backup; any version can be brought back.
struct SongHistoryView: View {
    @EnvironmentObject var library: SongLibrary
    @ObservedObject private var backups = LibraryBackups.shared
    let file: SongFile
    @State private var versions: [LibraryBackups.SongVersion]?
    @State private var restoring: LibraryBackups.SongVersion?

    var body: some View {
        Form {
            if let versions {
                if versions.isEmpty {
                    Text("Every backup has this song as it is now.").foregroundStyle(.secondary)
                }
                ForEach(versions) { v in
                    Section(v.backup.date.formatted(date: .abbreviated, time: .shortened) + " · " + v.backup.reason) {
                        ForEach(describe(v), id: \.self) { Text($0) }
                        Button("Restore this version", systemImage: "arrow.uturn.backward") { restoring = v }
                    }
                }
            } else {
                ProgressView("Looking through backups…")
            }
            if let m = backups.message { Text(m).font(.callout).foregroundStyle(.secondary) }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Song history")
        .task { versions = await backups.versions(of: file.id) }
        .confirmationDialog("Restore “\(file.song.title)” as it was then?",
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            titleVisibility: .visible) {
            Button("Restore") {
                guard let v = restoring else { return }
                backups.restore(v, songID: file.id)
                Task { versions = await backups.versions(of: file.id) }
            }
        } message: {
            Text("Its chart, key, capo, tempo, sticky notes and markings go back to that version. Set lists aren't changed. The library is backed up first.")
        }
    }

    /// What this version had, compared with the song now.
    private func describe(_ v: LibraryBackups.SongVersion) -> [String] {
        var lines: [String] = []
        let now = library.settings(for: file.id)
        if v.raw == nil { lines.append("The song wasn't in the library then.") }
        if let raw = v.raw, raw != file.raw {
            let then = ChordProSong(raw)
            var d = "The chart was different"
            if then.title != file.song.title { d += " (titled “\(then.title)”)" }
            else if then.key != file.song.key, let k = then.key { d += " (written in \(k.description))" }
            lines.append(d + ".")
        }
        if let s = v.settings {
            let key = (v.raw.map(ChordProSong.init)?.key ?? file.song.key)
            if s.semitones != now.semitones {
                lines.append(key.map { "Key: \($0.transposed(by: s.semitones).description)" } ?? "Transposed \(s.semitones) half steps")
            }
            if s.capo != now.capo { lines.append(s.capo == 0 ? "No capo" : "Capo \(s.capo)") }
            if s.tempo != now.tempo { lines.append(s.tempo.map { "Tempo \($0) BPM" } ?? "The chart's tempo") }
            if s.notes != now.notes { lines.append("\(s.notes.count) sticky note\(s.notes.count == 1 ? "" : "s")") }
            if s.keySet != now.keySet, let st = s.keySet { lines.append("Key last changed: " + st.sentence) }
        } else if v.raw != nil, now != SongSettings() {
            lines.append("No key, capo or notes of its own")
        }
        if lines.isEmpty { lines.append("Pencil markings were different.") }
        return lines
    }
}
