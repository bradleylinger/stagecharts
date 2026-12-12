import SwiftUI

// Teams on the StageCharts website (Settings → Account → Teams). A leader invites the band with a link; people who
// open it join as Band and see the sets the leader sends (SendToBand.swift) on the website, no app needed. Leaders
// manage roles, the invite link and the sets sent. The website owns all of this: the app only shows its answers.

/// A team as the website describes it to one person (members, and the invite link for leaders).
struct TeamDetail: Codable, Equatable {
    struct Member: Codable, Equatable, Identifiable {
        var id: String
        var name: String?
        var email: String?          // only leaders see other people's
        var role: String
        var you: Bool?
    }
    struct Invite: Codable, Equatable {
        var code: String
        var url: String
    }
    /// The team's choices (leaders see whether one was made or the usual one applies).
    struct Settings: Codable, Equatable {
        var sendSets: String?           // "leaders" | "leaders-production"
        var sendSetsChosen: Bool?
    }
    var team: AccountInfo.Team
    var members: [Member]
    var invite: Invite?
    var settings: Settings?
    var can: AccountInfo.Team.Can?

    /// Leads the team (renames it, invites, changes roles). Older sites without `can` mean leaders.
    var leads: Bool { can?.manage ?? (team.role == "leader") }
    /// May send sets to it and take them off.
    var sends: Bool { can?.sendSets ?? (team.role == "leader") }
}

/// A set sent to a team, as the website lists it.
struct SentSet: Codable, Equatable, Identifiable {
    var id: String
    var teamId: String
    var name: String
    var day: String?               // "2026-12-13", nil for a set without a date
    var songCount: Int
    var sentAt: String
    var url: String

    var dayText: String? {
        guard let day else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day)?.formatted(date: .abbreviated, time: .omitted) ?? day
    }
    var sentDate: Date? { ISO8601DateFormatter.withFractions.date(from: sentAt) ?? ISO8601DateFormatter().date(from: sentAt) }
}

extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

enum TeamRole {
    static let all = ["leader", "band", "production"]
    static func title(_ role: String) -> String {
        switch role {
        case "leader": return "Leader"
        case "band": return "Band"
        case "production": return "Production"
        default: return role.capitalized
        }
    }
}

