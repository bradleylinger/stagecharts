import SwiftUI
import ChordProKit

// MARK: - A–Z index

/// A large A–Z strip beside a song list: tap or slide along it to jump to the songs starting with that letter.
/// Letters are big enough to hit on a stand (Settings → Display: A–Z index size).
struct AlphabetIndex: View {
    let letters: [String]
    let jump: (String) -> Void
    @AppStorage("alphabetIndexLarge") private var large = true
    @State private var current: String?

    var body: some View {
        GeometryReader { geo in
            let rowHeight = geo.size.height / CGFloat(max(1, letters.count))
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { l in
                    Text(l)
                        .font(.system(size: min(large ? 20 : 13, rowHeight * 0.8), weight: .bold))
                        .foregroundStyle(current == l ? Color.white : Color.accentColor)
                        .frame(width: large ? 34 : 22, height: rowHeight)
                        .background(current == l ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let i = min(letters.count - 1, max(0, Int(v.location.y / max(1, rowHeight))))
                    guard letters.indices.contains(i), letters[i] != current else { return }
                    current = letters[i]
                    jump(letters[i])
                }
                .onEnded { _ in current = nil })
        }
        .frame(width: large ? 34 : 22)
        .padding(.vertical, 8)
        .background(.regularMaterial.opacity(0.8), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A to Z index")
    }

    /// The letter a title files under ("The Way" under T; numbers and symbols under #).
    static func letter(_ title: String) -> String {
        guard let c = title.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .diacriticInsensitive, locale: nil).first,
              c.isLetter else { return "#" }
        return String(c).uppercased()
    }

    /// The first song under each letter, in list order.
    static func firsts(_ songs: [SongFile]) -> [(letter: String, id: String)] {
        var seen = Set<String>(), out: [(String, String)] = []
        for f in songs {
            let l = letter(f.song.title)
            if seen.insert(l).inserted { out.append((l, f.id)) }
        }
        return out
    }
}

/// A song list with the A–Z index on its right edge (shown for longer lists when not searching).
struct WithAlphabetIndex<Content: View>: View {
    let songs: [SongFile]
    let searching: Bool
    @ViewBuilder let content: (ScrollViewProxy) -> Content

    var body: some View {
        ScrollViewReader { proxy in
            content(proxy)
                .overlay(alignment: .trailing) {
                    if !searching && songs.count > 15 {
                        let firsts = AlphabetIndex.firsts(songs)
                        AlphabetIndex(letters: firsts.map(\.letter)) { l in
                            if let id = firsts.first(where: { $0.letter == l })?.id { proxy.scrollTo(id, anchor: .top) }
                        }
                        .padding(.trailing, 4)
                    }
                }
        }
    }
}

// MARK: - Find any song mid-set

/// From a chart in a set: find any song in the library and open it (Next song then carries on with the set).
struct SongPickerSheet: View {
    @EnvironmentObject var library: SongLibrary
    let onPick: (SongFile) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var results: [SongFile] { SongSearchIndex.shared.filter(library.songs, search) }

    var body: some View {
        NavigationStack {
            WithAlphabetIndex(songs: results, searching: !search.isEmpty) { _ in
                List(results) { f in
                    Button { onPick(f); dismiss() } label: { SongRowLabel(file: f, search: search) }
                        .buttonStyle(.plain)
                        .id(f.id)
                }
            }
            .searchable(text: $search, prompt: "Title, author, keyword or words")
            .navigationTitle("Find a song")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }
}

// MARK: - Song lengths and set times

enum SongLength {
    /// The song's length: its own (Song length in its tempo settings), else its {duration}. Nil when unknown.
    static func seconds(_ file: SongFile, settings: SongSettings) -> Double? {
        if let s = settings.scrollSeconds, s > 0 { return Double(s) }
        return file.song.meta["duration"].flatMap(AutoScroller.parseDuration)
    }

    /// A set's running time: the songs with a length, plus 3½ minutes for each that has none (counted in `guessed`).
    @MainActor
    static func total(_ set: SetList, library: SongLibrary) -> (seconds: Double, guessed: Int) {
        var total = 0.0, guessed = 0
        for item in set.items where !item.isMoment {
            guard let f = library.song(id: item.songID) else { continue }
            if let s = seconds(f, settings: library.settings(for: f.id)) { total += s } else { total += AutoScroller.defaultSeconds; guessed += 1 }
        }
        return (total, guessed)
    }

    static func text(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }
}

// MARK: - When a song was played

/// When a song was played: the set lists it was in, dated today or earlier. Nothing extra is stored: it comes from
/// the set lists, so it's the same on every device.
struct Performance: Identifiable {
    var date: Date
    var setName: String
    var setID: UUID
    var id: String { setID.uuidString }
}

extension SongLibrary {
    func performances(of songID: String) -> [Performance] {
        let now = Date()
        return setLists.filter { !($0.undated ?? false) && $0.date <= now && $0.items.contains { $0.songID == songID } }
            .map { Performance(date: $0.date, setName: $0.name, setID: $0.id) }
            .sorted { $0.date > $1.date }
    }

    /// "Played 6 times · last 7 Dec" (nil if never).
    func playedText(_ songID: String) -> String? {
        let p = performances(of: songID)
        guard let last = p.first else { return nil }
        let thisYear = Calendar.current.isDate(last.date, equalTo: Date(), toGranularity: .year)
        let when = thisYear ? last.date.formatted(.dateTime.day().month(.abbreviated))
            : last.date.formatted(.dateTime.day().month(.abbreviated).year())
        return p.count == 1 ? "Played \(when)" : "Played \(p.count)× · last \(when)"
    }

    /// A copy of a set that changes on its own (new ids for the set and every entry), named "… (copy)".
    @discardableResult
    func duplicateSet(_ id: UUID) -> SetList? {
        guard var copy = setList(id: id) else { return nil }
        copy.id = UUID()
        copy.name += " (copy)"
        copy.items = copy.items.map { var i = $0; i.id = UUID(); i.planningCenter = nil; return i }
        copy.planningCenter = nil
        replaceOrAddSet(copy)
        return copy
    }
}
