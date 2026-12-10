import SwiftUI
import MixerKit

/// Which moment to edit (or nil to add one, after `after`).
struct MomentTarget: Identifiable {
    let id = UUID()
    let setID: UUID
    let itemID: UUID?
    var after: UUID? = nil
}

/// A set's moment in a list (Plan's set editor, Perform's set).
struct MomentRowLabel: View {
    let moment: SetMoment
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: moment.icon).foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text(moment.title.isEmpty ? "Moment" : moment.title).font(.headline).foregroundStyle(.primary)
                let details = [MomentSpeakers.text(moment.speakers), moment.notes.isEmpty ? nil : moment.notes.replacingOccurrences(of: "\n", with: " ")]
                    .compactMap { $0 }.joined(separator: " · ")
                if !details.isEmpty { Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

/// The speaking mics, by console name.
enum MomentSpeakers {
    @MainActor static func text(_ channels: [Int]) -> String? {
        guard !channels.isEmpty else { return nil }
        let a = StreamAssistant.shared
        return "Speaking: " + channels.map { a.channelName($0) ?? "Ch \($0)" }.joined(separator: ", ")
    }

    /// Every mic that someone might speak into: the singers' and the speaking mics set up here, or every channel.
    @MainActor static func choices() -> [(channel: Int, name: String)] {
        let a = StreamAssistant.shared
        let mics = a.channels.values.filter { [.leadVocal, .vocal, .speech].contains($0.role) }.map(\.channel)
        let list = mics.isEmpty ? Array(1...32) : Array(Set(mics)).sorted()
        return list.map { ($0, a.channelName($0) ?? "Channel \($0)") }
    }
}

/// Adds or edits a moment: what it is, notes for whoever leads it, and the mic(s) used for speaking.
struct MomentEditorSheet: View {
    let setID: UUID
    /// nil: a new moment, added after `after` (or at the end).
    let itemID: UUID?
    var after: UUID? = nil
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var moment = SetMoment(title: "")

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What it is (e.g. Communion)", text: $moment.title)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(SetMoment.suggestions, id: \.self) { s in
                                Button(s) { moment.title = s }
                                    .buttonStyle(.bordered)
                                    .tint(moment.title == s ? .accentColor : .secondary)
                            }
                        }
                    }
                } header: { Text("Moment") }
                Section {
                    TextEditor(text: $moment.notes).frame(minHeight: 90)
                } header: {
                    Text("Notes")
                } footer: {
                    Text("Shown on its page in Perform, e.g. who's speaking, what the band plays underneath, or a scripture reference.")
                }
                Section {
                    ForEach(MomentSpeakers.choices(), id: \.channel) { c in
                        Toggle(isOn: Binding(get: { moment.speakers.contains(c.channel) },
                                             set: { on in
                                                 if on { moment.speakers.append(c.channel); moment.speakers.sort() }
                                                 else { moment.speakers.removeAll { $0 == c.channel } }
                                             })) {
                            Text(c.name.hasPrefix("Channel") ? c.name : "\(c.name) · Ch \(c.channel)")
                        }
                    }
                } header: {
                    Text("Speaking mic")
                } footer: {
                    Text("While this moment is on in Perform, the mix assistant mixes these mics as speaking, with the music under them (for example a singer's mic handed to the communion speaker). It also notices talking on vocal mics by itself, so this is optional.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(itemID == nil ? "Add a moment" : "Edit moment")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(itemID == nil ? "Add" : "Save") { save(); dismiss() }
                        .disabled(moment.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let itemID, let m = library.setList(id: setID)?.items.first(where: { $0.id == itemID })?.moment { moment = m }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private func save() {
        moment.title = moment.title.trimmingCharacters(in: .whitespaces)
        if let itemID {
            library.updateItem(set: setID, item: itemID) { $0.moment = moment }
        } else {
            library.updateSet(setID) { s in
                let item = SetItem(moment: moment)
                if let after, let i = s.items.firstIndex(where: { $0.id == after }) { s.items.insert(item, at: i + 1) }
                else { s.items.append(item) }
            }
        }
    }
}

/// A moment's page in Perform (and Plan's preview): what it is, the notes, who's speaking, and what's next.
struct MomentPage: View {
    let moment: SetMoment
    let position: Int
    let total: Int
    var next: String?
    var onNext: (() -> Void)?
    var onEdit: (() -> Void)?
    /// Swiping, as on a song: left for the next item, right for the one before.
    var onSwipe: ((Int) -> Void)?

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 20)
            Image(systemName: moment.icon).font(.system(size: 54)).foregroundStyle(.purple)
            Text(moment.title).font(.system(size: 44, weight: .bold)).multilineTextAlignment(.center)
            Text("\(position) of \(total)").font(.callout).foregroundStyle(.secondary)
            if let s = MomentSpeakers.text(moment.speakers) {
                Label(s, systemImage: "music.mic").font(.title3).foregroundStyle(.purple)
            }
            if !moment.notes.isEmpty {
                Text(moment.notes).font(.title2).multilineTextAlignment(.center).frame(maxWidth: 700).padding(.horizontal)
            }
            if let onEdit { Button("Edit moment…", systemImage: "pencil", action: onEdit).buttonStyle(.bordered) }
            Spacer()
            if let next, let onNext {
                Button(action: onNext) {
                    HStack {
                        Text("NEXT").font(.caption.weight(.heavy)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.background)
                        Text(next).font(.title3.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 40).onEnded { g in
            guard let onSwipe, abs(g.translation.width) > abs(g.translation.height) * 1.5, abs(g.translation.width) > 80 else { return }
            onSwipe(g.translation.width < 0 ? 1 : -1)
        })
    }
}

/// At the bottom of a song when a moment comes next.
struct NextMomentBar: View {
    let position: Int
    let total: Int
    let moment: SetMoment
    let size: CGFloat
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Text("NEXT").font(.system(size: size * 0.6, weight: .heavy))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(.background)
                Image(systemName: moment.icon).foregroundStyle(.purple)
                Text("\(position). \(moment.title)").font(.system(size: size * 0.8, weight: .semibold))
                if let s = MomentSpeakers.text(moment.speakers) { Text(s).font(.system(size: size * 0.6)).foregroundStyle(.secondary) }
                Spacer()
                Text("\(position)/\(total)").font(.system(size: size * 0.55)).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .buttonStyle(.plain)
    }
}
