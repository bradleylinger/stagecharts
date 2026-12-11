import Foundation
import Combine
import AuthenticationServices
import CryptoKit
import PDFKit
import ChordProKit
import PlanningCenterKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Planning Center Services: sign in (OAuth + PKCE, no client secret, so any church can use it), import a plan as
// a set list, bring in charts the library doesn't have, keep imported sets in step with the plan, and send key
// and order changes back. Each part can be turned off in Settings → Planning Center.

// MARK: - Sign-in

@MainActor
final class PlanningCenterAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var isSignedIn = false
    @Published var organization: String?

    /// From Info.plist (StageChartsPlanningCenterClientID): the public OAuth app registered at
    /// api.planningcenteronline.com/oauth/applications. Not a secret.
    let clientID = (Bundle.main.object(forInfoDictionaryKey: "StageChartsPlanningCenterClientID") as? String)?
        .trimmingCharacters(in: .whitespaces) ?? ""
    var isConfigured: Bool { !clientID.isEmpty }

    static let redirectURI = "stagecharts://oauth/planning-center"
    private static let keychain = "StageCharts.PlanningCenter"
    private static let site = "https://api.planningcenteronline.com"

    private var accessToken: String?
    private var expiry = Date.distantPast
    private var refreshing: Task<String, Error>?
    private var session: ASWebAuthenticationSession?

    override init() {
        super.init()
        isSignedIn = Keychain.read("refreshToken", service: Self.keychain) != nil
        organization = UserDefaults.standard.string(forKey: "pco.organization")
        #if DEBUG
        // -pcoToken <t>: signed in with a fixed token (with -pcoBase, against a stand-in server).
        if let i = CommandLine.arguments.firstIndex(of: "-pcoToken"), i + 1 < CommandLine.arguments.count {
            debugToken = CommandLine.arguments[i + 1]
            isSignedIn = true
        }
        #endif
    }
    private var debugToken: String?

    func signIn() async throws {
        guard isConfigured else { throw PCOAuthError.notConfigured }
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: Self.site + "/oauth/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: "services"),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
        ]
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: "stagecharts") { url, error in
                if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? PCOAuthError.cancelled) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            s.start()
        }
        let q = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let e = q.first(where: { $0.name == "error" })?.value { throw PCOAuthError.message("Planning Center said: \(e)") }
        guard let code = q.first(where: { $0.name == "code" })?.value else { throw PCOAuthError.cancelled }
        let json = try await tokenRequest(["grant_type": "authorization_code", "code": code,
                                           "redirect_uri": Self.redirectURI, "code_verifier": verifier])
        guard json["refresh_token"] is String else { throw PCOAuthError.message("Planning Center didn't return a refresh token.") }
        apply(json)
        isSignedIn = true
    }

    func signOut() {
        if let t = Keychain.read("refreshToken", service: Self.keychain) {
            var req = URLRequest(url: URL(string: Self.site + "/oauth/revoke")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Self.form(["token": t, "client_id": clientID])
            URLSession.shared.dataTask(with: req).resume()          // best effort
        }
        Keychain.delete("refreshToken", service: Self.keychain)
        UserDefaults.standard.removeObject(forKey: "pco.organization")
        accessToken = nil; organization = nil; isSignedIn = false
    }

    /// A valid access token (refreshed when needed; one refresh at a time, since Planning Center replaces the
    /// refresh token each time).
    func token() async throws -> String {
        if let debugToken { return debugToken }
        if let accessToken, Date() < expiry.addingTimeInterval(-60) { return accessToken }
        if let refreshing { return try await refreshing.value }
        let task = Task { () throws -> String in
            guard let refresh = Keychain.read("refreshToken", service: Self.keychain) else { throw PCOError.notSignedIn }
            let json = try await tokenRequest(["grant_type": "refresh_token", "refresh_token": refresh])
            apply(json)
            guard let t = accessToken else { throw PCOError.notSignedIn }
            return t
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func apply(_ json: [String: Any]) {
        accessToken = json["access_token"] as? String
        expiry = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 7200)
        if let r = json["refresh_token"] as? String { Keychain.write("refreshToken", r, service: Self.keychain) }
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: Self.site + "/oauth/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var all = params; all["client_id"] = clientID
        req.httpBody = Self.form(all)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            if (json["error"] as? String) == "invalid_grant", params["grant_type"] == "refresh_token" { signOut() }
            throw PCOAuthError.message("Planning Center sign-in failed: \(json["error_description"] ?? json["error"] ?? "unknown error")")
        }
        return json
    }

    private static func form(_ p: [String: String]) -> Data? {
        p.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(iOS)
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first ?? ASPresentationAnchor()
            #else
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var g = SystemRandomNumberGenerator()
        return String((0..<n).map { _ in chars.randomElement(using: &g)! })
    }
}

