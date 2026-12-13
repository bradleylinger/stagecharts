import SwiftUI
import AuthenticationServices
import ClerkKit
import ClerkKitUI

// Settings → Account: an optional account on the StageCharts website (sign-in through Clerk). Everything in the app
// works signed out and offline; signing in adds the band's web view, teams and a plan that follows you between
// devices. The website (web/) answers /api/v1/me with the account, plan and teams; the app keeps the last answer so
// a leader offline still sees what they have.

/// What the website says about the signed-in person. Decoded leniently: the site adds fields, never renames them.
struct AccountInfo: Codable, Equatable {
    struct User: Codable, Equatable {
        var id: String
        var email: String?
        var name: String?
    }
    struct Plan: Codable, Equatable {
        var name: String          // "leader" | "band"
        var source: String?       // "beta" | "free" | later "apple", "web"…
    }
    struct Team: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var role: String          // "leader" | "band" | "production"
        /// What the website lets this person do on the team (nil from an older answer: go by the role).
        var can: Can?
        struct Can: Codable, Equatable { var sendSets: Bool?; var manage: Bool? }

        /// Offered Send to band for it. The website checks again and says why if not.
        var sends: Bool { can?.sendSets ?? (role == "leader") }
    }
    var user: User
    var plan: Plan?
    var teams: [Team]?
    /// When the app last heard this from the website (set by the app, not the site).
    var checked: Date?

    var planTitle: String? {
        guard let plan else { return nil }
        let name = plan.name.prefix(1).uppercased() + plan.name.dropFirst()
        switch plan.source {
        case "beta": return "\(name), free during the beta"
        case "free": return "\(name) (free)"
        default: return name
        }
    }
}

extension AccountInfo.Team {
    var roleTitle: String {
        switch role {
        case "leader": return "Leader"
        case "band": return "Band"
        case "production": return "Production"
        default: return role.capitalized
        }
    }
}

struct AccountError: LocalizedError {
    var message: String
    var status: Int? = nil     // the website's HTTP status, when it answered
    var errorDescription: String? { message }
}

