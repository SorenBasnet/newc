import AppKit
import AuthenticationServices

/// Runs its closure at most once (the session's completion handler and a failed start() could both resume).
private final class ResumeOnce {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

/// Generic OAuth 2.0 authorization code + PKCE sign-in in an ephemeral browser session.
/// Only used by Custom providers whose OAuth details the user typed in. Tokens are returned to
/// the caller, which stores them in `AICredentialStore`.
@MainActor
final class OAuthSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private weak var anchor: NSWindow?

    func signIn(config: OAuthConfig, presenting window: NSWindow?) async throws -> OAuthTokens {
        guard config.isComplete, let authURL = URL(string: config.authorizeURL) else {
            throw AIError.notConfigured("Fill in the authorize URL, token URL, client ID and callback scheme first.")
        }
        try AIEndpointPolicy.checkHTTPS(authURL)
        guard let tokenURL = URL(string: config.tokenURL) else { throw AIError.notConfigured("The token URL is not valid.") }
        try AIEndpointPolicy.checkHTTPS(tokenURL)

        let verifier = PKCE.makeVerifier()
        let state = PKCE.makeState()
        guard var comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false) else {
            throw AIError.notConfigured("The authorize URL is not valid.")
        }
        var items = comps.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if !config.scopes.isEmpty { items.append(URLQueryItem(name: "scope", value: config.scopes.joined(separator: " "))) }
        comps.queryItems = items
        guard let url = comps.url else { throw AIError.notConfigured("The authorize URL is not valid.") }

        anchor = window
        let once = ResumeOnce()
        defer { session = nil }  // also on throw, so a cancelled/failed session isn't kept alive
        let callback: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                let s = ASWebAuthenticationSession(url: url, callbackURLScheme: config.callbackScheme) { url, error in
                    once.run {
                        if let url { cont.resume(returning: url); return }
                        if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                            cont.resume(throwing: AIError.cancelled)
                        } else {
                            cont.resume(throwing: AIError.network("Sign-in failed: \(error?.localizedDescription ?? "unknown error")"))
                        }
                    }
                }
                s.prefersEphemeralWebBrowserSession = true
                s.presentationContextProvider = self
                session = s
                if Task.isCancelled || !s.start() {
                    once.run { cont.resume(throwing: Task.isCancelled ? AIError.cancelled : AIError.network("Could not start the sign-in window.")) }
                    s.cancel()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.session?.cancel() }
        }

        let q = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { q.first { $0.name == n }?.value }
        if let err = value("error") {
            throw AIError.network("Sign-in was refused: \(AIError.redact(value("error_description") ?? err, secrets: []))")
        }
        guard value("state") == state else { throw AIError.invalidResponse("sign-in state did not match; the attempt was discarded") }
        guard let code = value("code"), !code.isEmpty else { throw AIError.invalidResponse("no authorization code") }
        return try await OAuthTokenEndpoint.exchange(config: config, code: code, verifier: verifier)
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { anchor ?? NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
    }
}