extension AccountStore {
    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw AccountError(message: "The website's answer didn't make sense. Update StageCharts and try again.") }
    }
    private func body(_ dict: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: dict) }
    private func path(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s }

    /// The person's own team (the first one they lead), made on first use, with its invite link on.
    func ownTeam() async throws -> TeamDetail {
        let d = try decode(TeamDetail.self, try await call("POST", "api/v1/teams/mine"))
        await refresh()
        return d
    }
    func team(_ id: String) async throws -> TeamDetail {
        try decode(TeamDetail.self, try await call("GET", "api/v1/teams/\(path(id))"))
    }
    func renameTeam(_ id: String, to name: String) async throws -> TeamDetail {
        let d = try decode(TeamDetail.self, try await call("PATCH", "api/v1/teams/\(path(id))", json: body(["name": name])))
        await refresh()
        return d
    }
    func deleteTeam(_ id: String) async throws {
        _ = try await call("DELETE", "api/v1/teams/\(path(id))")
        await refresh()
    }
    /// Turns the invite link on with a new code (the old link stops working), or off.
    func setInvite(_ id: String, on: Bool) async throws -> TeamDetail {
        try decode(TeamDetail.self, try await call(on ? "POST" : "DELETE", "api/v1/teams/\(path(id))/invite"))
    }
    /// Who may send sets to the team: "leaders", "leaders-production", or nil for the usual choice.
    func setSendSets(_ id: String, to value: String?) async throws -> TeamDetail {
        let d = try decode(TeamDetail.self, try await call("PATCH", "api/v1/teams/\(path(id))",
                                                          json: body(["settings": ["sendSets": value.map { $0 as Any } ?? NSNull()]])))
        await refresh()
        return d
    }
    func setRole(_ team: String, member: String, role: String) async throws -> TeamDetail {
        try decode(TeamDetail.self, try await call("PATCH", "api/v1/teams/\(path(team))/members/\(path(member))", json: body(["role": role])))
    }
    /// Takes someone off the team (`member` "me" = leave it). True when that left the team empty, so it was deleted.
    func removeMember(_ team: String, member: String) async throws -> Bool {
        struct R: Decodable { var teamDeleted: Bool? }
        let r = try decode(R.self, try await call("DELETE", "api/v1/teams/\(path(team))/members/\(path(member))"))
        await refresh()
        return r.teamDeleted ?? false
    }
    func sentSets(_ team: String) async throws -> [SentSet] {
        struct R: Decodable { var sets: [SentSet] }
        return try decode(R.self, try await call("GET", "api/v1/teams/\(path(team))/sets")).sets
    }
    func unsend(_ set: SentSet) async throws {
        _ = try await call("DELETE", "api/v1/teams/\(path(set.teamId))/sets/\(path(set.id))")
    }

    struct InvitePreview: Decodable { var team: AccountInfo.Team.Short; var leader: String? }
    /// Which team an invite link or code is for.
    func invitePreview(_ code: String) async throws -> InvitePreview {
        try decode(InvitePreview.self, try await call("GET", "api/v1/join/\(path(code))"))
    }
    func join(_ code: String) async throws -> TeamDetail {
        let d = try decode(TeamDetail.self, try await call("POST", "api/v1/join/\(path(code))"))
        await refresh()
        return d
    }

    /// The code in an invite link ("https://www.usecues.app/join/AbC123xyz0"), or the code itself.
    static func inviteCode(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let code: Substring
        if let r = t.range(of: "/join/") {
            code = t[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        } else {
            code = Substring(t)
        }
        guard code.count >= 6, code.count <= 40, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return String(code)
    }
}

extension AccountInfo.Team {
    struct Short: Codable, Equatable { var id: String; var name: String }
}

enum SendSetsChoice {
    static let leaders = "leaders", leadersProduction = "leaders-production"
}

// MARK: - Settings → Account → Teams

/// The Teams section of Settings → Account.
struct TeamsSection: View {
    @ObservedObject private var store = AccountStore.shared
    @State private var opened: String?
    @State private var joining = false
    @State private var starting = false
    @State private var problem: String?

    var body: some View {
        let teams = store.info?.teams ?? []
        Section {
            ForEach(teams) { t in
                NavigationLink {
                    TeamView(teamID: t.id)
                } label: {
                    LabeledContent(t.name, value: t.roleTitle)
                }
            }
            if teams.isEmpty { Text("No teams yet").foregroundStyle(.secondary) }
            if !teams.contains(where: { $0.role == "leader" }) {
                Button {
                    Task {
                        starting = true
                        defer { starting = false }
                        do { opened = try await store.ownTeam().team.id; problem = nil }
                        catch { problem = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        Label("Invite your band", systemImage: "person.2.badge.plus")
                        if starting { Spacer(); ProgressView() }
                    }
                }
                .disabled(starting)
            }
            Button("Join a team…", systemImage: "link") { joining = true }
            // Sheets, not navigation destinations (those are ignored inside a Form), and on one row: modifiers on a
            // Section go to every row.
            .sheet(item: Binding(get: { opened.map(OpenedTeam.init) }, set: { opened = $0?.id })) { t in
                NavigationStack {
                    TeamView(teamID: t.id)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { opened = nil } } }
                }
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 520)
                #endif
            }
            .sheet(isPresented: $joining) { JoinTeamSheet() }
            #if DEBUG
            .task {     // testing: -openTeam shows the first team, -joinTeam the join sheet
                let a = ProcessInfo.processInfo.arguments
                if a.contains("-joinTeam") { joining = true }
                if a.contains("-openTeam") {
                    for _ in 0..<20 where store.info?.teams?.first == nil { try? await Task.sleep(nanoseconds: 250_000_000) }
                    opened = store.info?.teams?.first?.id
                }
            }
            #endif
        } header: {
            Text("Teams")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let problem { Text(problem).foregroundStyle(.red) }
                Text(teams.contains(where: { $0.role == "leader" })
                     ? "Tap your team to send its invite link, change roles, or see the sets you've sent."
                     : "Lead a band? Invite your band makes your team and a link to send them. Got a link from your leader? Join a team.")
            }
        }
    }
}

