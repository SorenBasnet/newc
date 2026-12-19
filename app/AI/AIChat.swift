import Foundation

// Foundation-only pieces of AI mode (chat): turns, history trimming, SSE parsing, stream decoders
// and a small Markdown block parser. No AppKit here, so tests/ai can compile it.

struct AIChatTurn: Equatable {
    enum Role: String { case user, assistant }
    var role: Role
    var text: String
}

struct AIChatRequest {
    var system: String = ""
    var turns: [AIChatTurn]
    var maxTokens: Int = 4096
    var effort: String? = nil
    var reasoningEffort: String? = nil
}

enum AIChatHistory {
    static let maxCharacters = 40_000

    /// The most recent turns within `maxCharacters`, always including the latest turn (cut if it
    /// alone is too long), starting at a user turn. Empty turns are dropped.
    static func trimmed(_ turns: [AIChatTurn], maxCharacters: Int = maxCharacters) -> [AIChatTurn] {
        // Drop empty turns, then merge neighbours with the same role (a retry after a failed answer
        // leaves two user turns; Anthropic requires alternating roles).
        var usable: [AIChatTurn] = []
        for t in turns where !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if var prev = usable.last, prev.role == t.role {
                prev.text += "\n\n" + t.text
                usable[usable.count - 1] = prev
            } else { usable.append(t) }
        }
        guard var last = usable.last else { return [] }
        if last.text.count > maxCharacters { last.text = String(last.text.suffix(maxCharacters)) }
        var kept = [last]
        var total = last.text.count
        for turn in usable.dropLast().reversed() {
            if total + turn.text.count > maxCharacters { break }
            kept.insert(turn, at: 0)
            total += turn.text.count
        }
        while let first = kept.first, first.role != .user, kept.count > 1 { kept.removeFirst() }
        return kept
    }

    static func systemPrompt(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "You are a helpful assistant inside the newc web browser. Answer in Markdown. "
            + "Be concise unless the user asks for detail. Today's date is \(f.string(from: date))."
    }
}

// MARK: Server-sent events

struct SSEEvent: Equatable {
    var event: String?
    var data: String
}

/// Incremental SSE parser. Input is raw bytes; lines are decoded only when complete, so a multibyte
/// UTF-8 character split across network chunks is never damaged.
struct SSEParser {
    private var buffer = Data()
    private var event: String?
    private var dataLines: [String] = []

    mutating func feed(_ bytes: Data) -> [SSEEvent] {
        buffer.append(bytes)
        var out: [SSEEvent] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if line.last == 0x0D { line = line.dropLast() }
            handle(String(decoding: line, as: UTF8.self), into: &out)
        }
        return out
    }

    /// End of stream: dispatches an event that was not followed by a blank line.
    mutating func finish() -> [SSEEvent] {
        var out: [SSEEvent] = []
        if !buffer.isEmpty {
            handle(String(decoding: buffer, as: UTF8.self), into: &out)
            buffer.removeAll()
        }
        dispatch(into: &out)
        return out
    }

    private mutating func handle(_ line: String, into out: inout [SSEEvent]) {
        if line.isEmpty { dispatch(into: &out); return }
        if line.hasPrefix(":") { return }
        let name: String, value: String
        if let colon = line.firstIndex(of: ":") {
            name = String(line[..<colon])
            var v = line[line.index(after: colon)...]
            if v.hasPrefix(" ") { v = v.dropFirst() }
            value = String(v)
        } else { name = line; value = "" }
        switch name {
        case "event": event = value
        case "data": dataLines.append(value)
        default: break
        }
    }

    private mutating func dispatch(into out: inout [SSEEvent]) {
        defer { event = nil; dataLines = [] }
        guard !dataLines.isEmpty else { return }
        out.append(SSEEvent(event: event, data: dataLines.joined(separator: "\n")))
    }
}

// MARK: Stream decoders

enum ChatStreamStep: Equatable {
    case none
    case text(String)
    case finished
    /// Text that arrived together with a terminal condition (yield the text, then fail).
    case textThenError(String, AIError)
}

protocol ChatStreamDecoder {
    mutating func step(_ e: SSEEvent) throws -> ChatStreamStep
}

/// Anthropic Messages API stream.
struct AnthropicStreamDecoder: ChatStreamDecoder {
    var secrets: [String?] = []
    private var stop: String?
    init(secrets: [String?] = []) { self.secrets = secrets }

    mutating func step(_ e: SSEEvent) throws -> ChatStreamStep {
        guard let o = AIClientSupport.jsonObject(Data(e.data.utf8)) else { return .none }
        switch (e.event ?? o["type"] as? String) ?? "" {
        case "content_block_delta":
            if let d = o["delta"] as? [String: Any], d["type"] as? String == "text_delta",
               let t = d["text"] as? String, !t.isEmpty { return .text(t) }
            return .none
        case "message_delta":
            if let d = o["delta"] as? [String: Any], let s = d["stop_reason"] as? String { stop = s }
            return .none
        case "message_stop":
            if stop == "refusal" { throw AIError.refused }
            if stop == "max_tokens" { throw AIError.truncated }
            return .finished
        case "error":
            let err = o["error"] as? [String: Any]
            throw AIError.http(status: 500, message: AIError.redact(err?["message"] as? String ?? "stream error", secrets: secrets))
        default:
            return .none
        }
    }
}

