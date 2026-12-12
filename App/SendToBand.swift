import SwiftUI
import CryptoKit
import ChordProKit

// Send to band: puts a set on the team's band pages on the StageCharts website. The app sends the band copy of the
// set file (SetBundle format 1, with nothing about the leader's rig, console, Helix or Planning Center) plus `web`:
// each song already drawn in the set's key at capo 0–7 and as words only, the way the Web viewer draws it, so the
// website never has to parse ChordPro. PDF-only songs upload their PDF first (by SHA-256, only the ones the site
// doesn't have). The site's API is described in web/src/lib/sets.ts.

/// What goes to PUT /api/v1/teams/{team}/sets/{set}.
struct BandUpload: Encodable {
    struct Web: Encodable {
        var version = 1
        var day: String?            // the service day on this device ("2026-12-13"); nil for a set without a date
        var items: [Item]
    }
    struct Item: Encodable {
        var id: UUID                // the SetItem's id
        var title: String
        var artist: String?
        var key: String?            // the key in this set
        var tempo: Int?
        var chords: [String]?       // the chart with chords at capo 0…7
        var words: String?          // the chart as words only
        var pdf: PDFRef?
    }
    struct PDFRef: Encodable { var sha256: String; var size: Int }

    var format = 1
    var set: SetList
    var songs: [SetBundle.Song]
    var web: Web
}

/// A band copy ready to send: the JSON, the PDFs it refers to, and PDFs left out for being too big.
struct BandPackage {
    var upload: BandUpload
    var pdfs: [String: (data: Data, title: String)]     // by SHA-256
    var tooBig: [String]                                 // song titles
    var songCount: Int

    static let maxPDF = 4_000_000          // the website's limit per PDF
    static let maxBody = 4_400_000         // and per set, compressed
}

extension SetList {
    /// The set without anything about the leader's rig, console or Planning Center (and without who set each key).
    func forBand(semitones: (SetItem) -> Int?) -> SetList {
        var s = self
        s.helixPreset = nil
        s.helixSnapshotNames = nil
        s.guitar = nil
        s.planningCenter = nil
        s.items = items.map { item in
            var i = item
            i.semitones = item.isMoment ? nil : semitones(item)
            i.keySet = nil
            i.helixSnapshot = nil
            i.guitar = nil
            i.playbackPad = nil
            i.values = nil
            i.leadVocal = nil
            i.planningCenter = nil
            if var m = i.moment {
                m.speakers = []                   // console channels
                m.planningCenterItemID = nil
                i.moment = m
            }
            return i
        }
        return s
    }
}

extension SongLibrary {
    /// The band copy of a set, with every song drawn for the band pages.
    func bandPackage(_ set: SetList) -> BandPackage {
        let bundle = makeSetBundle(set)
        var pdfs: [String: (data: Data, title: String)] = [:]
        var tooBig: [String] = []
        var items: [BandUpload.Item] = []
        var songCount = 0
        for item in set.items where !item.isMoment {
            guard let f = song(id: item.songID) else { continue }
            songCount += 1
            let semitones = item.semitones ?? settings(for: f.id).semitones
            let tempo = tempo(for: f)
            let setKey = f.song.key?.transposed(by: semitones)
            var w = BandUpload.Item(id: item.id, title: f.song.title,
                                    artist: f.song.artists.isEmpty ? nil : f.song.artists.joined(separator: ", "),
                                    key: setKey?.description, tempo: tempo)
            if let url = f.pdfURL {
                if let data = try? Data(contentsOf: url) {
                    if data.count > BandPackage.maxPDF {
                        tooBig.append(f.song.title)
                    } else {
                        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                        pdfs[sha] = (data, f.song.title)
                        w.pdf = .init(sha256: sha, size: data.count)
                    }
                }
            } else {
                func chart(_ capo: Int) -> ChordProSong {
                    let shift = semitones - capo
                    guard shift % 12 != 0, f.song.source.isTransposable else { return f.song }
                    let k = f.song.key?.transposed(by: shift)
                    return ChordProSong(Transposer.transpose(chordPro: f.raw, by: shift, preferFlats: k?.prefersFlats))
                }
                func line(_ capo: Int) -> String? {
                    var key: [String] = []
                    if let k = setKey {
                        key.append("Key \(k.description)")
                        if capo > 0 { key.append("capo \(capo): \(k.transposed(by: -capo).description) shapes") }
                    }
                    if let tempo { key.append("\(tempo) BPM") }
                    if let t = f.song.time { key.append(t) }
                    return key.isEmpty ? nil : key.joined(separator: " · ")
                }
                w.chords = (0...7).map { ChordProHTML.fragment(chart($0), chords: true, keyLine: line($0)) }
                w.words = ChordProHTML.fragment(f.song, chords: false, keyLine: line(0))
            }
            items.append(w)
        }
        let songs = bundle.songs.map { s -> SetBundle.Song in
            var s = s
            s.pdfData = nil
            return s
        }
        var day: String?
        if let date = set.serviceDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.dateFormat = "yyyy-MM-dd"
            day = f.string(from: date)
        }
        let band = set.forBand { [self] item in item.semitones ?? song(id: item.songID).map { settings(for: $0.id).semitones } }
        return BandPackage(upload: BandUpload(set: band, songs: songs, web: .init(day: day, items: items)),
                           pdfs: pdfs, tooBig: tooBig, songCount: songCount)
    }

    /// The band copy as JSON (the website reads ISO 8601 dates, like a set file).
    static func bandJSON(_ upload: BandUpload) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return try e.encode(upload)
    }
}

