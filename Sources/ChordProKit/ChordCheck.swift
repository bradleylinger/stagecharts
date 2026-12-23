import Foundation

/// A chord in a chart that may be a mistake (in the original or from converting it).
public struct DoubtfulChord: Equatable {
    public var chord: String
    /// How many times it appears.
    public var count: Int
    /// A chord used more often in the chart that is the same but for a ♯ or ♭ on its root (F/A# → F#/A#).
    public var suggestion: String?
}

/// Finds chords that are unusual for a chart's key, so they can be checked against the original.
public enum ChordCheck {
    /// Chord roots, in half steps above the key, that are normal in the key: the scale's own chords plus the
    /// borrowed ones common in worship and pop (♭VII, ♭VI, ♭III in major; V and the leading-tone chord in minor).
    static let majorRoots: Set<Int> = [0, 2, 4, 5, 7, 9, 11, 10, 8, 3]
    static let minorRoots: Set<Int> = [0, 2, 3, 5, 7, 8, 10, 11]

    public static func doubtful(in chordPro: String) -> [DoubtfulChord] {
        let song = ChordProSong(chordPro)
        var order: [String] = [], counts: [String: Int] = [:]
        let pattern = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]"#)
        for line in chordPro.components(separatedBy: "\n") where !line.hasPrefix("{") {
            for m in pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let r = Range(m.range(at: 1), in: line) else { continue }
                var c = String(line[r]).trimmingCharacters(in: .whitespaces)
                if c.hasPrefix("("), c.hasSuffix(")"), c.count > 2 { c = String(c.dropFirst().dropLast()) }
                guard parse(c) != nil else { continue }
                if counts[c] == nil { order.append(c) }
                counts[c, default: 0] += 1
            }
        }
        guard let key = song.key else { return [] }
        let allowed = key.isMinor ? minorRoots : majorRoots
        return order.compactMap { c in
            guard let p = parse(c), !allowed.contains((p.root - key.root + 12) % 12) else { return nil }
            let n = counts[c] ?? 0
            let near = order.filter { other in
                // A dropped or extra ♯/♭: same letter, same quality and bass, used more often.
                guard other != c, other.first == c.first, let q = parse(other), (counts[other] ?? 0) > n,
                      q.quality == p.quality, q.bass == p.bass else { return false }
                let d = (q.root - p.root + 12) % 12
                return d == 1 || d == 11
            }
            .max { (counts[$0] ?? 0) < (counts[$1] ?? 0) }
            return DoubtfulChord(chord: c, count: n, suggestion: near)
        }
    }

    /// Root, quality text and bass of a chord ("F#m7/A" → 6, "m7", 9), or nil if it isn't one.
    static func parse(_ chord: String) -> (root: Int, quality: String, bass: Int?)? {
        guard Transposer.transposeChord(chord, by: 0, preferFlats: false) != nil,
              let (root, len) = Note.parse(Substring(chord)) else { return nil }
        var body = String(chord.dropFirst(len))
        var bass: Int?
        if let slash = body.lastIndex(of: "/") {
            let after = body[body.index(after: slash)...]
            if let (b, bl) = Note.parse(after), bl == after.count { bass = b; body = String(body[..<slash]) }
        }
        return (root, body, bass)
    }
}
