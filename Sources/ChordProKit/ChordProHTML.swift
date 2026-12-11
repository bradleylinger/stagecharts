import Foundation

/// A chart as HTML (a fragment for a web page): chords above the words, wrapping word by word like the app's chart.
/// Used by the web viewer bandmates open in a browser.
public enum ChordProHTML {
    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(c)
            }
        }
        return out
    }

    /// The song's title, its key line and its sections. `chords: false` gives the words only.
    public static func fragment(_ song: ChordProSong, chords: Bool = true, keyLine: String? = nil) -> String {
        var h = "<h1>\(escape(song.title))</h1>\n"
        if !song.artists.isEmpty { h += "<div class=\"by\">\(escape(song.artists.joined(separator: ", ")))</div>\n" }
        if let keyLine { h += "<div class=\"meta\">\(escape(keyLine))</div>\n" }
        for section in song.sections {
            h += "<section id=\"s\(section.id)\"\(section.isChorus ? " class=\"chorus\"" : "")>\n"
            if let l = section.label { h += "<h2>\(escape(l.uppercased()))</h2>\n" }
            for line in section.lines {
                switch line {
                case .lyrics(let segs):
                    let hasChords = segs.contains { $0.chord != nil }
                    if !chords {
                        let words = joinSyllables(segs.map(\.lyric).joined())
                        if words.isEmpty || isBarLine(segs) { continue }
                        h += "<div class=\"l\">\(escape(words))</div>\n"
                    } else if hasChords {
                        h += "<div class=\"l c\">" + chunks(segs).map { chunk in
                            "<span class=\"w\"><b>\(escape(chunk.chord ?? "\u{00A0}"))</b><i>\(escape(chunk.text.isEmpty ? "\u{00A0}" : chunk.text))</i></span>"
                        }.joined() + "</div>\n"
                    } else {
                        h += "<div class=\"l\">\(escape(segs.map(\.lyric).joined()))</div>\n"
                    }
                case .comment(let c): h += "<div class=\"note\">\(escape(c))</div>\n"
                case .label(let l): h += "<h3>\(escape(l.uppercased()))</h3>\n"
                case .blank: h += "<div class=\"gap\"></div>\n"
                }
            }
            h += "</section>\n"
        }
        return h
    }

    /// Words with the chord on the first word it falls on (so lines wrap between words).
    static func chunks(_ segs: [Segment]) -> [(chord: String?, text: String)] {
        var out: [(chord: String?, text: String)] = []
        for seg in segs {
            let words = split(seg.lyric)
            if words.isEmpty { out.append((seg.chord, "")); continue }
            for (i, w) in words.enumerated() { out.append((i == 0 ? seg.chord : nil, w)) }
        }
        return out
    }

    /// "Amazing grace " → ["Amazing ", "grace "] (spaces stay with the word before them).
    static func split(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        for c in s {
            if c == " ", !cur.isEmpty, cur.last != " " { cur.append(c); continue }
            if c != " ", cur.last == " " { out.append(cur); cur = "" }
            cur.append(c)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Words as sung, with syllables split for chords joined back up: "A - mazing grace" → "Amazing grace".
    public static func joinSyllables(_ s: String) -> String {
        var out = s.replacingOccurrences(of: #"(\p{L})\s*-\s+(?=\p{L})"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// "| G . . | D |": a line of chords and bar symbols.
    static func isBarLine(_ segs: [Segment]) -> Bool {
        let lyric = segs.map(\.lyric).joined()
        return segs.contains { $0.chord != nil } && lyric.contains("|")
            && lyric.allSatisfy { " |./%:x0123456789()".contains($0) }
    }
}
