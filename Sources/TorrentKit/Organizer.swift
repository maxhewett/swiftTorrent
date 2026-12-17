import Foundation

/// Metadata and receipts only. The daemon persists every transfer and file selection.
public actor Library {
    private struct Index: Codable {
        var upgraded: Set<String>?
        var upgradeComplete: Bool?
        var grabs: [String: Grab] = [:]
        var receipts: [String: String] = [:]
    }
    private var index: Index
    private var lastItems: [Item] = []
    private let file: URL
    public init(root: URL) throws {
        file = root.appendingPathComponent("library.json")
        index = FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode(Index.self, from: Data(contentsOf: file)) : Index()
    }

    private func save(_ next: Index) throws {
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        index = next
    }

    var upgraded: Set<String> { index.upgraded ?? [] }
    var upgradeComplete: Bool { index.upgradeComplete == true }

    func finishUpgrade(handled: Set<String>, metadata: [String: Grab], cleaned: Set<String>, complete: Bool) throws {
        var next = index
        next.upgraded = handled
        next.upgradeComplete = complete
        for hash in cleaned where next.receipts[hash] == nil { next.receipts[hash] = "0.35" }
        next.grabs.merge(metadata) { current, _ in current }
        try save(next)
        lastItems.removeAll()
    }

    public func record(_ grab: Grab) throws {
        if let old = index.grabs[grab.hash] {
            guard old != grab else { return }
            if old.source.hasPrefix("manual-") && !grab.source.hasPrefix("manual-") { return }
        }
        var next = index
        next.grabs[grab.hash] = grab
        lastItems.removeAll()
        try save(next)
    }

    public func items(_ rows: [Transfer]) -> [Item] {
        if rows.count == lastItems.count && zip(rows, lastItems).allSatisfy({ $0 == $1.transfer }) {
            return lastItems
        }
        // A single active download shouldn't reparse release names for every idle seed.
        lastItems = rows.enumerated().map { position, transfer in
            if position < lastItems.count, lastItems[position].transfer == transfer { return lastItems[position] }
            return Item(transfer, grab: index.grabs[transfer.id])
        }
        return lastItems
    }

    public func usenetItems(_ queue: SABQueue) -> [Item] {
        queue.transfers.map { Item($0, grab: index.grabs[$0.id]) }
    }

    public var organizedIDs: Set<String> { Set(index.receipts.keys) }

    public func isOrganized(_ hash: String) -> Bool { index.receipts[hash] != nil }

    public static func destination(for item: Item, root: URL) throws -> URL {
        try destination(for: item, root: root, season: item.season)
    }

    static func destination(for item: Item, root: URL, season: Int?) throws -> URL {
        try destination(title: item.title, year: item.year, kind: item.kind, root: root, season: season)
    }

    static func destination(title: String, year: Int?, kind: LibraryKind, root: URL, season: Int?) throws -> URL {
        let bad = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var name = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { throw Failure("Invalid library title.") }
        if kind == .movie, let year, !name.hasSuffix("(\(year))") { name += " (\(year))" }
        var folder = root.appendingPathComponent(name, isDirectory: true)
        if kind == .tv, let season {
            folder.appendPathComponent(String(format: "Season %02d", season), isDirectory: true)
        }
        return folder
    }

    private let copier = MediaCopier()

    public func organizeFolder(_ plan: MediaPlan, trashOriginals: Bool) async throws {
        try await copier.apply(plan, trashOriginals: trashOriginals)
    }

    public func copy(_ item: Item, files: [PayloadFile], to root: URL) async throws -> URL {
        let destination = try await copier.copy(item, files: files, to: root)
        var next = index
        next.receipts[item.id] = destination.path
        try save(next)
        return destination
    }
}

/// Reuse Transmission's cumulative counters across launches and pauses.
public struct SeedCleanup: Equatable, Sendable {
    public var removeAtRatio: Bool
    public var minutes: Int

    public init(removeAtRatio: Bool = false, minutes: Int = 0) {
        self.removeAtRatio = removeAtRatio
        self.minutes = minutes
    }

    public func eligible(_ t: Transfer, ratio: Double) -> Bool {
        guard t.complete, t.error == 0, t.status == 6 || t.status == 0 else { return false }
        return (removeAtRatio && ratio > 0 && t.uploadRatio >= ratio) ||
            (minutes > 0 && (t.secondsSeeding ?? 0) / 60 >= minutes)
    }
}
