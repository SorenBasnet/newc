import Foundation

struct AnthropicClient: AIClient {
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let fallbackModels: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]

    var baseURL: String
    var model: String
    var credential: AICredential
    var http: AIHTTP = .shared

    private func prepare(_ url: URL, method: String) throws -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        switch credential {
        case .none: throw AIError.missingCredential
        case .apiKey(let k): r.setValue(k, forHTTPHeaderField: "x-api-key")
        case .bearer(let t): r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        }
        return r
    }

    func listModels() async throws -> [String] {
        let url = try AIClientSupport.endpoint(baseURL, "v1/models", query: [URLQueryItem(name: "limit", value: "1000")])
        let req = try prepare(url, method: "GET")
        let (data, resp) = try await http.data(for: req)
        let o = try check(data, resp)
        guard let arr = o["data"] as? [[String: Any]] else { throw AIError.invalidResponse("no model list") }
        return arr.compactMap { $0["id"] as? String }
    }

    func buildBody(_ r: AICompletionRequest) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": r.maxTokens,
            "messages": [["role": "user", "content": r.userText]],
        ]
        if !r.system.isEmpty { body["system"] = r.system }
        var output: [String: Any] = [:]
        if let schema = r.jsonSchema {
            output["format"] = ["type": "json_schema", "schema": schema.foundationObject]
        }
        if let e = r.effort, !e.isEmpty { output["effort"] = e }
        if !output.isEmpty { body["output_config"] = output }
        if Self.fallbackModels.contains(model) { body["fallbacks"] = "default" }
        return body
    }

    func buildChatBody(_ r: AIChatRequest) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": r.maxTokens,
            "stream": true,
            "messages": r.turns.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        if !r.system.isEmpty { body["system"] = r.system }
        if let e = r.effort, !e.isEmpty { body["output_config"] = ["effort": e] }
        if Self.fallbackModels.contains(model) { body["fallbacks"] = "default" }
        return body
    }

    func streamChat(_ r: AIChatRequest) -> AsyncThrowingStream<String, Error> {
        do {
            guard !model.isEmpty else { throw AIError.notConfigured("No model is selected. Pick one with Fetch models.") }
            let url = try AIClientSupport.endpoint(baseURL, "v1/messages")
            var req = try prepare(url, method: "POST")
            req.setValue("text/event-stream", forHTTPHeaderField: "accept")
            if Self.fallbackModels.contains(model) { req.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
            req.httpBody = try JSONSerialization.data(withJSONObject: buildChatBody(r))
            return AIClientSupport.textStream(http: http, request: req, secrets: [credential.secret],
                                              decoder: AnthropicStreamDecoder(secrets: [credential.secret]))
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    func complete(_ r: AICompletionRequest) async throws -> AICompletion {
        guard !model.isEmpty else { throw AIError.notConfigured("No model is selected. Pick one with Fetch models.") }
        let url = try AIClientSupport.endpoint(baseURL, "v1/messages")
        var req = try prepare(url, method: "POST")
        if Self.fallbackModels.contains(model) { req.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
        req.httpBody = try JSONSerialization.data(withJSONObject: buildBody(r))
        let (data, resp) = try await http.data(for: req)
        let o = try check(data, resp)
        let stop = o["stop_reason"] as? String
        if stop == "refusal" { throw AIError.refused }
        if stop == "max_tokens" { throw AIError.truncated }
        guard let blocks = o["content"] as? [[String: Any]] else { throw AIError.invalidResponse("no content") }
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        let usage = o["usage"] as? [String: Any]
        return AICompletion(text: text, model: o["model"] as? String ?? model, stopReason: stop,
                            inputTokens: AIClientSupport.intValue(usage?["input_tokens"]),
                            outputTokens: AIClientSupport.intValue(usage?["output_tokens"]))
    }

    private func check(_ data: Data, _ resp: HTTPURLResponse) throws -> [String: Any] {
        guard (200..<300).contains(resp.statusCode) else {
            throw AIError.http(status: resp.statusCode,
                               message: AIClientSupport.errorMessage(data, secrets: [credential.secret]))
        }
        guard let o = AIClientSupport.jsonObject(data) else { throw AIError.invalidResponse("not JSON") }
        return o
    }
}