@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()
    /// Posted after the website answered /me (the app came back to the front, or someone checked again).
    static let didRefresh = Notification.Name("AccountStore.didRefresh")

    /// The last /me answer, kept for offline use. nil = signed out (or never checked).
    @Published private(set) var info: AccountInfo?
    @Published private(set) var working = false
    @Published var problem: String?
    /// An invite code from a link opened in the app (https://www.usecues.app/join/…), waiting to be shown.
    @Published var pendingInvite: PendingInvite?
    struct PendingInvite: Identifiable { let id: String }

    private static let infoKey = "accountInfo"
    private var started = false

    private init() {
        info = UserDefaults.standard.data(forKey: Self.infoKey).flatMap { try? JSONDecoder().decode(AccountInfo.self, from: $0) }
    }

    // MARK: Set-up

    /// The Clerk publishable key from Info.plist (`StageChartsClerkKey`). DEBUG: `-clerkKey pk_test_…`.
    static var clerkKey: String? {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-clerkKey"), i + 1 < a.count { return valid(a[i + 1]) }
        #endif
        return valid(Bundle.main.object(forInfoDictionaryKey: "StageChartsClerkKey") as? String)
    }

    /// Clerk asserts on a malformed key, so only well-formed ones (pk_test_/pk_live_ + base64 of "host$") get through.
    private static func valid(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines),
              let range = key.range(of: #"^pk_(test|live)_"#, options: .regularExpression) else { return nil }
        var b64 = String(key[range.upperBound...])
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let host = String(data: data, encoding: .utf8),
              host.hasSuffix("$"), host.dropLast().contains("."),
              !host.dropLast().contains(where: { "$/?#@:% ".contains($0) }) else { return nil }
        return key
    }

    #if DEBUG
    /// Testing without Clerk: `-accountTestToken <anything>` acts signed in and sends that as the Bearer token
    /// (against a stand-in site given with -feedbackServer).
    private static var testToken: String? {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-accountTestToken"), i + 1 < a.count { return a[i + 1] }
        return nil
    }
    #endif

    /// Accounts work in this build: the website's address and a Clerk key are both set.
    var available: Bool {
        #if DEBUG
        if Self.testToken != nil { return Feedback.serviceURL != nil }
        #endif
        return Feedback.serviceURL != nil && Self.clerkKey != nil
    }

    /// Clerk is configured and usable (never touch `Clerk.shared` before this is true).
    private var clerkReady: Bool { started && Self.clerkKey != nil }

    /// Configures Clerk once at launch, when accounts are set up.
    func start() {
        guard !started, Feedback.serviceURL != nil, let key = Self.clerkKey else { return }
        #if DEBUG
        if Self.testToken != nil { return }
        #endif
        Clerk.configure(publishableKey: key)
        started = true
    }

    /// The Clerk instance, for the sign-in view (nil when accounts aren't set up).
    var clerk: Clerk? { clerkReady ? Clerk.shared : nil }

    /// Signed in, as far as this device knows. Offline, Clerk's stored session (or the cached answer) counts.
    var signedIn: Bool {
        #if DEBUG
        if Self.testToken != nil { return true }
        #endif
        guard clerkReady else { return false }
        let clerk = Clerk.shared
        if clerk.user != nil { return true }
        return !clerk.isLoaded && info != nil
    }

    /// The person's name or email from Clerk, before the website has answered.
    var clerkName: String? {
        guard clerkReady, let u = Clerk.shared.user else { return nil }
        let full = [u.firstName, u.lastName].compactMap { $0 }.joined(separator: " ")
        return full.isEmpty ? u.primaryEmailAddress?.emailAddress : full
    }

    // MARK: Talking to the website

    /// A fresh session token (Clerk's last about a minute; never kept).
    private func token() async throws -> String {
        #if DEBUG
        if let t = Self.testToken { return t }
        #endif
        guard clerkReady else { throw AccountError(message: "Accounts aren't set up in this build.") }
        guard let t = try await Clerk.shared.auth.getToken() else { throw AccountError(message: "Sign in first.") }
        return t
    }

    /// Calls the website's /api/v1 with the account's token. The site's "error" text is shown as it is.
    func call(_ method: String, _ path: String, json: Data? = nil) async throws -> Data {
        try await call(method, path, body: json, type: json == nil ? nil : "application/json")
    }

    /// The same with any body: `type` is its Content-Type, `encoding` its Content-Encoding ("deflate").
    func call(_ method: String, _ path: String, body: Data?, type: String?, encoding: String? = nil,
              timeout: TimeInterval = 30) async throws -> Data {
        guard let base = Feedback.serviceURL else { throw AccountError(message: "Accounts aren't set up in this build.") }
        var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            if let type { req.setValue(type, forHTTPHeaderField: "Content-Type") }
            if let encoding { req.setValue(encoding, forHTTPHeaderField: "Content-Encoding") }
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch { throw AccountError(message: "Couldn't reach the website. Check the internet connection and try again.") }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let why = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw AccountError(message: why ?? "The website answered \(code). Try again later.", status: code)
        }
        return data
    }

    /// Asks the website for the account, plan and teams, and keeps the answer.
    func refresh() async {
        guard available, !working else { return }
        #if DEBUG
        let test = Self.testToken != nil
        #else
        let test = false
        #endif
        if !test {
            guard clerkReady else { return }
            if Clerk.shared.isLoaded, Clerk.shared.user == nil { save(nil); return }   // signed out elsewhere
            guard Clerk.shared.user != nil else { return }                              // still loading or offline
        }
        working = true
        defer { working = false }
        do {
            var me = try JSONDecoder().decode(AccountInfo.self, from: try await call("GET", "api/v1/me"))
            me.checked = Date()
            save(me)
            problem = nil
            NotificationCenter.default.post(name: Self.didRefresh, object: nil)
        } catch let e as AccountError where e.status == 401 {
            // The website no longer accepts this sign-in (the account was deleted or signed out elsewhere).
            if clerkReady { try? await Clerk.shared.auth.signOut() }
            save(nil)
            problem = "Your sign-in has ended. Sign in again to keep using your account."
        } catch {
            problem = error.localizedDescription      // keep the cached answer: offline still has the plan
        }
    }

    func signOut() async {
        working = true
        defer { working = false }
        if clerkReady { try? await Clerk.shared.auth.signOut() }
        save(nil)
        problem = nil
    }

    /// Deletes the account on the website (and with it the Clerk sign-in), then signs out here.
    /// The library, sets and rig on this device stay.
    func deleteAccount() async -> Bool {
        working = true
        defer { working = false }
        do {
            // Apple requires an account made with Sign in with Apple to give up its Apple sign-in when it's deleted:
            // a fresh authorization code lets the website revoke it.
            // The Mac can't ask Apple here (the built-in Apple sign-in is for App Store apps), so it deletes without the code.
            var body: Data?
            if usesApple, AppleAuthorizationCode.available {
                guard let code = try await AppleAuthorizationCode.get() else {
                    problem = "Your account uses Sign in with Apple, so Apple needs to confirm before it's deleted. Try again and continue with Apple."
                    return false
                }
                body = try JSONSerialization.data(withJSONObject: ["appleAuthorizationCode": code])
            }
            _ = try await call("DELETE", "api/v1/me", json: body)
        } catch {
            problem = error.localizedDescription
            return false
        }
        if clerkReady { try? await Clerk.shared.auth.signOut() }
        save(nil)
        problem = nil
        return true
    }

    /// Signed in with Apple (Clerk lists it as a linked account).
    var usesApple: Bool {
        guard clerkReady, let user = Clerk.shared.user else { return false }
        return user.externalAccounts.contains { $0.provider.lowercased().contains("apple") }
    }

    #if DEBUG
    /// `-accountTest`: checks /me, deletes the account, and writes what happened to Documents/account-test.txt.
    func selfTest() async {
        var log: [String] = []
        await refresh()
        log.append("me: \(info.map { "\($0.user.id) \($0.plan?.name ?? "-") teams \($0.teams?.count ?? -1)" } ?? "nil") problem: \(problem ?? "-")")
        let deleted = await deleteAccount()
        log.append("delete: \(deleted) info: \(info == nil ? "cleared" : "kept") problem: \(problem ?? "-")")
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("account-test.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif

    private func save(_ new: AccountInfo?) {
        info = new
        if let new, let data = try? JSONEncoder().encode(new) { UserDefaults.standard.set(data, forKey: Self.infoKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.infoKey) }
    }
}

// MARK: - Settings → Account

struct AccountSections: View {
    @ObservedObject private var store = AccountStore.shared
    @State private var signingIn = false
    @State private var confirmingDelete = false
    @State private var confirmingSignOut = false

    var body: some View {
        if !store.available {
            Section {
                Label("Accounts aren't open yet", systemImage: "person.crop.circle.badge.clock")
            } footer: {
                Text("Everything in Cues works without an account. Accounts will let you send sets to your band's web page and keep your plan on every device.")
            }
        } else if store.signedIn {
            signedIn
        } else {
            signedOut
        }
    }

    // MARK: Signed out

    private var signedOut: some View {
        Section {
            Button {
                signingIn = true
            } label: {
                Label("Sign in or create an account", systemImage: "person.crop.circle.badge.plus")
            }
            .sheet(isPresented: $signingIn, onDismiss: { Task { await store.refresh() } }) {
                if let clerk = store.clerk {
                    SignInSheet(clerk: clerk) { signingIn = false }
                }
            }
        } header: {
            Text("Account")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let problem = store.problem { Text(problem).foregroundStyle(.red) }
                Text("An account is optional. Every chart, set and piece of stage gear works signed out and offline. Signing in lets you send sets to your band's web page, join your team and keep your plan on every device. Sign in with Apple or with a code sent to your email: there's no password. This account is separate from Google Drive library sync and Planning Center.")
            }
        }
    }

    // MARK: Signed in

    @ViewBuilder private var signedIn: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.info?.user.name ?? store.clerkName ?? store.info?.user.email ?? "Signed in").font(.headline)
                    if let email = store.info?.user.email, email != (store.info?.user.name ?? store.clerkName) {
                        Text(email).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if store.working { ProgressView() }
            }
            .task { await store.refresh() }      // on a row: a Section would hand it to every row
            if let plan = store.info?.planTitle {
                LabeledContent("Plan", value: plan)
            }
        } header: {
            Text("Account")
        } footer: {
            if let problem = store.problem {
                Text(problem).foregroundStyle(.red)
            } else if let checked = store.info?.checked {
                Text("Checked \(checked.formatted(.relative(presentation: .named))).")
            }
        }

        TeamsSection()

        Section {
            Button("Check again") { Task { await store.refresh() } }
                .disabled(store.working)
            Button("Sign out") { confirmingSignOut = true }
                .disabled(store.working)
                .confirmationDialog("Sign out on this device?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                    Button("Sign out") { Task { await store.signOut() } }
                } message: {
                    Text("Your charts, sets and rig stay on this device.")
                }
            Button("Delete account…", role: .destructive) { confirmingDelete = true }
                .disabled(store.working)
                .confirmationDialog("Delete your account?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete account", role: .destructive) { Task { _ = await store.deleteAccount() } }
                } message: {
                    Text("This deletes your account everywhere, and any team you lead on your own along with the sets sent to it. Your charts, sets and rig on this device stay. This can't be undone.")
                }
        } footer: {
            Text("Deleting your account signs you out on every device.")
        }
    }
}

