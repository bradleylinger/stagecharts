import Foundation
import AuthenticationServices
import CryptoKit
import Security
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Google Drive sync without the Files app: StageCharts signs in with Google (OAuth + PKCE, scope
// drive.file — only files this app creates) and mirrors the library to "Cues Library" in Drive ("StageCharts Library"
// for libraries made before the rename).

// MARK: - Sign-in

@MainActor
final class GoogleAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var email: String?
    @Published private(set) var isSignedIn = false

    /// From Info.plist (StageChartsGoogleClientID) — an iOS-type OAuth client for com.bradlinger.stagecharts.
    let clientID = (Bundle.main.object(forInfoDictionaryKey: "StageChartsGoogleClientID") as? String)?
        .trimmingCharacters(in: .whitespaces) ?? ""
    var isConfigured: Bool { clientID.hasSuffix(".apps.googleusercontent.com") }

    private var redirectScheme: String {
        "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
    }
    private var redirectURI: String { redirectScheme + ":/oauth2redirect" }
    private static let scopes = "openid email https://www.googleapis.com/auth/drive.file"

    private var accessToken: String?
    private var expiry = Date.distantPast
    private var session: ASWebAuthenticationSession?

    override init() {
        super.init()
        email = UserDefaults.standard.string(forKey: "googleEmail")
        isSignedIn = Keychain.read("refreshToken") != nil
    }

    func signIn() async throws {
        guard isConfigured else { throw DriveError.notConfigured }
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scopes),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
        ]
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: redirectScheme) { url, error in
                if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? DriveError.cancelled) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            s.start()
        }
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value else { throw DriveError.cancelled }
        let json = try await tokenRequest(["code": code, "code_verifier": verifier,
                                           "grant_type": "authorization_code", "redirect_uri": redirectURI])
        guard let refresh = json["refresh_token"] as? String else { throw DriveError.message("Google didn't return a refresh token.") }
        Keychain.write("refreshToken", refresh)
        apply(json)
        if let id = json["id_token"] as? String, let mail = Self.email(fromIDToken: id) {
            email = mail
            UserDefaults.standard.set(mail, forKey: "googleEmail")
        }
        isSignedIn = true
    }

    func signOut() {
        Keychain.delete("refreshToken")
        UserDefaults.standard.removeObject(forKey: "googleEmail")
        accessToken = nil; email = nil; isSignedIn = false
    }

    /// A valid access token (refreshed when needed).
    func token() async throws -> String {
        if let accessToken, Date() < expiry.addingTimeInterval(-60) { return accessToken }
        guard let refresh = Keychain.read("refreshToken") else { throw DriveError.notSignedIn }
        let json = try await tokenRequest(["refresh_token": refresh, "grant_type": "refresh_token"])
        apply(json)
        guard let accessToken else { throw DriveError.notSignedIn }
        return accessToken
    }

    private func apply(_ json: [String: Any]) {
        accessToken = json["access_token"] as? String
        expiry = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var all = params; all["client_id"] = clientID
        req.httpBody = all.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            if (json["error"] as? String) == "invalid_grant" { signOut() }
            throw DriveError.message("Google sign-in failed: \(json["error_description"] ?? json["error"] ?? "unknown error")")
        }
        return json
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

    private static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["email"] as? String
    }
}

enum DriveError: LocalizedError {
    case notConfigured, notSignedIn, cancelled, message(String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Google sign-in isn't set up in this build yet."
        case .notSignedIn: return "Not signed in to Google Drive."
        case .cancelled: return "Sign-in was cancelled."
        case .message(let m): return m
        }
    }
}

enum Keychain {
    static func write(_ key: String, _ value: String, service: String = "StageCharts.Google") {
        delete(key, service: service)
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key,
                    kSecValueData: Data(value.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock] as CFDictionary, nil)
    }
    static func read(_ key: String, service: String = "StageCharts.Google") -> String? {
        var out: AnyObject?
        let q = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key,
                 kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary
        guard SecItemCopyMatching(q, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ key: String, service: String = "StageCharts.Google") {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key] as CFDictionary)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Drive REST API (v3)

