import AppKit

extension Notification.Name {
    /// Posted on every change to the download list. `object` is the updated BRDownloadInfo, or nil.
    static let downloadsDidChange = Notification.Name("newc.downloadsDidChange")
}

/// Receives every engine download; keeps this session's list (newest first).
final class DownloadManager: NSObject, BRDownloadDelegate {
    static let shared = DownloadManager()

    private(set) var downloads: [BRDownloadInfo] = []

    /// Rows worth showing (a destination has been chosen).
    var visibleDownloads: [BRDownloadInfo] { downloads.filter { $0.fullPath != nil } }

    static func isActive(_ info: BRDownloadInfo) -> Bool {
        info.fullPath != nil && (info.state == .inProgress || info.state == .paused)
    }

    var activeCount: Int { downloads.filter(DownloadManager.isActive).count }

    /// Overall progress 0...1 of active downloads with known size, nil if none active.
    var aggregateProgress: Double? {
        let active = downloads.filter(DownloadManager.isActive)
        guard !active.isEmpty else { return nil }
        let known = active.filter { $0.totalBytes > 0 }
        guard !known.isEmpty else { return 0 }
        let total = known.reduce(0) { $0 + $1.totalBytes }
        let got = known.reduce(0) { $0 + $1.receivedBytes }
        return Double(got) / Double(total)
    }

    func activeDownloads(for tab: BRTab) -> [BRDownloadInfo] {
        downloads.filter { DownloadManager.isActive($0) && $0.tab === tab }
    }

    func clearFinished() {
        downloads.removeAll { !DownloadManager.isActive($0) }
        NotificationCenter.default.post(name: .downloadsDidChange, object: nil)
    }

    // MARK: BRDownloadDelegate

    func downloadWants(toStart info: BRDownloadInfo, decide: @escaping (URL?, Bool) -> Void) {
        let prefs = Preferences.shared
        decide(prefs.downloadDirectory, prefs.askWhereToSave)
    }

    func downloadDidUpdate(_ info: BRDownloadInfo) {
        if let i = downloads.firstIndex(where: { $0.downloadId == info.downloadId }) {
            downloads[i] = info
        } else {
            downloads.insert(info, at: 0)
        }
        NotificationCenter.default.post(name: .downloadsDidChange, object: info)
    }
}