enum PCOAuthError: LocalizedError {
    case notConfigured, cancelled, message(String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Planning Center sign-in isn't set up in this build yet."
        case .cancelled: return "Sign-in was cancelled."
        case .message(let m): return m
        }
    }
}

// MARK: - Import, sync and send back

@MainActor
final class PlanningCenterSync: ObservableObject {
    static let importKey = "pco.importPlans", chartsKey = "pco.fetchCharts", syncKey = "pco.keepInSync",
               sendKey = "pco.sendChanges", typesKey = "pco.hiddenServiceTypes"

    let auth: PlanningCenterAuth
    let library: SongLibrary
    let client: PlanningCenterClient

    @Published private(set) var busy = false
    /// The last import / sync result, in words (shown in Settings).
    @Published var status: String? { didSet { if let status { UserDefaults.standard.set(status, forKey: "pco.lastStatus") } } }
    /// The result of something the user asked for (shown as an alert; automatic syncs never set this).
    @Published var notice: String?

    private var cancellables: Set<AnyCancellable> = []
    private var pushing = false
    private var lastSyncAll = Date.distantPast

    init(auth: PlanningCenterAuth, library: SongLibrary) {
        self.auth = auth
        self.library = library
        status = UserDefaults.standard.string(forKey: "pco.lastStatus")
        var base = URL(string: "https://api.planningcenteronline.com")!
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-pcoBase"), i + 1 < CommandLine.arguments.count,
           let u = URL(string: CommandLine.arguments[i + 1]) { base = u }
        #endif
        client = PlanningCenterClient(base: base, token: { [auth] in try await auth.token() })
        // Key and order changes made here go back to Planning Center a few seconds after the edit.
        library.$setLists.dropFirst().debounce(for: .seconds(3), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.pushPending() }
            .store(in: &cancellables)
        auth.$isSignedIn.sink { [weak self] on in
            guard on, self?.auth.organization == nil else { return }
            Task { await self?.loadOrganization() }
        }.store(in: &cancellables)
    }

