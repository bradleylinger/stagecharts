import Foundation

/// Turns a typed chord chart into ChordPro: chords written above the lyrics ("G      D/F#" over a lyric line)
/// are merged into the line as [G] and [D/F#] at the same columns; inline [G] chords are kept; section names
/// ("VERSE 1", "Chorus:") become sections. Used for Planning Center's chord charts and other plain-text charts.
public enum PlainChordSheet {
    public struct Info {
        public var title: String
        public var artist: String?
        public var key: Key?
        public var tempo: Int?
        public var time: String?
        public var ccli: String?
        public var copyright: String?
        public var source: String?
        public init(title: String, artist: String? = nil, key: Key? = nil, tempo: Int? = nil, time: String? = nil,
                    ccli: String? = nil, copyright: String? = nil, source: String? = nil) {
            self.title = title; self.artist = artist; self.key = key; self.tempo = tempo; self.time = time
            self.ccli = ccli; self.copyright = copyright; self.source = source
        }
    }

    public static func chordPro(_ text: String, info: Info) -> String {
        var out = ["{title: \(info.title)}"]
        if let a = info.artist?.trimmed.nonEmpty { out.append("{artist: \(a)}") }
        if let k = info.key { out.append("{key: \(k.description)}") }
        if let t = info.tempo, t > 0 { out.append("{tempo: \(t)}") }
        if let t = info.time?.trimmed.nonEmpty { out.append("{time: \(t)}") }
        if let c = info.ccli?.trimmed.nonEmpty { out.append("{ccli: \(c)}") }
        if let c = info.copyright?.trimmed.nonEmpty { out.append("{copyright: \(c.replacingOccurrences(of: "\n", with: " "))}") }
        if let s = info.source { out.append("{x_source: \(s)}") }
        out.append("")
        out.append(body(text))
        return out.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// The chart's lines in ChordPro form (no metadata).
    public static func body(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
            .components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            let t = line.trimmingCharacters(in: .whitespaces)
            let upper = t.uppercased()
            if upper == "COLUMN_BREAK" || upper == "PAGE_BREAK" || upper == "{COLUMN_BREAK}" || upper == "{PAGE_BREAK}" {
                i += 1; continue
            }
            if t.hasPrefix("{") {                                  // already a ChordPro directive
                out.append(t); i += 1; continue
            }
            if (!t.contains("[") && ChordProSong.looksLikeSectionLabel(t)) || isBracketedLabel(t) {
                if out.last.map({ !$0.isEmpty }) == true { out.append("") }
                out.append("{comment: \(label(t))}")
                i += 1; continue
            }
            if let chords = chordPositions(line) {
                let next = i + 1 < lines.count ? lines[i + 1].replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) : ""
                let nt = next.trimmingCharacters(in: .whitespaces)
                if !nt.isEmpty, chordPositions(next) == nil, !nt.hasPrefix("{"), !nt.contains("["),
                   !ChordProSong.looksLikeSectionLabel(nt), !isBracketedLabel(nt) {
                    out.append(merge(chords: chords, into: next))
                    i += 2; continue
                }
                out.append(chords.map { "[\($0.chord)]" }.joined(separator: " "))
                i += 1; continue
            }
            out.append(line)
            i += 1
        }
        while out.last == "" { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// "[Verse 1]" or "(Chorus)" on a line of its own.
    static func isBracketedLabel(_ t: String) -> Bool {
        guard t.count > 2, let f = t.first, let l = t.last, (f == "[" && l == "]") || (f == "(" && l == ")") else { return false }
        return ChordProSong.looksLikeSectionLabel(String(t.dropFirst().dropLast()))
    }

    /// "VERSE 1:" → "Verse 1"; "[CHORUS]" → "Chorus".
    static func label(_ t: String) -> String {
        var s = t
        if isBracketedLabel(s) { s = String(s.dropFirst().dropLast()) }
        if s.hasSuffix(":") { s.removeLast() }
        s = s.trimmingCharacters(in: .whitespaces)
        if s == s.uppercased() { s = s.lowercased().capitalized }
        return s
    }

    /// The chords on a line made only of chords (plus bar lines, repeat marks and notes in parentheses),
    /// with the column where each starts. nil when it has lyrics.
    static func chordPositions(_ line: String) -> [(column: Int, chord: String)]? {
        let chars = Array(line)
        var result: [(Int, String)] = []
        var i = 0, chords = 0
        while i < chars.count {
            if chars[i] == " " { i += 1; continue }
            let start = i
            var tok = ""
            if chars[i] == "(" {                                   // "(x2)" or "(to Chorus)"
                while i < chars.count { tok.append(chars[i]); if chars[i] == ")" { i += 1; break }; i += 1 }
            } else {
                while i < chars.count, chars[i] != " " { tok.append(chars[i]); i += 1 }
            }
            if tok == "|" || tok == "||" || tok == "/" || tok == "-" || tok == "%" || tok.hasPrefix("(") {
                result.append((start, tok)); continue
            }
            if tok.range(of: #"^[xX]\d+$"#, options: .regularExpression) != nil { result.append((start, tok)); continue }
            let core = tok.hasSuffix("*") ? String(tok.dropLast()) : tok
            guard core.range(of: ChordProDocument.chordPattern, options: .regularExpression) != nil,
                  Transposer.transposeChord(core, by: 0, preferFlats: false) != nil else { return nil }
            chords += 1
            result.append((start, tok))
        }
        return chords > 0 ? result : nil
    }

    /// Puts each chord into the lyric at its column (padding short lyrics with spaces).
    static func merge(chords: [(column: Int, chord: String)], into lyric: String) -> String {
        var chars = Array(lyric)
        for (col, chord) in chords.reversed() {
            if col > chars.count { chars += Array(repeating: " ", count: col - chars.count) }
            chars.insert(contentsOf: Array("[\(chord)]"), at: col)
        }
        return String(chars).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}
