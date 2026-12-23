import SwiftUI
import ChordProKit

/// Adds library songs to a set list while looking at the set: tap a song to add it to the end, tap a checked
/// song to take it back out.
@available(iOS 17, macOS 14, *)
struct AddSongsToSetSheet: View {
    let setID: UUID
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @ObservedObject private var searchIndex = SongSearchIndex.shared

    private var set: SetList? { library.setList(id: setID) }

    private var songs: [SongFile] {
        let all = library.songs.sorted { $0.song.title.localizedCaseInsensitiveCompare($1.song.title) == .orderedAscending }
        return searchIndex.filter(all, search)
    }

    var body: some View {
        NavigationStack {
            List(songs) { file in
                let count = set?.items.filter { $0.songID == file.id }.count ?? 0
                Button { toggle(file.id, inSet: count > 0) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: count > 0 ? "checkmark.circle.fill" : "plus.circle")
                            .foregroundStyle(count > 0 ? Color.accentColor : Color.secondary)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.song.title).font(.headline).foregroundStyle(.primary)
                            Text([file.song.key.map { "Key \($0)" }, file.song.artists.first].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if case .words(let line?) = searchIndex.match(file, search) { MatchedLine(text: line) }
                        }
                        Spacer()
                        if let n = position(of: file.id) { Text("#\(n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $search, prompt: "Title, author or words")
            .navigationTitle("Add to “\(set?.name ?? "set")”")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .status) {
                    Text("\(set?.items.count ?? 0) songs in the set").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    /// Where the song sits in the set (1-based; the last place if it's in more than once).
    private func position(of songID: String) -> Int? {
        set?.items.lastIndex { $0.songID == songID }.map { $0 + 1 }
    }

    private func toggle(_ songID: String, inSet: Bool) {
        library.updateSet(setID) { s in
            if inSet, let i = s.items.lastIndex(where: { $0.songID == songID }) { s.items.remove(at: i) }
            else { s.items.append(SetItem(songID: songID)) }
        }
    }
}

// MARK: - Renaming a mixer or switcher

/// Something being named: a mixer or switcher just found on the network, or one already added.
struct RenameTarget: Identifiable {
    let id: UUID
    var name: String
    /// "mixer" / "switcher", for the prompt.
    let kind: String
    let isNew: Bool
}

@available(iOS 17, macOS 14, *)
extension View {
    /// Asks for a name (prefilled), e.g. right after adding a console found on the network. Cancel keeps the old name.
    func renamePrompt(_ target: Binding<RenameTarget?>, save: @escaping (UUID, String) -> Void) -> some View {
        modifier(RenamePrompt(target: target, save: save))
    }
}

@available(iOS 17, macOS 14, *)
private struct RenamePrompt: ViewModifier {
    @Binding var target: RenameTarget?
    let save: (UUID, String) -> Void
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(target.map { $0.isNew ? "Name this \($0.kind)" : "Rename \($0.kind)" } ?? "",
                   isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) { target = nil }
                Button("Save") {
                    let name = text.trimmingCharacters(in: .whitespaces)
                    if let t = target, !name.isEmpty { save(t.id, name) }
                    target = nil
                }
            } message: {
                Text(target?.isNew == true ? "Name it for its job, e.g. “House X32”, “Stream” or “Cameras”." : "")
            }
            .onChange(of: target?.id) { _ in text = target?.name ?? "" }
    }
}

// MARK: - Naming and dating a set list

/// Which set the details sheet is for: a new one (optionally starting with a song), or an existing one.
struct SetDetailsTarget: Identifiable {
    let id = UUID()
    var setID: UUID?
    var firstSong: String? = nil
}

/// Name and optional service date for a new set list, or for renaming / re-dating one.
@available(iOS 17, macOS 14, *)
struct SetDetailsSheet: View {
    let target: SetDetailsTarget
    /// Called with the new set's id after creating it.
    var created: (UUID) -> Void = { _ in }
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var hasDate = true
    @State private var date = Date()
    @FocusState private var nameFocused: Bool

    private var existing: SetList? { target.setID.flatMap { library.setList(id: $0) } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("e.g. Sunday morning"))
                        .focused($nameFocused)
                        .onSubmit(save)
                }
                Section {
                    Toggle("Service date", isOn: $hasDate.animation())
                    if hasDate {
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                            #if os(iOS)
                            .datePickerStyle(.graphical)
                            #endif
                    }
                } footer: {
                    Text(hasDate ? "Sets are listed newest date first. The date also goes on the CCLI report."
                                 : "Without a date the set isn't counted in the CCLI report.")
                }
                if let set = existing, set.planningCenter != nil {
                    Section {
                        Text("This set comes from Planning Center: syncing sets the date back to the plan's date.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(existing == nil ? "New set list" : "Set list details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Create" : "Save", action: save).disabled(trimmed.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 300)
        #else
        .presentationDetents([.large])
        #endif
        .onAppear {
            if let set = existing {
                name = set.name
                hasDate = set.serviceDate != nil
                date = set.date
            } else {
                date = Self.nextSunday()
                name = "Sunday – " + date.formatted(.dateTime.month(.abbreviated).day())
                nameFocused = true
            }
        }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        let day = Calendar.current.startOfDay(for: date)
        if let set = existing {
            library.setDetails(set.id, name: trimmed, date: hasDate ? day : nil)
        } else {
            let set = library.createSet(name: trimmed, date: hasDate ? day : nil, songIDs: target.firstSong.map { [$0] } ?? [])
            created(set.id)
        }
        dismiss()
    }

    /// Today if it's Sunday, else the coming Sunday.
    static func nextSunday(from now: Date = Date()) -> Date {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        if cal.component(.weekday, from: today) == 1 { return today }
        return cal.nextDate(after: today, matching: DateComponents(weekday: 1), matchingPolicy: .nextTime) ?? today
    }
}

// MARK: - Song rows (Plan and Perform)

/// A song's title, then its key (with the set's key and capo, or a follower's own capo), tempo in a set, and artist.
@available(iOS 17, macOS 14, *)
struct SongRowLabel: View {
    let file: SongFile
    var item: SetItem? = nil
    /// The search, when this row is a search result (shows the matching line if the words matched).
    var search: String = ""
    @EnvironmentObject private var library: SongLibrary
    @EnvironmentObject private var band: BandSync
    @AppStorage(FollowerCapo.storageKey) private var followerCaposRaw = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(file.song.title).font(.headline)
            HStack(spacing: 8) {
                // White on a coloured capsule: readable on a white row and on the blue of the selected one.
                if let key = keyText {
                    Text(key).fontWeight(.semibold).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(key.contains("Capo") ? Color(red: 0.8, green: 0.12, blue: 0.1)
                                                                       : Color(red: 0.72, green: 0.33, blue: 0.0)))
                }
                if item != nil, let len = SongLength.seconds(file, settings: library.settings(for: file.id)) {
                    Text(BackingTrack.time(len)).monospacedDigit()
                }
                if let a = file.song.artists.first { Text(a).lineLimit(1) }
                if item == nil, search.isEmpty, let played = library.playedText(file.id) { Text(played).lineLimit(1) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !search.isEmpty, case .words(let line?) = SongSearchIndex.shared.match(file, search) { MatchedLine(text: line) }
        }
    }

    private var keyText: String? {
        guard let k = file.song.key else { return nil }
        let s = library.settings(for: file.id)
        let semis = item?.semitones ?? s.semitones
        let capo = band.role == .follow ? FollowerCapo.capo(for: file.id, in: followerCaposRaw) : (item?.capo ?? s.capo)
        var parts = [k.transposed(by: semis).description]
        if capo > 0 { parts.append("Capo \(capo)") }
        if item != nil, let bpm = library.tempo(for: file) { parts.append("\(bpm) BPM") }
        return parts.joined(separator: " · ")
    }
}

/// The set's date and a pencil to rename it or change the date (a set list's section header).
@available(iOS 17, macOS 14, *)
struct SetDateHeader: View {
    let set: SetList
    let edit: () -> Void
    var body: some View {
        HStack {
            Text(set.dateText ?? "No date")
            Spacer()
            SetTotal(set: set)
            Button(action: edit) {
                Label("Rename or change date", systemImage: "pencil").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Rename this set or change its date")
        }
    }
}

/// The line of lyrics (or document text) a search matched, under the song in the results.
struct MatchedLine: View {
    let text: String
    var body: some View {
        Label { Text(text).lineLimit(1) } icon: { Image(systemName: "text.magnifyingglass") }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
    }
}


/// A set's running time in its header ("≈ 42 min" when some songs have no length yet).
struct SetTotal: View {
    let set: SetList
    @EnvironmentObject private var library: SongLibrary

    var body: some View {
        let t = SongLength.total(set, library: library)
        if t.seconds > 0 {
            Text((t.guessed > 0 ? "≈ " : "") + SongLength.text(t.seconds))
                .monospacedDigit()
                .help(t.guessed > 0 ? "\(t.guessed) song\(t.guessed == 1 ? " has" : "s have") no length yet (counted as 3½ min): set it in a song's tempo settings, Song length." : "The songs' lengths added up")
        }
    }
}