    #if DEBUG
    /// -pcoSelfTest: import the first upcoming plan, change a key and the order here, let them go back,
    /// then sync. Results go to pco-selftest.txt in the library folder.
    func selfTest() async {
        var log: [String] = []
        func note(_ s: String) { log.append(s); print("PCO selftest:", s) }
        do {
            let groups = try await upcomingPlans()
            guard let g = groups.first, let plan = g.plans.first else { note("no plans"); return }
            note("plans: \(groups.map { "\($0.type.name): \($0.plans.count)" })")
            guard let id = await importPlan(plan, serviceTypeName: g.type.name) else { note("import failed: \(status ?? "")"); return }
            note("import: \(status ?? "")")
            func dump() {
                for i in library.setList(id: id)?.items ?? [] {
                    if let m = i.moment { note("  moment \(m.title) pco \(m.planningCenterItemID ?? "-")"); continue }
                    let f = library.song(id: i.songID)
                    note("  \(f?.song.title ?? i.songID) key \(f?.song.key?.description ?? "-") semis \(i.semitones.map(String.init) ?? "nil") pco \(i.planningCenter?.itemID ?? "-")/\(i.planningCenter?.key ?? "-")")
                }
            }
            dump()
            // Up 2 on the second song, and move it to the front.
            library.updateSet(id) { s in
                let songs = s.items.indices.filter { !s.items[$0].isMoment }
                guard songs.count > 1 else { return }
                let k = songs[1]
                s.items[k].semitones = (s.items[k].semitones ?? 0) + 2
                s.items.insert(s.items.remove(at: k), at: 0)
            }
            try await Task.sleep(nanoseconds: 6_000_000_000)
            note("after push: \(status ?? "")")
            await sync(id, quietly: false)
            note("after sync: \(status ?? "")")
            dump()
        } catch { note("error: \(error.localizedDescription)") }
        try? log.joined(separator: "\n").write(to: library.folder.deletingLastPathComponent().appendingPathComponent("pco-selftest.txt"),
                                               atomically: true, encoding: .utf8)
    }
    #endif

    private func flag(_ key: String, default d: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? d : UserDefaults.standard.bool(forKey: key)
    }
    var importEnabled: Bool { flag(Self.importKey, default: true) }
    var chartsEnabled: Bool { flag(Self.chartsKey, default: true) }
    var syncEnabled: Bool { flag(Self.syncKey, default: true) }
    var sendEnabled: Bool { flag(Self.sendKey, default: false) }
    var hiddenServiceTypes: Set<String> {
        get { Set((UserDefaults.standard.string(forKey: Self.typesKey) ?? "").split(separator: ",").map(String.init)) }
        set { UserDefaults.standard.set(newValue.sorted().joined(separator: ","), forKey: Self.typesKey); objectWillChange.send() }
    }

    func loadOrganization() async {
        guard let name = try? await client.organizationName() else { return }
        auth.organization = name
        UserDefaults.standard.set(name, forKey: "pco.organization")
    }

    func serviceTypes() async throws -> [PCOServiceType] { try await client.serviceTypes() }

    /// Upcoming plans of the service types shown in Settings.
    func upcomingPlans() async throws -> [(type: PCOServiceType, plans: [PCOPlan])] {
        let hidden = hiddenServiceTypes
        var out: [(PCOServiceType, [PCOPlan])] = []
        for t in try await client.serviceTypes() where !hidden.contains(t.id) {
            let plans = try await client.plans(serviceType: t.id)
            if !plans.isEmpty { out.append((t, plans)) }
        }
        return out
    }

    func linkedSet(_ plan: PCOPlan) -> SetList? { library.setLists.first { $0.planningCenter?.planID == plan.id } }

    // MARK: Import

    struct Report {
        var songs = 0
        var chartsAdded: [String] = []
        var missing: [String] = []
        var keysChanged = 0, keysSent = 0, newSongs = 0, removed = 0
        var reordered = false
        var problems: [String] = []
    }

    /// Makes a set list from a plan (or syncs the set already made from it). Returns the set's id.
    func importPlan(_ plan: PCOPlan, serviceTypeName: String) async -> UUID? {
        if let existing = linkedSet(plan) { await sync(existing.id, quietly: false); return existing.id }
        busy = true; defer { busy = false }
        do {
            let items = try await client.items(serviceType: plan.serviceTypeID, plan: plan.id)
            var report = Report()
            var setItems: [SetItem] = []
            for it in items where it.isSong || it.isMoment {
                if it.isMoment { setItems.append(Self.moment(it)); continue }
                if let si = await resolve(it, report: &report) { setItems.append(si) }
            }
            let day = (plan.sortDate ?? Date()).formatted(.dateTime.month(.abbreviated).day())
            let name = "\(plan.title?.isEmpty == false ? plan.title! : serviceTypeName) – \(day)"
            let link = PlanningCenterPlanLink(serviceTypeID: plan.serviceTypeID, planID: plan.id,
                                              songOrder: items.filter(\.isSong).map(\.id), lastSynced: Date())
            let set = SetList(name: name, date: plan.sortDate ?? Date(), items: setItems, planningCenter: link)
            library.replaceOrAddSet(set)
            report.songs = setItems.filter { !$0.isMoment }.count
            status = "Imported “\(name)”: " + describe(report)
            notice = status
            return set.id
        } catch {
            status = "Couldn't import the plan: \(error.localizedDescription)"
            notice = status
            return nil
        }
    }

