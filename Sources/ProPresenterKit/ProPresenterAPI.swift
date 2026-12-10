import Foundation

/// ProPresenter 7.9+'s network API (http://host:port/v1/…): official, and the way to talk to current versions.
public enum PPAPI {
    /// A request: method, path (with query) and an optional JSON body.
    public struct Request: Equatable {
        public var method: String
        public var path: String
        public var body: Data?
    }

    public static let version = Request(method: "GET", path: "/version", body: nil)
    public static let looks = Request(method: "GET", path: "/v1/looks", body: nil)
    public static let macros = Request(method: "GET", path: "/v1/macros", body: nil)
    public static let currentPresentation = Request(method: "GET", path: "/v1/presentation/current", body: nil)

    // Finding and showing a presentation (StageCharts leading).
    public static let libraries = Request(method: "GET", path: "/v1/libraries", body: nil)
    public static func library(_ id: String) -> Request { Request(method: "GET", path: "/v1/library/\(escape(id))", body: nil) }
    public static let playlists = Request(method: "GET", path: "/v1/playlists", body: nil)
    public static func playlist(_ id: String) -> Request { Request(method: "GET", path: "/v1/playlist/\(escape(id))", body: nil) }
    public static func details(_ uuid: String) -> Request { Request(method: "GET", path: "/v1/presentation/\(escape(uuid))", body: nil) }
    /// Shows cue `index` of the presentation (counted in its arrangement).
    public static func show(_ uuid: String, slide index: Int) -> Request {
        Request(method: "GET", path: "/v1/presentation/\(escape(uuid))/\(index)/trigger", body: nil)
    }
    /// Selects the presentation in ProPresenter without changing what's on screen.
    public static func focus(_ uuid: String) -> Request { Request(method: "GET", path: "/v1/presentation/\(escape(uuid))/focus", body: nil) }

