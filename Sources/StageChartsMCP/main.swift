import Foundation
import ChordProKit

// StageCharts' MCP server: lets AI assistants read and edit a StageCharts library on this
// Mac — songs, keys, set lists, the CCLI report. Speaks MCP (JSON-RPC 2.0, one message per line) on stdin/stdout.
// Every change backs the library up first (the backups StageCharts shows in Settings → Library & sync).
//
//   stagecharts-mcp [--library <folder>]
// The library is the one the StageCharts Mac app uses (its own folder, or the folder chosen in Library & sync).

// MARK: - Library on disk

struct Library {
    let base: URL
    var songsDir: URL { base.appendingPathComponent("Songs", isDirectory: true) }
    var settingsURL: URL { base.appendingPathComponent("song-settings.json") }
    var setsURL: URL { base.appendingPathComponent("setlists.json") }
    static let extensions: Set<String> = ["chordpro", "cho", "crd", "chopro", "pro", "txt"]

    /// --library, $STAGECHARTS_LIBRARY, the folder chosen in the app, else the app's own folder.
    static func locate(_ args: [String]) -> Library {
        if let i = args.firstIndex(of: "--library"), i + 1 < args.count {
            return Library(base: URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath))
        }
        if let env = ProcessInfo.processInfo.environment["STAGECHARTS_LIBRARY"], !env.isEmpty {
            return Library(base: URL(fileURLWithPath: (env as NSString).expandingTildeInPath))
        }
        if let d = UserDefaults(suiteName: "com.bradlinger.stagecharts")?.data(forKey: "libraryFolderBookmark") {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: d, options: [.withoutUI], bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: u.path) { return Library(base: u) }
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Library(base: support.appendingPathComponent("StageCharts", isDirectory: true))
    }

    struct Song { let id: String; let raw: String; let song: ChordProSong }

    func songs() -> [Song] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: songsDir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { Self.extensions.contains($0.pathExtension.lowercased()) }.compactMap { u in
            guard let d = try? Data(contentsOf: u), let raw = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1252) else { return nil }
            return Song(id: u.lastPathComponent, raw: raw, song: ChordProSong(raw))
        }
        .sorted { $0.song.title.localizedCaseInsensitiveCompare($1.song.title) == .orderedAscending }
    }

    func settings() -> [String: [String: Any]] {
        guard let d = try? Data(contentsOf: settingsURL) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: [String: Any]] ?? [:]
    }

    func saveSettings(_ s: [String: [String: Any]]) throws {
        let d = try JSONSerialization.data(withJSONObject: s)
        try d.write(to: settingsURL, options: .atomic)
    }

    func sets() -> [[String: Any]] {
        guard let d = try? Data(contentsOf: setsURL) else { return [] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] ?? []
    }

    func saveSets(_ s: [[String: Any]]) throws {
        let sorted = s.sorted { ($0["date"] as? String ?? "") > ($1["date"] as? String ?? "") }
        let d = try JSONSerialization.data(withJSONObject: sorted, options: [.prettyPrinted, .sortedKeys])
        try d.write(to: setsURL, options: .atomic)
    }

    // MARK: Backups (the same folders and manifest as the app's, so StageCharts can restore them)

    static var backupRoot: URL {
        if let env = ProcessInfo.processInfo.environment["STAGECHARTS_BACKUPS"], !env.isEmpty { return URL(fileURLWithPath: env) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts Backups", isDirectory: true)
    }

    func backUp(reason: String) throws {
        let fm = FileManager.default
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var id = df.string(from: Date()), n = 2
        while fm.fileExists(atPath: Self.backupRoot.appendingPathComponent(id).path) { id = df.string(from: Date()) + " (\(n))"; n += 1 }
        let dest = Self.backupRoot.appendingPathComponent(id, isDirectory: true)
        for dir in ["Songs", "Songs/PDF", "Ink", "Helix"] {
            try fm.createDirectory(at: dest.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
            let src = base.appendingPathComponent(dir, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] where !name.hasPrefix(".") {
                var isDir: ObjCBool = false
                let u = src.appendingPathComponent(name)
                if fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue {
                    try? fm.copyItem(at: u, to: dest.appendingPathComponent(dir).appendingPathComponent(name))
                }
            }
        }
        for name in ["song-settings.json", "setlists.json", "midi-map.json", "rig.json"] {
            let u = base.appendingPathComponent(name)
            if fm.fileExists(atPath: u.path) { try? fm.copyItem(at: u, to: dest.appendingPathComponent(name)) }
        }
        let manifest: [String: Any] = ["id": id, "date": Date().timeIntervalSinceReferenceDate, "reason": reason,
                                       "songs": songs().count, "sets": sets().count, "device": "AI assistant (MCP)", "fingerprint": ""]
        try JSONSerialization.data(withJSONObject: manifest).write(to: dest.appendingPathComponent("backup.json"))
    }
}

// MARK: - Tools

enum ToolError: Error { case message(String) }

final class Server {
    var lib: Library
    private var lastBackup = Date.distantPast

    init(lib: Library) { self.lib = lib }

    var tools: [[String: Any]] { Self.libraryTools + Self.rigTools + Self.liveTools }

    static let libraryTools: [[String: Any]] = [
        tool("search_songs", "Find songs in the StageCharts library by title, artist, CCLI number, keyword or words in the lyrics. Returns each song's id (use it with the other tools), the key it's written in and the key it's played in.",
             ["query": str("Words to look for; empty lists every song."), "limit": int("Most results (default 25).")], required: []),
        tool("get_song", "A song's chart as ChordPro, with its settings (the key it's played in, capo, tempo, length) and when it was played. Optionally transposed to another key.",
             ["id": str("The song's id from search_songs."), "key": str("Show the chords in this key (e.g. \"A\", \"Bb\", \"F#m\"); default: the key it's played in.")], required: ["id"]),
        tool("list_sets", "The set lists, newest first: id, name, date and how many songs.",
             ["upcoming_only": bool("Only sets dated today or later."), "limit": int("Most sets (default 20).")], required: []),
        tool("get_set", "One set list in order: each song's title, id, the key it's played in that set, capo, tempo and length, and any moments (Welcome, Communion…).",
             ["id": str("The set's id from list_sets.")], required: ["id"]),
        tool("song_history", "When songs were played (from dated set lists up to today). With days, the songs NOT played in that many days (and never-played songs), to plan fresh sets.",
             ["id": str("One song's id (optional)."), "not_played_in_days": int("List songs not played in this many days.")], required: []),
        tool("ccli_report", "Songs used in set lists between two dates with their CCLI numbers and how many times, for a CCLI copy report.",
             ["from": str("Start date, YYYY-MM-DD."), "to": str("End date, YYYY-MM-DD.")], required: ["from", "to"]),
        tool("create_set", "Makes a new set list. Songs by id (or exact title); each may give the key to play it in for this set. Backs the library up first.",
             ["name": str("The set's name."), "date": str("Service date, YYYY-MM-DD (omit for no date)."),
              "songs": ["type": "array", "description": "Songs in order.", "items": ["type": "object", "properties": [
                "id": str("Song id (or use title)."), "title": str("Exact song title, if no id."), "key": str("Key for this set, e.g. \"G\".")]]]],
             required: ["name", "songs"]),
        tool("add_song", "Adds a song from ChordPro text (chords in [brackets], {title:}, {artist:}, {key:}, {tempo:}, {ccli:} …). Returns its id. Backs the library up first.",
             ["chordpro": str("The whole chart in ChordPro.")], required: ["chordpro"]),
        tool("update_song", "Changes a song's settings: the key it's played in (everywhere it isn't set per set), capo, tempo (BPM) or length (seconds, used for set times and autoscroll). Backs the library up first.",
             ["id": str("The song's id."), "key": str("Key to play it in, e.g. \"A\"."), "capo": int("Capo fret, 0 for none."),
              "tempo": int("BPM."), "length_seconds": int("Song length in seconds.")], required: ["id"]),
        tool("replace_chart", "Replaces a song's chart with new ChordPro text (keeps its key, notes, set lists and MIDI). The old chart stays in Song history. Backs the library up first.",
             ["id": str("The song's id."), "chordpro": str("The new chart.")], required: ["id", "chordpro"]),
    ]

    static func tool(_ name: String, _ description: String, _ props: [String: Any], required: [String],
                     readOnly: Bool? = nil, destructive: Bool = false) -> [String: Any] {
        let ro = readOnly ?? !["create_set", "add_song", "update_song", "replace_chart"].contains(name)
        return ["name": name, "description": description,
                "inputSchema": ["type": "object", "properties": props, "required": required],
                "annotations": ["readOnlyHint": ro, "destructiveHint": destructive || name == "replace_chart",
                                "openWorldHint": false]]
    }
    static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    static func int(_ d: String) -> [String: Any] { ["type": "integer", "description": d] }
    static func bool(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }

    func call(_ name: String, _ a: [String: Any]) throws -> String {
        switch name {
        case "search_songs": return searchSongs(a["query"] as? String ?? "", limit: a["limit"] as? Int ?? 25)
        case "get_song": return try getSong(try need(a, "id"), key: a["key"] as? String)
        case "list_sets": return listSets(upcoming: a["upcoming_only"] as? Bool ?? false, limit: a["limit"] as? Int ?? 20)
        case "get_set": return try getSet(try need(a, "id"))
        case "song_history": return history(id: a["id"] as? String, days: a["not_played_in_days"] as? Int)
        case "ccli_report": return try ccli(from: try need(a, "from"), to: try need(a, "to"))
        case "create_set": return try createSet(a)
        case "add_song": return try addSong(try need(a, "chordpro"))
        case "update_song": return try updateSong(a)
        case "replace_chart": return try replaceChart(try need(a, "id"), try need(a, "chordpro"))
        default:
            if let r = try rigCall(name, a) { return r }
            if let r = try liveCall(name, a) { return r }
            throw ToolError.message("No tool called \(name).")
        }
    }

    func need(_ a: [String: Any], _ k: String) throws -> String {
        guard let v = a[k] as? String, !v.isEmpty else { throw ToolError.message("Missing \(k).") }
        return v
    }

    // MARK: Reading

    private func playedKey(_ s: Library.Song, _ st: [String: Any]?) -> String? {
        s.song.key.map { $0.transposed(by: st?["semitones"] as? Int ?? 0).description }
    }

    private func line(_ s: Library.Song, _ settings: [String: [String: Any]], _ played: [String: [(Date, String)]]) -> String {
        let st = settings[s.id]
        var parts = ["\(s.song.title) — id: \(s.id)"]
        if !s.song.artists.isEmpty { parts.append(s.song.artists.joined(separator: ", ")) }
        if let k = s.song.key {
            let p = playedKey(s, st) ?? k.description
            parts.append(p == k.description ? "key \(k.description)" : "plays in \(p) (written in \(k.description))")
        } else if s.song.source == .pdfDocument {
            parts.append("kept as a document (can't transpose)")
        }
        if let c = st?["capo"] as? Int, c > 0 { parts.append("capo \(c)") }
        if let t = (st?["tempo"] as? Int) ?? s.song.tempo.flatMap({ Int($0) }) { parts.append("\(t) BPM") }
        if let ccli = s.song.ccli { parts.append("CCLI \(ccli)") }
        if let last = played[s.id]?.first { parts.append("last played \(Self.day(last.0))") }
        return "• " + parts.joined(separator: " · ")
    }

    func searchSongs(_ query: String, limit: Int) -> String {
        let songs = lib.songs(), settings = lib.settings(), played = playedBySong()
        let q = query.trimmingCharacters(in: .whitespaces)
        let terms = q.lowercased().split(separator: " ").map(String.init)
        let hits = q.isEmpty ? songs : songs.filter { s in
            let details = ([s.song.title] + s.song.artists + [s.song.ccli ?? "", s.song.meta["keywords"] ?? ""]).joined(separator: " ").lowercased()
            let words = s.raw.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression).lowercased()
            return terms.allSatisfy { details.contains($0) || words.contains($0) }
        }
        guard !hits.isEmpty else { return "No songs match “\(q)” (the library has \(songs.count) songs)." }
        let shown = hits.prefix(max(1, limit)).map { line($0, settings, played) }
        return "\(hits.count) song\(hits.count == 1 ? "" : "s")\(hits.count > shown.count ? " (first \(shown.count))" : ""):\n" + shown.joined(separator: "\n")
    }

    func getSong(_ id: String, key: String?) throws -> String {
        guard let s = lib.songs().first(where: { $0.id == id }) else { throw ToolError.message("No song with id \(id). Use search_songs.") }
        let st = lib.settings()[id]
        var raw = s.raw
        var shownKey = playedKey(s, st)
        if s.song.source.isTransposable, let written = s.song.key {
            let target = key.flatMap(Key.init) ?? written.transposed(by: st?["semitones"] as? Int ?? 0)
            let shift = written.semitones(to: target)
            if shift % 12 != 0 { raw = Transposer.transpose(chordPro: raw, by: shift, preferFlats: target.prefersFlats) }
            shownKey = target.description
        }
        var head = ["Song: \(s.song.title) (id \(id))"]
        if key != nil, !(s.song.source.isTransposable && s.song.key != nil) {
            head.append("Not transposed: the chart doesn't say what key it's in" + (s.song.source == .pdfDocument ? " (it's a document)" : " — add a {key: } line with replace_chart first") + ".")
        }
        if let k = s.song.key { head.append("Written in \(k.description); shown in \(shownKey ?? k.description).") }
        if let c = st?["capo"] as? Int, c > 0 { head.append("Capo \(c).") }
        if let t = st?["tempo"] as? Int { head.append("Our tempo \(t) BPM.") }
        if let l = st?["scrollSeconds"] as? Int { head.append("Length \(l / 60):\(String(format: "%02d", l % 60)).") }
        if let p = playedBySong()[id], !p.isEmpty {
            head.append("Played \(p.count)×: " + p.prefix(5).map { "\(Self.day($0.0)) (\($0.1))" }.joined(separator: ", "))
        }
        if s.song.source == .pdfDocument { head.append("This song is kept as its original document (a PDF); the text below is only its details.") }
        return head.joined(separator: "\n") + "\n\n" + raw
    }

    func listSets(upcoming: Bool, limit: Int) -> String {
        let today = Calendar.current.startOfDay(for: Date())
        let sets = lib.sets().filter { !upcoming || (Self.date($0["date"]) ?? .distantPast) >= today }
        guard !sets.isEmpty else { return upcoming ? "No upcoming set lists." : "No set lists." }
        return sets.prefix(max(1, limit)).map { s in
            let items = s["items"] as? [[String: Any]] ?? []
            let songs = items.filter { $0["moment"] == nil }.count
            let date = (s["undated"] as? Bool == true) ? "no date" : Self.date(s["date"]).map(Self.day) ?? "?"
            return "• \(s["name"] as? String ?? "?") — id: \(s["id"] as? String ?? "?") · \(date) · \(songs) song\(songs == 1 ? "" : "s")"
        }.joined(separator: "\n")
    }

    func getSet(_ id: String) throws -> String {
        guard let set = lib.sets().first(where: { ($0["id"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError.message("No set with id \(id). Use list_sets.")
        }
        let songs = Dictionary(lib.songs().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), settings = lib.settings()
        var out = ["\(set["name"] as? String ?? "Set") — \(Self.date(set["date"]).map(Self.day) ?? "no date")"]
        var total = 0
        for (i, item) in (set["items"] as? [[String: Any]] ?? []).enumerated() {
            if let m = item["moment"] as? [String: Any] { out.append("\(i + 1). [moment] \(m["title"] as? String ?? "")"); continue }
            guard let sid = item["songID"] as? String, let s = songs[sid] else { out.append("\(i + 1). (missing song)"); continue }
            let st = settings[sid]
            let semis = (item["semitones"] as? Int) ?? (st?["semitones"] as? Int ?? 0)
            var parts = ["\(i + 1). \(s.song.title) — id: \(sid)"]
            if let k = s.song.key { parts.append("key \(k.transposed(by: semis).description)") }
            if let c = (item["capo"] as? Int) ?? (st?["capo"] as? Int), c > 0 { parts.append("capo \(c)") }
            if let t = (st?["tempo"] as? Int) ?? s.song.tempo.flatMap({ Int($0) }) { parts.append("\(t) BPM") }
            if let l = st?["scrollSeconds"] as? Int { total += l; parts.append("\(l / 60):\(String(format: "%02d", l % 60))") }
            out.append(parts.joined(separator: " · "))
        }
        if total > 0 { out.append("Songs with a length add up to \(total / 60) min.") }
        return out.joined(separator: "\n")
    }

    /// Song id → (date, set name) for dated sets up to today, newest first.
    private func playedBySong() -> [String: [(Date, String)]] {
        var out: [String: [(Date, String)]] = [:]
        let now = Date()
        for s in lib.sets() where s["undated"] as? Bool != true {
            guard let d = Self.date(s["date"]), d <= now else { continue }
            for item in s["items"] as? [[String: Any]] ?? [] {
                if let id = item["songID"] as? String, !id.isEmpty { out[id, default: []].append((d, s["name"] as? String ?? "")) }
            }
        }
        return out.mapValues { $0.sorted { $0.0 > $1.0 } }
    }

    func history(id: String?, days: Int?) -> String {
        let played = playedBySong(), songs = lib.songs()
        if let id {
            guard let s = songs.first(where: { $0.id == id }) else { return "No song with id \(id)." }
            let p = played[id] ?? []
            return p.isEmpty ? "\(s.song.title) hasn't been in a dated set list yet."
                : "\(s.song.title) — played \(p.count)×:\n" + p.map { "• \(Self.day($0.0)) — \($0.1)" }.joined(separator: "\n")
        }
        if let days {
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            let stale = songs.filter { s in (played[s.id]?.first?.0).map { $0 < cutoff } ?? true }
            return "\(stale.count) song\(stale.count == 1 ? "" : "s") not played in \(days) days:\n"
                + stale.map { s in "• \(s.song.title) — id: \(s.id) · " + (played[s.id]?.first.map { "last \(Self.day($0.0))" } ?? "never played") }.joined(separator: "\n")
        }
        let ranked = songs.compactMap { s in played[s.id].map { (s, $0) } }.sorted { $0.1.count > $1.1.count }
        return "Most played:\n" + ranked.prefix(30).map { "• \($0.0.song.title) — \($0.1.count)× · last \(Self.day($0.1[0].0))" }.joined(separator: "\n")
    }

    func ccli(from: String, to: String) throws -> String {
        guard let a = Self.parseDay(from), let b = Self.parseDay(to) else { throw ToolError.message("Dates must be YYYY-MM-DD.") }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: b) ?? b
        let songs = Dictionary(lib.songs().map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        var counts: [String: Int] = [:]
        for s in lib.sets() where s["undated"] as? Bool != true {
            guard let d = Self.date(s["date"]), d >= a, d < end else { continue }
            for item in s["items"] as? [[String: Any]] ?? [] { if let id = item["songID"] as? String, songs[id] != nil { counts[id, default: 0] += 1 } }
        }
        guard !counts.isEmpty else { return "No songs in set lists between \(from) and \(to)." }
        return "Songs used \(from) – \(to):\n" + counts.sorted { $0.value > $1.value }.map { id, n in
            let s = songs[id]!
            return "• \(s.song.title) — CCLI \(s.song.ccli ?? "none") · \(n)×" + (s.song.artists.isEmpty ? "" : " · \(s.song.artists.joined(separator: ", "))")
        }.joined(separator: "\n")
    }

    // MARK: Changing

    func backUpForTools(_ reason: String) throws { try backUp(reason) }

    private func backUp(_ reason: String) throws {
        // Several changes in a row need one backup.
        guard Date().timeIntervalSince(lastBackup) > 600 else { return }
        try lib.backUp(reason: reason)
        lastBackup = Date()
    }

    private func stamp() -> [String: Any] {
        ["by": "AI assistant (MCP)", "at": Date().timeIntervalSinceReferenceDate, "how": "mcp"]
    }

    func createSet(_ a: [String: Any]) throws -> String {
        let name = try need(a, "name")
        let wanted = a["songs"] as? [[String: Any]] ?? []
        let songs = lib.songs()
        var items: [[String: Any]] = [], notes: [String] = []
        for w in wanted {
            let s = (w["id"] as? String).flatMap { id in songs.first { $0.id == id } }
                ?? (w["title"] as? String).flatMap { t in songs.first { $0.song.title.caseInsensitiveCompare(t) == .orderedSame } }
            guard let s else { notes.append("not found: \(w["id"] as? String ?? w["title"] as? String ?? "?")"); continue }
            var item: [String: Any] = ["id": UUID().uuidString, "songID": s.id]
            if let k = (w["key"] as? String).flatMap(Key.init) {
                if let written = s.song.key, s.song.source.isTransposable {
                    var semis = written.semitones(to: k)
                    if semis > 6 { semis -= 12 }
                    item["semitones"] = semis
                    item["keySet"] = ["by": "AI assistant (MCP)", "at": ISO8601DateFormatter().string(from: Date()), "how": "mcp"]
                } else { notes.append("\(s.song.title) can't be transposed (no key or a document)") }
            }
            items.append(item)
        }
        guard !items.isEmpty else { throw ToolError.message("None of those songs are in the library. " + notes.joined(separator: "; ")) }
        try backUp("Before an AI assistant made the set “\(name)”")
        var set: [String: Any] = ["id": UUID().uuidString, "name": name, "items": items]
        if let ds = a["date"] as? String, let d = Self.parseDay(ds) {
            set["date"] = ISO8601DateFormatter().string(from: d)
        } else {
            set["date"] = ISO8601DateFormatter().string(from: Date()); set["undated"] = true
        }
        var sets = lib.sets()
        sets.append(set)
        try lib.saveSets(sets)
        return "Made “\(name)” (id \(set["id"]!)) with \(items.count) song\(items.count == 1 ? "" : "s")." + (notes.isEmpty ? "" : " Notes: " + notes.joined(separator: "; "))
            + " It appears in StageCharts when the app is next brought to the front."
    }

    func addSong(_ chordpro: String) throws -> String {
        let song = ChordProSong(chordpro)
        guard !song.sections.isEmpty || song.title != "Untitled" else { throw ToolError.message("That doesn't look like a chart.") }
        if let ccli = song.ccli, let same = lib.songs().first(where: { $0.song.ccli == ccli }) {
            throw ToolError.message("“\(same.song.title)” (id \(same.id)) already has CCLI \(ccli). Use replace_chart to change it.")
        }
        try backUp("Before an AI assistant added “\(song.title)”")
        let safe = song.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: lib.songsDir.path)) ?? []).map { $0.lowercased() })
        var name = "\(safe.isEmpty ? "Untitled" : safe).chordpro", n = 2
        while taken.contains(name.lowercased()) { name = "\(safe) (\(n)).chordpro"; n += 1 }
        try FileManager.default.createDirectory(at: lib.songsDir, withIntermediateDirectories: true)
        try Data(chordpro.utf8).write(to: lib.songsDir.appendingPathComponent(name), options: .atomic)
        return "Added “\(song.title)” — id: \(name)."
    }

    func updateSong(_ a: [String: Any]) throws -> String {
        let id = try need(a, "id")
        guard let s = lib.songs().first(where: { $0.id == id }) else { throw ToolError.message("No song with id \(id).") }
        var all = lib.settings()
        var st = all[id] ?? ["semitones": 0, "capo": 0, "fontScale": 1.0]
        var done: [String] = []
        if let ks = a["key"] as? String {
            guard let k = Key(ks) else { throw ToolError.message("“\(ks)” isn't a key.") }
            guard let written = s.song.key, s.song.source.isTransposable else { throw ToolError.message("\(s.song.title) can't be transposed (its chart has no key, or it's a document).") }
            var semis = written.semitones(to: k)
            if semis > 6 { semis -= 12 }
            st["semitones"] = semis; done.append("key \(k.description)")
        }
        if let c = a["capo"] as? Int { st["capo"] = max(0, min(11, c)); done.append(c == 0 ? "no capo" : "capo \(c)") }
        if a["key"] != nil || a["capo"] != nil { st["keySet"] = stamp() }
        if let t = a["tempo"] as? Int { st["tempo"] = t; done.append("\(t) BPM") }
        if let l = a["length_seconds"] as? Int { st["scrollSeconds"] = l; done.append("length \(l / 60):\(String(format: "%02d", l % 60))") }
        guard !done.isEmpty else { return "Nothing to change." }
        try backUp("Before an AI assistant changed “\(s.song.title)”")
        all[id] = st
        try lib.saveSettings(all)
        return "\(s.song.title): " + done.joined(separator: ", ") + ". StageCharts shows it when the app is next brought to the front."
    }

    func replaceChart(_ id: String, _ chordpro: String) throws -> String {
        guard let s = lib.songs().first(where: { $0.id == id }) else { throw ToolError.message("No song with id \(id).") }
        guard s.song.source != .pdfDocument || !ChordProSong(chordpro).sections.isEmpty else { throw ToolError.message("That chart is empty.") }
        try backUp("Before an AI assistant replaced the chart of “\(s.song.title)”")
        try Data(chordpro.utf8).write(to: lib.songsDir.appendingPathComponent(id), options: .atomic)
        return "Replaced the chart of “\(s.song.title)”. The old one is in its Song history (and the backup made just before)."
    }

    // MARK: Dates

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return ISO8601DateFormatter().date(from: s)
    }
    static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s).map { Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: $0) ?? $0 }
    }
    static func day(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE d MMM yyyy"
        return f.string(from: d)
    }
}