    /// The library song for a plan item, bringing the chart in from Planning Center when allowed.
    /// A plan item that isn't a song, as a moment in the set.
    static func moment(_ it: PCOItem) -> SetItem {
        SetItem(moment: SetMoment(title: it.title.isEmpty ? "Moment" : it.title, notes: it.description ?? "", planningCenterItemID: it.id))
    }

    private func resolve(_ item: PCOItem, report: inout Report) async -> SetItem? {
        guard let song = item.song else { report.missing.append(item.title); return nil }
        var fileID = match(song)
        if fileID == nil, chartsEnabled {
            do { fileID = try await fetchChart(item, song) } catch { report.problems.append("\(song.title): \(error.localizedDescription)") }
            if fileID != nil { report.chartsAdded.append(song.title) }
        }
        guard let id = fileID, let file = library.song(id: id) else { report.missing.append(song.title); return nil }
        var si = SetItem(songID: id)
        si.planningCenter = PlanningCenterItemLink(itemID: item.id, songID: song.id, arrangementID: item.arrangement?.id,
                                                   key: item.plannedKey?.description)
        if let k = item.plannedKey { applyKey(k, to: &si, file: file) }
        return si
    }

    /// Library song with the same CCLI number, else the same title.
    private func match(_ song: PCOSong) -> String? {
        if let c = song.ccli, !c.isEmpty, let f = library.songs.first(where: { $0.song.ccli == c }) { return f.id }
        let t = PlanningCenterMatch.normalizedTitle(song.title)
        return library.songs.first { PlanningCenterMatch.normalizedTitle($0.song.title) == t }?.id
    }

    private func applyKey(_ key: Key, to item: inout SetItem, file: SongFile) {
        guard file.song.source.isTransposable, let original = file.song.key else { return }
        let semis = original.semitones(to: key)
        if item.semitones != semis { item.keySet = library.stamp(.planningCenter) }
        item.semitones = semis
    }