    /// The ids in /v1/libraries: [{"uuid", "name", "index"}].
    public static func libraryIDs(_ data: Data) -> [String] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []).compactMap { $0["uuid"] as? String }
    }
    /// The presentations in /v1/library/{id}: {"items": [{"uuid", "name"}]}.
    public static func libraryItems(_ data: Data) -> [PPItem] {
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.compactMap { i in (i["uuid"] as? String).flatMap { u in (i["name"] as? String).map { PPItem(id: u, name: $0) } } }
    }
    /// Every playlist's id in /v1/playlists, folders opened: [{"id": {"uuid"}, "field_type", "children": [...]}].
    public static func playlistIDs(_ data: Data) -> [String] {
        func walk(_ list: [[String: Any]]) -> [String] {
            list.flatMap { p -> [String] in
                let mine = ((p["field_type"] as? String) == "playlist" ? ((p["id"] as? [String: Any])?["uuid"] as? String).map { [$0] } : nil) ?? []
                return mine + walk(p["children"] as? [[String: Any]] ?? [])
            }
        }
        return walk((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? [])
    }
    /// The presentations in /v1/playlist/{id}: items of type "presentation" (Planning Center ones included).
    public static func playlistItems(_ data: Data) -> [PPItem] {
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.compactMap { i in
            guard (i["type"] as? String) == "presentation",
                  let u = (i["presentation_info"] as? [String: Any])?["presentation_uuid"] as? String,
                  let n = (i["id"] as? [String: Any])?["name"] as? String else { return nil }
            return PPItem(id: u, name: n)
        }
    }

    /// What to keep watching: the presentation showing, which slide, and the slide's text.
    public static let statusFeeds = ["presentation/current", "presentation/slide_index", "status/slide"]
    /// One long response with an update per line whenever any feed changes.
    public static var statusStream: Request {
        Request(method: "POST", path: "/v1/status/updates",
                body: try? JSONSerialization.data(withJSONObject: statusFeeds))
    }

    public static func requests(for c: PPCommand, looks: [PPItem], macros: [PPItem]) -> [Request] {
        func get(_ p: String) -> Request { Request(method: "GET", path: p, body: nil) }
        switch c {
        case .next: return [get("/v1/trigger/next")]
        case .previous: return [get("/v1/trigger/previous")]
        case .clear(let l):
            switch l {
            case .all: return ["slide", "media", "props", "messages", "announcements", "audio"].map { get("/v1/clear/layer/\($0)") }
            case .slide: return [get("/v1/clear/layer/slide")]
            case .media: return [get("/v1/clear/layer/media")]
            case .props: return [get("/v1/clear/layer/props")]
            case .messages: return [get("/v1/clear/layer/messages")]
            case .audio: return [get("/v1/clear/layer/audio")]
            }
        case .stageMessage(let t):
            return [Request(method: "PUT", path: "/v1/stage/message", body: try? JSONSerialization.data(withJSONObject: t, options: .fragmentsAllowed))]
        case .hideStageMessage:
            return [Request(method: "DELETE", path: "/v1/stage/message", body: nil)]
        case .look(let name):
            guard let l = PPItem.named(name, in: looks) else { return [] }
            return [get("/v1/look/\(escape(l.id))/trigger")]
        case .macro(let name):
            guard let m = PPItem.named(name, in: macros) else { return [] }
            return [get("/v1/macro/\(escape(m.id))/trigger")]
        }
    }

    // MARK: Reading

    /// "ProPresenter 7.14" from /version (it gives the app's name and version in a few ways across releases).
    public static func versionText(_ data: Data) -> String? {
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let h = d["host_description"] as? String, !h.isEmpty { return h }
        let name = d["name"] as? String
        let v = (d["version"] as? String) ?? (d["api_version"] as? String)
        return [name, v].compactMap { $0 }.joined(separator: " ").nilIfEmpty ?? "ProPresenter"
    }

    /// Looks or macros: [{"id": {"uuid", "name", "index"}, …}].
    public static func items(_ data: Data) -> [PPItem] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            let id = d["id"] as? [String: Any]
            guard let uuid = (id?["uuid"] as? String) ?? (d["uuid"] as? String),
                  let name = (id?["name"] as? String) ?? (d["name"] as? String) else { return nil }
            return PPItem(id: uuid, name: name)
        }
    }

    /// One update from the status stream: {"url": "presentation/slide_index", "data": {…}}.
    public enum Update: Equatable {
        case presentation(PPPresentation?)
        case slideIndex(Int?, presentationID: String?)
        case slideText(current: String?, next: String?)
    }

    public static func update(_ obj: [String: Any]) -> Update? {
        guard let url = obj["url"] as? String else { return nil }
        let data = obj["data"]
        switch url.hasPrefix("/") ? String(url.dropFirst()) : url {
        case "presentation/current", "v1/presentation/current":
            return .presentation(presentation(data))
        case "presentation/slide_index", "v1/presentation/slide_index":
            let pi = (data as? [String: Any])?["presentation_index"] as? [String: Any]
            let id = (pi?["presentation_id"] as? [String: Any])?["uuid"] as? String
            return .slideIndex(PPRemote.int(pi?["index"]), presentationID: id)
        case "status/slide", "v1/status/slide":
            let d = data as? [String: Any]
            func text(_ k: String) -> String? { ((d?[k] as? [String: Any])?["text"] as? String)?.nilIfEmpty }
            return .slideText(current: text("current"), next: text("next"))
        default:
            return nil
        }
    }

    /// {"presentation": {"id": {...}, "groups": [{"name", "slides": [{"text", "label"}]}]}} (null: nothing showing).
    public static func presentation(_ data: Any?) -> PPPresentation? {
        guard let p = ((data as? [String: Any])?["presentation"] as? [String: Any]) ?? (data as? [String: Any]).flatMap({ $0["groups"] != nil ? $0 : nil }) else {
            return nil
        }
        let id = p["id"] as? [String: Any]
        let groups = (p["groups"] as? [[String: Any]] ?? []).map { g in
            PPGroup(name: g["name"] as? String ?? "",
                    slides: (g["slides"] as? [[String: Any]] ?? []).map {
                        PPSlide(text: $0["text"] as? String ?? "", label: $0["label"] as? String ?? "")
                    })
        }
        return PPPresentation(id: id?["uuid"] as? String ?? "", name: id?["name"] as? String ?? "", groups: groups)
    }

    /// Splits the chunked status stream into whole JSON objects (one per line, CRLF between them). Returns the
    /// objects and whatever's left over for next time.
    public static func splitStream(_ buffer: Data) -> (objects: [[String: Any]], rest: Data) {
        var objects: [[String: Any]] = []
        var rest = buffer
        while let r = rest.range(of: Data("\r\n".utf8)) ?? rest.range(of: Data("\n".utf8)) {
            let line = rest.subdata(in: rest.startIndex..<r.lowerBound)
            rest.removeSubrange(rest.startIndex..<r.upperBound)
            if !line.isEmpty, let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { objects.append(o) }
        }
        // A last object with no line break after it yet.
        if !rest.isEmpty, let o = try? JSONSerialization.jsonObject(with: rest) as? [String: Any] {
            objects.append(o); rest = Data()
        }
        return (objects, rest)
    }

    static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }
}

extension String {
    var nilIfEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