/// Clerk's sign-in, or a note when Clerk can't load its settings (offline, or the service refused): without them
/// its view is an empty box.
struct SignInSheet: View {
    let clerk: Clerk
    let done: () -> Void
    @State private var waitedLong = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
    }

    @ViewBuilder private var content: some View {
        if clerk.isLoaded {
            #if os(macOS)
            MacSignInView(clerk: clerk) { done() }      // see MacSignIn.swift: Apple's sign-in opens in the browser
            #else
            AuthView { done() }
                .environment(clerk)
            #endif
        } else {
            VStack(spacing: 16) {
                if waitedLong {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Couldn't reach sign-in").font(.headline)
                    Text("Check the internet connection and try again later. Everything else in Cues works without an account.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
                } else {
                    ProgressView()
                    Text("Connecting…").foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
            .frame(width: 400, height: 300)
            #endif
            .task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                waitedLong = true
            }
        }
    }
}

/// Asks Apple for a one-time authorization code for the signed-in Apple ID (to revoke it when the account goes).
/// Nil when the person cancels.
@MainActor
private final class AppleAuthorizationCode: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<String?, Error>?

    /// iPhone and iPad only: Developer ID Mac apps can't use the built-in Sign in with Apple.
    static var available: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    static func get() async throws -> String? {
        let helper = AppleAuthorizationCode()
        return try await withCheckedThrowingContinuation { c in
            helper.continuation = c
            let controller = ASAuthorizationController(authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()])
            controller.delegate = helper
            controller.presentationContextProvider = helper
            objc_setAssociatedObject(controller, "helper", helper, .OBJC_ASSOCIATION_RETAIN)   // lives until it answers
            controller.performRequests()
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let code = (authorization.credential as? ASAuthorizationAppleIDCredential)?.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        MainActor.assumeIsolated { continuation?.resume(returning: code); continuation = nil }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated {
            if (error as? ASAuthorizationError)?.code == .canceled { continuation?.resume(returning: nil) }
            else { continuation?.resume(throwing: AccountError(message: "Apple couldn't confirm it's you: \(error.localizedDescription)")) }
            continuation = nil
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(iOS)
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
            #else
            NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }
}
