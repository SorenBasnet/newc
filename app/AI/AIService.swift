import Foundation
import CryptoKit
import Security

/// PKCE (RFC 7636, S256) helpers.
enum PKCE {
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomBytes(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        if SecRandomCopyBytes(kSecRandomDefault, n, &b) != errSecSuccess {
            for i in b.indices { b[i] = UInt8.random(in: 0...255) }
        }
        return Data(b)
    }

    static func makeVerifier() -> String { base64URL(randomBytes(32)) }
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
    static func makeState() -> String { base64URL(randomBytes(16)) }
}

/// Token endpoint calls (code exchange and refresh). Foundation only.
enum OAuthTokenEndpoint {
    static func exchange(config: OAuthConfig, code: String, verifier: String,
                         http: AIHTTP = .shared) async throws -> OAuthTokens {
        try await post(config: config, previous: nil, secrets: [code, verifier], form: [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", config.redirectURI),
            ("client_id", config.clientID), ("code_verifier", verifier),
        ], http: http)
    }

    static func refresh(config: OAuthConfig, tokens: OAuthTokens, http: AIHTTP = .shared) async throws -> OAuthTokens {
        guard let rt = tokens.refreshToken else { throw AIError.missingCredential }
        return try await post(config: config, previous: tokens, secrets: [rt, tokens.accessToken], form: [
            ("grant_type", "refresh_token"), ("refresh_token", rt), ("client_id", config.clientID),
        ], http: http)
    }

    private static func formEncode(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let s = pairs.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
        return Data(s.utf8)
    }

    private static func post(config: OAuthConfig, previous: OAuthTokens?, secrets: [String],
                             form: [(String, String)], http: AIHTTP) async throws -> OAuthTokens {
        guard let url = URL(string: config.tokenURL) else { throw AIError.notConfigured("The token URL is not valid.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        req.setValue("application/json", forHTTPHeaderField: "accept")
        req.httpBody = formEncode(form)
        let (data, resp) = try await http.data(for: req, httpsOnly: true)
        guard (200..<300).contains(resp.statusCode) else {
            throw AIError.http(status: resp.statusCode, message: AIClientSupport.errorMessage(data, secrets: secrets))
        }
        guard let o = AIClientSupport.jsonObject(data), let access = o["access_token"] as? String, !access.isEmpty else {
            throw AIError.invalidResponse("no access token")
        }
        let refresh = (o["refresh_token"] as? String) ?? previous?.refreshToken
        let seconds = (o["expires_in"] as? NSNumber)?.doubleValue ?? (o["expires_in"] as? String).flatMap(Double.init)
        let expiry = seconds.map { Date().addingTimeInterval($0) }
        return OAuthTokens(accessToken: access, refreshToken: refresh, expiresAt: expiry)
    }
}

struct AIConnectionResult {
    var modelCount: Int
    var modelFound: Bool
    var summary: String
}

struct AITestMessageResult {
    var text: String
    var inputTokens: Int?
    var outputTokens: Int?
    var summary: String
}

/// Builds clients for configured providers. Nothing here runs unless the user presses a button.
final class AIService {
    static let shared = AIService(store: .shared, credentials: .shared)

    let store: AIProviderStore
    let credentials: AICredentialStore
    private let http: AIHTTP

    init(store: AIProviderStore, credentials: AICredentialStore, http: AIHTTP = .shared) {
        self.store = store; self.credentials = credentials; self.http = http
    }

    var activeProvider: AIProviderConfig? { store.activeProvider }

    func credential(for p: AIProviderConfig) async throws -> AICredential {
        switch p.auth {
        case .none:
            return .none
        case .apiKey:
            guard let k = try credentials.apiKey(for: p.id), !k.isEmpty else { throw AIError.missingCredential }
            return .apiKey(k)
        case .oauth(let cfg):
            return .bearer(try await validAccessToken(for: p.id, config: cfg))
        }
    }

    /// A valid access token, refreshed first when it expires within 60 s.
    func validAccessToken(for id: UUID, config: OAuthConfig) async throws -> String {
        guard var tokens = try credentials.tokens(for: id) else { throw AIError.missingCredential }
        if tokens.expires(within: 60) {
            tokens = try await OAuthTokenEndpoint.refresh(config: config, tokens: tokens, http: http)
            try credentials.saveTokens(tokens, for: id)
        }
        return tokens.accessToken
    }

    func client(for p: AIProviderConfig) async throws -> AIClient {
        guard !p.baseURL.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AIError.notConfigured("Enter an endpoint URL.")
        }
        _ = try AIEndpointPolicy.parse(p.baseURL)
        let cred = try await credential(for: p)
        switch p.kind {
        case .anthropic: return AnthropicClient(baseURL: p.baseURL, model: p.model, credential: cred, http: http)
        case .openAICompatible: return OpenAICompatibleClient(baseURL: p.baseURL, model: p.model, credential: cred, http: http)
        }
    }

    /// Runs `op` with a client; on a 401 with OAuth, refreshes the token once and retries.
    private func perform<T>(_ p: AIProviderConfig, _ op: (AIClient) async throws -> T) async throws -> T {
        let c = try await client(for: p)
        do { return try await op(c) } catch let AIError.http(status, message) {
            guard status == 401, case .oauth(let cfg) = p.auth,
                  let tokens = try credentials.tokens(for: p.id), tokens.refreshToken != nil else {
                throw AIError.http(status: status, message: message)
            }
            try credentials.saveTokens(try await OAuthTokenEndpoint.refresh(config: cfg, tokens: tokens, http: http), for: p.id)
            return try await op(try await client(for: p))
        }
    }

    func listModels(_ p: AIProviderConfig) async throws -> [String] {
        try await perform(p) { try await $0.listModels() }.sorted()
    }

    func testConnection(_ p: AIProviderConfig) async throws -> AIConnectionResult {
        let models = try await listModels(p)
        let found = !p.model.isEmpty && models.contains(p.model)
        let noun = models.count == 1 ? "model" : "models"
        var s = "Connected. \(models.count) \(noun) available."
        if p.model.isEmpty { s += " No model chosen yet." }
        else if !found { s += " Warning: Model not found on server (\(p.model))." }
        else { s += " Model \(p.model) is available." }
        return AIConnectionResult(modelCount: models.count, modelFound: found, summary: s)
    }

    func sendTestMessage(_ p: AIProviderConfig) async throws -> AITestMessageResult {
        let r = AICompletionRequest(system: "You are a connection test.",
                                    userText: "Reply with the single word: OK",
                                    maxTokens: 1024,
                                    effort: p.kind == .anthropic ? "low" : nil)
        let out = try await perform(p) { try await $0.complete(r) }
        var text = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 200 { text = String(text.prefix(200)) }
        var s = "Reply: \(text.isEmpty ? "(empty)" : text)"
        if let i = out.inputTokens, let o = out.outputTokens { s += " (\(i) tokens in, \(o) out)" }
        return AITestMessageResult(text: text, inputTokens: out.inputTokens, outputTokens: out.outputTokens, summary: s)
    }
}
