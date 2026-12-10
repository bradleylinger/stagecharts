import Foundation
import ChordProKit

// Planning Center Services (api.planningcenteronline.com/services/v2): service types, plans, the songs in a
// plan with their arrangement (chord chart) and key, and the two changes StageCharts sends back — an item's
// key and the order of the songs.

public struct PCOServiceType: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
}

public struct PCOPlan: Identifiable, Hashable, Sendable {
    public var id: String
    public var serviceTypeID: String
    public var title: String?
    public var seriesTitle: String?
    public var dates: String
    public var sortDate: Date?
    public var itemsCount: Int?
    public var updatedAt: Date?

    /// "Sunday Morning – Dec 7" style name for the set list.
    public var displayTitle: String {
        [title, seriesTitle].compactMap { $0?.isEmpty == false ? $0 : nil }.first ?? dates
    }
}

public struct PCOSong: Hashable, Sendable {
    public var id: String
    public var title: String
    public var author: String?
    public var ccli: String?
    public var copyright: String?
}

public struct PCOArrangement: Hashable, Sendable {
    public var id: String
    public var name: String?
    public var bpm: Int?
    public var meter: String?
    public var chordChart: String?
    public var chordChartKey: String?
}

public struct PCOKey: Hashable, Sendable {
    public var id: String
    public var name: String?
    public var startingKey: String?
    public var startingMinor: Bool

    /// The key as a ChordProKit key ("G", "Bbm").
    public var key: Key? {
        guard let s = startingKey, let k = Key(s) else { return nil }
        return startingMinor && !k.isMinor ? Key(root: k.root, isMinor: true) : k
    }
}

public struct PCOItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var itemType: String
    public var title: String
    public var sequence: Int
    public var keyName: String?
    public var song: PCOSong?
    public var arrangement: PCOArrangement?
    public var key: PCOKey?
    /// The item's description in the plan (notes for a non-song item).
    public var description: String? = nil

    public var isSong: Bool { itemType == "song" }
    /// A part of the service that isn't a song (not a header): Welcome, Communion, Announcements, a video…
    public var isMoment: Bool { itemType == "item" || itemType == "media" }
    /// The key this plan has the song in: the chosen arrangement key, else the item's key name.
    public var plannedKey: Key? { key?.key ?? keyName.flatMap(Key.init) }
}

public struct PCOAttachment: Identifiable, Hashable, Sendable {
    public var id: String
    public var filename: String
    public var contentType: String?
    public var downloadable: Bool
    public var linkedType: String
    public var linkedID: String
    public var isPDF: Bool { contentType == "application/pdf" || filename.lowercased().hasSuffix(".pdf") }
}

public enum PCOError: LocalizedError, Equatable {
    case notSignedIn
    case forbidden(String)
    case http(Int, String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Not signed in to Planning Center."
        case .forbidden(let m): return m.isEmpty ? "Your Planning Center account isn't allowed to do that." : m
        case .http(let code, let m): return "Planning Center error \(code)\(m.isEmpty ? "" : ": " + m)"
        case .badResponse: return "Planning Center sent something unexpected."
        }
    }
}

public final class PlanningCenterClient: @unchecked Sendable {
    public let base: URL
    let session: URLSession
    let token: @Sendable () async throws -> String

    public init(base: URL = URL(string: "https://api.planningcenteronline.com")!, session: URLSession = .shared,
                token: @escaping @Sendable () async throws -> String) {
        self.base = base
        self.session = session
        self.token = token
    }

    // MARK: Reading

    public func organizationName() async throws -> String {
        try await get("/services/v2").data.first?.string("name") ?? "Planning Center"
    }

    public func serviceTypes() async throws -> [PCOServiceType] {
        try await getAll("/services/v2/service_types", ["order": "sequence"]).data.map {
            PCOServiceType(id: $0.id, name: $0.string("name") ?? "Services")
        }
    }

    /// Upcoming plans (soonest first).
    public func plans(serviceType: String, limit: Int = 12) async throws -> [PCOPlan] {
        try await get("/services/v2/service_types/\(serviceType)/plans",
                      ["filter": "future", "order": "sort_date", "per_page": String(limit)])
            .data.map { Self.plan($0, serviceType: serviceType) }
    }

