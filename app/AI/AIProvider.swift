import Foundation

/// A Codable JSON value (schemas, request bodies).
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// Plain Foundation object for JSONSerialization.
    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.foundationObject }
        case .object(let o): return o.mapValues { $0.foundationObject }
        }
    }
}

enum AIProviderKind: String, Codable {
    case anthropic
    case openAICompatible

    var displayName: String {
        switch self {
        case .anthropic: return "Anthropic Messages API"
        case .openAICompatible: return "OpenAI-compatible"
        }
    }
}

/// Generic OAuth 2.0 authorization code + PKCE settings (user supplied, Custom provider only).
struct OAuthConfig: Codable, Equatable {
    var authorizeURL: String = ""
    var tokenURL: String = ""
    var clientID: String = ""
    var scopes: [String] = []
    var callbackScheme: String = "newc-oauth"
    var redirectURI: String { "\(callbackScheme):/oauth/callback" }

    var isComplete: Bool {
        !authorizeURL.isEmpty && !tokenURL.isEmpty && !clientID.isEmpty && !callbackScheme.isEmpty
    }
}

enum AIAuthMethod: Codable, Equatable {
    case none
    case apiKey
    case oauth(OAuthConfig)

    private enum CodingKeys: String, CodingKey { case type, oauth }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "apiKey": self = .apiKey
        case "oauth": self = .oauth(try c.decodeIfPresent(OAuthConfig.self, forKey: .oauth) ?? OAuthConfig())
        default: self = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none: try c.encode("none", forKey: .type)
        case .apiKey: try c.encode("apiKey", forKey: .type)
        case .oauth(let cfg):
            try c.encode("oauth", forKey: .type)
            try c.encode(cfg, forKey: .oauth)
        }
    }
}

/// A configured model connection. Holds no secrets (those live in the Keychain, keyed by `id`).
struct AIProviderConfig: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var kind: AIProviderKind
    var baseURL: String
    var model: String
    var auth: AIAuthMethod
    /// True for the "Custom" preset: the user may choose the auth method.
    var isCustom: Bool

    init(id: UUID = UUID(), name: String, kind: AIProviderKind, baseURL: String,
         model: String = "", auth: AIAuthMethod, isCustom: Bool = false) {
        self.id = id; self.name = name; self.kind = kind
        self.baseURL = baseURL; self.model = model; self.auth = auth; self.isCustom = isCustom
    }

    private enum CodingKeys: String, CodingKey { case id, name, kind, baseURL, model, auth, isCustom }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(AIProviderKind.self, forKey: .kind)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        model = try c.decode(String.self, forKey: .model)
        auth = try c.decode(AIAuthMethod.self, forKey: .auth)
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

enum AIProviderPreset: CaseIterable {
    case ollama, lmStudio, anthropic, openAI, openRouter, ollamaCloud, custom

    var displayName: String {
        switch self {
        case .ollama: return "Ollama (local)"
        case .lmStudio: return "LM Studio (local)"
        case .anthropic: return "Anthropic (Claude API key)"
        case .openAI: return "OpenAI"
        case .openRouter: return "OpenRouter"
        case .ollamaCloud: return "Ollama Cloud"
        case .custom: return "Custom (OpenAI-compatible)"
        }
    }

    var kind: AIProviderKind { self == .anthropic ? .anthropic : .openAICompatible }

    var baseURL: String {
        switch self {
        case .ollama: return "http://localhost:11434/v1"
        case .lmStudio: return "http://localhost:1234/v1"
        case .anthropic: return "https://api.anthropic.com"
        case .openAI: return "https://api.openai.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .ollamaCloud: return "https://ollama.com/v1"
        case .custom: return ""
        }
    }

    var auth: AIAuthMethod {
        switch self {
        case .ollama, .lmStudio: return .none
        default: return .apiKey
        }
    }

    var defaultModel: String { self == .anthropic ? "claude-opus-5-5" : "" }

    func makeConfig() -> AIProviderConfig {
        AIProviderConfig(name: displayName, kind: kind, baseURL: baseURL, model: defaultModel, auth: auth, isCustom: self == .custom)
    }
}
