import Foundation

struct AICompletionRequest {
    var system: String = ""
    var userText: String
    var jsonSchema: JSONValue? = nil
    var maxTokens: Int = 1024
    var effort: String? = nil
    /// OpenAI-compatible `reasoning_effort` (e.g. "none" turns off thinking on local Ollama
    /// models). Sent only when set; not every server accepts it.
    var reasoningEffort: String? = nil
}

struct AICompletion: Equatable {
    var text: String
    var model: String
    var stopReason: String?
    var inputTokens: Int?
    var outputTokens: Int?
}

protocol AIClient {
    func listModels() async throws -> [String]
    func complete(_ request: AICompletionRequest) async throws -> AICompletion
    /// Chat answer as text chunks (SSE streaming). The default implementation answers in one chunk.
    func streamChat(_ request: AIChatRequest) -> AsyncThrowingStream<String, Error>
}

extension AIClient {
    func streamChat(_ request: AIChatRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let last = request.turns.last(where: { $0.role == .user })?.text ?? ""
                    let out = try await complete(AICompletionRequest(system: request.system, userText: last,
                                                                    maxTokens: request.maxTokens, effort: request.effort,
                                                                    reasoningEffort: request.reasoningEffort))
                    cont.yield(out.text)
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

/// The secret a client sends. `bearer` is an OAuth access token.
enum AICredential {
    case none
    case apiKey(String)
    case bearer(String)

    var secret: String? {
        switch self {
        case .none: return nil
        case .apiKey(let s), .bearer(let s): return s
        }
    }
}

enum AIError: Error, Equatable {
    case notConfigured(String)
    case missingCredential
    case insecureEndpoint
    case http(status: Int, message: String)
    case refused
    case truncated
    case invalidResponse(String)
    case cancelled
    case network(String)
    case keychain(Int)

    /// Cuts to 300 characters and replaces every secret with "[redacted]".
    static func redact(_ text: String, secrets: [String?]) -> String {
        var s = text
        for case let secret? in secrets where !secret.isEmpty {
            s = s.replacingOccurrences(of: secret, with: "[redacted]")
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }

    var userMessage: String {
        switch self {
        case .notConfigured(let m): return m
        case .missingCredential: return "No key or sign-in is saved for this provider."
        case .insecureEndpoint:
            return "Only https endpoints are allowed, or http on this Mac (localhost, 127.0.0.1)."
        case .http(let status, let message):
            if status == 401 || status == 403 {
                return "The key was rejected by the server (\(status)). Check the key or sign in again."
            }
            if status >= 300 && status < 400 { return message }
            return message.isEmpty ? "The server returned an error (\(status))." : "Server error \(status): \(message)"
        case .refused: return "The model declined to answer."
        case .truncated: return "The answer was cut off because it reached the token limit."
        case .invalidResponse(let m): return "Unexpected response from the server: \(m)"
        case .cancelled: return "Cancelled."
        case .network(let m): return m
        case .keychain(let code): return "Keychain error (\(code))."
        }
    }
}

enum AIEndpointPolicy {
    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return loopbackHosts.contains(host)
    }

    static func check(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            throw AIError.insecureEndpoint
        }
        if scheme == "https" { return }
        if scheme == "http", loopbackHosts.contains(host) { return }
        throw AIError.insecureEndpoint
    }

    /// OAuth authorize/token URLs must be https, no loopback exception.
    static func checkHTTPS(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { throw AIError.insecureEndpoint }
    }

    /// A base URL: allowed scheme/host, and no userinfo, query or fragment.
    static func parse(_ raw: String) throws -> URL {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let url = URL(string: t), let c = URLComponents(string: t) else {
            throw AIError.notConfigured("Enter an endpoint URL.")
        }
        try check(url)
        if c.user != nil || c.password != nil || c.query != nil || c.fragment != nil {
            throw AIError.notConfigured("The endpoint URL must not contain a user name, password, query or fragment.")
        }
        return url
    }
}

/// Refuses every redirect, so a key is never forwarded to another host.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The one hardened URLSession all AI traffic goes through.
final class AIHTTP {
    static let shared = AIHTTP()
    private let session: URLSession
    private let refuser = RedirectRefuser()

