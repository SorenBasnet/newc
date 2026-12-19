import Foundation

struct OpenAICompatibleClient: AIClient {
    var baseURL: String
    var model: String
    var credential: AICredential
    var http: AIHTTP = .shared

    private func prepare(_ url: URL, method: String) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        if let s = credential.secret, !s.isEmpty { r.setValue("Bearer \(s)", forHTTPHeaderField: "Authorization") }
        return r
    }

    func listModels() async throws -> [String] {
        let url = try AIClientSupport.endpoint(baseURL, "models")
        let (data, resp) = try await http.data(for: prepare(url, method: "GET"))
        let o = try check(data, resp)
        guard let arr = o["data"] as? [[String: Any]] else { throw AIError.invalidResponse("no model list") }
        return arr.compactMap { $0["id"] as? String }
    }

    func buildBody(_ r: AICompletionRequest, host: String?) -> [String: Any] {
        var messages: [[String: String]] = []
        if !r.system.isEmpty { messages.append(["role": "system", "content": r.system]) }
        messages.append(["role": "user", "content": r.userText])
        var body: [String: Any] = ["model": model, "messages": messages]
        body[host?.lowercased() == "api.openai.com" ? "max_completion_tokens" : "max_tokens"] = r.maxTokens
        if let e = r.reasoningEffort, !e.isEmpty { body["reasoning_effort"] = e }
        if let schema = r.jsonSchema {
            body["response_format"] = ["type": "json_schema",
                                       "json_schema": ["name": "newc_output", "schema": schema.foundationObject, "strict": true] as [String: Any]] as [String: Any]
        }
        return body
    }

    func buildChatBody(_ r: AIChatRequest, host: String?) -> [String: Any] {
        var messages: [[String: String]] = []
        if !r.system.isEmpty { messages.append(["role": "system", "content": r.system]) }
        messages += r.turns.map { ["role": $0.role.rawValue, "content": $0.text] }
        var body: [String: Any] = ["model": model, "messages": messages, "stream": true]
        body[host?.lowercased() == "api.openai.com" ? "max_completion_tokens" : "max_tokens"] = r.maxTokens
        if let e = r.reasoningEffort, !e.isEmpty { body["reasoning_effort"] = e }
        return body
    }

    func streamChat(_ r: AIChatRequest) -> AsyncThrowingStream<String, Error> {
        do {
            guard !model.isEmpty else { throw AIError.notConfigured("No model is selected. Pick one with Fetch models.") }
            let url = try AIClientSupport.endpoint(baseURL, "chat/completions")
            var req = prepare(url, method: "POST")
            req.setValue("text/event-stream", forHTTPHeaderField: "accept")
            req.httpBody = try JSONSerialization.data(withJSONObject: buildChatBody(r, host: url.host))
            return AIClientSupport.textStream(http: http, request: req, secrets: [credential.secret],
                                              decoder: OpenAIStreamDecoder(secrets: [credential.secret]))
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    func complete(_ r: AICompletionRequest) async throws -> AICompletion {
        guard !model.isEmpty else { throw AIError.notConfigured("No model is selected. Pick one with Fetch models.") }
        let url = try AIClientSupport.endpoint(baseURL, "chat/completions")
        var req = prepare(url, method: "POST")
        req.httpBody = try JSONSerialization.data(withJSONObject: buildBody(r, host: url.host))
        let (data, resp) = try await http.data(for: req)
        let o = try check(data, resp)
        guard let choice = (o["choices"] as? [[String: Any]])?.first else { throw AIError.invalidResponse("no choices") }
        let finish = choice["finish_reason"] as? String
        if finish == "content_filter" { throw AIError.refused }
        if finish == "length" { throw AIError.truncated }
        let message = choice["message"] as? [String: Any]
        if let refusal = message?["refusal"] as? String, !refusal.isEmpty { throw AIError.refused }
        guard let text = message?["content"] as? String else {
            throw AIError.invalidResponse("no message content")
        }
        let usage = o["usage"] as? [String: Any]
        return AICompletion(text: text, model: o["model"] as? String ?? model, stopReason: finish,
                            inputTokens: AIClientSupport.intValue(usage?["prompt_tokens"]),
                            outputTokens: AIClientSupport.intValue(usage?["completion_tokens"]))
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
