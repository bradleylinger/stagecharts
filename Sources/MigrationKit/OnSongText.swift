import Foundation
import ChordProKit

/// OnSong's own chart format → ChordPro. An OnSong chart is plain text: the first line is the title and the
/// second the artist unless they're "Name: value" metadata lines (Key: G, Tempo: 72, Capo: 2, Flow: V1 C V2 C…);
/// a line ending in a colon ("Verse 1:", "Pre Chorus:") starts a section; chords sit inline ([G]) or on a line of
/// their own above the lyrics. ChordPro tags ({title: …}) may be mixed in. The body goes through PlainChordSheet,
/// which merges chords-over-lyrics into the line.
public enum OnSongText {
    /// What the header said (anything the database knows better can be passed in to `chordPro`).
    public struct Header: Equatable {
        public var title: String?
        public var artist: String?
        public var key: Key?
        public var capo: Int?
        public var tempo: Int?
        public var time: String?
        public var ccli: String?
        public var copyright: String?
        public var flow: String?
        /// Other metadata kept as ChordPro directives (album, duration, keywords…).
        public var extra: [(String, String)] = []

        public static func == (a: Header, b: Header) -> Bool {
            a.title == b.title && a.artist == b.artist && a.key == b.key && a.capo == b.capo && a.tempo == b.tempo
                && a.time == b.time && a.ccli == b.ccli && a.copyright == b.copyright && a.flow == b.flow
                && a.extra.map { $0.0 + "=" + $0.1 } == b.extra.map { $0.0 + "=" + $0.1 }
        }
    }

    /// The chart as ChordPro. `title`, `artist`, `key` and `ccli` fill in what the text doesn't say (OnSong keeps
    /// them in its database too); `source` goes in {x_source: …}.
    public static func chordPro(_ text: String, title: String? = nil, artist: String? = nil, key: Key? = nil,
                                ccli: String? = nil, source: String? = nil, extra: [(String, String)] = []) -> String {
        var (h, body) = split(text)
        h.title = h.title ?? title
        h.artist = h.artist ?? artist?.nonEmpty
        h.key = h.key ?? key
        h.ccli = h.ccli ?? ccli?.nonEmpty
        var out = PlainChordSheet.chordPro(markSections(body), info: .init(
            title: h.title ?? "Untitled", artist: h.artist, key: h.key, tempo: h.tempo, time: h.time,
            ccli: h.ccli, copyright: h.copyright, source: source))
        var more: [String] = []
        if let c = h.capo, c > 0 { more.append("{capo: \(c)}") }
        if let f = h.flow { more.append("{x_flow: \(f)}") }
        for (k, v) in h.extra + extra { more.append("{\(k): \(v)}") }
        if !more.isEmpty, let r = out.range(of: "\n\n") {
            out.insert(contentsOf: "\n" + more.joined(separator: "\n"), at: r.lowerBound)
        }
        return out
    }

    /// The header's metadata, and the rest of the chart.
    public static func split(_ text: String) -> (Header, String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var h = Header()
        var i = 0
        var named = 0            // lines taken as title / artist
        var lastWasTitle = false
        while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                // A blank line ends the header unless metadata follows (a title, a blank line, then Key: …).
                let next = lines[(i + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
                    .trimmingCharacters(in: .whitespaces)
                if let next, isMetadata(next) || isDirective(next) && directiveIsHeader(next) { i += 1; lastWasTitle = false; continue }
                break
            }
            if isDirective(t) {
                guard directiveIsHeader(t) else { break }
                apply(directive: t, to: &h)
                i += 1; lastWasTitle = false; continue
            }
            if let (k, v) = metadata(t) {
                apply(k, v, to: &h)
                i += 1; lastWasTitle = false; continue
            }
            // First line: the title. The line right after it: the artist (unless it's part of the song).
            if named == 0, h.title == nil, !looksLikeSongLine(t) {
                h.title = t; named = 1; lastWasTitle = true; i += 1; continue
            }
            if named == 1, lastWasTitle, h.artist == nil, !looksLikeSongLine(t) {
                h.artist = t; named = 2; lastWasTitle = false; i += 1; continue
            }
            break
        }
        var rest = Array(lines[i...])
        while let f = rest.first, f.trimmingCharacters(in: .whitespaces).isEmpty { rest.removeFirst() }
        return (h, rest.joined(separator: "\n"))
    }

    // MARK: Header lines