    /// Adds the arrangement's chord chart (typed chart first, else its PDF) to the library. Returns the file id.
    private func fetchChart(_ item: PCOItem, _ song: PCOSong) async throws -> String? {
        let arr = item.arrangement
        if let chart = arr?.chordChart, !chart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let raw = PlainChordSheet.chordPro(chart, info: .init(
                title: song.title, artist: song.author, key: arr?.chordChartKey.flatMap(Key.init), tempo: arr?.bpm,
                time: arr?.meter, ccli: song.ccli, copyright: song.copyright, source: "planning-center"))
            let name = library.uniqueFileName(song.title, ext: "chordpro")
            try library.addSong(fileName: name, raw: raw)
            library.reload()
            return name
        }
        guard let arrID = arr?.id,
              let pdf = try await client.attachments(song: song.id, arrangement: arrID).first(where: { $0.isPDF && $0.downloadable })
        else { return nil }
        let data = try await client.download(pdf, song: song.id)
        let name = library.uniqueFileName(song.title, ext: "chordpro")
        if let text = Self.convertedPDF(data) {
            var raw = text
            if ChordProSong(raw).ccli == nil, let c = song.ccli { raw = ChordProDocument.setting("ccli", to: c, in: raw) }
            try library.addSong(fileName: name, raw: raw)
        } else {
            // Keep the PDF as it is (shown as pages; can't change key).
            let pdfName = library.uniqueFileName(song.title, ext: "pdf", in: library.pdfFolder)
            var stub = ["{title: \(song.title)}", "{x_pdf: \(pdfName)}", "{x_doc: PDF}", "{x_source: planning-center}"]
            if let k = arr?.chordChartKey.flatMap(Key.init) ?? item.plannedKey { stub.append("{key: \(k.description)}") }
            if let c = song.ccli { stub.append("{ccli: \(c)}") }
            try library.addSong(fileName: name, raw: stub.joined(separator: "\n") + "\n", pdf: (pdfName, data))
        }
        library.reload()
        return name
    }

    /// A chords-over-lyrics PDF as ChordPro (SongSelect layout first, then any layout), or nil.
    private static func convertedPDF(_ data: Data) -> String? {
        guard let doc = PDFDocument(data: data) else { return nil }
        for relaxed in [false, true] {
            guard let text = try? PDFChordSheetImporter.chordPro(from: doc, relaxed: relaxed) else { continue }
            let chords = ChordProSong(text).sections.flatMap(\.lines).reduce(0) { n, l in
                if case .lyrics(let segs) = l { return n + segs.filter { $0.chord != nil }.count }; return n }
            if chords >= 6 { return relaxed ? text.replacingOccurrences(of: "{x_source: songselect-pdf}", with: "{x_source: chord-chart}") : text }
        }
        return nil
    }

    // MARK: Sync

    /// Imported sets for upcoming services, when the app comes to the front (at most once a minute).
    func syncAll() async {
        guard auth.isSignedIn, syncEnabled || sendEnabled, Date().timeIntervalSince(lastSyncAll) > 60 else { return }
        lastSyncAll = Date()
        let since = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86_400)
        for set in library.setLists where set.planningCenter != nil && set.date >= since {
            await sync(set.id, quietly: true)
        }
    }

    /// Every imported set, now (Settings → Sync now).
    func syncAllNow() async {
        busy = true; defer { busy = false }
        var lines: [String] = []
        for set in library.setLists where set.planningCenter != nil {
            status = nil
            await sync(set.id, quietly: false)
            if let s = status { lines.append(s) }
        }
        busy = true
        notice = nil
        status = lines.isEmpty ? "No set lists from Planning Center yet." : lines.joined(separator: "\n")
    }

    /// Sends this set's changes (if allowed), then brings in the plan's changes. `quietly` = automatic (no
    /// message unless something changed; skips the pull when "Keep sets in sync" is off).
    func sync(_ setID: UUID, quietly: Bool) async {
        guard auth.isSignedIn, let set = library.setList(id: setID), let link = set.planningCenter else { return }
        if !quietly { busy = true }
        defer { if !quietly { busy = false } }
        var report = Report()
        do {
            if sendEnabled { try await push(setID, report: &report) }
            if syncEnabled || !quietly { try await pull(setID, link: link, report: &report) }
            let changed = report.keysChanged + report.keysSent + report.newSongs + report.removed > 0 || report.reordered
            if !quietly || changed { status = "\(library.setList(id: setID)?.name ?? set.name): " + describe(report, sync: true) }
        } catch {
            if !quietly || !(error is URLError) { status = "Planning Center sync failed: \(error.localizedDescription)" }
        }
        if !quietly { notice = status }
    }

    private func pull(_ setID: UUID, link: PlanningCenterPlanLink, report: inout Report) async throws {
        let items = try await client.items(serviceType: link.serviceTypeID, plan: link.planID)
        let plan = try? await client.plan(serviceType: link.serviceTypeID, id: link.planID)
        guard let current = library.setList(id: setID) else { return }
        let byItem = Dictionary(current.items.compactMap { i in i.planningCenter.map { ($0.itemID, i) } }, uniquingKeysWith: { a, _ in a })
        // Songs added here (not in the plan) stay after the song they followed.
        var localAfter: [String: [SetItem]] = [:]
        var prev = ""
        for i in current.items {
            if let l = i.planningCenter { prev = l.itemID } else { localAfter[prev, default: []].append(i) }
        }
        var result = localAfter[""] ?? []
        let songs = items.filter(\.isSong)
        for it in songs {
            if var si = byItem[it.id] {
                if si.planningCenter?.songID != it.song?.id {               // a different song in that slot now
                    guard let replaced = await resolve(it, report: &report) else { continue }
                    si = replaced
                    report.newSongs += 1
                } else if let k = it.plannedKey, k.description != si.planningCenter?.key {
                    if let f = library.song(id: si.songID) { applyKey(k, to: &si, file: f) }
                    si.planningCenter?.key = k.description
                    report.keysChanged += 1
                }
                si.planningCenter?.arrangementID = it.arrangement?.id
                result.append(si)
            } else if let si = await resolve(it, report: &report) {
                result.append(si)
                report.newSongs += 1
            }
            result += localAfter[it.id] ?? []
        }
        let placed = Set(result.map(\.id))
        result += current.items.filter { $0.planningCenter == nil && !placed.contains($0.id) }
        // The plan's moments (Welcome, Communion…): renamed as the plan renames them, gone when it drops them, and new
        // ones placed after the plan item before them.
        let planMoments = items.filter(\.isMoment)
        result.removeAll { i in i.moment?.planningCenterItemID.map { id in !planMoments.contains { $0.id == id } } ?? false }
        for (n, it) in items.enumerated() where it.isMoment {
            if let k = result.firstIndex(where: { $0.moment?.planningCenterItemID == it.id }) {
                if result[k].moment?.title != it.title, !it.title.isEmpty { result[k].moment?.title = it.title }
                if result[k].moment?.notes.isEmpty == true, let d = it.description, !d.isEmpty { result[k].moment?.notes = d }
                continue
            }
            let before = items[..<n].last { $0.isSong || $0.isMoment }
            let at = before.flatMap { b in result.firstIndex { $0.planningCenter?.itemID == b.id || $0.moment?.planningCenterItemID == b.id } }
            result.insert(Self.moment(it), at: at.map { $0 + 1 } ?? 0)
        }
        report.removed = current.items.filter { i in i.planningCenter.map { l in !songs.contains { $0.id == l.itemID } } ?? false }.count
        let oldOrder = current.items.compactMap { $0.planningCenter?.itemID }
        let newOrder = result.compactMap { $0.planningCenter?.itemID }
        if oldOrder.filter(newOrder.contains) != newOrder.filter(oldOrder.contains) { report.reordered = true }
        report.songs = result.filter { !$0.isMoment }.count
        library.updateSet(setID) { s in
            s.items = result
            s.planningCenter?.songOrder = songs.map(\.id)
            s.planningCenter?.lastSynced = Date()
            if let d = plan?.sortDate { s.date = d; s.undated = nil }
        }
    }

    // MARK: Send back

    /// The key a set item is played in here.
    private func soundingKey(_ item: SetItem) -> Key? {
        guard let f = library.song(id: item.songID), f.song.source.isTransposable, let k = f.song.key else { return nil }
        return k.transposed(by: item.semitones ?? library.settings(for: f.id).semitones)
    }

    /// Items whose key here differs from Planning Center's.
    private func changedKeys(_ set: SetList) -> [(SetItem, Key)] {
        set.items.compactMap { item in
            guard let l = item.planningCenter, l.songID != nil, l.arrangementID != nil,
                  let planned = l.key.flatMap(Key.init), let here = soundingKey(item), here.root != planned.root else { return nil }
            return (item, here)
        }
    }

    /// The order here differs from the plan's (songs both have).
    private func orderChanged(_ set: SetList) -> Bool {
        guard let link = set.planningCenter else { return false }
        let here = set.items.compactMap { $0.planningCenter?.itemID }
        return here != link.songOrder.filter(here.contains)
    }

    private func pushPending() {
        guard sendEnabled, auth.isSignedIn, !pushing else { return }
        let waiting = library.setLists.filter { $0.planningCenter != nil && (!changedKeys($0).isEmpty || orderChanged($0)) }
        guard !waiting.isEmpty else { return }
        pushing = true
        Task {
            defer { pushing = false }
            for set in waiting {
                var report = Report()
                do {
                    try await push(set.id, report: &report)
                    if report.keysSent > 0 || report.reordered { status = "\(set.name): " + describe(report, sync: true) }
                } catch {
                    status = "Couldn't update Planning Center: \(error.localizedDescription)"
                }
            }
        }
    }

    private func push(_ setID: UUID, report: inout Report) async throws {
        guard let set = library.setList(id: setID), let link = set.planningCenter else { return }
        var sent: [UUID: String] = [:]
        for (item, key) in changedKeys(set) {
            guard let l = item.planningCenter, let song = l.songID, let arr = l.arrangementID else { continue }
            let keys = try await client.keys(song: song, arrangement: arr)
            var keyID = PlanningCenterMatch.keyID(for: key, in: keys)
            if keyID == nil { keyID = try await client.createKey(song: song, arrangement: arr, key: key).id }
            guard let keyID else { continue }
            try await client.setItemKey(serviceType: link.serviceTypeID, plan: link.planID, item: l.itemID, keyID: keyID)
            sent[item.id] = key.description
            report.keysSent += 1
        }
        var newOrder: [String]?
        if orderChanged(set) {
            let items = try await client.items(serviceType: link.serviceTypeID, plan: link.planID)
            let here = set.items.compactMap { $0.planningCenter?.itemID }
            if let all = PlanningCenterMatch.reorderedItems(items, songOrder: here) {
                try await client.reorder(serviceType: link.serviceTypeID, plan: link.planID, itemIDs: all)
                report.reordered = true
                let songIDs = Set(items.filter(\.isSong).map(\.id))
                newOrder = all.filter(songIDs.contains)
            } else {
                newOrder = items.filter(\.isSong).map(\.id)
            }
        }
        guard !sent.isEmpty || newOrder != nil else { return }
        library.updateSet(setID) { s in
            for i in s.items.indices { if let k = sent[s.items[i].id] { s.items[i].planningCenter?.key = k } }
            if let newOrder { s.planningCenter?.songOrder = newOrder }
        }
    }

    private func describe(_ r: Report, sync: Bool = false) -> String {
        var parts: [String] = []
        if sync {
            if r.keysSent > 0 { parts.append("sent \(r.keysSent) key change\(r.keysSent == 1 ? "" : "s")") }
            if r.reordered { parts.append("order updated") }
            if r.keysChanged > 0 { parts.append("\(r.keysChanged) key\(r.keysChanged == 1 ? "" : "s") changed in Planning Center") }
            if r.newSongs > 0 { parts.append("\(r.newSongs) song\(r.newSongs == 1 ? "" : "s") added") }
            if r.removed > 0 { parts.append("\(r.removed) removed") }
            if parts.isEmpty { parts.append("up to date") }
        } else {
            parts.append("\(r.songs) song\(r.songs == 1 ? "" : "s")")
        }
        var text = parts.joined(separator: ", ") + "."
        if !r.chartsAdded.isEmpty { text += " Charts added from Planning Center: " + r.chartsAdded.joined(separator: ", ") + "." }
        if !r.missing.isEmpty {
            text += " Not in your library" + (chartsEnabled ? " and no chart in Planning Center" : "") + ": "
                + r.missing.joined(separator: ", ") + "."
        }
        if !r.problems.isEmpty { text += " " + r.problems.joined(separator: " ") }
        return text
    }
}