    init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 120
        session = URLSession(configuration: c, delegate: refuser, delegateQueue: nil)
    }

    /// Checks the endpoint policy, then sends. 3xx answers are errors (redirects are refused).
    /// Other statuses are returned for the caller to interpret.
    func data(for request: URLRequest, httpsOnly: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw AIError.insecureEndpoint }
        if httpsOnly { try AIEndpointPolicy.checkHTTPS(url) } else { try AIEndpointPolicy.check(url) }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError {
            throw Self.map(e, url: url)
        } catch is CancellationError {
            throw AIError.cancelled
        }
        guard let http = response as? HTTPURLResponse else { throw AIError.invalidResponse("not an HTTP response") }
        if (300..<400).contains(http.statusCode) {
            throw AIError.http(status: http.statusCode, message: "The server tried to redirect the request. Redirects are refused to protect your key.")
        }
        return (data, http)
    }

    /// Like `data(for:)` but returns the response head and a byte stream (for SSE). Same policy:
    /// https (or loopback http), no redirects. Non-2xx bodies are read by the caller.
    func bytes(for request: URLRequest, httpsOnly: Bool = false) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        guard let url = request.url else { throw AIError.insecureEndpoint }
        if httpsOnly { try AIEndpointPolicy.checkHTTPS(url) } else { try AIEndpointPolicy.check(url) }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let e as URLError {
            throw Self.map(e, url: url)
        } catch is CancellationError {
            throw AIError.cancelled
        }
        guard let http = response as? HTTPURLResponse else { throw AIError.invalidResponse("not an HTTP response") }
        if (300..<400).contains(http.statusCode) {
            throw AIError.http(status: http.statusCode, message: "The server tried to redirect the request. Redirects are refused to protect your key.")
        }
        return (bytes, http)
    }

    static func map(_ e: URLError, url: URL) -> AIError {
        if e.code == .cancelled { return .cancelled }
        let local = AIEndpointPolicy.isLoopback(url)
        switch e.code {
        case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost:
            if local {
                let port = url.port.map { ":\($0)" } ?? ""
                return .network("Could not connect to \(url.host ?? "localhost")\(port). Is Ollama or LM Studio running?")
            }
            return .network("Could not connect to \(url.host ?? "the server"). Check the endpoint and your network.")
        case .timedOut: return .network("The request timed out.")
        case .notConnectedToInternet: return .network("You appear to be offline.")
        default: return .network("Network error: \(e.localizedDescription)")
        }
    }
}

enum AIClientSupport {
    /// Appends `path` to the base URL's path (tolerating a trailing slash and a doubled "/v1").
    static func endpoint(_ base: String, _ path: String, query: [URLQueryItem] = []) throws -> URL {
        let url = try AIEndpointPolicy.parse(base)
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw AIError.insecureEndpoint }
        var basePath = c.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        var p = path
        if basePath.hasSuffix("/v1"), p.hasPrefix("v1/") { p.removeFirst(3) }
        c.path = basePath + "/" + p
        c.queryItems = query.isEmpty ? nil : query
        guard let full = c.url else { throw AIError.insecureEndpoint }
        try AIEndpointPolicy.check(full)
        return full
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Error message from {"error":{"message"}}, {"error":"..."} or plain text.
    static func errorMessage(_ data: Data, secrets: [String?]) -> String {
        var text = String(decoding: data, as: UTF8.self)
        if let o = jsonObject(data) {
            if let e = o["error"] as? [String: Any], let m = e["message"] as? String { text = m }
            else if let e = o["error"] as? String { text = e }
            else if let m = o["message"] as? String { text = m }
        }
        return AIError.redact(text, secrets: secrets)
    }

    static func intValue(_ any: Any?) -> Int? { (any as? NSNumber)?.intValue }
}