struct DriveFile: Decodable {
    let id: String
    let name: String
    let md5Checksum: String?
    let modifiedTime: String?
    var mimeType: String? = nil
    var parents: [String]? = nil
}

@MainActor
struct DriveAPI {
    let auth: GoogleAuth
    static let folderMime = "application/vnd.google-apps.folder"

    private func send(_ req: URLRequest) async throws -> Data {
        try await sendForResponse(req).0
    }

    private func sendForResponse(_ req: URLRequest) async throws -> (Data, HTTPURLResponse?) {
        var r = req
        r.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: r)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw DriveError.message("Google Drive error \(code): " + (String(data: data, encoding: .utf8)?.prefix(200) ?? ""))
        }
        return (data, http)
    }

    func list(in folder: String) async throws -> [DriveFile] {
        try await list(query: "'\(folder)' in parents and trashed=false")
    }

    /// Files in any of `folders` (with their parent ids), a few dozen folders per request.
    func list(inAny folders: [String]) async throws -> [DriveFile] {
        var out: [DriveFile] = []
        for start in stride(from: 0, to: folders.count, by: 40) {
            let group = folders[start..<min(folders.count, start + 40)].map { "'\($0)' in parents" }.joined(separator: " or ")
            out += try await list(query: "(\(group)) and trashed=false")
        }
        return out
    }

    private func list(query: String) async throws -> [DriveFile] {
        struct Page: Decodable { let files: [DriveFile]; let nextPageToken: String? }
        var out: [DriveFile] = [], token: String?
        repeat {
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            c.queryItems = [.init(name: "q", value: query),
                            .init(name: "fields", value: "nextPageToken,files(id,name,md5Checksum,modifiedTime,mimeType,parents)"),
                            .init(name: "pageSize", value: "1000"), .init(name: "spaces", value: "drive")]
            if let token { c.queryItems?.append(.init(name: "pageToken", value: token)) }
            let page = try JSONDecoder().decode(Page.self, from: try await send(URLRequest(url: c.url!)))
            out += page.files; token = page.nextPageToken
        } while token != nil
        return out
    }

    /// Finds (or creates) a folder this app made, by name under `parent` ("root" = My Drive).
    func folder(named name: String, in parent: String) async throws -> String {
        if let id = try await existingFolder(named: name, in: parent) { return id }
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "mimeType": Self.folderMime, "parents": [parent]])
        struct Created: Decodable { let id: String }
        return try JSONDecoder().decode(Created.self, from: try await send(req)).id
    }

    /// The folder with this name in `parent`, if this app made one (nil = none yet).
    func existingFolder(named name: String, in parent: String) async throws -> String? {
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        let safe = name.replacingOccurrences(of: "'", with: "\\'")
        c.queryItems = [.init(name: "q", value: "name='\(safe)' and mimeType='\(Self.folderMime)' and '\(parent)' in parents and trashed=false"),
                        .init(name: "fields", value: "files(id,name)")]
        struct R: Decodable { let files: [DriveFile] }
        return try JSONDecoder().decode(R.self, from: try await send(URLRequest(url: c.url!))).files.first?.id
    }

    func download(_ id: String) async throws -> Data {
        try await send(URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?alt=media")!))
    }

    /// Creates (id nil) or replaces a file's content. Returns the file's metadata.
    func upload(_ data: Data, name: String, parent: String, id: String?) async throws -> DriveFile {
        let fields = "fields=id,name,md5Checksum,modifiedTime"
        // Drive takes one-request uploads up to 5 MB; recordings are bigger, so they go up as a resumable upload.
        if data.count > 4_000_000 { return try await resumableUpload(data, name: name, parent: parent, id: id, fields: fields) }
        var req: URLRequest
        if let id {
            req = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(id)?uploadType=media&\(fields)")!)
            req.httpMethod = "PATCH"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
        } else {
            let boundary = "stagecharts-\(UUID().uuidString)"
            req = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&\(fields)")!)
            req.httpMethod = "POST"
            req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
            body += try JSONSerialization.data(withJSONObject: ["name": name, "parents": [parent]])
            body += Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
            body += data
            body += Data("\r\n--\(boundary)--\r\n".utf8)
            req.httpBody = body
        }
        return try JSONDecoder().decode(DriveFile.self, from: try await send(req))
    }

    private func resumableUpload(_ data: Data, name: String, parent: String, id: String?, fields: String) async throws -> DriveFile {
        var start = URLRequest(url: URL(string: id.map { "https://www.googleapis.com/upload/drive/v3/files/\($0)?uploadType=resumable&\(fields)" }
                                        ?? "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&\(fields)")!)
        start.httpMethod = id == nil ? "POST" : "PATCH"
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(data.count), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: id == nil ? ["name": name, "parents": [parent]] : [:])
        guard let location = try await sendForResponse(start).1?.value(forHTTPHeaderField: "Location"),
              let session = URL(string: location) else { throw DriveError.message("Google Drive didn't start the upload.") }
        var put = URLRequest(url: session)
        put.httpMethod = "PUT"
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        put.httpBody = data
        put.timeoutInterval = 600
        return try JSONDecoder().decode(DriveFile.self, from: try await send(put))
    }

    func trash(_ id: String) async throws {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!)
        req.httpMethod = "PATCH"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"trashed":true}"#.utf8)
        _ = try await send(req)
    }
}

