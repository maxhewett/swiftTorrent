import Foundation

/// Group only the current filtered snapshot. A pack remains a single actionable transfer.
public enum QueueEntry: Identifiable, Sendable {
    case transfer(Item)
    case series(Series)

    public var id: String {
        switch self {
        case .transfer(let item): item.id
        case .series(let series): series.id
        }
    }

    public static func grouped(_ sorted: [Item]) -> [QueueEntry] {
        // Old grab scripts may only send TVDB IDs. Use a Sonarr ID as a
        // bridge when both IDs appear on another episode of the same series.
        var aliases = [Int: String]()
        for item in sorted where item.kind == .tv {
            if let local = item.grab?.mediaID, let key = item.seriesID, key.hasPrefix("tvdb:") {
                aliases[local] = key
            }
        }
        var groups = [String: [Item]]()
        var order = [String]()
        for item in sorted {
            let seriesKey = item.seriesID
            let alias = seriesKey?.hasPrefix("sonarr:") == true ? item.grab?.mediaID.flatMap { aliases[$0] } : nil
            let key = alias ?? seriesKey ?? item.id
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.compactMap { key in
            guard let items = groups[key], let first = items.first else { return nil }
            if items.count == 1 { return .transfer(first) }
            return .series(Series(id: key, items: items))
        }
    }
}

extension Item {
    public var seriesID: String? {
        guard kind == .tv else { return nil }
        if let value = grab?.ids["tvdbid"], let id = Int(value), id > 0 { return "tvdb:\(id)" }
        if let id = grab?.mediaID { return "sonarr:\(id)" }
        let key = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "show:\(key):\(year ?? 0)"
    }
}

public struct Series: Identifiable, Sendable {
    public struct Season: Identifiable, Sendable {
        public let id: String
        public let number: Int?
        public let items: [Item]
        public var title: String {
            guard let number else { return items.contains { $0.packSeasons.count > 1 } ? "Season packs" : "Unspecified season" }
            return number == 0 ? "Specials" : "Season \(number)"
        }
    }

    public let id: String
    public let cover: Item
    public let seasons: [Season]
    public let count: Int
    public let progress: Double
    public let download: Int64
    public let upload: Int64
    public let needsAttention: Bool
    public let hasTorrents: Bool
    public let hasUsenet: Bool

    fileprivate init(id: String, items: [Item]) {
        self.id = id
        count = items.count
        hasTorrents = items.contains { $0.transfer.job == nil }
        hasUsenet = items.contains { $0.transfer.job != nil }
        let bySeason = Dictionary(grouping: items, by: \.season)
        let sections = bySeason.map { number, rows in
            let ordered = rows.sorted { a, b in
                if a.episodes != b.episodes { return a.episodes.lexicographicallyPrecedes(b.episodes) }
                return a.id < b.id
            }
            return Season(id: "\(id)/\(number ?? -1)", number: number, items: ordered)
        }.sorted { ($0.number ?? .max) < ($1.number ?? .max) }
        seasons = sections
        let ordered = sections.lazy.flatMap(\.items)
        cover = ordered.first { $0.grab?.posterURL != nil } ??
            ordered.first { $0.grab?.mediaID != nil } ?? sections[0].items[0]
        var total = 0.0, done = 0.0
        var down: Int64 = 0, up: Int64 = 0
        for row in items {
            let t = row.transfer
            let size = max(0, Double(t.sizeWhenDone))
            total += size
            done += size * t.percentDone
            down += t.rateDownload
            up += t.rateUpload
        }
        progress = total > 0 ? min(1, max(0, done / total)) : 0
        download = down
        upload = up
        needsAttention = items.contains { $0.transfer.error != 0 }
    }
}