/// OpenAI-compatible `chat/completions` stream.
struct OpenAIStreamDecoder: ChatStreamDecoder {
    var secrets: [String?] = []
    mutating func step(_ e: SSEEvent) throws -> ChatStreamStep {
        let data = e.data.trimmingCharacters(in: .whitespaces)
        if data == "[DONE]" { return .finished }
        guard let o = AIClientSupport.jsonObject(Data(data.utf8)) else { return .none }
        if let err = o["error"] as? [String: Any] {
            throw AIError.http(status: 500, message: AIError.redact(err["message"] as? String ?? "stream error", secrets: secrets))
        }
        guard let choice = (o["choices"] as? [[String: Any]])?.first else { return .none }
        let delta = choice["delta"] as? [String: Any]
        if let r = delta?["refusal"] as? String, !r.isEmpty { throw AIError.refused }
        let finish = choice["finish_reason"] as? String
        let text = (delta?["content"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if finish == "content_filter" { throw AIError.refused }
        if finish == "length" {
            if let text { return .textThenError(text, .truncated) }   // Ollama sends the last words with finish_reason
            throw AIError.truncated
        }
        if let text { return .text(text) }
        return .none
    }
}

extension AIClientSupport {
    /// Sends `request` and yields text chunks decoded from its SSE response.
    static func textStream(http: AIHTTP, request: URLRequest, secrets: [String?],
                           decoder: ChatStreamDecoder) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                var decoder = decoder
                do {
                    let (bytes, resp) = try await http.bytes(for: request)
                    guard (200..<300).contains(resp.statusCode) else {
                        var body = Data()
                        for try await b in bytes { body.append(b); if body.count > 4096 { break } }
                        throw AIError.http(status: resp.statusCode, message: errorMessage(body, secrets: secrets))
                    }
                    var parser = SSEParser()
                    var line = Data()
                    func handle(_ events: [SSEEvent]) throws -> Bool {
                        for e in events {
                            switch try decoder.step(e) {
                            case .text(let t): cont.yield(t)
                            case .textThenError(let t, let err): cont.yield(t); throw err
                            case .finished: return true
                            case .none: break
                            }
                        }
                        return false
                    }
                    for try await b in bytes {
                        line.append(b)
                        if b == 0x0A {
                            if try handle(parser.feed(line)) { cont.finish(); return }
                            line.removeAll(keepingCapacity: true)
                        }
                    }
                    if try handle(parser.feed(line) + parser.finish()) { cont.finish(); return }
                    // The connection ended without the terminal event: the answer may be incomplete.
                    throw AIError.network("The connection ended before the answer was complete.")
                } catch is CancellationError {
                    cont.finish(throwing: AIError.cancelled)
                } catch let e as URLError {
                    cont.finish(throwing: request.url.map { AIHTTP.map(e, url: $0) } ?? AIError.network(e.localizedDescription))
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: Markdown blocks

struct AIMarkdownListItem: Equatable {
    var indent: Int
    var text: String
}

enum AIMarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String, text: String)
    case list(ordered: Bool, start: Int, items: [AIMarkdownListItem])
    case quote(String)
    case rule
}

/// Splits Markdown into blocks; inline syntax (bold, italics, code spans, links) stays in the text
/// for the view layer. Tolerant of half-written input (an unclosed code fence runs to the end).
enum AIMarkdown {
    static func blocks(_ source: String) -> [AIMarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [AIMarkdownBlock] = []
        var para: [String] = []
        var quote: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                flush()
                let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i]); i += 1
                }
                out.append(.code(language: lang, text: code.joined(separator: "\n")))
                i += 1
                continue
            }
            if t.isEmpty { flush(); i += 1; continue }
            if let h = heading(t) { flush(); out.append(h); i += 1; continue }
            if t.count >= 3, t.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), Set(t).count == 1 {
                flush(); out.append(.rule); i += 1; continue
            }
            if t.hasPrefix(">") {
                if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
                quote.append(String(t.dropFirst().drop(while: { $0 == " " })))
                i += 1
                continue
            }
            if let first = listItem(raw) {
                flush()
                var items = [first.item]
                let ordered = first.ordered
                let start = first.number
                i += 1
                while i < lines.count, let next = listItem(lines[i]), next.ordered == ordered {
                    items.append(next.item); i += 1
                }
                out.append(.list(ordered: ordered, start: start, items: items))
                continue
            }
            if !quote.isEmpty { flush() }
            para.append(t)
            i += 1
        }
        flush()
        return out
    }

    private static func heading(_ t: String) -> AIMarkdownBlock? {
        let hashes = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = t.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return .heading(level: hashes, text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ raw: String) -> (item: AIMarkdownListItem, ordered: Bool, number: Int)? {
        let spaces = raw.prefix(while: { $0 == " " || $0 == "\t" }).count
        let t = raw.trimmingCharacters(in: .whitespaces)
        let indent = spaces / 2
        if let c = t.first, "-*+".contains(c), t.dropFirst().first == " " {
            let text = t.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if text.isEmpty { return nil }
            return (AIMarkdownListItem(indent: indent, text: text), false, 1)
        }
        let digits = t.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let rest = t.dropFirst(digits.count)
            if let c = rest.first, c == "." || c == ")", rest.dropFirst().first == " " {
                let text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if text.isEmpty { return nil }
                return (AIMarkdownListItem(indent: indent, text: text), true, Int(digits) ?? 1)
            }
        }
        return nil
    }
}