    public func plan(serviceType: String, id: String) async throws -> PCOPlan {
        guard let r = try await get("/services/v2/service_types/\(serviceType)/plans/\(id)").data.first else { throw PCOError.badResponse }
        return Self.plan(r, serviceType: serviceType)
    }

    /// Every item in the plan in order, songs with their song, arrangement and key.
    public func items(serviceType: String, plan: String) async throws -> [PCOItem] {
        let doc = try await getAll("/services/v2/service_types/\(serviceType)/plans/\(plan)/items",
                                   ["include": "song,arrangement,key", "per_page": "100"])
        return doc.data.map { r in
            let song = doc.included("Song", r.related("song")).map {
                PCOSong(id: $0.id, title: $0.string("title") ?? r.string("title") ?? "Untitled", author: $0.string("author"),
                        ccli: $0.string("ccli_number"), copyright: $0.string("copyright"))
            }
            let arrangement = doc.included("Arrangement", r.related("arrangement")).map {
                PCOArrangement(id: $0.id, name: $0.string("name"), bpm: $0["bpm"]?.double.map { Int($0.rounded()) },
                               meter: $0.string("meter"), chordChart: $0.string("chord_chart"),
                               chordChartKey: $0.string("chord_chart_key"))
            }
            let key = doc.included("Key", r.related("key")).map(Self.key)
            return PCOItem(id: r.id, itemType: r.string("item_type") ?? "item", title: r.string("title") ?? "",
                           sequence: r["sequence"]?.double.map { Int($0) } ?? 0, keyName: r.string("key_name"),
                           song: song, arrangement: arrangement, key: key, description: r.string("description"))
        }.sorted { $0.sequence < $1.sequence }
    }

    /// Files attached to an arrangement (chord charts, lead sheets).
    public func attachments(song: String, arrangement: String) async throws -> [PCOAttachment] {
        try await getAll("/services/v2/songs/\(song)/arrangements/\(arrangement)/attachments").data.map {
            PCOAttachment(id: $0.id, filename: $0.string("filename") ?? "chart", contentType: $0.string("content_type"),
                          downloadable: $0["downloadable"]?.bool ?? true, linkedType: "arrangements", linkedID: arrangement)
        }
    }

    /// Downloads an attachment (asks Planning Center for a short-lived link first).
    public func download(_ a: PCOAttachment, song: String) async throws -> Data {
        let doc = try await send("POST", "/services/v2/songs/\(song)/arrangements/\(a.linkedID)/attachments/\(a.id)/open", body: nil)
        guard let link = doc?.data.first?.string("attachment_url"), let url = URL(string: link) else { throw PCOError.badResponse }
        let (data, resp) = try await session.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode ?? 200 < 300 else { throw PCOError.badResponse }
        return data
    }

    public func keys(song: String, arrangement: String) async throws -> [PCOKey] {
        try await getAll("/services/v2/songs/\(song)/arrangements/\(arrangement)/keys").data.map(Self.key)
    }

    // MARK: Sending changes

    public func createKey(song: String, arrangement: String, key: Key) async throws -> PCOKey {
        let root = Key(root: key.root, isMinor: false).description
        let body: [String: Any] = ["data": ["type": "Key", "attributes": [
            "name": key.description, "starting_key": root, "starting_minor": key.isMinor]]]
        guard let r = try await send("POST", "/services/v2/songs/\(song)/arrangements/\(arrangement)/keys", body: body)?.data.first
        else { throw PCOError.badResponse }
        return Self.key(r)
    }

    /// Points a plan item at one of its arrangement's keys.
    public func setItemKey(serviceType: String, plan: String, item: String, keyID: String) async throws {
        let body: [String: Any] = ["data": ["type": "Item", "id": item, "attributes": ["key_id": keyID]]]
        _ = try await send("PATCH", "/services/v2/service_types/\(serviceType)/plans/\(plan)/items/\(item)", body: body)
    }

    /// Puts the plan's items in this order (every item id in the plan).
    public func reorder(serviceType: String, plan: String, itemIDs: [String]) async throws {
        let body: [String: Any] = ["data": ["type": "PlanItemReorder", "attributes": ["sequence": itemIDs]]]
        _ = try await send("POST", "/services/v2/service_types/\(serviceType)/plans/\(plan)/item_reorder", body: body)
    }

