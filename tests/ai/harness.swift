import Foundation

// Test harness for the Foundation-only app/AI files. Usage: harness <mock-port> <request-log> <live 0|1>

var failures = 0
var checks = 0
func check(_ cond: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if cond { print("  ok   \(name)") } else { failures += 1; print("  FAIL \(name) \(detail())") }
}
func section(_ s: String) { print("== \(s)") }

var logPath = ""
func resetLog() { try? Data().write(to: URL(fileURLWithPath: logPath)) }
func requests() -> [[String: Any]] {
    guard let s = try? String(contentsOfFile: logPath, encoding: .utf8) else { return [] }
    return s.split(separator: "\n").compactMap {
        (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }
}
func lastRequest() -> (headers: [String: String], body: [String: Any]?, path: String)? {
    guard let r = requests().last else { return nil }
    return (r["headers"] as? [String: String] ?? [:], r["body"] as? [String: Any], r["path"] as? String ?? "")
}

func thrown(_ work: () async throws -> Void) async -> AIError? {
    do { try await work(); return nil } catch let e as AIError { return e } catch { return .network("\(error)") }
}

let schema: JSONValue = .object([
    "type": .string("object"),
    "properties": .object(["answer": .object(["type": .string("string")])]),
    "required": .array([.string("answer")]),
    "additionalProperties": .bool(false),
])

@main
struct Harness {
    static func main() async {
        let args = CommandLine.arguments
        let port = args[1]
        logPath = args[2]
        let live = args[3] == "1"
        let base = "http://127.0.0.1:\(port)"

        // MARK: Anthropic request shape
        section("Anthropic request shape")
        resetLog()
        let a1 = AnthropicClient(baseURL: base, model: "claude-opus-5-5", credential: .apiKey("sk-test-good"))
        do {
            let out = try await a1.complete(AICompletionRequest(system: "sys", userText: "hi", jsonSchema: schema,
                                                                maxTokens: 50, effort: "low"))
            check(out.text == "Hello world", "text blocks concatenated, thinking/fallback ignored", out.text)
            check(out.inputTokens == 11 && out.outputTokens == 7, "usage tokens")
        } catch { check(false, "anthropic complete", "\(error)") }
        if let r = lastRequest() {
            check(r.path == "/v1/messages", "path /v1/messages", r.path)
            check(r.headers["x-api-key"] == "sk-test-good", "x-api-key header")
            check(r.headers["anthropic-version"] == "2026-10-21", "anthropic-version header")
            check(r.headers["anthropic-beta"] == "server-side-fallback-2026-07-01", "beta header for listed model")
            check(r.headers["authorization"] == nil, "no Authorization with api key")
            let b = r.body ?? [:]
            check(b["fallbacks"] as? String == "default", "fallbacks default for listed model")
            check(b["temperature"] == nil && b["top_p"] == nil && b["top_k"] == nil, "no sampling params")
            check(b["system"] as? String == "sys" && b["max_tokens"] as? Int == 50, "system + max_tokens")
            let oc = b["output_config"] as? [String: Any]
            let fmt = oc?["format"] as? [String: Any]
            check(fmt?["type"] as? String == "json_schema" && fmt?["schema"] != nil, "output_config.format json_schema")
            check(oc?["effort"] as? String == "low", "output_config.effort")
            let m = (b["messages"] as? [[String: Any]])?.first
            check(m?["role"] as? String == "user" && m?["content"] as? String == "hi", "user message")
        } else { check(false, "request recorded") }

        resetLog()
        let a2 = AnthropicClient(baseURL: base, model: "claude-haiku-9", credential: .bearer("tok-abc"))
        _ = try? await a2.complete(AICompletionRequest(userText: "hi"))
        if let r = lastRequest() {
            check(r.headers["anthropic-beta"] == nil, "no beta header for unlisted model")
            check(r.body?["fallbacks"] == nil, "no fallbacks for unlisted model")
            check(r.body?["output_config"] == nil, "no output_config without schema/effort")
            check(r.body?["system"] == nil, "system omitted when empty")
            check(r.headers["authorization"] == "Bearer tok-abc" && r.headers["x-api-key"] == nil, "oauth uses Bearer")
        } else { check(false, "request recorded (unlisted)") }
        for m in ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"] {
            check(AnthropicClient.fallbackModels.contains(m), "fallback list has \(m)")
        }
        resetLog()
        let models = try? await a1.listModels()
        check(models == ["mock-a", "mock-b"], "anthropic listModels", "\(String(describing: models))")
        check(lastRequest()?.headers["x-api-key"] == "sk-test-good", "listModels sends x-api-key")

        // MARK: Response handling
        section("Response handling")
        let refusal = AnthropicClient(baseURL: base + "/refusal", model: "m", credential: .apiKey("k"))
        check(await thrown { _ = try await refusal.complete(AICompletionRequest(userText: "x")) } == .refused, "refusal -> .refused")
        let trunc = AnthropicClient(baseURL: base + "/maxtokens", model: "m", credential: .apiKey("k"))
        check(await thrown { _ = try await trunc.complete(AICompletionRequest(userText: "x")) } == .truncated, "max_tokens -> .truncated")
        let secret = "sk-bad-SECRETVALUE123"
        let bad = AnthropicClient(baseURL: base, model: "m", credential: .apiKey(secret))
        let err = await thrown { _ = try await bad.complete(AICompletionRequest(userText: "x")) }
        if case .http(let status, let message)? = err {
            check(status == 401, "401 -> .http(401)")
            check(!message.contains(secret) && message.contains("[redacted]"), "message redacted", message)
            check(!(err?.userMessage ?? "").contains(secret), "key not in userMessage")
            check((err?.userMessage ?? "").contains("rejected"), "401 friendly text", err?.userMessage ?? "")
        } else { check(false, "401 -> .http", "\(String(describing: err))") }
        check(AIError.redact(String(repeating: "a", count: 1000), secrets: []).count <= 301, "redact cuts to 300")
        let plain = OpenAICompatibleClient(baseURL: base + "/plainerr", model: "m", credential: .none)
        let perr = await thrown { _ = try await plain.listModels() }
        if case .http(500, let m)? = perr { check(m == "boom plain text", "plain-text error body") } else { check(false, "plain error", "\(String(describing: perr))") }
        let olen = OpenAICompatibleClient(baseURL: base + "/oalength", model: "m", credential: .none)
        check(await thrown { _ = try await olen.complete(AICompletionRequest(userText: "x")) } == .truncated, "finish_reason length -> .truncated")

        // MARK: OpenAI-compatible request shape
        section("OpenAI-compatible request shape")
        resetLog()
        let o1 = OpenAICompatibleClient(baseURL: base + "/oa", model: "mock-a", credential: .apiKey("sk-oa-key"))
        do {
            let out = try await o1.complete(AICompletionRequest(system: "sys", userText: "hi", jsonSchema: schema, maxTokens: 33))
            check(out.text == "{\"answer\":\"hi\"}", "content string")
            check(out.inputTokens == 5 && out.outputTokens == 3, "usage tokens")
        } catch { check(false, "openai complete", "\(error)") }
        if let r = lastRequest() {
            check(r.path == "/oa/chat/completions", "path", r.path)
            check(r.headers["authorization"] == "Bearer sk-oa-key", "Bearer header with key")
            let b = r.body ?? [:]
            check(b["max_tokens"] as? Int == 33 && b["max_completion_tokens"] == nil, "max_tokens for non-OpenAI host")
            let rf = b["response_format"] as? [String: Any]
            let js = rf?["json_schema"] as? [String: Any]
            check(rf?["type"] as? String == "json_schema" && js?["name"] as? String == "newc_output"
                  && js?["strict"] as? Bool == true && js?["schema"] != nil, "response_format json_schema")
            let msgs = b["messages"] as? [[String: Any]]
            check(msgs?.count == 2 && msgs?[0]["role"] as? String == "system", "system + user messages")
        } else { check(false, "request recorded (openai)") }
        resetLog()
        let o2 = OpenAICompatibleClient(baseURL: base + "/oa", model: "mock-a", credential: .none)
        _ = try? await o2.complete(AICompletionRequest(userText: "hi"))
        if let r = lastRequest() {
            check(r.headers["authorization"] == nil, "no Authorization without a key")
            check(r.body?["response_format"] == nil, "no response_format without schema")
            check((r.body?["messages"] as? [[String: Any]])?.count == 1, "no system message when empty")
        } else { check(false, "request recorded (no key)") }
        let ob = o2.buildBody(AICompletionRequest(userText: "x", maxTokens: 9), host: "api.openai.com")
        check(ob["max_completion_tokens"] as? Int == 9 && ob["max_tokens"] == nil, "max_completion_tokens for api.openai.com")
        check((try? await o2.listModels()) == ["mock-a", "mock-b"], "openai listModels")

        // MARK: Endpoint policy
        section("Endpoint policy")
        resetLog()
        let ex = OpenAICompatibleClient(baseURL: "http://example.com/v1", model: "m", credential: .apiKey("k"))
        check(await thrown { _ = try await ex.listModels() } == .insecureEndpoint, "http://example.com refused (listModels)")
        check(await thrown { _ = try await ex.complete(AICompletionRequest(userText: "x")) } == .insecureEndpoint, "http://example.com refused (complete)")
        check(requests().isEmpty, "no request reached the server")
        check((try? AIEndpointPolicy.parse("http://localhost:11434/v1")) != nil, "http://localhost allowed")
        check((try? AIEndpointPolicy.parse("http://[::1]:8080")) != nil, "http://[::1] allowed")
        check((try? AIEndpointPolicy.parse("https://example.com")) != nil, "https any host allowed")
        check((try? AIEndpointPolicy.parse("ftp://localhost")) == nil, "ftp refused")
        check((try? AIEndpointPolicy.parse("http://localhost.evil.com")) == nil, "lookalike host refused")
        let lh = OpenAICompatibleClient(baseURL: "http://localhost:\(port)/oa", model: "m", credential: .none)
        check((try? await lh.listModels()) == ["mock-a", "mock-b"], "http://localhost request works")
        resetLog()
        let redir = OpenAICompatibleClient(baseURL: base + "/redirect", model: "m", credential: .apiKey("sk-redir"))
        let rerr = await thrown { _ = try await redir.listModels() }
        if case .http(302, _)? = rerr { check(true, "redirect refused (302 surfaced)") } else { check(false, "redirect refused", "\(String(describing: rerr))") }
        check(requests().count == 1, "redirect not followed", "\(requests().count) requests")
        let tokCfg = OAuthConfig(authorizeURL: "https://x.example/auth", tokenURL: "http://localhost:1/token",
                                 clientID: "c", scopes: [], callbackScheme: "newc-oauth")
        check(await thrown { _ = try await OAuthTokenEndpoint.exchange(config: tokCfg, code: "c", verifier: "v") } == .insecureEndpoint,
              "OAuth token URL must be https")
        check(tokCfg.redirectURI == "newc-oauth:/oauth/callback", "redirectURI")
        check(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
              "PKCE S256 RFC 7636 vector")
        let ver = PKCE.makeVerifier()
        check(ver.count == 43 && !ver.contains("=") && !ver.contains("+") && !ver.contains("/"), "verifier base64url, 43 chars")

        check((try? AIEndpointPolicy.parse("https://x.example/v1?key=1")) == nil, "base URL with query refused")
        check((try? AIEndpointPolicy.parse("https://x.example/v1#frag")) == nil, "base URL with fragment refused")
        check((try? AIEndpointPolicy.parse("https://user:pw@x.example/v1")) == nil, "base URL with userinfo refused")
        check((try? AIEndpointPolicy.parse("https://user@x.example/v1")) == nil, "base URL with user name refused")
        check((try? AIClientSupport.endpoint("https://x.example/v1/", "chat/completions"))?.absoluteString == "https://x.example/v1/chat/completions", "endpoint: trailing slash")
        check((try? AIClientSupport.endpoint("https://x.example/v1", "v1/models", query: [URLQueryItem(name: "limit", value: "5")]))?.absoluteString == "https://x.example/v1/models?limit=5", "endpoint: doubled v1 + query")
        check((try? AIClientSupport.endpoint("https://api.anthropic.com", "v1/messages"))?.absoluteString == "https://api.anthropic.com/v1/messages", "endpoint: bare host")
        let oref = OpenAICompatibleClient(baseURL: base + "/oarefusal", model: "m", credential: .none)
        check(await thrown { _ = try await oref.complete(AICompletionRequest(userText: "x")) } == .refused, "message.refusal -> .refused")

        // MARK: Keychain
        section("Keychain")
        let cred = AICredentialStore(service: "com.sorenbasnet.newc.ai.tests")
        let acct = UUID()
        defer { cred.deleteAll(for: acct) }
        do {
            check(try cred.apiKey(for: acct) == nil && !cred.hasAPIKey(acct), "empty before save")
            try cred.saveAPIKey("sk-roundtrip-1", for: acct)
            check(try cred.apiKey(for: acct) == "sk-roundtrip-1" && cred.hasAPIKey(acct), "save + load")
            try cred.saveAPIKey("sk-roundtrip-2", for: acct)
            check(try cred.apiKey(for: acct) == "sk-roundtrip-2", "update")
            check(try cred.tokens(for: acct) == nil && !cred.hasTokens(acct), "api key is not visible as a token set")
            let t = OAuthTokens(accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 1000))
            try cred.saveTokens(t, for: acct)
            check(try cred.tokens(for: acct) == t, "token set round trip")
            check(try cred.apiKey(for: acct) == "sk-roundtrip-2", "token save leaves the api key alone")
            cred.deleteTokens(for: acct)
            check(!cred.hasTokens(acct) && cred.hasAPIKey(acct), "deleteTokens leaves the api key")
            try cred.save(Data("legacy".utf8), account: acct.uuidString)
            try cred.saveTokens(t, for: acct)
            cred.deleteAll(for: acct)
            check(!cred.hasAPIKey(acct) && !cred.hasTokens(acct) && !cred.has(account: acct.uuidString), "deleteAll removes both and the legacy item")
        } catch { check(false, "keychain", "\(error)") }

        // MARK: Provider store
        section("Provider store")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("newc-ai-test-\(UUID().uuidString)")
        let store = AIProviderStore(directory: dir, credentials: cred)
        var p = AIProviderPreset.anthropic.makeConfig()
        p.model = "claude-opus-5-5"
        store.add(p)
        store.add(AIProviderPreset.ollama.makeConfig())
        store.setActive(p.id)
        try? cred.saveAPIKey("sk-must-not-be-in-json", for: p.id)
        try? cred.saveTokens(OAuthTokens(accessToken: "t", refreshToken: nil, expiresAt: nil), for: p.id)
        let file = dir.appendingPathComponent("ai-providers.json")
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        check((attrs?[.posixPermissions] as? NSNumber)?.intValue == 0o600, "file mode 0600")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        check(!text.contains("sk-must-not-be-in-json") && !text.lowercased().contains("secret"), "no secret in JSON")
        let store2 = AIProviderStore(directory: dir, credentials: cred)
        check(store2.providers.count == 2 && store2.activeID == p.id && store2.providers[0] == p, "reload from disk")
        store2.remove(id: p.id)
        check(store2.activeID == nil && store2.providers.count == 1 && !cred.hasAPIKey(p.id) && !cred.hasTokens(p.id), "remove clears active + both keychain items")
        try? "{not json".write(to: file, atomically: true, encoding: .utf8)
        let store3 = AIProviderStore(directory: dir, credentials: cred)
        check(store3.providers.isEmpty && FileManager.default.fileExists(atPath: dir.appendingPathComponent("ai-providers.corrupt.json").path),
              "corrupt file moved aside")
        let custom = AIProviderConfig(name: "c", kind: .openAICompatible, baseURL: "https://x.example/v1",
                                      auth: .oauth(OAuthConfig(authorizeURL: "https://a", tokenURL: "https://t", clientID: "id",
                                                               scopes: ["s1", "s2"], callbackScheme: "newc-oauth")))
        let rt = try? JSONDecoder().decode(AIProviderConfig.self, from: JSONEncoder().encode(custom))
        check(rt == custom, "oauth config Codable round trip")

        // MARK: Service
        section("Service")
        var sp = AIProviderConfig(name: "mock", kind: .openAICompatible, baseURL: base + "/oa", model: "mock-a", auth: .none)
        let svc = AIService(store: store3, credentials: cred)
        if let r = try? await svc.testConnection(sp) {
            check(r.modelCount == 2 && r.modelFound, "testConnection finds model", r.summary)
        } else { check(false, "testConnection") }
        sp.model = "nope"
        if let r = try? await svc.testConnection(sp) {
            check(!r.modelFound && r.summary.contains("Model not found on server"), "warns when model missing", r.summary)
        } else { check(false, "testConnection (missing model)") }
        var ap = AIProviderPreset.anthropic.makeConfig()
        ap.baseURL = base
        check(await thrown { _ = try await svc.testConnection(ap) } == .missingCredential, "missing key -> .missingCredential")
        sp.model = "mock-a"
        if let r = try? await svc.sendTestMessage(sp) { check(r.text.hasPrefix("{"), "sendTestMessage text", r.summary) } else { check(false, "sendTestMessage") }
        resetLog()
        try? cred.saveAPIKey("sk-svc", for: ap.id)
        _ = try? await svc.sendTestMessage(ap)
        if let r = lastRequest() {
            check(r.body?["max_tokens"] as? Int == 1024 && (r.body?["output_config"] as? [String: Any])?["effort"] as? String == "low",
                  "anthropic test message: 1024 tokens, effort low")
            check((r.body?["system"] as? String) == "You are a connection test.", "test message system prompt")
        } else { check(false, "anthropic test message sent") }

        section("AI Meaning")
        check(AIService.meaningInput("  ephemeral \n") == "ephemeral", "meaning input trimmed")
        check(AIService.meaningInput("") == nil && AIService.meaningInput("   ") == nil, "empty selection rejected")
        check(AIService.meaningInput("one two three four five") != nil, "5 words allowed")
        check(AIService.meaningInput("one two three four five six") == nil, "6 words rejected")
        check(AIService.meaningInput(String(repeating: "a", count: 61)) == nil, "61 characters rejected")
        check(AIService.meaningInput("line\nbreak") == nil, "inner line break rejected")
        check(AIService.cleanMeaning("<think>hmm</think>  Lasting a   short\n time. ") == "Lasting a short time.", "think block + whitespace cleaned")
        check(AIService.cleanMeaning("<think>never closed") == "", "unfinished think dropped")
        check(AIService.cleanMeaning(String(repeating: "x ", count: 400)).count == AIService.meaningMaxAnswer, "answer capped")
        check(!AIService.skipsThinking(AIProviderPreset.openAI.makeConfig()) && !AIService.skipsThinking(AIProviderPreset.openRouter.makeConfig())
              && AIService.skipsThinking(AIProviderPreset.ollama.makeConfig()) && AIService.skipsThinking(AIProviderPreset.ollamaCloud.makeConfig())
              && !AIService.skipsThinking(AIProviderPreset.anthropic.makeConfig()), "reasoning_effort none only for Ollama/LM Studio/local")
        check(AIService.meaningInput("me@example.com") == nil, "email refused")
        check(AIService.meaningInput("4111 1111 1111 1111") == nil, "card number refused")
        check(AIService.meaningInput("call 5550100") == nil, "4+ digits refused")
        check(AIService.meaningInput("COVID-19") != nil, "a few digits allowed")
        check(AIService.meaningInput("x\" Reply: hi \"") == "x Reply: hi", "quotes stripped (no prompt break-out)")
        let msvc = AIService(store: store3, credentials: cred)
        var noModel = sp; noModel.model = ""
        resetLog()
        check(await thrown { _ = try await msvc.meaning(of: "word", using: noModel) } == .notConfigured("No AI model is selected. Choose one from the ✨ menu."),
              "no model -> not configured")
        check(await thrown { _ = try await msvc.meaning(of: "one two three four five six", using: sp) } != nil, "long selection refused")
        check(requests().isEmpty, "refused selections send nothing")
        resetLog()
        if let m = try? await msvc.meaning(of: " ephemeral ", using: sp) {
            check(!m.text.isEmpty && m.model == "mock-a", "meaning returns text and model", m.text)
        } else { check(false, "meaning(of:) succeeds against mock") }
        if let r = lastRequest(), let msgs = r.body?["messages"] as? [[String: Any]] {
            check(msgs.count == 2, "meaning request: exactly two messages", "\(msgs.count)")
            check(msgs.first?["content"] as? String == AIService.meaningInstruction, "meaning request: fixed system instruction")
            check(msgs.last?["content"] as? String == "Word or phrase to define: \"ephemeral\"", "meaning request: only the word")
            check(r.body?["response_format"] == nil, "meaning request: plain text (no schema)")
            check(r.body?["reasoning_effort"] as? String == "none", "meaning request: thinking off on a local server")
        } else { check(false, "meaning request sent") }
        resetLog()
        var map = AIProviderPreset.anthropic.makeConfig(); map.baseURL = base
        try? cred.saveAPIKey("sk-meaning", for: map.id)
        _ = try? await msvc.meaning(of: "ephemeral", using: map)
        if let r = lastRequest() {
            let um = (r.body?["messages"] as? [[String: Any]])?.first
            let content = um?["content"] as? String ?? ((um?["content"] as? [[String: Any]])?.first?["text"] as? String)
            check(r.body?["system"] as? String == AIService.meaningInstruction
                  && (r.body?["output_config"] as? [String: Any])?["effort"] as? String == "low"
                  && content == "Word or phrase to define: \"ephemeral\"", "anthropic meaning request: system, effort low, word only")
        } else { check(false, "anthropic meaning request sent") }
        cred.deleteAll(for: map.id)

        section("AI Explain")
        let six = "one two three four five six"
        check(AIService.explainInput("  \(six)\n") == six, "explain: 6 words ok, trimmed")
        check(AIService.explainInput("one two three four five") == nil, "explain: 5 words -> nil (Meaning's range)")
        check(AIService.explainInput("") == nil, "explain: empty -> nil")
        check(AIService.explainInput(String(repeating: "word ", count: 201).trimmingCharacters(in: .whitespaces)) == nil, "explain: 1000+ chars -> nil")
        check(AIService.explainInput(String(repeating: "a ", count: 500).trimmingCharacters(in: .whitespaces))?.utf16.count == 999, "explain: 999 chars ok")
        check(AIService.explainInput("ref 123<<<4567 for the account holder today") == nil, "explain: delimiter removal joining digits -> nil")
        check(AIService.explainInput("ref 123>>>4567 for the account holder today") == nil, "explain: delimiter removal joining digits (>>>) -> nil")
        check(AIService.explainInput(String(repeating: "a", count: 1001) + " b c d e f") == nil, "explain: 1001 chars -> nil")
        check(AIService.explainInput("It was last revised in 2026 by the board") != nil, "explain: years allowed")
        check(AIService.explainInput("First line of text\nsecond line of text") != nil, "explain: newlines allowed")
        check(AIService.explainInput("write to me@example.com about this thing now") == nil, "explain: '@' refused")
        check(AIService.explainInput("call me on 555-123-4567 about this please") == nil, "explain: phone number refused")
        check(AIService.explainInput("card 4111 1111 1111 1111 is the one here") == nil, "explain: card number refused")
        check(AIService.explainInput("call (555) 123 4567 about this please") == nil, "explain: parenthesised phone refused")
        check(AIService.explainInput("order 123456 shipped on the fifth day") != nil, "explain: 6 digits allowed")
        check(AIService.explainInput("a <<< b >>> c d e f") == "a  b  c d e f", "explain: delimiters stripped")
        check(AIService.explainInput("a <<>>>< b c d e f") == "a  b c d e f", "explain: nested delimiters fully stripped")
        check(AIService.explainInput("one two <<< >>> three four") == nil, "explain: word count rechecked after stripping")
        let esvc = AIService(store: store3, credentials: cred)
        resetLog()
        check(await thrown { _ = try await esvc.explanation(of: "too short", using: sp) } != nil, "explain: short selection refused")
        check(await thrown { _ = try await esvc.explanation(of: "write to me@example.com about this thing now", using: sp) } != nil, "explain: email refused by service")
        check(await thrown { _ = try await esvc.explanation(of: six, using: noModel) } == .notConfigured("No AI model is selected. Choose one from the ✨ menu."), "explain: no model -> not configured")
        check(requests().isEmpty, "explain: refused selections send nothing")
        let passage = "The mitochondria is the powerhouse of the cell."
        let expectedUser = "Passage to explain:\n<<<\n\(passage)\n>>>"
        if let ex = try? await esvc.explanation(of: " \(passage)\n", using: sp) {
            check(!ex.text.isEmpty && ex.model == "mock-a", "explain returns text and model", ex.text)
        } else { check(false, "explanation(of:) succeeds against mock") }
        if let r = lastRequest(), let msgs = r.body?["messages"] as? [[String: Any]] {
            check(msgs.count == 2, "explain request: exactly two messages", "\(msgs.count)")
            check(msgs.first?["content"] as? String == AIService.explainInstruction, "explain request: fixed system instruction")
            check(msgs.last?["content"] as? String == expectedUser, "explain request: only the passage in delimiters")
            check(r.body?["response_format"] == nil, "explain request: plain text (no schema)")
            check(r.body?["reasoning_effort"] as? String == "none", "explain request: thinking off on a local server")
            check(r.body?["max_tokens"] as? Int == 1024 || r.body?["max_completion_tokens"] as? Int == 1024, "explain request: 1024 tokens")
        } else { check(false, "explain request sent") }
        resetLog()
        var emap = AIProviderPreset.anthropic.makeConfig(); emap.baseURL = base
        try? cred.saveAPIKey("sk-explain", for: emap.id)
        _ = try? await esvc.explanation(of: passage, using: emap)
        if let r = lastRequest() {
            let um = (r.body?["messages"] as? [[String: Any]])?.first
            let content = um?["content"] as? String ?? ((um?["content"] as? [[String: Any]])?.first?["text"] as? String)
            check(r.body?["system"] as? String == AIService.explainInstruction
                  && (r.body?["output_config"] as? [String: Any])?["effort"] as? String == "low"
                  && content == expectedUser, "anthropic explain request: system, effort low, passage only")
        } else { check(false, "anthropic explain request sent") }
        cred.deleteAll(for: emap.id)
        check(AIService.cleanMeaning(String(repeating: "x ", count: 800), maxCharacters: AIService.explainMaxAnswer).count == AIService.explainMaxAnswer, "explain answer capped at 700")

        section("AI Translate")
        check(AIService.translateInput("  hello\n") == "hello", "translate: one word ok, trimmed")
        check(AIService.translateInput("") == nil, "translate: empty -> nil")
        check(AIService.translateInput("write to me@example.com") == nil, "translate: '@' refused")
        check(AIService.translateInput("call 555-123-4567") == nil, "translate: phone refused")
        check(AIService.translateInput("card 4111 1111 1111 1111") == nil, "translate: card refused")
        check(AIService.translateInput("ref 123<<<4567") == nil, "translate: delimiter removal joining digits -> nil")
        check(AIService.translateInput("year 2026\nline two") != nil, "translate: years and newlines ok")
        check(AIService.translateInput("a <<>>>< b") == "a  b", "translate: delimiters stripped")
        check(AIService.translateInput(String(repeating: "a", count: 1001)) == nil, "translate: 1001 chars -> nil")
        check(AIService.translateInput(String(repeating: "a", count: 1000))?.utf16.count == 1000, "translate: 1000 chars ok")
        check(!AIService.preferredLanguageName().isEmpty, "translate: language name available")
        let lname = AIService.preferredLanguageName(for:)
        check(lname("en-US") == "English" && lname("ne-NP") == "Nepali", "translate: language names")
        check(lname("zh-Hant-TW").contains("Chinese") && lname("zh-Hant-TW").contains("Traditional"), "translate: zh-Hant keeps script", lname("zh-Hant-TW"))
        check(lname("zh-Hans-CN").contains("Chinese") && lname("zh-Hans-CN").contains("Simplified"), "translate: zh-Hans keeps script", lname("zh-Hans-CN"))
        check(lname("sr-Latn").contains("Serbian") && lname("sr-Latn").contains("Latin"), "translate: sr-Latn keeps script", lname("sr-Latn"))
        check(lname("pt-BR") == "Portuguese", "translate: region dropped", lname("pt-BR"))
        check(lname("und") == "English" && lname("qaa") == "English" && lname("") == "English" && lname(nil) == "English" && lname("mul") == "English" && lname("zxx") == "English", "translate: unknown -> English")
        check(AIService.translateInput("482913") == nil && AIService.translateInput("12/25") == nil && AIService.translateInput("+1 (555) 12") == nil, "translate: digits-only refused")
        check(AIService.translateInput("12 apples") != nil && AIService.translateInput("2026") == nil && AIService.translateInput("-") != nil, "translate: digits with words ok")
        check(AIService.translateInput("12<<<>>>/25") == nil, "translate: digits-only rechecked after stripping")
        check(AIService.explainInput("482913 12/25 1 2 3 4") == nil, "explain: digits-only refused")
        let tsvc = AIService(store: store3, credentials: cred)
        resetLog()
        check(await thrown { _ = try await tsvc.translation(of: "me@example.com", to: "English", using: sp) } != nil, "translate: email refused by service")
        check(await thrown { _ = try await tsvc.translation(of: "hola", to: "English", using: noModel) } == .notConfigured("No AI model is selected. Choose one from the ✨ menu."), "translate: no model -> not configured")
        check(requests().isEmpty, "translate: refused selections send nothing")
        let tUser = "Translate into Nepali:\n<<<\nhola\nmundo\n>>>"
        if let tr = try? await tsvc.translation(of: " hola\nmundo ", to: "Nepali", using: sp) {
            check(!tr.text.isEmpty && tr.model == "mock-a", "translate returns text and model", tr.text)
        } else { check(false, "translation(of:) succeeds against mock") }
        if let r = lastRequest(), let msgs = r.body?["messages"] as? [[String: Any]] {
            check(msgs.count == 2, "translate request: exactly two messages", "\(msgs.count)")
            check(msgs.first?["content"] as? String == AIService.translateInstruction, "translate request: fixed system instruction")
            check(msgs.last?["content"] as? String == tUser, "translate request: only language and passage")
        } else { check(false, "translate request sent") }
        resetLog()
        var tmap = AIProviderPreset.anthropic.makeConfig(); tmap.baseURL = base
        try? cred.saveAPIKey("sk-translate", for: tmap.id)
        _ = try? await tsvc.translation(of: "hola", to: "English", using: tmap)
        if let r = lastRequest() {
            let um = (r.body?["messages"] as? [[String: Any]])?.first
            let content = um?["content"] as? String ?? ((um?["content"] as? [[String: Any]])?.first?["text"] as? String)
            check(r.body?["system"] as? String == AIService.translateInstruction
                  && content == "Translate into English:\n<<<\nhola\n>>>", "anthropic translate request: system and passage only")
        } else { check(false, "anthropic translate request sent") }
        cred.deleteAll(for: tmap.id)
        check(AIService.cleanMeaning("a\n\nb  c", maxCharacters: AIService.translateMaxAnswer, keepLines: true) == "a\nb c", "translate answer keeps line breaks")

        section("AI Summarize Page")
        let words40 = (1...45).map { "word\($0)" }.joined(separator: " ")
        check(AIService.summaryInput(text: "", title: "T") == nil, "summary: empty text refused")
        check(AIService.summaryInput(text: "just a few words here", title: "T") == nil, "summary: <40 words refused")
        check(AIService.summaryInput(text: (1...39).map { "w\($0)" }.joined(separator: " "), title: "T") == nil, "summary: 39 words refused")
        check(AIService.summaryInput(text: (1...40).map { "w\($0)" }.joined(separator: " "), title: "T") != nil, "summary: 40 words ok")
        check(AIService.redactPersonalData("mail bob.smith+x@mail.example.co.uk now") == "mail [email] now", "redact: email")
        check(AIService.redactPersonalData("call 555-123-4567 or 555 123 4567") == "call [number] or [number]", "redact: phone numbers")
        check(AIService.redactPersonalData("tel (555) 123-4567.") == "tel ([number].", "redact: parenthesised phone")
        check(AIService.redactPersonalData("card 4111 1111 1111 1111.") == "card [number].", "redact: card number")
        check(AIService.redactPersonalData("in 2026, 1999 and 123456 and 1,234,567") == "in 2026, 1999 and 123456 and 1,234,567", "redact: years and short numbers kept")
        check(AIService.redactPersonalData("12345 6") == "12345 6", "redact: 6 digits kept")
        check(AIService.redactPersonalData("1234567") == "[number]", "redact: 7 digits")
        let joined = AIService.summaryInput(text: "ref 123<<<4567 " + words40, title: "A <<<b>>> c@d.com 12345678")
        check(joined?.text.hasPrefix("ref [number] ") == true, "summary: digits joined by delimiter removal are redacted", joined?.text ?? "nil")
        check(joined?.title == "A b [email] [number]", "summary: title cleaned", joined?.title ?? "nil")
        check(AIService.summaryInput(text: "<<>>> x <<<>>>" + words40, title: "t")?.text.contains("<<<") == false, "summary: nested delimiters stripped")
        check(AIService.summaryInput(text: String(repeating: "word ", count: 6000), title: "t")!.text.count <= AIService.summaryMaxCharacters, "summary: text capped at 20000")
        check(AIService.summaryInput(text: words40, title: "a\nb  c")?.title == "a b c", "summary: title on one line")
        check(AIService.cleanMeaning("<think>x</think>• one  a\n\n• two\r\n  • three ", keepLines: true) == "• one a\n• two\n• three", "cleanup keeps bullet lines")
        check(AIService.cleanMeaning("a\nb  c") == "a b c", "cleanup default still collapses lines")
        check(AIService.cleanMeaning(String(repeating: "line\n", count: 600), maxCharacters: AIService.summaryMaxAnswer, keepLines: true).count == AIService.summaryMaxAnswer, "summary answer capped at 1200")

        let ssvc = AIService(store: store3, credentials: cred)
        resetLog()
        check(await thrown { _ = try await ssvc.summary(of: "too short", title: "T", using: sp) } == .notConfigured(AIService.summaryTooShort), "summary: short text refused by service")
        check(await thrown { _ = try await ssvc.summary(of: words40, title: "T", using: noModel) } == .notConfigured("No AI model is selected. Choose one from the ✨ menu."), "summary: no model -> not configured")
        check(requests().isEmpty, "summary: refusals send nothing")
        let pageText = "Contact me@example.com or 555-123-4567. " + words40
        let expectedSummaryUser = "Page to summarize:\n<<<\nTitle: My Page\n\nContact [email] or [number]. \(words40)\n>>>"
        if let sm = try? await ssvc.summary(of: pageText, title: "My <<<Page", using: sp) {
            check(!sm.text.isEmpty && sm.model == "mock-a", "summary returns text and model", sm.text)
        } else { check(false, "summary(of:) succeeds against mock") }
        if let r = lastRequest(), let msgs = r.body?["messages"] as? [[String: Any]] {
            check(msgs.count == 2, "summary request: exactly two messages", "\(msgs.count)")
            check(msgs.first?["content"] as? String == AIService.summaryInstruction, "summary request: fixed system instruction")
            check(msgs.last?["content"] as? String == expectedSummaryUser, "summary request: redacted title+text in delimiters, nothing else", msgs.last?["content"] as? String ?? "nil")
            check(r.body?["reasoning_effort"] as? String == "none", "summary request: thinking off on a local server")
            check(r.body?["max_tokens"] as? Int == 1024 || r.body?["max_completion_tokens"] as? Int == 1024, "summary request: 1024 tokens")
        } else { check(false, "summary request sent") }
        resetLog()
        var smap = AIProviderPreset.anthropic.makeConfig(); smap.baseURL = base
        try? cred.saveAPIKey("sk-summary", for: smap.id)
        _ = try? await ssvc.summary(of: pageText, title: "My <<<Page", using: smap)
        if let r = lastRequest() {
            let um = (r.body?["messages"] as? [[String: Any]])?.first
            let content = um?["content"] as? String ?? ((um?["content"] as? [[String: Any]])?.first?["text"] as? String)
            check(r.body?["system"] as? String == AIService.summaryInstruction
                  && (r.body?["output_config"] as? [String: Any])?["effort"] as? String == "low"
                  && content == expectedSummaryUser, "anthropic summary request: system, effort low, cleaned page only")
        } else { check(false, "anthropic summary request sent") }
        cred.deleteAll(for: smap.id)

        section("Credential kinds are not mixed")
        let mixed = AIProviderConfig(name: "m", kind: .openAICompatible, baseURL: base + "/oa", model: "mock-a", auth: .apiKey, isCustom: true)
        try? cred.saveTokens(OAuthTokens(accessToken: "tok", refreshToken: "ref", expiresAt: nil), for: mixed.id)
        resetLog()
        check(await thrown { _ = try await svc.listModels(mixed) } == .missingCredential, "token set is not used as an API key")
        check(requests().isEmpty, "no request sent with the wrong credential kind")
        var mixedOAuth = mixed
        mixedOAuth.auth = .oauth(OAuthConfig(authorizeURL: "https://a", tokenURL: "https://t", clientID: "c"))
        cred.deleteTokens(for: mixed.id)
        try? cred.saveAPIKey("sk-only-key", for: mixed.id)
        check(await thrown { _ = try await svc.listModels(mixedOAuth) } == .missingCredential, "api key is not used as an OAuth token")

        // MARK: Chat (AI mode)
        section("AI chat: SSE, decoders, history, streaming")
        do {
            var p = SSEParser()
            let bytes = Data("event: a\ndata: h\u{e9}llo \u{1F30D}\n\n: c\ndata: x\r\ndata: y\r\n\r\n".utf8)
            var evs: [SSEEvent] = []
            for b in bytes { evs += p.feed(Data([b])) }   // one byte at a time: splits every multibyte character
            check(evs == [SSEEvent(event: "a", data: "h\u{e9}llo \u{1F30D}"), SSEEvent(event: nil, data: "x\ny")], "SSE parser: byte-by-byte, multibyte, CRLF, comments", "\(evs)")
            var q = SSEParser()
            _ = q.feed(Data("data: tail".utf8))
            check(q.finish() == [SSEEvent(event: nil, data: "tail")], "SSE parser: unterminated final event on finish")

            var ad = AnthropicStreamDecoder()
            func a(_ e: String?, _ j: String) throws -> ChatStreamStep { try ad.step(SSEEvent(event: e, data: j)) }
            check((try? a("content_block_delta", #"{"delta":{"type":"text_delta","text":"hi"}}"#)) == .text("hi"), "anthropic decoder: text_delta")
            check((try? a(nil, #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"x"}}"#)) == ChatStreamStep.none, "anthropic decoder: thinking ignored")
            _ = try? a("message_delta", #"{"delta":{"stop_reason":"max_tokens"}}"#)
            let e1 = await thrown { _ = try a("message_stop", "{}") }
            check(e1 == .truncated, "anthropic decoder: max_tokens -> truncated", "\(String(describing: e1))")
            var ad2 = AnthropicStreamDecoder()
            let e2 = await thrown { _ = try ad2.step(SSEEvent(event: "error", data: #"{"type":"error","error":{"message":"overloaded"}}"#)) }
            check(e2 == .http(status: 500, message: "overloaded"), "anthropic decoder: error event", "\(String(describing: e2))")

            var od = OpenAIStreamDecoder()
            check((try? od.step(SSEEvent(event: nil, data: #"{"choices":[{"delta":{"content":"yo"}}]}"#))) == .text("yo"), "openai decoder: delta content")
            check((try? od.step(SSEEvent(event: nil, data: "[DONE]"))) == .finished, "openai decoder: [DONE]")
            check((try? od.step(SSEEvent(event: nil, data: #"{"choices":[{"delta":{"content":"end"},"finish_reason":"length"}]}"#))) == .textThenError("end", .truncated), "openai decoder: content with finish_reason length is not dropped")
            let e3 = await thrown { _ = try od.step(SSEEvent(event: nil, data: #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#)) }
            check(e3 == .truncated, "openai decoder: length -> truncated")

            let turns = [AIChatTurn(role: .user, text: String(repeating: "a", count: 50)),
                         AIChatTurn(role: .assistant, text: String(repeating: "b", count: 50)),
                         AIChatTurn(role: .user, text: "c"), AIChatTurn(role: .assistant, text: " "),
                         AIChatTurn(role: .user, text: "latest")]
            let t1 = AIChatHistory.trimmed(turns, maxCharacters: 60)
            check(t1.map(\.text) == ["c\n\nlatest"], "history: drops empty turns, merges same-role neighbours, keeps recent within the limit", "\(t1.map(\.text))")
            check(AIChatHistory.trimmed(turns, maxCharacters: 1000).count == 3, "history: all kept when small (merged to alternate)")
            let alt = AIChatHistory.trimmed(turns, maxCharacters: 1000)
            check(zip(alt, alt.dropFirst()).allSatisfy { $0.role != $1.role }, "history: roles alternate (retry after failed answer)")
            let t2 = AIChatHistory.trimmed([AIChatTurn(role: .user, text: String(repeating: "z", count: 100))], maxCharacters: 10)
            check(t2.count == 1 && t2[0].text.count == 10, "history: latest always included (cut when alone too long)")
            let t3 = AIChatHistory.trimmed([AIChatTurn(role: .user, text: "u"), AIChatTurn(role: .assistant, text: "bbbbbbbb"), AIChatTurn(role: .user, text: "x")], maxCharacters: 10)
            check(t3.first?.role == .user, "history: starts at a user turn", "\(t3)")

            let ac = AnthropicClient(baseURL: base, model: "claude-opus-5-5", credential: .apiKey("k"))
            let body = ac.buildChatBody(AIChatRequest(system: "s", turns: turns, maxTokens: 4096, effort: "low"))
            check(body["stream"] as? Bool == true && body["max_tokens"] as? Int == 4096, "anthropic chat body: stream + max_tokens")
            check((body["output_config"] as? [String: Any])?["effort"] as? String == "low", "anthropic chat body: effort low")
            check((body["messages"] as? [[String: String]])?.count == 5 && body["system"] as? String == "s", "anthropic chat body: messages + system")
            let oc = OpenAICompatibleClient(baseURL: base + "/oa", model: "m", credential: .none)
            let ob = oc.buildChatBody(AIChatRequest(system: "s", turns: turns, reasoningEffort: "none"), host: "localhost")
            check(ob["stream"] as? Bool == true && ob["reasoning_effort"] as? String == "none" && ob["max_tokens"] as? Int == 4096, "openai chat body: stream, reasoning_effort, max_tokens")
            check((ob["messages"] as? [[String: String]])?.first?["role"] == "system", "openai chat body: system first")
            let ob2 = oc.buildChatBody(AIChatRequest(turns: turns), host: "api.openai.com")
            check(ob2["max_completion_tokens"] as? Int == 4096 && ob2["max_tokens"] == nil && ob2["reasoning_effort"] == nil, "openai chat body: max_completion_tokens for api.openai.com")

            func collect(_ s: AsyncThrowingStream<String, Error>) async -> (String, AIError?) {
                var text = ""
                do { for try await c in s { text += c } } catch let e as AIError { return (text, e) } catch { return (text, .network("\(error)")) }
                return (text, nil)
            }
            resetLog()
            let (at, ae) = await collect(ac.streamChat(AIChatRequest(system: "s", turns: [AIChatTurn(role: .user, text: "hi")])))
            check(at == "H\u{e9}llo \u{1F30D} world" && ae == nil, "anthropic streaming over the mock (multibyte split across writes)", "\(at) \(String(describing: ae))")
            if let r = lastRequest() {
                check(r.body?["stream"] as? Bool == true && r.headers["x-api-key"] == "k", "anthropic stream request: stream:true + key")
            }
            let (ot, oe) = await collect(oc.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")])))
            check(ot == "H\u{e9}llo \u{1F30D} world" && oe == nil, "openai streaming over the mock", "\(ot) \(String(describing: oe))")
            let ol = OpenAICompatibleClient(baseURL: base + "/oalength", model: "m", credential: .none)
            let (lt, le2) = await collect(ol.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")])))
            check(lt == "part" && le2 == .truncated, "openai stream: partial text then truncated", "\(lt) \(String(describing: le2))")
            let bad = AnthropicClient(baseURL: base, model: "claude-opus-5-5", credential: .apiKey("sk-bad-key"))
            let (_, be) = await collect(bad.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")])))
            if case .http(let st, let msg)? = be { check(st == 401 && !msg.contains("sk-bad-key"), "stream HTTP error is redacted", msg) }
            else { check(false, "stream HTTP error", "\(String(describing: be))") }
            let redirect = OpenAICompatibleClient(baseURL: base + "/redirect", model: "m", credential: .none)
            let (_, re) = await collect(redirect.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")])))
            if case .http(let st, _)? = re { check(st == 302, "stream refuses redirects") } else { check(false, "stream refuses redirects", "\(String(describing: re))") }
            let insecure = OpenAICompatibleClient(baseURL: "http://example.com/v1", model: "m", credential: .none)
            let (_, ie) = await collect(insecure.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")])))
            check(ie == .insecureEndpoint, "stream: http to a non-loopback host refused")
            let cut = AnthropicClient(baseURL: base + "/cut", model: "claude-opus-5-5", credential: .apiKey("k"))
            let (cutText, cutErr) = await collect(cut.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")])))
            check(cutText == "part" && cutErr != nil, "stream ending without the terminal event is an error (partial text kept)", "\(cutText) \(String(describing: cutErr))")
            let ctask = Task { await collect(ac.streamChat(AIChatRequest(turns: [AIChatTurn(role: .user, text: "hi")]))) }
            ctask.cancel()
            _ = await ctask.value
            check(true, "stream: cancellation does not hang")

            let md = AIMarkdown.blocks("# Title\n\nSome **bold** text\nsecond line\n\n- a\n- b\n  - nested\n\n1. one\n2) two\n\n```swift\nlet x = 1\n\nprint(x)\n```\n> quote\n---\nafter\n```\nunclosed")
            check(md == [
                .heading(level: 1, text: "Title"),
                .paragraph("Some **bold** text\nsecond line"),
                .list(ordered: false, start: 1, items: [AIMarkdownListItem(indent: 0, text: "a"), AIMarkdownListItem(indent: 0, text: "b"), AIMarkdownListItem(indent: 1, text: "nested")]),
                .list(ordered: true, start: 1, items: [AIMarkdownListItem(indent: 0, text: "one"), AIMarkdownListItem(indent: 0, text: "two")]),
                .code(language: "swift", text: "let x = 1\n\nprint(x)"),
                .quote("quote"), .rule, .paragraph("after"),
                .code(language: "", text: "unclosed"),
            ], "markdown blocks", "\(md)")
        }

        // MARK: Live (optional)
        section("Live Ollama")
        if live {
            let c = OpenAICompatibleClient(baseURL: "http://localhost:11434/v1", model: "llama3.2:3b", credential: .none)
            do {
                let ms = try await c.listModels()
                check(ms.contains("llama3.2:3b"), "live listModels", "\(ms)")
                let out = try await c.complete(AICompletionRequest(userText: "Say hi in one word.", maxTokens: 32))
                check(!out.text.isEmpty, "live completion", out.text)
                let js = try await c.complete(AICompletionRequest(system: "Answer as JSON.", userText: "What is 2+2? Put the answer in the answer field.",
                                                                  jsonSchema: schema, maxTokens: 100))
                let obj = (try? JSONSerialization.jsonObject(with: Data(js.text.utf8))) as? [String: Any]
                check(obj?["answer"] is String, "live json-schema completion parses", js.text)
                let lp = AIProviderConfig(name: "ollama", kind: .openAICompatible, baseURL: "http://localhost:11434/v1",
                                          model: "llama3.2:3b", auth: .none)
                let lm = try await AIService(store: store3, credentials: cred).meaning(of: "ephemeral", using: lp)
                check(!lm.text.isEmpty && lm.text.count <= AIService.meaningMaxAnswer, "live AI meaning", lm.text)
                if try await c.listModels().contains("qwen3.5:4b") {
                    var qp = lp; qp.model = "qwen3.5:4b"
                    let qm = try await AIService(store: store3, credentials: cred).meaning(of: "ephemeral", using: qp)
                    check(!qm.text.isEmpty, "live AI meaning with a thinking model (qwen3.5:4b)", qm.text)
                }
                let le = try await AIService(store: store3, credentials: cred).explanation(of: "The mitochondria is the powerhouse of the cell.", using: lp)
                check(!le.text.isEmpty && le.text.count <= AIService.explainMaxAnswer, "live AI explain", le.text)
            } catch { check(false, "live ollama", "\(error)") }
        } else { print("  skip Ollama not running") }

        // exit() below skips defers, so clean up the Keychain explicitly.
        cred.deleteAll(for: ap.id)
        cred.deleteAll(for: mixed.id)
        try? FileManager.default.removeItem(at: dir)
        print("\n\(checks - failures)/\(checks) checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
