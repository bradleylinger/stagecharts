import Foundation

/// PraiseCharts cuts long titles short in its PDFs ("O Come All Ye Faithful (His Name Shal..."). Its file names
/// carry more of the title, then the artist ("O_Come_All_Ye_Faithful_His_Name_Shall_Be_Passion_Melo..._Chord_Chart_-_C_-_2_Column_Layout"),
/// so the title is finished from the file name, up to where the artist starts.
public enum PraiseChartsTitle {
    /// The chart with its title completed, or unchanged when the title isn't cut short or the file name doesn't match.
    public static func completed(_ chordPro: String, fileName: String) -> String {
        let song = ChordProSong(chordPro)
        guard let full = complete(song.title, fileName: fileName, artist: song.artists.first), full != song.title else { return chordPro }
        return ChordProDocument.setting("title", to: full, in: chordPro)
    }

    static func complete(_ title: String, fileName: String, artist: String?) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("...") || trimmed.hasSuffix("…") else { return nil }
        let shown = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".…")).trimmingCharacters(in: .whitespaces)

        // The file name's words, without a leading "12345-", the "_Chord_Chart…" tail and any "..." of its own.
        var name = fileName.replacingOccurrences(of: #"^\d+-"#, with: "", options: .regularExpression)
        if let r = name.range(of: "_Chord_Chart", options: .caseInsensitive) { name = String(name[..<r.lowerBound]) }
        let fileWords = name.split(whereSeparator: { $0 == "_" || $0 == " " }).map(String.init)
        let shownWords = words(shown)
        guard !shownWords.isEmpty, fileWords.count >= shownWords.count else { return nil }

        // The file name must start with the shown title (its last word may be cut: "Shal" of "Shall").
        for (i, w) in shownWords.enumerated() {
            let f = key(fileWords[i])
            if i == shownWords.count - 1 { guard f.hasPrefix(w) else { return nil } } else { guard f == w else { return nil } }
        }
        let last = shownWords.count - 1
        var added = String(key(fileWords[last]) == shownWords[last] ? "" : fileWords[last].dropFirst(cutLength(shown)))
        // More words until the artist starts; without a known artist only the cut word is finished.
        let artistStart = artist.flatMap { words($0).first }
        if let artistStart, let end = fileWords[(last + 1)...].firstIndex(where: { key($0) == artistStart }) {
            for w in fileWords[(last + 1)..<end] where !w.contains("...") { added += " " + w }
        }
        guard !added.isEmpty else { return nil }
        var result = shown + added
        if result.filter({ $0 == "(" }).count > result.filter({ $0 == ")" }).count { result += ")" }
        return result
    }

    /// Lower-case letters and digits of each word.
    static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }).map { key(String($0)) }.filter { !$0.isEmpty }
    }

    static func key(_ w: String) -> String { w.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Letters already shown of the cut last word ("Shal" → 4).
    private static func cutLength(_ shown: String) -> Int {
        shown.reversed().prefix { $0.isLetter || $0.isNumber }.count
    }
}
