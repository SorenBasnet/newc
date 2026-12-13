import Foundation

extension Notification.Name {
    static let historyDidChange = Notification.Name("newc.historyDidChange")
}

/// Browsing history: one entry per URL (visit count + last visit), newest last in `entries`.
/// Main-thread API; JSON persistence is debounced and written atomically on a utility queue.
final class HistoryStore {
    struct Entry: Codable, Equatable {
        var url: String
        var title: String
        var lastVisit: Date
        var visitCount: Int
    }

    static let shared = HistoryStore()
    static let maxEntries = 5000
    /// Only real web pages are recorded; about:, data:, javascript:, chrome:, blob: ... are skipped.
    static let recordedSchemes: Set<String> = ["http", "https", "file", "ftp"]

    private(set) var entries: [Entry] = []
    private let fileURL: URL
    private let queue = DispatchQueue(label: "newc.history.io", qos: .utility)
    private var pendingWrite: DispatchWorkItem?

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        let dir = base.appendingPathComponent("newc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            entries = try decoder.decode([Entry].self, from: data)
        } catch {
            // Keep the unreadable file as history.corrupt.json (replacing an older one), start fresh.
            let aside = fileURL.deletingLastPathComponent().appendingPathComponent("history.corrupt.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            entries = []
        }
    }

    static func shouldRecord(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return recordedSchemes.contains(scheme)
    }

    func record(url: URL, title: String) {
        guard HistoryStore.shouldRecord(url) else { return }
        let key = url.absoluteString
        if let i = entries.firstIndex(where: { $0.url == key }) {
            var e = entries.remove(at: i)
            e.lastVisit = Date()
            e.visitCount += 1
            if !title.isEmpty { e.title = title }
            entries.append(e)
        } else {
            entries.append(Entry(url: key, title: title, lastVisit: Date(), visitCount: 1))
            if entries.count > HistoryStore.maxEntries {
                entries.removeFirst(entries.count - HistoryStore.maxEntries)
            }
        }
        changed()
    }

    func updateTitle(url: URL, title: String) {
        guard !title.isEmpty, let i = entries.lastIndex(where: { $0.url == url.absoluteString }),
              entries[i].title != title else { return }
        entries[i].title = title
        changed()
    }

    func remove(urls: Set<String>) {
        entries.removeAll { urls.contains($0.url) }
        changed()
    }

    func clear() {
        entries.removeAll()
        pendingWrite?.cancel()
        let url = fileURL
        queue.async { try? FileManager.default.removeItem(at: url) }
        NotificationCenter.default.post(name: .historyDidChange, object: nil)
    }

    /// Newest first.
    func recent(_ count: Int) -> [Entry] { Array(entries.suffix(count).reversed()) }

    /// Newest first, filtered by a case-insensitive match on title or URL.
    func search(_ query: String) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let all = entries.reversed()
        if q.isEmpty { return Array(all) }
        return all.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.url.localizedCaseInsensitiveContains(q) }
    }

    private func changed() {
        NotificationCenter.default.post(name: .historyDidChange, object: nil)
        pendingWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.writeNow() }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func writeNow() {
        let snapshot = entries
        let url = fileURL
        queue.async { HistoryStore.write(snapshot, to: url) }
    }

    /// Write immediately and wait (used when the app is about to quit).
    func flush() {
        pendingWrite?.cancel()
        pendingWrite = nil
        let snapshot = entries
        let url = fileURL
        queue.sync { HistoryStore.write(snapshot, to: url) }
    }

    private static func write(_ entries: [Entry], to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