    /// OnSong's metadata names (and common spellings), lowercased → what they become.
    static let names: [String: String] = [
        "title": "title", "artist": "artist", "author": "artist", "by": "artist", "byline": "artist",
        "key": "key", "original key": "key", "capo": "capo", "tempo": "tempo", "bpm": "tempo",
        "time": "time", "time signature": "time", "copyright": "copyright", "ccli": "ccli", "ccli #": "ccli",
        "ccli number": "ccli", "song number": "ccli", "flow": "flow",
        "album": "album", "duration": "duration", "keywords": "x_keywords", "topic": "x_topic", "topics": "x_topic",
        "book": "x_book", "number": "x_number", "composer": "composer", "lyricist": "lyricist", "year": "year",
        "midi": "x_midi", "midi-index": "x_midi_index",
    ]

    static func metadata(_ t: String) -> (String, String)? {
        guard let c = t.firstIndex(of: ":") else { return nil }
        let name = t[..<c].trimmingCharacters(in: .whitespaces).lowercased()
        guard let key = names[name] else { return nil }
        let value = t[t.index(after: c)...].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : (key, value)
    }

    static func isMetadata(_ t: String) -> Bool { metadata(t) != nil }

    static func isDirective(_ t: String) -> Bool { t.hasPrefix("{") && t.hasSuffix("}") }

    /// Header directives (title, key…) are read; others (start_of_chorus, comment) belong to the song.
    static func directiveIsHeader(_ t: String) -> Bool {
        guard let (k, _) = directive(t) else { return false }
        return ["title", "t", "subtitle", "st", "su", "artist", "key", "k", "capo", "tempo", "time", "ccli",
                "copyright", "flow", "album", "duration"].contains(k)
    }

    static func directive(_ t: String) -> (String, String)? {
        let inner = t.dropFirst().dropLast()
        guard let c = inner.firstIndex(of: ":") else { return nil }
        return (inner[..<c].trimmingCharacters(in: .whitespaces).lowercased(),
                inner[inner.index(after: c)...].trimmingCharacters(in: .whitespaces))
    }

    static func apply(directive t: String, to h: inout Header) {
        guard let (k, v) = directive(t), !v.isEmpty else { return }
        switch k {
        case "t": apply("title", v, to: &h)
        case "subtitle", "st", "su": apply("artist", v, to: &h)
        case "k": apply("key", v, to: &h)
        default: apply(names[k] ?? k, v, to: &h)
        }
    }

    static func apply(_ key: String, _ v: String, to h: inout Header) {
        switch key {
        case "title": h.title = v
        case "artist": if h.artist == nil { h.artist = v }
        case "key": if h.key == nil { h.key = Key(v) }
        case "capo": h.capo = Int(v.filter(\.isNumber))
        case "tempo": h.tempo = Int(v.prefix { $0.isNumber || $0 == " " }.filter(\.isNumber))
        case "time": h.time = v
        case "copyright": h.copyright = v
        case "ccli": h.ccli = v
        case "flow": h.flow = v
        default: h.extra.append((key, v))
        }
    }

    /// A section label, a chord line or a line with inline chords: the song has started.
    static func looksLikeSongLine(_ t: String) -> Bool {
        if t.contains("[") || t.hasSuffix(":") { return true }
        let words = t.split(separator: " ")
        return !words.isEmpty && words.allSatisfy { isChord(String($0)) }
    }

    static func isChord(_ w: String) -> Bool {
        let w = w.trimmingCharacters(in: CharacterSet(charactersIn: "()|-"))
        guard let f = w.first, "ABCDEFG".contains(f) else { return false }
        return w.range(of: #"^[A-G](#|b)?(m|maj|min|dim|aug|sus|add|M)?[0-9]*(sus[0-9]*|add[0-9]*|maj[0-9]*|b[0-9]+|#[0-9]+)*(/[A-G](#|b)?)?$"#,
                       options: .regularExpression) != nil
    }

    // MARK: Body

    /// OnSong's rule: a line ending in a colon is a section label. Those become {comment: …} so any name works
    /// ("Pre Chorus:", "Tag 2x:"), not only the names PlainChordSheet recognizes.
    static func markSections(_ body: String) -> String {
        var out: [String] = []
        var previousBlank = true
        for line in body.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            // At the start of a stanza (after a blank line), so a lyric that ends in a colon stays a lyric.
            if previousBlank, t.hasSuffix(":"), t.count > 1, t.count <= 40, !t.contains("["), !t.hasPrefix("{") {
                let label = String(t.dropLast()).trimmingCharacters(in: .whitespaces)
                if !label.isEmpty {
                    if out.last.map({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) == true { out.append("") }
                    out.append("{comment: \(label)}")
                    previousBlank = false
                    continue
                }
            }
            out.append(line)
            previousBlank = t.isEmpty
        }
        return out.joined(separator: "\n")
    }
}

private extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
