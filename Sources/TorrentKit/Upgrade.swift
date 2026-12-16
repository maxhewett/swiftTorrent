import Foundation

/// One-time import of the 0.35 manifest. Native libtorrent resume files are
/// never passed to Transmission or deleted. An imported hash is never replayed.
public enum Upgrade {
    struct Record: Decodable {
        let key, magnet, savePath: String
        let category, overrideQuery, overrideType: String?
        let overrideYear: Int?
    }

    struct Hint: Decodable {
        struct Episode: Decodable { let season, episode: Int }
        let type, title: String
        let arrID, year, tvdbID, tmdbID: Int?
        let episodes: [Episode]?
        let seasons: [Int]?
    }

    public struct Result: Sendable {
        public let imported: Int
        public let pending: Int
    }

    public typealias Add = @Sendable (_ magnet: String, _ category: String?, _ folder: String, _ paused: Bool) async throws -> String

    public static func restore(from old: URL, into library: Library, paused: Set<String>, cleaned: Set<String>,
                               existing: Set<String>, add: Add) async throws -> Result {
        let manifest = old.appendingPathComponent("torrents.json")
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifest.path), !(await library.upgradeComplete) else {
            return Result(imported: 0, pending: 0)
        }
        let decoder = JSONDecoder()
        let rows = try decoder.decode([Record].self, from: Data(contentsOf: manifest))
        let hintsFile = old.appendingPathComponent("arr-metadata.json")
        let hints = (try? decoder.decode([String: Hint].self, from: Data(contentsOf: hintsFile))) ?? [:]
        var handled = await library.upgraded
        var pending = 0
        var metadata = [String: Grab]()
        var imported = 0
        for row in rows {
            try Task.checkCancellation()
            let key = row.key.lowercased()
            guard !handled.contains(key) else { continue }
            guard key.count == 40, key.allSatisfy(\.isHexDigit), row.savePath.hasPrefix("/"),
                  row.magnet.lowercased().hasPrefix("magnet:?") else { pending += 1; continue }
            let hint = hints[key] ?? hints[row.key]
            let type = row.overrideType ?? hint?.type ?? row.category ?? ""
            let category = LibraryKind.match(type) ?? (type == "show" ? .tv : nil)
            if !existing.contains(key) {
                var directory: ObjCBool = false
                guard fm.fileExists(atPath: row.savePath, isDirectory: &directory), directory.boolValue else {
                    pending += 1
                    continue
                }
                do {
                    let id = try await add(row.magnet, row.category ?? category?.rawValue, row.savePath, paused.contains(key))
                    guard id == key else { pending += 1; continue }
                    imported += 1
                } catch {
                    pending += 1
                    continue
                }
            }
            if let name = row.overrideQuery ?? hint?.title, !name.isEmpty, let category, category != .other {
                var ids: [String: String] = [:]
                if let value = hint?.tvdbID { ids["tvdbid"] = String(value) }
                if let value = hint?.tmdbID { ids["tmdbid"] = String(value) }
                let episodes = hint?.episodes ?? []
                let seasons = Set((hint?.seasons ?? []) + episodes.map(\.season)).sorted()
                metadata[key] = Grab(key: key, service: category == .tv ? .sonarr : .radarr, mediaID: hint?.arrID,
                    title: name, year: row.overrideYear ?? hint?.year, season: seasons.count == 1 ? seasons[0] : nil,
                    episodes: seasons.count == 1 ? episodes.map(\.episode).sorted() : [], ids: ids, seasons: seasons)
            }
            handled.insert(key)
        }
        try await library.finishUpgrade(handled: handled, metadata: metadata, cleaned: cleaned, complete: pending == 0)
        return Result(imported: imported, pending: pending)
    }
}
