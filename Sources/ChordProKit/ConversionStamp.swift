import Foundation

/// Marks a chart converted from a PDF with the converter's version and a fingerprint of what it made
/// ({x_converter: 2} {x_converted: …}). Later, a chart whose words, chords and sections still match the fingerprint
/// hasn't been edited by hand, so it can safely be converted again when the converter improves.
public enum ConversionStamp {
    /// Raise this whenever the PDF converter changes what it makes.
    public static let converterVersion = 2

    /// Song details, not the chart itself: changing these doesn't count as editing the chart.
    static let detailNames: Set<String> = ["title", "t", "subtitle", "st", "artist", "key", "tempo", "time", "ccli",
                                          "copyright", "capo", "album", "year", "duration", "meta", "tuning"]

    /// The chart itself: words, chords and sections, without blank lines or spacing differences.
    static func body(_ raw: String) -> String {
        raw.components(separatedBy: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return nil }
            if let d = ChordProDocument.directive(in: t), d.name.hasPrefix("x_") || detailNames.contains(d.name) { return nil }
            return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }.joined(separator: "\n")
    }

    /// FNV-1a, 64-bit (stable across launches, unlike Hasher).
    static func fingerprint(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    public static func stamped(_ raw: String) -> String {
        let v = ChordProDocument.setting("x_converter", to: String(converterVersion), in: raw)
        return ChordProDocument.setting("x_converted", to: fingerprint(body(v)), in: v)
    }

    /// true: unchanged since it was converted; false: edited by hand; nil: converted before stamps existed.
    public static func isUnedited(_ raw: String) -> Bool? {
        guard let f = ChordProSong(raw).meta["x_converted"] else { return nil }
        return f == fingerprint(body(raw))
    }

    /// The converter version that made this chart (1 = before stamps).
    public static func version(of raw: String) -> Int {
        ChordProSong(raw).meta["x_converter"].flatMap(Int.init) ?? 1
    }

    /// Whether two charts have the same words, chords and sections.
    public static func sameChart(_ a: String, _ b: String) -> Bool { body(a) == body(b) }

    /// A chart converted again from its original: the new words and chords, with the old chart's title and any details
    /// the new one doesn't have (artist, CCLI #, the kept original, import tags…).
    public static func merged(old: String, new: String) -> String {
        let oldSong = ChordProSong(old)
        var out = ChordProDocument.setting("title", to: oldSong.title, in: new)
        let newMeta = ChordProSong(out).meta
        for line in old.components(separatedBy: "\n") {
            guard let d = ChordProDocument.directive(in: line), newMeta[d.name] == nil,
                  d.name.hasPrefix("x_") || detailNames.contains(d.name),
                  !["x_converter", "x_converted", "x_source", "x_pdf", "x_doc", "x_checked"].contains(d.name), d.name != "artist" || oldSong.artists.count > 0
            else { continue }
            if d.name == "artist", !ChordProSong(out).artists.isEmpty { continue }
            out = ChordProDocument.setting(d.name, to: d.value, in: out)
        }
        // OnSong's SongSelect charts keep saying so.
        if oldSong.meta["x_source"] == "onsong-songselect" { out = ChordProDocument.setting("x_source", to: "onsong-songselect", in: out) }
        return out
    }
}
