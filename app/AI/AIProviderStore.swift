import Foundation

extension Notification.Name {
    static let aiProvidersDidChange = Notification.Name("newc.aiProvidersDidChange")
}

/// Provider list + active id in ai-providers.json (mode 0600, no secrets).
/// Main-thread API; writes are synchronous (the file is tiny).
final class AIProviderStore {
    private struct FileFormat: Codable {
        var version = 1
        var activeID: UUID?
        var providers: [AIProviderConfig]
    }

    static let shared = AIProviderStore(
        directory: (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support"))
            .appendingPathComponent("newc", isDirectory: true),
        credentials: .shared)

    private(set) var providers: [AIProviderConfig] = []
    private(set) var activeID: UUID?
    let fileURL: URL
    private let credentials: AICredentialStore

    init(directory: URL, credentials: AICredentialStore) {
        self.credentials = credentials
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        fileURL = directory.appendingPathComponent("ai-providers.json")
        load()
    }

    var activeProvider: AIProviderConfig? { activeID.flatMap(provider(id:)) }

    func provider(id: UUID) -> AIProviderConfig? { providers.first { $0.id == id } }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let f = try JSONDecoder().decode(FileFormat.self, from: data)
            providers = f.providers
            activeID = f.activeID.flatMap { id in f.providers.contains { $0.id == id } ? id : nil }
        } catch {
            let aside = fileURL.deletingLastPathComponent().appendingPathComponent("ai-providers.corrupt.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            providers = []
            activeID = nil
        }
    }

    func add(_ p: AIProviderConfig) {
        providers.append(p)
        changed()
    }

    func update(_ p: AIProviderConfig) {
        guard let i = providers.firstIndex(where: { $0.id == p.id }), providers[i] != p else { return }
        providers[i] = p
        changed()
    }

    func setActive(_ id: UUID?) {
        guard id == nil || provider(id: id!) != nil, id != activeID else { return }
        activeID = id
        changed()
    }

    func remove(id: UUID) {
        guard providers.contains(where: { $0.id == id }) else { return }
        providers.removeAll { $0.id == id }
        credentials.deleteAll(for: id)
        if activeID == id { activeID = nil }
        changed()
    }

    private func changed() {
        write()
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .aiProvidersDidChange, object: self)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .aiProvidersDidChange, object: self) }
        }
    }

    private func write() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(FileFormat(activeID: activeID, providers: providers)) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
