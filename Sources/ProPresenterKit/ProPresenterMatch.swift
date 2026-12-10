import Foundation

/// Matching what ProPresenter shows to StageCharts: a presentation to a song (by title), and a slide group
/// (Verse 1, Chorus…) to a chart section.
public enum PPMatch {
    /// Lowercase, accents and punctuation gone, single spaces: "Way Maker (Live)" → "way maker live".
    public static func normalized(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        let words = folded.unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) }.map { String(String.UnicodeScalarView($0)) }
        return words.joined(separator: " ")
    }

    /// The ways a presentation's name might give a song title: as is; without "(Live)" / "[E]"; without " - Artist"
    /// or " | Key"; without a leading "03 " or "03. ".
    public static func titleKeys(_ name: String) -> [String] {
        var keys: [String] = []
        func add(_ s: String) { let n = normalized(s); if !n.isEmpty, !keys.contains(n) { keys.append(n) } }
        add(name)
        var s = name.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        add(s)
        for sep in [" - ", " – ", " — ", " | "] {
            if let r = s.range(of: sep) { s = String(s[..<r.lowerBound]) }
        }
        add(s)
        add(s.replacingOccurrences(of: #"^\s*\d{1,3}[\.\)]?\s+"#, with: "", options: .regularExpression))
        return keys
    }

    /// True when the presentation `name` is the song titled `title`.
    public static func titlesMatch(presentation name: String, song title: String) -> Bool {
        let t = normalized(title)
        guard !t.isEmpty else { return false }
        let without = normalized(title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression))
        let keys = titleKeys(name)
        return keys.contains(t) || (!without.isEmpty && keys.contains(without))
    }

    /// Where slide `index` is: its group's place in the presentation, the group's name, and which time that name
    /// has come up so far (the 2nd Chorus is 2).
    public static func groupPosition(in p: PPPresentation, slide index: Int) -> (index: Int, name: String, occurrence: Int)? {
        var n = index
        for (gi, g) in p.groups.enumerated() {
            if n < g.slides.count {
                let key = normalized(g.name)
                let occurrence = p.groups[..<gi].filter { normalized($0.name) == key }.count + 1
                return (gi, g.name, occurrence)
            }
            n -= g.slides.count
        }
        return nil
    }

    /// The chart section (index into `labels`) for ProPresenter's group `group`, the `occurrence`-th time it's
    /// shown: the same label (Verse 1 = Verse 1), else the same kind by number (Verse 2 → the 2nd Verse) or by
    /// turn (the 3rd Chorus → the 3rd Chorus, or the last if the chart writes it out fewer times). Nil: no match
    /// (a blank or unnamed group, or a part the chart doesn't have).
    public static func section(group: String, occurrence: Int, in labels: [String?]) -> Int? {
        guard let want = part(group) else { return nil }
        let parts = labels.map { $0.flatMap(part) }
        func pick(_ candidates: [Int], _ n: Int) -> Int? {
            candidates.isEmpty ? nil : candidates[min(max(n, 1), candidates.count) - 1]
        }
        let exact = parts.indices.filter { parts[$0] == want }
        if !exact.isEmpty { return pick(exact, occurrence) }
        let sameKind = parts.indices.filter { parts[$0]?.kind == want.kind }
        return pick(sameKind, want.number ?? occurrence)
    }

    /// The group (index into `p.groups`) to show for chart section `section` (index into `labels`): the groups that
    /// following would take to that section, the first after `after` (the group last shown) if there is one, else
    /// the first. Nil: ProPresenter has nothing for it (an instrumental the chart has and the slides don't).
    public static func group(forSection section: Int, labels: [String?], in p: PPPresentation, after: Int? = nil) -> Int? {
        var seen: [String: Int] = [:]
        var candidates: [Int] = []
        for (gi, g) in p.groups.enumerated() {
            let key = normalized(g.name)
            seen[key, default: 0] += 1
            if !g.slides.isEmpty, self.section(group: g.name, occurrence: seen[key]!, in: labels) == section { candidates.append(gi) }
        }
        if let after, let next = candidates.first(where: { $0 > after }) { return next }
        return candidates.first
    }

    /// The first slide of group `gi`, counted through the whole presentation.
    public static func firstSlide(ofGroup gi: Int, in p: PPPresentation) -> Int {
        p.groups.prefix(gi).reduce(0) { $0 + $1.slides.count }
    }

    /// "Verse 2" → (verse, 2); "Pre-Chorus" → (prechorus, nil); "Outro" → (ending, nil). Nil for blank groups.
    struct Part: Equatable { var kind: String; var number: Int? }

    static func part(_ label: String) -> Part? {
        var words = normalized(label).split(separator: " ").map(String.init)
        var number: Int?
        if let last = words.last, let n = Int(last), words.count > 1 { number = n; words.removeLast() }
        // "V1", "C2": ProPresenter's and charts' short forms.
        if words.count == 1, number == nil, let w = words.first {
            let letters = w.prefix { $0.isLetter }, digits = w.dropFirst(letters.count)
            if !letters.isEmpty, !digits.isEmpty, digits.allSatisfy(\.isNumber) { words = [String(letters)]; number = Int(digits) }
        }
        var kind = words.joined()
        guard !kind.isEmpty else { return nil }
        let aliases = ["v": "verse", "c": "chorus", "ch": "chorus", "refrain": "chorus", "b": "bridge", "pc": "prechorus",
                       "pre": "prechorus", "outro": "ending", "end": "ending", "instrumental": "interlude", "inst": "interlude"]
        kind = aliases[kind] ?? kind
        if ["blank", "blanks", "copyright", "title", "logo"].contains(kind) { return nil }
        return Part(kind: kind, number: number)
    }
}