// MARK: - Sync engine

/// Two-way sync between the library folder and "Cues Library" (or the older "StageCharts Library") in Google Drive.
/// Each file's MD5 at the last sync is remembered, so we know which side changed.
@MainActor
final class GoogleDriveSync: ObservableObject {
    @Published private(set) var status = "Not syncing"
    @Published private(set) var lastSync: Date?
    @Published private(set) var isSyncing = false
    @Published var lastError: String?

    let auth: GoogleAuth
    private let library: SongLibrary
    private var pending: Task<Void, Never>?
    private var timer: Timer?

    init(auth: GoogleAuth, library: SongLibrary) {
        self.auth = auth
        self.library = library
        library.onLocalChange = { [weak self] in self?.scheduleSync() }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync(after: 0) }
        }
    }

    /// Debounced sync after local edits (and on launch / foreground / timer).
    func scheduleSync(after delay: Double = 3) {
        guard auth.isSignedIn else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    private struct State: Codable {
        var root: String?, songs: String?, pdf: String?, ink: String?, helix: String?, recordings: String?
        var base: [String: String] = [:]     // path → MD5 when last in sync
        var ids: [String: String] = [:]      // path → Drive file id
        /// Recordings are big: their MD5 is remembered with the file's size and date, and only worked out again
        /// when those change.
        var audio: [String: Stamped]? = nil
        struct Stamped: Codable { let stamp: String; let md5: String }
    }

    /// Practice recordings and parts: `Recordings/<file>` and `Recordings/<song>/<part>`.
    private static func isRecording(_ path: String) -> Bool { path.hasPrefix("Recordings/") }

    private static func stamped(_ stamp: String?, _ md5: String?) -> State.Stamped? {
        guard let stamp, let md5 else { return nil }
        return State.Stamped(stamp: stamp, md5: md5)
    }

    private static func stamp(_ url: URL) -> String? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = v.fileSize, let date = v.contentModificationDate else { return nil }
        return "\(size)-\(date.timeIntervalSince1970)"
    }

    private var stateURL: URL { library.base.appendingPathComponent(".google-drive-sync.json") }

    func syncNow() async {
        guard auth.isSignedIn, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let api = DriveAPI(auth: auth)
            var state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))) ?? State()
            status = "Connecting…"
            // Libraries made before the app was called Cues keep their "StageCharts Library" folder.
            let root: String
            if let old = try await api.existingFolder(named: "StageCharts Library", in: "root") { root = old }
            else { root = try await api.folder(named: "Cues Library", in: "root") }
            let songsDir = try await api.folder(named: "Songs", in: root)
            let pdfDir = try await api.folder(named: "PDF", in: songsDir)
            let inkDir = try await api.folder(named: "Ink", in: root)
            let helixDir = try await api.folder(named: "Helix", in: root)
            let recordingsDir = try await api.folder(named: "Recordings", in: root)
            state.root = root; state.songs = songsDir; state.pdf = pdfDir; state.ink = inkDir; state.helix = helixDir
            state.recordings = recordingsDir

            // Remote listing by relative path.
            var remote: [String: DriveFile] = [:]
            for f in try await api.list(in: root) where ["song-settings.json", "setlists.json", RigMIDIMap.fileName, RigProfile.fileName].contains(f.name) { remote[f.name] = f }
            for f in try await api.list(in: songsDir) where f.md5Checksum != nil { remote["Songs/" + f.name] = f }
            for f in try await api.list(in: pdfDir) where f.md5Checksum != nil { remote["Songs/PDF/" + f.name] = f }
            for f in try await api.list(in: inkDir) where f.md5Checksum != nil { remote["Ink/" + f.name] = f }
            for f in try await api.list(in: helixDir) where f.md5Checksum != nil { remote["Helix/" + f.name] = f }
            var songFolders: [String: String] = [:]       // a song's parts folder name → Drive id (for uploads)
            var folderNames: [String: String] = [:]       // every parts folder's id → name: two devices can make
            for f in try await api.list(in: recordingsDir) {   // same-named folders, and none may be skipped, or its
                if f.mimeType == DriveAPI.folderMime {         // files would look deleted
                    folderNames[f.id] = f.name
                    if songFolders[f.name] == nil { songFolders[f.name] = f.id }
                } else if f.md5Checksum != nil { remote["Recordings/" + f.name] = f }
            }
            for f in try await api.list(inAny: Array(folderNames.keys)) where f.md5Checksum != nil {
                if let folder = f.parents?.lazy.compactMap({ folderNames[$0] }).first { remote["Recordings/\(folder)/\(f.name)"] = f }
            }

            // Local listing by relative path.
            let fm = FileManager.default
            var local: [String: URL] = [:]
            for name in ["song-settings.json", "setlists.json", RigMIDIMap.fileName, RigProfile.fileName] {
                let u = library.base.appendingPathComponent(name)
                if fm.fileExists(atPath: u.path) { local[name] = u }
            }
            for (dir, prefix) in [(library.folder, "Songs/"), (library.pdfFolder, "Songs/PDF/"), (library.inkFolder, "Ink/"), (library.helixFolder, "Helix/")] {
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !name.hasPrefix(".") {
                    var isDir: ObjCBool = false
                    let u = dir.appendingPathComponent(name)
                    if fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue { local[prefix + name] = u }
                }
            }
            let recordings = library.base.appendingPathComponent("Recordings", isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: recordings.path)) ?? [] where !name.hasPrefix(".") {
                var isDir: ObjCBool = false
                let u = recordings.appendingPathComponent(name)
                guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
                if !isDir.boolValue { local["Recordings/" + name] = u; continue }
                for part in (try? fm.contentsOfDirectory(atPath: u.path)) ?? [] where !part.hasPrefix(".") {
                    var partIsDir: ObjCBool = false
                    let p = u.appendingPathComponent(part)
                    if fm.fileExists(atPath: p.path, isDirectory: &partIsDir), !partIsDir.boolValue { local["Recordings/\(name)/\(part)"] = p }
                }
            }

            func parent(_ path: String) async throws -> String {
                if Self.isRecording(path) {
                    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                    guard parts.count == 3 else { return recordingsDir }
                    if let id = songFolders[parts[1]] { return id }
                    let id = try await api.folder(named: parts[1], in: recordingsDir)
                    songFolders[parts[1]] = id
                    return id
                }
                return path.hasPrefix("Songs/PDF/") ? pdfDir : path.hasPrefix("Songs/") ? songsDir : path.hasPrefix("Ink/") ? inkDir : path.hasPrefix("Helix/") ? helixDir : root
            }
            var audio = state.audio ?? [:]
            func localURL(_ path: String) -> URL { library.base.appendingPathComponent(path) }

            let paths = Set(remote.keys).union(local.keys)
            var done = 0, changedLocally = false
            // Another device's changes are about to come in: back up first (at most every half hour).
            var backedUp = false
            func beforeLocalChange() {
                guard !backedUp else { return }
                backedUp = true
                LibraryBackups.shared.backUpIfOlder(than: 1800, reason: "Before bringing in changes from your other devices")
            }
            for path in paths.sorted() {
                done += 1
                if done % 10 == 0 { status = "Syncing \(done)/\(paths.count)…" }
                let isAudio = Self.isRecording(path)
                // Recordings: the MD5 from the last look if the file hasn't changed since, so it isn't re-read.
                var lData: Data?
                let L: String?
                if isAudio, let u = local[path], let stamp = Self.stamp(u), let known = audio[path], known.stamp == stamp {
                    L = known.md5
                } else {
                    lData = local[path].flatMap { SongLibrary.coordinatedData($0) }
                    L = lData.map(Self.md5)
                    if isAudio { audio[path] = Self.stamped(local[path].flatMap(Self.stamp), L) }
                }
                func localData() -> Data? { lData ?? local[path].flatMap { SongLibrary.coordinatedData($0) } }
                func remember(_ path: String) {
                    if isAudio { audio[path] = Self.stamped(Self.stamp(localURL(path)), state.base[path]) }
                }
                let R = remote[path]?.md5Checksum, B = state.base[path]
                if L == R { if let L { state.base[path] = L; state.ids[path] = remote[path]?.id } else { state.base[path] = nil }; continue }

                if R == B {                                         // only local changed
                    if let data = localData() {
                        let f = try await api.upload(data, name: (path as NSString).lastPathComponent, parent: try await parent(path), id: remote[path]?.id)
                        state.ids[path] = f.id; state.base[path] = f.md5Checksum ?? L
                    } else if let id = remote[path]?.id {
                        try await api.trash(id); state.base[path] = nil; state.ids[path] = nil; audio[path] = nil
                    }
                } else if L == B {                                  // only remote changed
                    if let r = remote[path] {
                        let data = try await api.download(r.id)
                        try fm.createDirectory(at: localURL(path).deletingLastPathComponent(), withIntermediateDirectories: true)
                        if !isAudio { beforeLocalChange() }
                        SongLibrary.coordinatedWrite(data, to: localURL(path))
                        state.base[path] = r.md5Checksum; state.ids[path] = r.id; changedLocally = true
                        remember(path)
                    } else {
                        if !isAudio { beforeLocalChange() }
                        try? fm.removeItem(at: localURL(path)); state.base[path] = nil; changedLocally = true; audio[path] = nil
                    }
                } else if isAudio {                                 // both changed: the newer recording wins
                    let remoteNewer = Self.isRemoteNewer(remote[path], than: local[path])
                    if let r = remote[path], remoteNewer || local[path] == nil {
                        let data = try await api.download(r.id)
                        try fm.createDirectory(at: localURL(path).deletingLastPathComponent(), withIntermediateDirectories: true)
                        if !isAudio { beforeLocalChange() }
                        SongLibrary.coordinatedWrite(data, to: localURL(path))
                        state.base[path] = r.md5Checksum; state.ids[path] = r.id; changedLocally = true
                        remember(path)
                    } else if let data = localData() {
                        let f = try await api.upload(data, name: (path as NSString).lastPathComponent, parent: try await parent(path), id: remote[path]?.id)
                        state.ids[path] = f.id; state.base[path] = f.md5Checksum ?? L
                    }
                } else {                                            // both changed (or first sync)
                    let lData = localData()
                    var rData: Data?
                    if let r = remote[path] { rData = try await api.download(r.id) }
                    let merged = Self.merge(path: path, local: lData, remote: rData,
                                            remoteNewer: Self.isRemoteNewer(remote[path], than: local[path]))
                    if merged != lData {
                        beforeLocalChange()
                        try fm.createDirectory(at: localURL(path).deletingLastPathComponent(), withIntermediateDirectories: true)
                        SongLibrary.coordinatedWrite(merged, to: localURL(path)); changedLocally = true
                    }
                    if merged != rData {
                        let f = try await api.upload(merged, name: (path as NSString).lastPathComponent, parent: try await parent(path), id: remote[path]?.id)
                        state.ids[path] = f.id; state.base[path] = f.md5Checksum ?? Self.md5(merged)
                    } else {
                        state.base[path] = Self.md5(merged); state.ids[path] = remote[path]?.id
                    }
                }
            }
            state.audio = audio.filter { local[$0.key] != nil || remote[$0.key] != nil }
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            if changedLocally { library.reloadAll(); RigStore.shared.reload() }
            lastSync = Date(); lastError = nil
            status = "Synced \(local.count > remote.count ? local.count : remote.count) files"
        } catch {
            lastError = error.localizedDescription
            status = "Sync failed"
        }
    }

    // MARK: Helpers

    static func md5(_ d: Data) -> String { Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    private static func isRemoteNewer(_ r: DriveFile?, than l: URL?) -> Bool {
        guard let r, let t = r.modifiedTime, let rDate = ISO8601DateFormatter.withFraction.date(from: t) else { return false }
        guard let l, let lDate = (try? l.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return true }
        return rDate > lDate
    }

    /// Both sides changed: JSON files are merged entry by entry (newer side wins per entry);
    /// songs/documents: the newer file wins (a deleted side never deletes an edited one).
    static func merge(path: String, local: Data?, remote: Data?, remoteNewer: Bool) -> Data {
        guard let local else { return remote ?? Data() }
        guard let remote else { return local }
        if path == "song-settings.json",
           let l = try? JSONSerialization.jsonObject(with: local) as? [String: Any],
           let r = try? JSONSerialization.jsonObject(with: remote) as? [String: Any] {
            let m = remoteNewer ? l.merging(r) { _, b in b } : r.merging(l) { _, b in b }
            return (try? JSONSerialization.data(withJSONObject: m)) ?? local
        }
        if path == "setlists.json",
           let l = try? JSONSerialization.jsonObject(with: local) as? [[String: Any]],
           let r = try? JSONSerialization.jsonObject(with: remote) as? [[String: Any]] {
            var byID: [String: [String: Any]] = [:]
            for s in (remoteNewer ? l + r : r + l) { if let id = s["id"] as? String { byID[id] = s } }
            let sorted = byID.values.sorted { ($0["date"] as? String ?? "") > ($1["date"] as? String ?? "") }
            return (try? JSONSerialization.data(withJSONObject: sorted, options: [.prettyPrinted])) ?? local
        }
        if path == RigProfile.fileName,
           let l = try? JSONDecoder().decode(RigProfile.self, from: local),
           let r = try? JSONDecoder().decode(RigProfile.self, from: remote) {
            // A device that just installed StageCharts writes a blank rig before its first sync; being newer,
            // it used to replace the real one. A rig with devices or rules always beats a blank one.
            let lBlank = l.devices.isEmpty && l.rules.isEmpty && l.customDevices.isEmpty
            let rBlank = r.devices.isEmpty && r.rules.isEmpty && r.customDevices.isEmpty
            if lBlank != rBlank { return lBlank ? remote : local }
        }
        return remoteNewer ? remote : local
    }
}

private extension ISO8601DateFormatter {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
}