// MARK: - MCP over stdio

let server = Server(lib: Library.locate(CommandLine.arguments))
FileHandle.standardError.write(Data("stagecharts-mcp: library at \(server.lib.base.path)\n".utf8))

func send(_ obj: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
    d.append(0x0A)
    FileHandle.standardOutput.write(d)
}

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let data = line.data(using: .utf8),
          let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
    let id = msg["id"]
    let method = msg["method"] as? String ?? ""
    let params = msg["params"] as? [String: Any] ?? [:]
    guard let id else { continue }          // notifications (initialized, cancelled) need no answer
    switch method {
    case "initialize":
        send(["jsonrpc": "2.0", "id": id, "result": [
            "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "stagecharts", "version": "1.0"],
            "instructions": "Tools for the StageCharts library on this Mac: songs (ChordPro charts, keys, tempos), set lists, play history, the CCLI report, and the rig (devices, MIDI rules, per-song MIDI values, MIDI map notes). Find ids with search_songs, list_sets and get_rig first. Changes are backed up first and show in StageCharts when it's next brought to the front. Live tools (stage_status, midi_status, list_devices, and with full control open_song, stage_action, go_to_section, device_command for the mixer, video switchers, ProPresenter and MIDI devices, and send_midi) work only while StageCharts is open with live control turned on in Settings → AI; during a service, check with the person before changing anything live.",
        ]])
    case "ping":
        send(["jsonrpc": "2.0", "id": id, "result": [:] as [String: Any]])
    case "tools/list":
        send(["jsonrpc": "2.0", "id": id, "result": ["tools": server.tools]])
    case "tools/call":
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        do {
            let text = try server.call(name, args)
            send(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": text]]]])
        } catch ToolError.message(let m) {
            send(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": m]], "isError": true]])
        } catch {
            send(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]])
        }
    default:
        send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
    }
}
