import Foundation

public enum QueueActivity: String, CaseIterable, Sendable {
    case all = "All Transfers", downloading = "Downloading", queued = "Queued", seeding = "Seeding"
    case paused = "Paused", errors = "Needs Attention"

    public func matches(_ item: Item) -> Bool {
        switch self {
        case .all: true
        case .downloading: item.transfer.status == 4
        case .queued: [1, 3, 5].contains(item.transfer.status)
        case .seeding: item.transfer.status == 6
        case .paused: item.transfer.status == 0
        case .errors: item.transfer.error != 0
        }
    }
}

public struct TransferFilter: Equatable, Sendable {
    public enum Source: String, Sendable { case torrent = "Torrent", usenet = "Usenet" }
    public var source: Source?
    public func matchesSource(_ item: Item) -> Bool {
        source == nil || source == (item.transfer.job == nil ? .torrent : .usenet)
    }
    public var activity = QueueActivity.all
    public var category: LibraryKind?
    public var search = ""

    public init() {}

    public func matchesCategory(_ item: Item) -> Bool {
        category == nil || item.kind == category
    }

    public func matches(_ item: Item) -> Bool {
        matchesSource(item) && matchesCategory(item) && activity.matches(item) &&
            (search.isEmpty || item.title.localizedCaseInsensitiveContains(search) ||
             item.transfer.name.localizedCaseInsensitiveContains(search) ||
             item.detail.localizedCaseInsensitiveContains(search) ||
             item.transfer.sourceName.localizedCaseInsensitiveContains(search) ||
             item.transfer.job?.cat?.localizedCaseInsensitiveContains(search) == true)
    }
}
