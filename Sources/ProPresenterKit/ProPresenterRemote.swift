import Foundation

/// ProPresenter's Remote connection (ws://host:port/remote): what ProPresenter 6 and 7 accept from their remote apps.
/// Not documented by Renewed Vision; the shapes follow the community's reverse-engineered notes
/// (github.com/jeffmikels/ProPresenter-API). ProPresenter can crash on a malformed message, so every message is
/// built here and only these are sent.
public enum PPRemote {
    /// 600 for ProPresenter 6, 701 for 7.4.2 and later (7.0–7.4.1 take 700 and up).
    public static func authenticate(protocol p: Int, password: String) -> String {
        json(["action": "authenticate", "protocol": String(p), "password": password])
    }

    /// Quality 0: no slide pictures. It must be the number 0: as "0", 7.4.2 sends a JPEG of every slide.
    public static let presentationCurrent = #"{"action":"presentationCurrent","presentationSlideQuality":0}"#
    /// One presentation by the path a slide change gave. 7 answers presentationCurrent with its playlist place ("0:0")
    /// but slide changes with its file, so asking by the file keeps the two matching.
    public static func presentationRequest(path: String) -> String {
        let d: [String: Any] = ["action": "presentationRequest", "presentationPath": path, "presentationSlideQuality": 0]
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
    public static let slideIndexRequest = json(["action": "presentationSlideIndex"])
    /// Every presentation's file in ProPresenter's library.
    public static let libraryRequest = json(["action": "libraryRequest"])
    /// Shows slide `index` of the presentation at `path` (its file, as the library gives it).
    public static func show(path: String, slide index: Int) -> String {
        json(["action": "presentationTriggerIndex", "slideIndex": String(index), "presentationPath": path])
    }
    /// A presentation's name from its file: "/…/Way Maker.pro6" → "Way Maker".
    public static func name(ofPath path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        if let dot = last.lastIndex(of: "."), dot != last.startIndex { return String(last[..<dot]) }
        return last
    }
    public static let looksRequest = json(["action": "looksRequest"])
    public static let macrosRequest = json(["action": "macrosRequest"])

    /// The messages for a command; empty when this version can't do it. `pro7`: ProPresenter 7.
    public static func messages(for c: PPCommand, pro7: Bool, looks: [PPItem], macros: [PPItem]) -> [String] {
        switch c {
        case .next: return [json(["action": "presentationTriggerNext"])]
        case .previous: return [json(["action": "presentationTriggerPrevious"])]
        case .clear(let l):
            switch l {
            case .all: return [json(["action": "clearAll"])]
            case .slide: return [json(["action": "clearText"])]
            case .media: return [json(["action": "clearVideo"])]
            case .props: return [json(["action": "clearProps"])]
            case .audio: return [json(["action": "clearAudio"])]
            case .messages: return pro7 ? [json(["action": "clearMessages"])] : []      // 6 has no "clear messages"
            }
        case .stageMessage(let t): return [json(["action": "stageDisplaySendMessage", "stageDisplayMessage": t])]
        case .hideStageMessage: return [json(["action": "stageDisplayHideMessage"])]
        case .look(let name):
            guard pro7, let l = PPItem.named(name, in: looks) else { return [] }
            return [json(["action": "looksTrigger", "lookID": l.id])]
        case .macro(let name):
            guard pro7, let m = PPItem.named(name, in: macros) else { return [] }
            return [json(["action": "macrosTrigger", "macroID": m.id])]
        }
    }

    /// What ProPresenter said.
    public enum Event: Equatable {
        case authenticated(ok: Bool, error: String?, version: String?)
        case presentation(PPPresentation)
        case slideIndex(Int, path: String?)
        case looks([PPItem])
        case library([String])
        case macros([PPItem])
        case other(String)
    }

    public static func parse(_ text: String) -> Event? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let action = obj["action"] as? String else { return nil }
        switch action {
        case "authenticate":
            let ok = int(obj["authenticated"]) == 1
            let error = (obj["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            // 7.x reports minorVersion 0 whatever its release (7.4.2 says 7.0), so only the major is worth showing.
            let version = int(obj["majorVersion"]).map { String($0) }
            return .authenticated(ok: ok, error: error, version: version)
        case "presentationCurrent", "presentationRequest":
            guard let p = obj["presentation"] as? [String: Any] else { return .other(action) }
            let path = (obj["presentationPath"] as? String) ?? (p["presentationCurrentLocation"] as? String) ?? ""
            let groups = (p["presentationSlideGroups"] as? [[String: Any]] ?? []).map { g in
                PPGroup(name: g["groupName"] as? String ?? "",
                        slides: (g["groupSlides"] as? [[String: Any]] ?? []).map {
                            PPSlide(text: $0["slideText"] as? String ?? "", label: $0["slideLabel"] as? String ?? "")
                        })
            }
            return .presentation(PPPresentation(id: path, name: p["presentationName"] as? String ?? "", groups: groups))
        case "presentationSlideIndex", "presentationTriggerIndex":
            guard let i = int(obj["slideIndex"]) else { return .other(action) }
            return .slideIndex(i, path: obj["presentationPath"] as? String)
        case "libraryRequest":
            return .library((obj["library"] as? [Any] ?? []).compactMap { $0 as? String })
        case "looksRequest":
            return .looks(items(obj["looks"], id: "lookID", name: "lookName"))
        case "macrosRequest":
            return .macros(items(obj["macros"], id: "macroID", name: "macroName"))
        default:
            return .other(action)
        }
    }

    static func items(_ v: Any?, id: String, name: String) -> [PPItem] {
        (v as? [[String: Any]] ?? []).compactMap { d in
            guard let i = d[id].map({ "\($0)" }), let n = d[name] as? String else { return nil }
            return PPItem(id: i, name: n)
        }
    }

    /// ProPresenter sends numbers as numbers or strings depending on version.
    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        if let b = v as? Bool { return b ? 1 : 0 }
        return nil
    }

    public static func json(_ d: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

extension PPItem {
    /// The item called `name` (any case).
    static func named(_ name: String, in items: [PPItem]) -> PPItem? {
        items.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }
}
