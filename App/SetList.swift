import Foundation
import StageMIDI

/// One song in a set, with its own key and capo for that service (nil = use the song's saved setting).
struct SetItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var songID: String
    var semitones: Int? = nil
    var capo: Int? = nil
    /// Who last set this set's key or capo for the song, where and when ("Why this key?").
    var keySet: KeyStamp? = nil
    /// Helix Native snapshot (0–7) recalled when this song opens (see Helix.swift).
    var helixSnapshot: Int? = nil
    /// The guitar played on this song in this set (nil = the set's guitar).
    var guitar: UUID? = nil
    /// MultiTracks Playback pad for this song in this set: a pad's ContentID, 0 = Playback's default pad,
    /// nil = leave Playback's choice alone. Written by Sync to Playback (Mac).
    var playbackPad: Int? = nil
    /// Values this song sends in this set, by role ("guitarProcessor.preset" → 11, as sent). The Helix snapshot
    /// stays in `helixSnapshot` so devices still on 1.1 keep reading it.
    var values: [String: Int]? = nil
    /// The console channel of whoever leads this song in this set (the mix assistant lifts it over the band and
    /// mixes the usual lead as a background vocal); nil = the song's usual leader.
    var leadVocal: Int? = nil
    /// The transition chosen from this song into the next one in the set (shown at the bottom of the chart).
    var transition: ChosenTransition? = nil
    /// The Planning Center plan item this song came from (sets imported from Planning Center).
    var planningCenter: PlanningCenterItemLink? = nil
    /// Not a song but a part of the service between songs (Welcome, Communion, Announcements…): then `songID` is "".
    var moment: SetMoment? = nil

    var isMoment: Bool { moment != nil }

    func value(_ key: String) -> Int? { key == SongValueKey.scene ? helixSnapshot : values?[key] }
    mutating func setValue(_ v: Int?, for key: String) {
        if key == SongValueKey.scene { helixSnapshot = v; return }
        var d = values ?? [:]
        d[key] = v
        values = d.isEmpty ? nil : d
    }
    /// Every value, the snapshot included, for the song-open rules.
    var allValues: [String: Int] {
        var d = values ?? [:]
        if let s = helixSnapshot { d[SongValueKey.scene] = s }
        return d
    }
}

/// A part of the service that isn't a song (Welcome, Prayer, Communion, Announcements…), placed in the set between
/// songs. In Perform it has its own page; the mix assistant mixes its speaking mics as speaking, with the music under.
struct SetMoment: Codable, Hashable {
    var title: String
    var notes: String = ""
    /// Console channels used for speaking (often a singer's mic handed over): mixed as speaking while it's on.
    var speakers: [Int] = []
    /// The Planning Center plan item it came from.
    var planningCenterItemID: String? = nil

    static let suggestions = ["Welcome", "Prayer", "Scripture reading", "Communion", "Offering", "Announcements",
                              "Sermon", "Baptism", "Benediction", "Video"]

    var icon: String {
        let t = title.lowercased()
        func has(_ w: String...) -> Bool { w.contains { t.contains($0) } }
        if has("communion", "lord's supper", "eucharist") { return "cup.and.saucer" }
        if has("prayer", "pray") { return "hands.and.sparkles" }
        if has("scripture", "reading", "word", "bible") { return "book" }
        if has("offering", "giving", "tithe") { return "gift" }
        if has("announce", "news") { return "megaphone" }
        if has("sermon", "message", "preach", "teaching") { return "person.wave.2" }
        if has("baptism") { return "drop" }
        if has("video", "countdown", "media") { return "play.rectangle" }
        if has("welcome", "greeting", "benediction", "blessing", "dismissal") { return "hand.wave" }
        return "text.bubble"
    }
}

extension SetItem {
    /// A moment in the set (no song).
    init(moment: SetMoment) { self.init(songID: "", moment: moment) }
}

struct SetList: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// The service date; also orders the sets. When `undated` is set it's only the day the set was made.
    var date: Date
    var items: [SetItem]
    /// True when the set has no service date (older devices ignore this and show `date`).
    var undated: Bool? = nil
    /// The Helix Native preset made for this set (file name in the library's Helix folder).
    var helixPreset: String? = nil
    /// That preset's snapshot names (index = snapshot), shown beside each song.
    var helixSnapshotNames: [String]? = nil
    /// The guitar normally played in this set (nil = the usual guitar from Settings → Helix).
    var guitar: UUID? = nil
    /// The Planning Center plan this set mirrors (nil = a set made in StageCharts).
    var planningCenter: PlanningCenterPlanLink? = nil

    /// "5 songs", or "4 songs, 2 moments".
    var contentsText: String {
        let moments = items.filter(\.isMoment).count, songs = items.count - moments
        let s = "\(songs) song\(songs == 1 ? "" : "s")"
        return moments == 0 ? s : s + ", \(moments) moment\(moments == 1 ? "" : "s")"
    }

    /// The date to show, or nil for a set without one.
    var serviceDate: Date? { undated == true ? nil : date }
    /// "Sunday, December 7, 2026", or nil.
    var dateText: String? { serviceDate?.formatted(date: .complete, time: .omitted) }
}

/// Which Planning Center plan a set came from, and the song order last seen there.
struct PlanningCenterPlanLink: Codable, Hashable {
    var serviceTypeID: String
    var planID: String
    /// Plan item ids of the songs, in Planning Center's order at the last sync.
    var songOrder: [String] = []
    var lastSynced: Date? = nil
}

/// The plan item behind a set item, and the key Planning Center had for it at the last sync.
struct PlanningCenterItemLink: Codable, Hashable {
    var itemID: String
    var songID: String?
    var arrangementID: String?
    /// The key in Planning Center at the last sync ("Bb"); a different key there means it was changed there.
    var key: String?
}

extension JSONEncoder {
    static var setLists: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var setLists: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension SongLibrary {
    /// The set as text for building the same setlist in Playback (MultiTracks) – e.g. paste into Claude with
    /// the MultiTracks connector. Keys are the sounding keys (no capo).
    func playbackText(_ set: SetList) -> String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let dated = set.serviceDate.map { " dated \(df.string(from: $0))" } ?? ""
        var lines = ["Create a MultiTracks/Playback setlist named \"\(set.name)\"\(dated) with these songs in order. "
                     + "Match each song in my MultiTracks library (then the catalog) by title and artist, and set the key, tempo and time signature:", ""]
        for (i, item) in set.items.enumerated() {
            guard let f = song(id: item.songID) else { continue }
            let s = settings(for: f.id)
            let r = RenderedSong(file: f, semitones: item.semitones ?? s.semitones, capo: 0, tempo: s.tempo)
            var parts = ["\(i + 1). \(f.song.title)"]
            if !f.song.artists.isEmpty { parts.append("artist: \(f.song.artists.joined(separator: ", "))") }
            if let k = r.soundingKey { parts.append("key: \(k.description)") }
            if let t = r.tempo { parts.append("tempo: \(t) BPM") }
            if let t = f.song.time { parts.append("time: \(t)") }
            if let c = f.song.ccli { parts.append("CCLI \(c)") }
            lines.append(parts.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }
}