    // MARK: Plumbing

    static func plan(_ r: APIResource, serviceType: String) -> PCOPlan {
        PCOPlan(id: r.id, serviceTypeID: serviceType, title: r.string("title"), seriesTitle: r.string("series_title"),
                dates: r.string("dates") ?? r.string("short_dates") ?? "", sortDate: r.string("sort_date").flatMap(parseDate),
                itemsCount: r["items_count"]?.double.map { Int($0) }, updatedAt: r.string("updated_at").flatMap(parseDate))
    }

    static func key(_ r: APIResource) -> PCOKey {
        PCOKey(id: r.id, name: r.string("name"), startingKey: r.string("starting_key"),
               startingMinor: r["starting_minor"]?.bool ?? false)
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    func get(_ path: String, _ query: [String: String] = [:]) async throws -> APIDocument {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return try await get(url: c.url!)
    }

    /// Follows "next" links (up to 20 pages) and joins the pages.
    func getAll(_ path: String, _ query: [String: String] = [:]) async throws -> APIDocument {
        var q = query
        if q["per_page"] == nil { q["per_page"] = "100" }
        var doc = try await get(path, q)
        var next = doc.next, pages = 1
        while let url = next, pages < 20 {
            let more = try await get(url: url)
            doc.data += more.data
            doc.included += more.included
            next = more.next
            pages += 1
        }
        return doc
    }

    func get(url: URL) async throws -> APIDocument {
        let data = try await request(URLRequest(url: url))
        do { return try JSONDecoder().decode(APIDocument.self, from: data) } catch { throw PCOError.badResponse }
    }

    func send(_ method: String, _ path: String, body: [String: Any]?) async throws -> APIDocument? {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data = try await request(req)
        return data.isEmpty ? nil : try? JSONDecoder().decode(APIDocument.self, from: data)
    }

    /// Sends with the access token; waits and retries when rate limited.
    func request(_ r: URLRequest) async throws -> Data {
        var req = r
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for attempt in 0..<4 {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200..<300: return data
            case 429 where attempt < 3:
                let wait = Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
                try await Task.sleep(nanoseconds: UInt64(min(max(wait, 1), 20) * 1_000_000_000))
            case 401: throw PCOError.notSignedIn
            case 403: throw PCOError.forbidden(Self.message(data))
            default: throw PCOError.http(code, Self.message(data))
            }
        }
        throw PCOError.http(429, "Too many requests")
    }

    static func message(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let errors = obj["errors"] as? [[String: Any]] {
            return errors.compactMap { ($0["detail"] as? String) ?? ($0["title"] as? String) }.joined(separator: " ")
        }
        return (obj["message"] as? String) ?? ""
    }
}

// MARK: - Matching and ordering (no network)

public enum PlanningCenterMatch {
    /// A title reduced for comparison: lower case, no punctuation, no "(Live)"-style suffixes, no leading "The".
    public static func normalizedTitle(_ s: String) -> String {
        var t = s.lowercased()
        t = t.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "&", with: "and")
        t = t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }.map(String.init).joined()
        t = t.split(separator: " ").joined(separator: " ")
        if t.hasPrefix("the ") { t.removeFirst(4) }
        return t
    }

    /// The arrangement key to use for a sounding key (same root and major/minor; root alone if that's all there is).
    public static func keyID(for target: Key, in keys: [PCOKey]) -> String? {
        keys.first { $0.key == target }?.id ?? keys.first { $0.key?.root == target.root }?.id
    }

    /// The plan's full item order with the songs moved into `songOrder` (non-song items stay where they are; songs
    /// fill the song slots in the new order). nil when nothing would change.
    public static func reorderedItems(_ items: [PCOItem], songOrder: [String]) -> [String]? {
        let present = Set(items.filter(\.isSong).map(\.id))
        let wanted = songOrder.filter { present.contains($0) }
        let missing = items.filter { $0.isSong && !wanted.contains($0.id) }.map(\.id)
        var queue = wanted + missing
        let result = items.map { item -> String in
            guard item.isSong, !queue.isEmpty else { return item.id }
            return queue.removeFirst()
        }
        return result == items.map(\.id) ? nil : result
    }
}