/// Which team each set was last sent to and its band page, so the sheet can offer it again (kept on this device).
struct BandSendRecord: Codable, Equatable {
    var teamID: String
    var teamName: String
    var url: String
    var sentAt: Date

    private static let key = "bandSends"
    static func all() -> [String: BandSendRecord] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: BandSendRecord].self, from: $0) } ?? [:]
    }
    static func last(for set: UUID) -> BandSendRecord? { all()[set.uuidString] }
    static func save(_ r: BandSendRecord, for set: UUID) {
        var a = all()
        a[set.uuidString] = r
        if let data = try? JSONEncoder().encode(a) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension AccountStore {
    struct BandSendResult {
        var set: SentSet
        var pdfProblem: String?          // why some PDFs didn't upload (the set went anyway)
        var pdfsSent = 0
    }

    /// Uploads the PDFs the website doesn't have yet, then the set. `progress` gets short status lines.
    func sendToBand(_ package: BandPackage, team: String, progress: @escaping @MainActor (String) -> Void) async throws -> BandSendResult {
        var pdfProblem: String?
        var sent = 0
        if !package.pdfs.isEmpty {
            progress("Checking PDFs…")
            do {
                struct Missing: Decodable { var missing: [String] }
                let ask = try JSONSerialization.data(withJSONObject: ["sha256": Array(package.pdfs.keys)])
                let missing = try JSONDecoder().decode(Missing.self, from: try await call("POST", "api/v1/files/missing", json: ask)).missing
                let todo = missing.compactMap { sha in package.pdfs[sha].map { (sha, $0) } }
                for (n, (sha, pdf)) in todo.enumerated() {
                    progress("Sending PDFs (\(n + 1) of \(todo.count))…")
                    do {
                        _ = try await call("PUT", "api/v1/files/\(sha)", body: pdf.data, type: "application/pdf", timeout: 120)
                        sent += 1
                    } catch {
                        pdfProblem = "“\(pdf.title)” didn't upload: \(error.localizedDescription)"
                        if (error as? AccountError)?.status == 503 { break }    // storage isn't set up: the rest would fail too
                    }
                }
            } catch {
                pdfProblem = "PDFs didn't upload: \(error.localizedDescription)"
            }
        }
        progress("Sending the set…")
        let json = try SongLibrary.bandJSON(package.upload)
        let body = (try? (json as NSData).compressed(using: .zlib) as Data) ?? json
        guard body.count <= BandPackage.maxBody else {
            throw AccountError(message: "That set is too big to send in one go. Try sending fewer songs.")
        }
        let id = package.upload.set.id.uuidString.lowercased()
        let data = try await call("PUT", "api/v1/teams/\(team)/sets/\(id)", body: body, type: "application/json",
                                  encoding: body == json ? nil : "deflate", timeout: 120)
        guard let summary = try? JSONDecoder().decode(SentSet.self, from: data) else {
            throw AccountError(message: "The website's answer didn't make sense. Update StageCharts and try again.")
        }
        return BandSendResult(set: summary, pdfProblem: pdfProblem, pdfsSent: sent)
    }
}

// MARK: - Plan → Set → Send to band

struct SendToBandSheet: View {
    let setID: UUID
    @EnvironmentObject private var library: SongLibrary
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var teamID: String?
    @State private var status: String?
    @State private var problem: String?
    @State private var result: AccountStore.BandSendResult?
    @State private var invite: TeamDetail?
    @State private var copied = false

    /// Teams this person may send to, from the last /me answer (never waited on).
    private var senderTeams: [AccountInfo.Team] { (store.info?.teams ?? []).filter(\.sends) }

    var body: some View {
        NavigationStack {
            Form {
                if !store.available {
                    Section {
                        Label("Accounts aren't open yet", systemImage: "person.crop.circle.badge.clock")
                    } footer: {
                        Text("Until then, use Send set list to send the set as a file.")
                    }
                } else if !store.signedIn {
                    Section {
                        Label("Sign in first", systemImage: "person.crop.circle.badge.questionmark")
                    } footer: {
                        Text("Sign in in Settings → Account, then come back here. Your band doesn't need the app: they see the set on the website.")
                    }
                } else if let set = library.setList(id: setID) {
                    if let result { done(result, set: set) } else { form(set) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Send to band")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: result == nil ? .cancellationAction : .confirmationAction) {
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }.disabled(status != nil)
                }
            }
            .task {
                if teamID == nil { teamID = BandSendRecord.last(for: setID)?.teamID }
                await store.refresh()
            }
        }
        .interactiveDismissDisabled(status != nil)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 440)
        #endif
    }

    @ViewBuilder private func form(_ set: SetList) -> some View {
        let songs = set.items.filter { !$0.isMoment && library.song(id: $0.songID) != nil }
        let pdfSongs = songs.filter { library.song(id: $0.songID)?.pdfURL != nil }.count
        let teams = senderTeams
        let chosen = teams.first { $0.id == teamID } ?? teams.first
        Section {
            LabeledContent("Set", value: set.name)
            if let d = set.dateText { LabeledContent("Date", value: d) }
            LabeledContent("Songs", value: "\(songs.count)" + (pdfSongs > 0 ? " (\(pdfSongs) PDF)" : ""))
            if teams.count > 1 {
                Picker("Team", selection: Binding(get: { chosen?.id }, set: { teamID = $0 })) {
                    ForEach(teams) { Text($0.name).tag(String?.some($0.id)) }
                }
            } else if let chosen {
                LabeledContent("Team", value: chosen.name)
            }
            if let last = BandSendRecord.last(for: setID) {
                LabeledContent("Last sent", value: "\(last.teamName), \(last.sentAt.formatted(.relative(presentation: .named)))")
            }
        } footer: {
            Text(teams.isEmpty
                 ? "This makes your team on the website. Then send your band the invite link: they see the set there, no app needed."
                 : "The band sees it on the website in each person's choice of capo, chords or words only, and light or dark. Sending it again updates their copy.")
        }
        Section {
            Button {
                send(set, team: chosen?.id)
            } label: {
                HStack {
                    Label(chosen.map { "Send to \($0.name)" } ?? "Make my team and send", systemImage: "paperplane.fill")
                    if let status { Spacer(); ProgressView(); Text(status).foregroundStyle(.secondary) }
                }
            }
            .disabled(status != nil || songs.isEmpty)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let problem { Text(problem).foregroundStyle(.red) }
                if songs.isEmpty { Text("Add songs to the set first.") }
                Text("Sends the charts in the set's keys, tempos, sticky notes, moments and PDFs (up to 4 MB each). Your rig, Helix, console and Planning Center details stay on this device.")
            }
        }
    }

    @ViewBuilder private func done(_ r: AccountStore.BandSendResult, set: SetList) -> some View {
        Section {
            Label("Sent “\(r.set.name)”", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            if let url = URL(string: r.set.url) {
                Button("Open the band page", systemImage: "safari") { openURL(url) }
                ShareLink(item: url, subject: Text(r.set.name), message: Text("This week's set: \(r.set.name)")) {
                    Label("Send the link to the band…", systemImage: "square.and.arrow.up")
                }
            }
        } footer: {
            Text("Everyone on the team sees it on the website when they sign in. Send the set again after changes to update their copy.")
        }
        let tooBig = library.setList(id: setID).map { library.bandPackageTooBig($0) } ?? []
        if r.pdfProblem != nil || !tooBig.isEmpty {
            Section {
                if let p = r.pdfProblem { Text(p) }
                ForEach(tooBig, id: \.self) { Text("“\($0)” is a PDF over 4 MB, so it wasn't sent. Make it smaller (or convert it to a chart) and send the set again.") }
            } header: {
                Text("PDFs")
            } footer: {
                Text("The band page says a PDF hasn't arrived until it uploads.")
            }
        }
        if let invite, let link = invite.invite, invite.members.count < 2, let url = URL(string: link.url) {
            Section {
                ShareLink(item: url, subject: Text("Join \(invite.team.name)"),
                          message: Text("Join \(invite.team.name) to see our set lists and charts:")) {
                    Label("Send the invite link…", systemImage: "person.2.badge.plus")
                }
            } header: {
                Text("Invite your band")
            } footer: {
                Text("Nobody else is on \(invite.team.name) yet. Send them this link: they sign in with their email and see every set you send.")
            }
        }
    }

    private func send(_ set: SetList, team: String?) {
        problem = nil
        status = "Getting ready…"
        Task {
            defer { status = nil }
            do {
                var teamID = team
                var teamName = senderTeams.first { $0.id == team }?.name
                if teamID == nil {
                    let mine = try await store.ownTeam()
                    teamID = mine.team.id
                    teamName = mine.team.name
                }
                guard let teamID else { return }
                let package = library.bandPackage(set)
                let r = try await store.sendToBand(package, team: teamID) { status = $0 }
                BandSendRecord.save(.init(teamID: teamID, teamName: teamName ?? "your team", url: r.set.url, sentAt: Date()), for: set.id)
                if let d = try? await store.team(teamID), d.members.count < 2 { invite = d }
                result = r
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

extension SongLibrary {
    /// Titles of the set's PDF-only songs too big for the website.
    func bandPackageTooBig(_ set: SetList) -> [String] {
        set.items.compactMap { item -> String? in
            guard !item.isMoment, let f = song(id: item.songID), let url = f.pdfURL,
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > BandPackage.maxPDF else { return nil }
            return f.song.title
        }
    }
}
