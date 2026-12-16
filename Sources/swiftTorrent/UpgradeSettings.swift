import Foundation
#if canImport(TorrentKit)
import TorrentKit
#endif

@MainActor
struct UpgradeSettings {
    let old: URL
    let root: URL
    let legacy: Bool
    private let defaults = UserDefaults.standard
    private let prefix = "swiftTorrent.settings."

    init(support: URL) {
        let fm = FileManager.default
        old = support.appendingPathComponent("swiftTorrent")
        let beta = support.appendingPathComponent("swiftTorrent Next")
        // Keep existing daemon configuration paths and credentials stable.
        let hasBeta = fm.fileExists(atPath: beta.appendingPathComponent("Engine/settings.json").path)
        root = hasBeta && !fm.fileExists(atPath: old.appendingPathComponent("Engine/settings.json").path) ? beta : old
        legacy = fm.fileExists(atPath: old.appendingPathComponent("torrents.json").path)
            || defaults.object(forKey: prefix + "webUIPort") != nil
            || defaults.object(forKey: prefix + "lastDownloadPath") != nil
            || defaults.object(forKey: prefix + "rpcUsername") != nil
    }

    var port: UInt16? {
        guard legacy else { return nil }
        let port = defaults.integer(forKey: prefix + "webUIPort")
        return port > 0 ? UInt16(exactly: port) : 8080
    }
    var username: String { defaults.string(forKey: prefix + "rpcUsername") ?? "" }
    var password: String { defaults.string(forKey: prefix + "rpcPassword") ?? "" }
    var paused: Set<String> { Set(defaults.stringArray(forKey: "swiftTorrent.pausedTorrentKeys") ?? []) }
    var cleaned: Set<String> { Set(defaults.stringArray(forKey: prefix + "cleanedTorrentKeys") ?? []) }

    private func folder(_ name: String, bookmark: String) -> String? {
        if let path = defaults.string(forKey: prefix + name), path.hasPrefix("/") { return path }
        guard let data = defaults.data(forKey: prefix + bookmark) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &stale).path
    }

    func apply(to model: ClientModel, api: Transmission, info: SessionInfo) async throws {
        guard !defaults.bool(forKey: "transmissionPreferencesImported") else { return }
        if root != old, let beta = defaults.persistentDomain(forName: "com.maxhewett.swiftTorrent.next") {
            for key in ["movies", "shows", "autoCopy", "queueMode", "queueOrder", "reduceMotion", "showTransferTypes"] {
                if let value = beta[key] { defaults.set(value, forKey: key) }
            }
        } else if legacy {
            let path = folder("lastDownloadPath", bookmark: "downloadBookmark") ?? info.downloadDir
            let count = defaults.integer(forKey: prefix + "maxActiveDownloads")
            let ratio = defaults.bool(forKey: prefix + "autoRemoveAfterSeedRatio")
            let limit = defaults.double(forKey: prefix + "seedRatioLimit")
            let duration = defaults.bool(forKey: prefix + "autoRemoveAfterSeedTime")
            let minutes = defaults.integer(forKey: prefix + "seedTimeLimitMinutes")
            try await api.configure(directory: path, limit: count > 0 ? count : info.downloadQueueSize,
                                    ratio: ratio ? (limit > 0 ? limit : 1.5) : 0)
            defaults.set(folder("lastMoviesPath", bookmark: "moviesBookmark") ?? "", forKey: "movies")
            defaults.set(folder("lastTVPath", bookmark: "tvBookmark") ?? "", forKey: "shows")
            defaults.set(defaults.bool(forKey: prefix + "autoCleanupEnabled"), forKey: "autoCopy")
            defaults.set(ratio, forKey: "cleanupAtRatio")
            defaults.set(duration ? (minutes > 0 ? minutes : 120) : 0, forKey: "cleanupMinutes")
        }
        model.movies = defaults.string(forKey: "movies") ?? ""
        model.shows = defaults.string(forKey: "shows") ?? ""
        model.autoCopy = defaults.bool(forKey: "autoCopy")
        model.cleanup = SeedCleanup(removeAtRatio: defaults.bool(forKey: "cleanupAtRatio"),
                                    minutes: defaults.integer(forKey: "cleanupMinutes"))
        defaults.set(true, forKey: "transmissionPreferencesImported")
    }
}
