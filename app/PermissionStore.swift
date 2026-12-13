import Foundation

extension Notification.Name {
    static let permissionStoreDidChange = Notification.Name("PermissionStoreDidChange")
}

typealias PermissionRecord = PermissionStore.PermissionRecord

/// Remembered per-origin permission decisions, persisted to
/// ~/Library/Application Support/newc/permissions.json. Main-thread API.
final class PermissionStore {
    struct PermissionRecord: Codable {
        let origin: String
        /// "camera", "microphone", "location", "clipboard", "downloads" or "other".
        let kind: String
        let allowed: Bool
        let date: Date
    }

    static let shared = PermissionStore()

    private var records: [PermissionRecord] = []
    private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        let dir = base.appendingPathComponent("newc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("permissions.json")
        load()
    }

    /// Kind names for the set flags of a bridge permission mask.
    static func kindNames(_ kinds: BRPermissionKind) -> [String] {
        var names: [String] = []
        if kinds.contains(.camera) { names.append("camera") }
        if kinds.contains(.microphone) { names.append("microphone") }
        if kinds.contains(.geolocation) { names.append("location") }
        if kinds.contains(.clipboard) { names.append("clipboard") }
        if kinds.contains(.multipleDownloads) { names.append("downloads") }
        if kinds.contains(.other) { names.append("other") }
        return names
    }

    func all() -> [PermissionRecord] {
        records.sorted { ($0.origin, $0.kind) < ($1.origin, $1.kind) }
    }

    /// Allow/deny only if every requested kind has the same stored decision.
    func decision(origin: String, kinds: BRPermissionKind) -> Bool? {
        let names = PermissionStore.kindNames(kinds)
        guard !names.isEmpty, !names.contains("other") else { return nil }
        var result: Bool?
        for name in names {
            guard let r = records.first(where: { $0.origin == origin && $0.kind == name }) else { return nil }
            if let existing = result, existing != r.allowed { return nil }
            result = r.allowed
        }
        return result
    }

    func set(origin: String, kinds: BRPermissionKind, allowed: Bool) {
        // "other" is never remembered.
        for name in PermissionStore.kindNames(kinds) where name != "other" {
            records.removeAll { $0.origin == origin && $0.kind == name }
            records.append(PermissionRecord(origin: origin, kind: name, allowed: allowed, date: Date()))
        }
        changed()
    }

    func remove(origin: String, kind: String) {
        records.removeAll { $0.origin == origin && $0.kind == kind }
        changed()
    }

    func removeAll() {
        records.removeAll()
        changed()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            records = try decoder.decode([PermissionRecord].self, from: data)
        } catch {
            let aside = fileURL.deletingLastPathComponent().appendingPathComponent("permissions.corrupt.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            records = []
        }
    }

    private func changed() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(records) { try? data.write(to: fileURL, options: .atomic) }
        NotificationCenter.default.post(name: .permissionStoreDidChange, object: nil)
    }
}
