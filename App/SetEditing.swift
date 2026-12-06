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

    private var set: SetList? { library.setList(id: setID) }

    private var songs: [SongFile] {
        let all = library.songs.sorted { $0.song.title.localizedCaseInsensitiveCompare($1.song.title) == .orderedAscending }
        guard !search.isEmpty else { return all }
        return all.filter {
            $0.song.title.localizedCaseInsensitiveContains(search)
                || $0.song.artists.joined(separator: " ").localizedCaseInsensitiveContains(search)
                || ($0.song.ccli ?? "") == search
        }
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
                        }
                        Spacer()
                        if let n = position(of: file.id) { Text("#\(n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $search, prompt: "Search songs")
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
