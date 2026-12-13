#if os(macOS)
import SwiftUI
import ClerkKit
import AuthenticationServices

/// The Mac's own sign-in. Clerk's ready-made screen always uses the built-in Sign in with Apple, which Apple only
/// allows in Mac App Store apps; Cues for Mac comes from GitHub, so here Apple's sign-in opens in the browser
/// instead, the way it does on a website. Email codes work the same as everywhere else.
struct MacSignInView: View {
    let clerk: Clerk
    let done: () -> Void

    @State private var email = ""
    @State private var code = ""
    @State private var codeSentTo: String?
    @State private var signIn: SignIn?
    @State private var signUp: SignUp?
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    private enum Field { case email, code }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "person.crop.circle").font(.system(size: 40)).foregroundStyle(.tint)
            Text(codeSentTo == nil ? "Sign in to Cues" : "Check your email").font(.title2.weight(.semibold))
            Group { if let sentTo = codeSentTo { codeStep(sentTo) } else { startStep } }.disabled(busy)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if codeSentTo != nil {
                    Button("Use a different email") { codeSentTo = nil; code = ""; signIn = nil; signUp = nil; problem = nil }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(width: 400)
        .onAppear { focus = .email }
    }

    @ViewBuilder private var startStep: some View {
        Button { Task { await apple() } } label: {
            Label("Continue with Apple", systemImage: "apple.logo")
                .font(.body.weight(.medium)).frame(maxWidth: .infinity).padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent).tint(.black).controlSize(.large)
        Text("Opens Apple's sign-in in your browser.").font(.caption).foregroundStyle(.secondary)

        HStack { VStack { Divider() }; Text("or").font(.caption).foregroundStyle(.secondary); VStack { Divider() } }

        TextField("Email", text: $email)
            .textFieldStyle(.roundedBorder).textContentType(.emailAddress).focused($focus, equals: .email)
            .onSubmit { Task { await sendCode() } }
        Button { Task { await sendCode() } } label: {
            HStack { if busy { ProgressView().controlSize(.small) }; Text("Email me a code") }.frame(maxWidth: .infinity)
        }
        .controlSize(.large).keyboardShortcut(.defaultAction)
        .disabled(!email.contains("@"))
        Text("There's no password: we email you a code each time you sign in.").font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func codeStep(_ sentTo: String) -> some View {
        Text("Enter the code sent to \(sentTo).").foregroundStyle(.secondary).multilineTextAlignment(.center)
        TextField("Code", text: $code)
            .textFieldStyle(.roundedBorder).textContentType(.oneTimeCode).font(.title3.monospacedDigit())
            .multilineTextAlignment(.center).focused($focus, equals: .code)
            .onSubmit { Task { await verify() } }
            .onAppear { focus = .code }
        Button { Task { await verify() } } label: {
            HStack { if busy { ProgressView().controlSize(.small) }; Text("Continue") }.frame(maxWidth: .infinity)
        }
        .controlSize(.large).keyboardShortcut(.defaultAction)
        .disabled(code.trimmingCharacters(in: .whitespaces).count < 6)
        Button("Send a new code") { Task { await sendCode(again: true) } }.buttonStyle(.link).font(.callout)
    }

    // MARK: Steps

    private func apple() async {
        busy = true; problem = nil
        defer { busy = false }
        do {
            let result = try await clerk.auth.signInWithOAuth(provider: .apple)
            if finished(result) { done() } else {
                problem = "Apple sign-in didn't finish. Try again, or use an email code."
            }
        } catch {
            if !Self.cancelled(error) { problem = Self.message(error, doing: "sign in with Apple") }
        }
    }

    private func sendCode(again: Bool = false) async {
        let address = (again ? codeSentTo ?? email : email).trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@") else { return }
        busy = true; problem = nil
        defer { busy = false }
        do {
            if again, let signUp {
                self.signUp = try await signUp.sendEmailCode()
            } else {
                do {
                    signIn = try await clerk.auth.signInWithEmailCode(emailAddress: address)
                    signUp = nil
                } catch let e as ClerkAPIError where e.code == "form_identifier_not_found" {
                    // No account yet: the same code makes one.
                    signUp = try await clerk.auth.signUp(emailAddress: address).sendEmailCode()
                    signIn = nil
                }
            }
            codeSentTo = address
            code = ""
        } catch {
            problem = Self.message(error, doing: "send a code")
        }
    }

    private func verify() async {
        let entered = code.filter(\.isNumber)
        guard !entered.isEmpty else { return }
        busy = true; problem = nil
        defer { busy = false }
        do {
            if let signUp {
                let s = try await signUp.verifyEmailCode(entered)
                self.signUp = s
                if s.status == .complete || clerk.session != nil { done(); return }
            } else if let signIn {
                let s = try await signIn.verifyCode(entered)
                self.signIn = s
                if s.status == .complete || clerk.session != nil { done(); return }
            }
            problem = "That didn't finish signing in. Send a new code and try again."
        } catch {
            problem = Self.message(error, doing: "check the code")
        }
    }

    private func finished(_ result: TransferFlowResult) -> Bool {
        if clerk.session != nil { return true }
        switch result {
        case .signIn(let s): return s.status == .complete
        case .signUp(let s): return s.status == .complete
        }
    }

    private static func cancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if case ASWebAuthenticationSessionError.canceledLogin = error { return true }
        return false
    }

    private static func message(_ error: Error, doing what: String) -> String {
        if let e = error as? ClerkAPIError { return e.longMessage ?? e.message ?? "Couldn't \(what)." }
        return "Couldn't \(what): \(error.localizedDescription)"
    }
}
#endif