private struct OpenedTeam: Identifiable { let id: String }

/// One team: its invite link, members and roles, and the sets sent to it.
struct TeamView: View {
    let teamID: String
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var detail: TeamDetail?
    @State private var sets: [SentSet]?
    @State private var problem: String?
    @State private var busy = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingNewLink = false
    @State private var confirmingLeave = false
    @State private var confirmingDelete = false
    @State private var removing: TeamDetail.Member?
    @State private var unsending: SentSet?
    @State private var copied = false

    private var cached: AccountInfo.Team? { store.info?.teams?.first { $0.id == teamID } }

    var body: some View {
        Form {
            if let detail {
                content(detail)
            } else if let problem {
                Section { Text(problem).foregroundStyle(.red) }
                Section { Button("Try again") { Task { await load() } } }
            } else {
                Section { HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(detail?.team.name ?? cached?.name ?? "Team")
        .task { await load() }
        .refreshable { await load() }
        .alert("Rename team", isPresented: $renaming) {
            TextField("Team name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { run { detail = try await store.renameTeam(teamID, to: newName) } }
        }
        .confirmationDialog("Make a new invite link?", isPresented: $confirmingNewLink, titleVisibility: .visible) {
            Button("New link") { run { detail = try await store.setInvite(teamID, on: true) } }
        } message: {
            Text("The old link stops working. People already on the team stay.")
        }
        .confirmationDialog("Leave \(detail?.team.name ?? "this team")?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave team", role: .destructive) { run { _ = try await store.removeMember(teamID, member: "me"); dismiss() } }
        } message: {
            Text("You'll stop seeing the sets sent to it. A leader can invite you again.")
        }
        .confirmationDialog("Delete \(detail?.team.name ?? "this team")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete team", role: .destructive) { run { try await store.deleteTeam(teamID); dismiss() } }
        } message: {
            Text("Everyone comes off the team and the sets sent to it are deleted from the website. Charts and sets on your devices stay. This can't be undone.")
        }
        .confirmationDialog("Take \(removing?.name ?? removing?.email ?? "this person") off the team?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible,
                            presenting: removing) { m in
            Button("Remove", role: .destructive) { run { _ = try await store.removeMember(teamID, member: m.id); await load() } }
        } message: { _ in
            Text("They stop seeing the team's sets. You can invite them again.")
        }
        .confirmationDialog("Take “\(unsending?.name ?? "this set")” off the website?",
                            isPresented: Binding(get: { unsending != nil }, set: { if !$0 { unsending = nil } }), titleVisibility: .visible,
                            presenting: unsending) { s in
            Button("Take it off", role: .destructive) { run { try await store.unsend(s); sets = try await store.sentSets(teamID) } }
        } message: { _ in
            Text("The band stops seeing it. The set stays on your devices, and you can send it again.")
        }
    }

    @ViewBuilder private func content(_ d: TeamDetail) -> some View {
        Section {
            LabeledContent("Your role", value: TeamRole.title(d.team.role))
            if d.leads {
                Button("Rename…") { newName = d.team.name; renaming = true }
                if let settings = d.settings {
                    Picker("Who can send sets", selection: Binding(
                        get: { settings.sendSets ?? SendSetsChoice.leaders },
                        set: { v in run { detail = try await store.setSendSets(teamID, to: v) } })) {
                        Text("Leaders only").tag(SendSetsChoice.leaders)
                        Text("Leaders and production").tag(SendSetsChoice.leadersProduction)
                    }
                }
            } else if d.sends {
                Text("You can send sets to this team.").foregroundStyle(.secondary)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let problem { Text(problem).foregroundStyle(.red) }
                if d.leads, d.settings != nil {
                    Text("Choose Leaders and production to let your production people send sets too, for example when you're away. Everyone on the team sees the sets either way.")
                }
            }
        }

        if d.leads {
            Section {
                if let invite = d.invite, let url = URL(string: invite.url) {
                    Text(invite.url).font(.callout.monospaced()).textSelection(.enabled)
                    ShareLink(item: url, subject: Text("Join \(d.team.name)"),
                              message: Text("Join \(d.team.name) to see our set lists and charts:")) {
                        Label("Send the invite link…", systemImage: "square.and.arrow.up")
                    }
                    Button(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        copy(invite.url)
                        copied = true
                    }
                    Button("New link…", systemImage: "arrow.clockwise") { confirmingNewLink = true }
                    Button("Turn off the link", systemImage: "xmark.circle") {
                        run { detail = try await store.setInvite(teamID, on: false) }
                    }
                } else {
                    Text("The invite link is off.").foregroundStyle(.secondary)
                    Button("Turn on an invite link", systemImage: "link") { run { detail = try await store.setInvite(teamID, on: true) } }
                }
            } header: {
                Text("Invite link")
            } footer: {
                Text("Send this link to your band and production team (in your group chat, say). They open it, sign in with their email and join as Band, then see the sets you send on the website: no app needed. Anyone with the link can join, so make a new one if it gets passed around.")
            }
        }

        Section {
            ForEach(d.members) { m in
                memberRow(m, leads: d.leads)
            }
        } header: {
            Text("People (\(d.members.count))")
        } footer: {
            Text(d.leads
                 ? "Leaders send sets and manage the team. Band and Production see the sets you send. A team always keeps at least one leader."
                 : "Leaders send sets and manage the team.")
        }

        Section {
            if let sets {
                if sets.isEmpty {
                    Text("No sets sent yet").foregroundStyle(.secondary)
                }
                ForEach(sets) { s in
                    Button {
                        if let url = URL(string: s.url) { openURL(url) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).foregroundStyle(.primary)
                            Text([s.dayText, "\(s.songCount) song\(s.songCount == 1 ? "" : "s")",
                                  s.sentDate.map { "sent \($0.formatted(.relative(presentation: .named)))" }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        if let url = URL(string: s.url) {
                            Button("Open band page", systemImage: "safari") { openURL(url) }
                            Button("Copy link", systemImage: "doc.on.doc") { copy(s.url) }
                        }
                        if d.sends {
                            Button("Take off the website…", systemImage: "trash", role: .destructive) { unsending = s }
                        }
                    }
                    #if os(iOS)
                    .swipeActions {
                        if d.sends { Button("Take off", role: .destructive) { unsending = s } }
                    }
                    #endif
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Sets sent")
        } footer: {
            if d.sends {
                Text("To send a set, open it in Plan and choose Set → Send to band. Sending it again updates the band's copy.")
            }
        }

        Section {
            if busy { ProgressView() }
            Button("Leave team", role: .destructive) { confirmingLeave = true }
            if d.leads {
                Button("Delete team…", role: .destructive) { confirmingDelete = true }
            }
        }
        .disabled(busy)
    }

    @ViewBuilder private func memberRow(_ m: TeamDetail.Member, leads: Bool) -> some View {
        let label = HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text((m.name ?? m.email ?? "Someone") + (m.you == true ? " (you)" : ""))
                if let email = m.email, m.name != nil {
                    Text(email).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(TeamRole.title(m.role)).foregroundStyle(.secondary)
        }
        if leads {
            Menu {
                Picker("Role", selection: Binding(get: { m.role }, set: { role in
                    run { detail = try await store.setRole(teamID, member: m.id, role: role) }
                })) {
                    ForEach(TeamRole.all, id: \.self) { Text(TeamRole.title($0)).tag($0) }
                }
                if m.you != true {
                    Button("Remove from team…", systemImage: "person.badge.minus", role: .destructive) { removing = m }
                }
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }

    private func load() async {
        do {
            async let d = store.team(teamID)
            async let s = store.sentSets(teamID)
            detail = try await d
            sets = (try? await s) ?? []
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Runs a change on the website, showing its answer when it refuses (the site's text says why).
    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            busy = true
            defer { busy = false }
            do { try await work(); problem = nil; await store.refresh() }
            catch { problem = error.localizedDescription }
        }
    }

    private func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

/// Paste an invite link (or its code), see which team it is, and join.
struct JoinTeamSheet: View {
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var preview: AccountStore.InvitePreview?
    @State private var problem: String?
    @State private var busy = false
    @State private var joined: TeamDetail?
    @State private var signingIn = false
    private let opened: String?

    /// `code`: from an invite link opened in the app; it's looked up straight away.
    init(code: String? = nil) {
        opened = code
        _text = State(initialValue: code.map { "https://www.usecues.app/join/\($0)" } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if !store.available {
                    Section {
                        Label("Accounts aren't open yet", systemImage: "person.crop.circle.badge.clock")
                    }
                } else if !store.signedIn {
                    Section {
                        Button("Sign in or create an account", systemImage: "person.crop.circle.badge.plus") { signingIn = true }
                            .sheet(isPresented: $signingIn, onDismiss: {
                                Task { await store.refresh(); if store.signedIn { lookUp() } }
                            }) {
                                if let clerk = store.clerk {
                                    SignInSheet(clerk: clerk) { signingIn = false }
                                        #if os(macOS)
                                        .frame(minWidth: 420, minHeight: 560)
                                        #endif
                                }
                            }
                    } footer: {
                        Text("To join the team, sign in or create an account first. Type your email and enter the code you're sent: there's no password.")
                    }
                } else if let joined {
                    Section {
                        Label("You're on \(joined.team.name)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } footer: {
                        Text("You're on the team as \(TeamRole.title(joined.team.role)). Sets your leader sends show on the website, and in Settings → Account → Teams.")
                    }
                } else {
                    Section {
                        TextField("Invite link", text: $text, prompt: Text("https://www.usecues.app/join/…"))
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                            .autocorrectionDisabled()
                            .onChange(of: text) { _, _ in preview = nil; problem = nil }
                            .onSubmit(lookUp)
                        if preview == nil {
                            Button("Find the team", action: lookUp)
                                .disabled(AccountStore.inviteCode(from: text) == nil || busy)
                        }
                    } footer: {
                        Text("Paste the invite link your leader sent you.")
                    }
                    if let preview {
                        Section {
                            LabeledContent("Team", value: preview.team.name)
                            if let leader = preview.leader { LabeledContent("Leader", value: leader) }
                            Button("Join \(preview.team.name)") {
                                guard let code = AccountStore.inviteCode(from: text) else { return }
                                Task {
                                    busy = true
                                    defer { busy = false }
                                    do { joined = try await store.join(code) } catch { problem = error.localizedDescription }
                                }
                            }
                            .disabled(busy)
                        }
                    }
                }
                if busy { Section { ProgressView() } }
                if let problem { Section { Text(problem).foregroundStyle(.red) } }
            }
            .formStyle(.grouped)
            .navigationTitle("Join a team")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: joined == nil ? .cancellationAction : .confirmationAction) {
                    Button(joined == nil ? "Cancel" : "Done") { dismiss() }
                }
            }
            .task { if opened != nil, store.signedIn { lookUp() } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    private func lookUp() {
        guard let code = AccountStore.inviteCode(from: text) else { return }
        Task {
            busy = true
            defer { busy = false }
            do { preview = try await store.invitePreview(code); problem = nil }
            catch { problem = error.localizedDescription }
        }
    }
}
