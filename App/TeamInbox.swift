import SwiftUI
import ChordProKit

// Sets sent to your team, straight into your library (Plan → From your team). Band and production members see the
// sets their leaders sent with Send to band; getting one imports it like opening a set file: its songs are added or
// updated and the set replaces any older copy of itself. The website keeps what was sent (GET …/sets/{set}/bundle);
// the app only remembers which version of each set it last got. Offline, nothing here blocks anything.

/// A sent set as the website hands it back to the app.
struct TeamSetBundle: Decodable {
    struct Item: Decodable {
        var id: UUID
        var songID: String
        var semitones: Int?
        var capo: Int?
        var moment: Moment?
    }
    struct Moment: Decodable { var title: String; var notes: String? }
    struct SetInfo: Decodable {
        var id: UUID
        var name: String
        var date: String?
        var undated: Bool?
        var items: [Item]
    }
    struct Note: Decodable { var section: Int?; var text: String; var tint: String? }
    struct PDF: Decodable { var sha256: String; var size: Int }
    struct Song: Decodable {
        var fileName: String
        var chordPro: String
        var tempo: Int?
        var recordingKey: String?
        var partShifts: [String: Int]?
        var notes: [Note]?
        var pdf: PDF?
    }
    var sentAt: String?
    var set: SetInfo
    var songs: [Song]

    /// The set file this would have been, with the PDFs fetched by `pdf`.
    func setBundle(pdf: (PDF) async -> Data?) async -> SetBundle {
        let date = set.date.flatMap { ISO8601DateFormatter.withFractions.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        let items = set.items.map { i -> SetItem in
            var item = SetItem(songID: i.moment == nil ? i.songID : "")
            item.id = i.id
            item.semitones = i.semitones
            item.capo = i.capo
            if let m = i.moment { item.moment = SetMoment(title: m.title, notes: m.notes ?? "") }
            return item
        }
        let list = SetList(id: set.id, name: set.name, date: date ?? Date(), items: items,
                           undated: (set.undated == true || date == nil) ? true : nil)
        var out: [SetBundle.Song] = []
        for s in songs {
            let notes = s.notes?.map { SongNote(section: $0.section, text: $0.text, tint: SongNote.Tint(rawValue: $0.tint ?? "") ?? .yellow) }
            let data = await s.pdf.asyncMap(pdf) ?? nil
            out.append(SetBundle.Song(fileName: s.fileName, chordPro: s.chordPro, notes: notes?.isEmpty == false ? notes : nil,
                                      tempo: s.tempo, pdfData: data, recordingKey: s.recordingKey, partShifts: s.partShifts))
        }
        return SetBundle(set: list, songs: out)
    }
}

private extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await f(self)
    }
}

@MainActor
final class TeamInbox: ObservableObject {
    static let shared = TeamInbox()

    struct Waiting: Identifiable, Equatable {
        var sent: SentSet
        var teamName: String
        var updated: Bool          // an earlier version is already in the library
        var id: String { sent.id }
    }

    /// Sets sent to your teams that are new or changed since you last got them.
    @Published private(set) var waiting: [Waiting] = []
    @Published private(set) var getting: String?
    @Published var problem: String?
    private var checking = false
    private var lastCheck: Date?

    private static let key = "teamSetsGot"     // set id (lowercase) → the sentAt that was got
    private static var got: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set(value) { UserDefaults.standard.set(value, forKey: key) }
    }

    /// Asks the website for the sets sent to teams you're on but don't send to (at most once a minute unless `force`).
    func check(library: SongLibrary, force: Bool = false) async {
        let store = AccountStore.shared
        guard store.available, store.signedIn, !checking else { return }
        if !force, let lastCheck, Date().timeIntervalSince(lastCheck) < 60 { return }
        let teams = (store.info?.teams ?? []).filter { !$0.sends }
        guard !teams.isEmpty else { waiting = []; return }
        checking = true
        defer { checking = false; lastCheck = Date() }
        var found: [Waiting] = []
        let got = Self.got
        for t in teams {
            guard let sets = try? await store.sentSets(t.id) else { continue }      // offline: keep what's shown
            for s in sets where got[s.id.lowercased()] != s.sentAt {
                let inLibrary = UUID(uuidString: s.id).flatMap { library.setList(id: $0) } != nil
                found.append(Waiting(sent: s, teamName: t.name, updated: inLibrary))
            }
        }
        waiting = found.sorted { ($0.sent.day ?? "9999") < ($1.sent.day ?? "9999") }
    }

    /// Gets a sent set into the library. Returns its id.
    func get(_ w: Waiting, library: SongLibrary) async -> UUID? {
        let store = AccountStore.shared
        getting = w.id
        defer { getting = nil }
        do {
            let path = "api/v1/teams/\(w.sent.teamId)/sets/\(w.sent.id)"
            let data = try await store.call("GET", path + "/bundle")
            let sent = try JSONDecoder().decode(TeamSetBundle.self, from: data)
            let bundle = await sent.setBundle { pdf in try? await store.call("GET", path + "/files/\(pdf.sha256)", body: nil, type: nil, timeout: 120) }
            let id = try library.importSetBundle(bundle)
            Self.got[w.id.lowercased()] = sent.sentAt ?? w.sent.sentAt
            waiting.removeAll { $0.id == w.id }
            problem = nil
            return id
        } catch {
            problem = "Couldn't get “\(w.sent.name)”: \(error.localizedDescription)"
            return nil
        }
    }
}

/// Plan's sidebar section: sets your team sent that you haven't got yet.
struct TeamInboxSection: View {
    @ObservedObject private var inbox = TeamInbox.shared
    @EnvironmentObject private var library: SongLibrary
    let open: (UUID) -> Void

    var body: some View {
        if !inbox.waiting.isEmpty || inbox.problem != nil {
            Section {
                ForEach(inbox.waiting) { w in
                    Button {
                        Task { if let id = await inbox.get(w, library: library) { open(id) } }
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(w.sent.name).lineLimit(1).foregroundStyle(.primary)
                                Text([w.teamName, w.sent.dayText, w.updated ? "Updated" : "New"].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if inbox.getting == w.id { ProgressView().controlSize(.small) }
                            else { Text(w.updated ? "Update" : "Get").font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor) }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .disabled(inbox.getting != nil)
                    .selectionDisabled()
                }
                if let problem = inbox.problem {
                    Text(problem).font(.caption).foregroundStyle(.red).selectionDisabled()
                }
            } header: {
                Text("From your team")
            }
            #if DEBUG
            .task {     // testing: -getTeamSet gets the first waiting set
                guard ProcessInfo.processInfo.arguments.contains("-getTeamSet"), let w = inbox.waiting.first else { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if let id = await inbox.get(w, library: library) { open(id) }
            }
            #endif
        }
    }
}
