import SwiftUI

/// Settings → Feedback: report a problem or ask for a feature, then follow it like a ticket — its status, the team's
/// replies, replying back, and closing it once it's sorted. Reports go to the StageCharts website (web/), which passes
/// them to Userback; Userback's API key stays on the website. There are no accounts: sending a report returns a
/// receipt that only this device keeps, and only that receipt can see the report.
enum FeedbackKind: String, CaseIterable, Identifiable, Codable {
    case bug, feature, general
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bug: return "Problem"
        case .feature: return "Feature"
        case .general: return "Other"
        }
    }
    var icon: String {
        switch self {
        case .bug: return "ladybug"
        case .feature: return "lightbulb"
        case .general: return "bubble.left"
        }
    }
}

enum Feedback {
    /// The website reports go through (Info.plist StageChartsServiceURL); nil when this build has none.
    static var serviceURL: URL? {
        #if DEBUG
        // Testing: -feedbackServer http://127.0.0.1:3123
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-feedbackServer"), i + 1 < a.count { return URL(string: a[i + 1]) }
        #endif
        return (Bundle.main.object(forInfoDictionaryKey: "StageChartsServiceURL") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    /// App and device details sent with a report (no song titles or other library contents).
    @MainActor
    static func details(library: SongLibrary, midi: MIDIController) -> [String: String] {
        let info = Bundle.main.infoDictionary ?? [:]
        var model = ""
        #if os(macOS)
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        model = String(cString: buf)
        #else
        var sys = utsname()
        uname(&sys)
        model = withUnsafeBytes(of: &sys.machine) { b in String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
        let rig = RigStore.shared.profile.devices.map(\.rawValue).joined(separator: ", ")
        return [
            "App": "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
            "System": "\(OSUpdates.osName) \(OSUpdates.currentVersion)",
            "Device": model,
            "Songs": "\(library.songs.count)",
            "Set lists": "\(library.setLists.count)",
            "Library": library.usesCustomFolder ? "folder" : "this device",
            "MIDI inputs": "\(midi.sourceNames.count)",
            "Mixers": "\(MixerStore.shared.mixers.count)",
            "Video switchers": "\(SwitcherStore.shared.switchers.count)",
            "ProPresenters": "\(ProPresenterStore.shared.computers.count)",
            "Rig": rig.isEmpty ? "none" : rig,
        ]
    }
}

// MARK: Tickets

/// A report as the website shows it.
struct Ticket: Codable, Equatable {
    struct Status: Codable, Equatable { var name: String; var color: String? }
    struct Message: Codable, Equatable, Identifiable {
        var id: Int
        var from: String          // "you" or "team"
        var name: String?
        var text: String
        var created: String
    }
    var receipt: String
    var id: Int
    var key: String?
    var kind: FeedbackKind
    var title: String
    var details: String
    var status: Status
    var closed: Bool
    var created: String
    var modified: String
    var messages: [Message]

    var teamMessages: Int { messages.filter { $0.from == "team" }.count }
}

/// A report sent from this device: its receipt, what it looked like last time, and what the person has seen.
struct SavedTicket: Codable, Identifiable, Equatable {
    var receipt: String
    var id: Int
    var key: String?
    var kind: FeedbackKind
    var title: String
    var sent: Date
    var latest: Ticket?
    var seenStatus: String?
    var seenTeamMessages = 0

    /// A new reply from the team, or the status changed, since the person last looked.
    var unread: Bool {
        guard let t = latest else { return false }
        return t.teamMessages > seenTeamMessages || (seenStatus != nil && t.status.name != seenStatus)
    }
    var closed: Bool { latest?.closed == true }
}

struct FeedbackServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class TicketStore: ObservableObject {
    static let shared = TicketStore()

    @Published private(set) var tickets: [SavedTicket] = []
    @Published private(set) var refreshing = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastError: String?

    private static let savedKey = "feedbackTickets"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.savedKey),
           let s = try? JSONDecoder().decode([SavedTicket].self, from: d) { tickets = s }
    }

    var unreadCount: Int { tickets.filter(\.unread).count }

    private func persist() {
        if let d = try? JSONEncoder().encode(tickets) { UserDefaults.standard.set(d, forKey: Self.savedKey) }
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any], as: T.Type) async throws -> T {
        guard let base = Feedback.serviceURL else { throw FeedbackServiceError(message: "Reports aren't set up in this build.") }
        var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch { throw FeedbackServiceError(message: "Couldn't reach StageCharts. Check the internet connection and try again.") }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let why = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? "StageCharts answered \(code). Try again later."
            throw FeedbackServiceError(message: why)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Sending and following

    /// Sends a new report and keeps its receipt.
    func send(kind: FeedbackKind, title: String, details: String, name: String, email: String,
              appDetails: [String: String]) async throws {
        struct Sent: Decodable { struct T: Decodable { var receipt: String; var id: Int; var key: String? }; var ticket: T }
        var body: [String: Any] = ["kind": kind.rawValue, "title": title, "details": details, "appDetails": appDetails]
        if !name.isEmpty { body["name"] = name }
        if !email.isEmpty { body["email"] = email }
        let s = try await post("api/v1/tickets", body, as: Sent.self)
        tickets.insert(SavedTicket(receipt: s.ticket.receipt, id: s.ticket.id, key: s.ticket.key, kind: kind,
                                   title: title, sent: Date()), at: 0)
        persist()
        await refresh()
    }

    /// Fetches the latest of every report (quietly keeps the last copy when offline).
    func refresh() async {
        guard Feedback.serviceURL != nil, !tickets.isEmpty, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        struct Looked: Decodable { var tickets: [Ticket]; var gone: [String] }
        do {
            let r = try await post("api/v1/tickets/lookup", ["receipts": tickets.map(\.receipt)], as: Looked.self)
            for t in r.tickets { update(t) }
            tickets.removeAll { r.gone.contains($0.receipt) }
            lastChecked = Date()
            lastError = nil
            persist()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// On becoming active: at most every 30 minutes, and only with open reports.
    func refreshIfDue() async {
        guard tickets.contains(where: { !$0.closed }) else { return }
        if let last = lastChecked, Date().timeIntervalSince(last) < 1800 { return }
        await refresh()
    }

    func reply(_ t: SavedTicket, text: String, name: String, email: String) async throws {
        struct R: Decodable { var ticket: Ticket }
        var body: [String: Any] = ["receipt": t.receipt, "text": text]
        if !name.isEmpty { body["name"] = name }
        if !email.isEmpty { body["email"] = email }
        let r = try await post("api/v1/tickets/reply", body, as: R.self)
        update(r.ticket); markSeen(t.receipt); persist()
    }

    func close(_ t: SavedTicket, name: String, email: String) async throws {
        struct R: Decodable { var ticket: Ticket }
        var body: [String: Any] = ["receipt": t.receipt]
        if !name.isEmpty { body["name"] = name }
        if !email.isEmpty { body["email"] = email }
        let r = try await post("api/v1/tickets/close", body, as: R.self)
        update(r.ticket); markSeen(t.receipt); persist()
    }

    /// Removes a closed report from this device (it stays with the StageCharts team).
    func forget(_ receipt: String) {
        tickets.removeAll { $0.receipt == receipt }
        persist()
    }

    func markSeen(_ receipt: String) {
        guard let i = tickets.firstIndex(where: { $0.receipt == receipt }), let t = tickets[i].latest else { return }
        tickets[i].seenStatus = t.status.name
        tickets[i].seenTeamMessages = t.teamMessages
        persist()
    }

    private func update(_ t: Ticket) {
        guard let i = tickets.firstIndex(where: { $0.receipt == t.receipt }) else { return }
        if tickets[i].seenStatus == nil { tickets[i].seenStatus = t.status.name }   // the first status isn't news
        tickets[i].latest = t
        tickets[i].title = t.title
    }

    #if DEBUG
    /// -feedbackTest (with -feedbackServer and the stand-in): send, follow, reply, close; writes feedback-test.txt.
    func selfTest(library: SongLibrary, midi: MIDIController) async {
        var log: [String] = []
        func line(_ s: String) { log.append(s) }
        do {
            try await send(kind: .bug, title: "Self-test report", details: "The click drifts after three songs.",
                           name: "Tester", email: "", appDetails: Feedback.details(library: library, midi: midi))
            guard let t = tickets.first else { throw FeedbackServiceError(message: "no ticket kept") }
            line("PASS sent: #\(t.id) \(t.key ?? "-") status \(t.latest?.status.name ?? "-")")
            line(t.unread ? "FAIL new report shows unread" : "PASS new report not unread")
            if let base = Feedback.serviceURL?.absoluteString.replacingOccurrences(of: ":3123", with: ":8789"),
               let u = URL(string: base + "/_team/\(t.id)/comment") {
                var r = URLRequest(url: u); r.httpMethod = "POST"
                r.httpBody = #"{"comment":"Thanks — which iPad is it?","isPublic":true}"#.data(using: .utf8)
                _ = try await URLSession.shared.data(for: r)
                var p = URLRequest(url: URL(string: base + "/_team/\(t.id)/comment")!); p.httpMethod = "POST"
                p.httpBody = #"{"comment":"internal note","isPublic":false}"#.data(using: .utf8)
                _ = try await URLSession.shared.data(for: p)
            }
            await refresh()
            let after = tickets.first!
            line(after.unread ? "PASS team reply shows unread (\(unreadCount))" : "FAIL team reply not unread")
            line(after.latest?.messages.contains { $0.text == "internal note" } == true ? "FAIL private note shown" : "PASS private note hidden")
            try await reply(after, text: "An iPad Air 2.", name: "Tester", email: "")
            line(tickets.first!.latest?.messages.last?.from == "you" ? "PASS reply sent" : "FAIL reply")
            line(tickets.first!.unread ? "FAIL still unread after reply" : "PASS read after reply")
            try await close(tickets.first!, name: "Tester", email: "")
            line(tickets.first!.closed ? "PASS closed: \(tickets.first!.latest!.status.name)" : "FAIL not closed")
            do { try await reply(tickets.first!, text: "again", name: "", email: ""); line("FAIL replied to closed") }
            catch { line("PASS closed refuses replies: \(error.localizedDescription)") }
        } catch {
            line("FAIL \(error.localizedDescription)")
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("feedback-test.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif
}

// MARK: Views

/// The count of reports with news, next to Feedback in the Settings list.
struct FeedbackUnreadBadge: View {
    @ObservedObject private var store = TicketStore.shared
    var body: some View {
        if store.unreadCount > 0 {
            Spacer()
            Text("\(store.unreadCount)")
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.red, in: Capsule())
                .accessibilityLabel("\(store.unreadCount) reports with news")
        }
    }
}

@available(iOS 17, macOS 14, *)
struct FeedbackSections: View {
    @EnvironmentObject var library: SongLibrary
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var store = TicketStore.shared
    @State private var kind: FeedbackKind = .bug
    @State private var title = ""
    @State private var details = ""
    @AppStorage("feedbackName") private var name = ""
    @AppStorage("feedbackEmail") private var email = ""
    @AppStorage("feedbackIncludeDetails") private var includeDetails = true
    @State private var sending = false
    @State private var sendError: String?
    @State private var justSent = false
    @State private var open: SavedTicket?

    private var canSend: Bool {
        Feedback.serviceURL != nil && !sending
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Section {
            Picker("Type", selection: $kind) {
                ForEach(FeedbackKind.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            // On a row that's always there: a Section hands its modifiers to its rows, and the report rows change
            // while a report is open.
            .task {
                await store.refresh()
                #if DEBUG
                if CommandLine.arguments.contains("-feedbackOpen") { try? await Task.sleep(nanoseconds: 2_000_000_000); open = store.tickets.first }   // testing
                #endif
            }
            .sheet(item: $open) { t in TicketSheet(receipt: t.receipt) }
            TextField(kind == .bug ? "What went wrong, in a few words" : kind == .feature ? "What you'd like, in a few words" : "Subject",
                      text: $title)
            TextField(kind == .bug ? "What you did, what you expected, and what happened instead"
                      : kind == .feature ? "What it would let you do, and how you'd use it" : "Details",
                      text: $details, axis: .vertical)
                .lineLimit(4...12)
            TextField("Your name (optional)", text: $name)
            TextField("Your email (optional, for replies by email too)", text: $email)
                .textContentType(.emailAddress)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Toggle("Include app and device details", isOn: $includeDetails)
            Button {
                Task { await send() }
            } label: {
                HStack {
                    Label("Send", systemImage: "paperplane")
                    if sending { Spacer(); ProgressView() }
                }
            }
            .disabled(!canSend)
            if Feedback.serviceURL == nil {
                Text("Reports aren't set up in this build.").foregroundStyle(.secondary)
            }
            if let sendError { Text(sendError).foregroundStyle(.red) }
            if justSent { Label("Sent. You'll see the team's replies under Your reports.", systemImage: "checkmark.circle").foregroundStyle(.green) }
        } header: {
            Text("Report a problem or ask for a feature")
        } footer: {
            Text("With details on, the report includes the app version, your device and system, and how many songs, set lists and devices you have — never your songs or set lists themselves. Your name and email are only used to reply.")
        }

        Section {
            if store.tickets.isEmpty {
                Text("Reports you send appear here with their status and the team's replies.").foregroundStyle(.secondary)
            }
            ForEach(store.tickets) { t in
                Button { open = t } label: { TicketRow(ticket: t) }
                    .buttonStyle(.plain)
            }
            if !store.tickets.isEmpty {
                Button {
                    Task { await store.refresh() }
                } label: {
                    HStack {
                        Label("Check for replies", systemImage: "arrow.clockwise")
                        if store.refreshing { Spacer(); ProgressView() }
                    }
                }
                .disabled(store.refreshing || Feedback.serviceURL == nil)
            }
        } header: {
            Text("Your reports")
        } footer: {
            if let e = store.lastError {
                Text(e)
            } else if let d = store.lastChecked {
                Text("Checked \(d.formatted(.relative(presentation: .named))). Reports are kept on this device only.")
            } else if !store.tickets.isEmpty {
                Text("Reports are kept on this device only.")
            }
        }
    }

    private func send() async {
        sending = true; sendError = nil; justSent = false
        defer { sending = false }
        do {
            try await store.send(kind: kind,
                                 title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                 details: details.trimmingCharacters(in: .whitespacesAndNewlines),
                                 name: name.trimmingCharacters(in: .whitespaces),
                                 email: email.trimmingCharacters(in: .whitespaces),
                                 appDetails: includeDetails ? Feedback.details(library: library, midi: midi) : [:])
            title = ""; details = ""; justSent = true
        } catch {
            sendError = error.localizedDescription
        }
    }
}

/// A status as a colored capsule (the color the team gave it in Userback).
struct TicketStatusBadge: View {
    let name: String
    let color: String?
    var body: some View {
        Text(name)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: Capsule())
    }
    private var tint: Color { color.flatMap(Color.init(hex:)) ?? .secondary }
}

private extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

private func ticketDate(_ iso: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: iso) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: iso)
}

private struct TicketRow: View {
    let ticket: SavedTicket
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(ticket.unread ? Color.accentColor : .clear).frame(width: 8, height: 8).padding(.top, 6)
            Image(systemName: ticket.kind.icon).foregroundStyle(.secondary).frame(width: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(ticket.title).fontWeight(ticket.unread ? .semibold : .regular).lineLimit(2)
                HStack(spacing: 6) {
                    if let s = ticket.latest?.status { TicketStatusBadge(name: s.name, color: s.color) }
                    Text(updatedText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).padding(.top, 4)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(ticket.unread ? "Has news" : "")
    }
    private var updatedText: String {
        let d = ticket.latest.flatMap { ticketDate($0.modified) } ?? ticket.sent
        let replies = ticket.latest?.teamMessages ?? 0
        return (replies > 0 ? "\(replies) \(replies == 1 ? "reply" : "replies") · " : "") + "updated \(d.formatted(.relative(presentation: .named)))"
    }
}

/// One report: what was sent, its status, the conversation, replying, and closing it.
private struct TicketSheet: View {
    let receipt: String
    @ObservedObject private var store = TicketStore.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("feedbackName") private var name = ""
    @AppStorage("feedbackEmail") private var email = ""
    @State private var reply = ""
    @State private var working = false
    @State private var error: String?
    @State private var confirmClose = false

    private var saved: SavedTicket? { store.tickets.first { $0.receipt == receipt } }

    var body: some View {
        NavigationStack {
            Group {
                if let saved {
                    content(saved)
                } else {
                    ContentUnavailableView("Report removed", systemImage: "tray")
                }
            }
            .navigationTitle(saved?.key ?? "Report")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
        .onAppear { store.markSeen(receipt) }
        .onChange(of: store.tickets) { store.markSeen(receipt) }
    }

    @ViewBuilder
    private func content(_ saved: SavedTicket) -> some View {
        let t = saved.latest
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(saved.title).font(.headline)
                    HStack(spacing: 8) {
                        if let s = t?.status { TicketStatusBadge(name: s.name, color: s.color) }
                        Label(saved.kind.title, systemImage: saved.kind.icon).font(.caption).foregroundStyle(.secondary)
                        Text("Sent \(saved.sent.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    }
                    if let d = t?.details, !d.isEmpty { Text(d).textSelection(.enabled) }
                }
                .padding(.vertical, 4)
            }

            Section("Conversation") {
                if (t?.messages ?? []).isEmpty {
                    Text(t == nil ? "Checking…" : "No replies yet. The team usually answers within a few days.")
                        .foregroundStyle(.secondary)
                }
                ForEach(t?.messages ?? []) { m in MessageBubble(message: m) }
            }

            if saved.closed {
                Section {
                    Label("This report is closed. Thanks for helping make StageCharts better.", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                    Button("Remove from this device", role: .destructive) { store.forget(receipt); dismiss() }
                } footer: {
                    Text("Removing it only takes it off this list; the StageCharts team keeps it. To report something new, send a new report.")
                }
            } else {
                Section {
                    TextField("Reply to the team", text: $reply, axis: .vertical).lineLimit(2...8)
                    Button {
                        Task { await run { try await store.reply(saved, text: reply.trimmingCharacters(in: .whitespacesAndNewlines), name: name, email: email); reply = "" } }
                    } label: {
                        HStack { Label("Send reply", systemImage: "arrowshape.turn.up.left"); if working { Spacer(); ProgressView() } }
                    }
                    .disabled(working || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section {
                    Button("Close this report", systemImage: "checkmark.circle") { confirmClose = true }
                        .disabled(working)
                } footer: {
                    Text("Close it once it's been sorted out to your satisfaction. A closed report can't take more replies.")
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .formStyle(.grouped)
        .refreshable { await store.refresh() }
        .confirmationDialog("Close this report?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Close Report") { Task { await run { try await store.close(saved, name: name, email: email) } } }
        } message: {
            Text("This tells the team it's been sorted out. You won't be able to reply to it afterwards.")
        }
    }

    private func run(_ work: () async throws -> Void) async {
        working = true; error = nil
        defer { working = false }
        do { try await work() } catch { self.error = error.localizedDescription }
    }
}

private struct MessageBubble: View {
    let message: Ticket.Message
    private var mine: Bool { message.from == "you" }
    var body: some View {
        HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                Text(mine ? "You" : "StageCharts team").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(mine ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 12))
                if let d = ticketDate(message.created) {
                    Text(d.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            if !mine { Spacer(minLength: 40) }
        }
        .listRowSeparator(.hidden)
    }
}
