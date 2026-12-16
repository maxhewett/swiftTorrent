import Foundation

/// Metadata and receipts only. The daemon persists every transfer and file selection.
public actor Library {
    private struct Index: Codable {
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

    public func record(_ grab: Grab) throws {
        guard index.grabs[grab.hash] != grab else { return }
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

    public func isOrganized(_ hash: String) -> Bool { index.receipts[hash] != nil }

    public static func destination(for item: Item, root: URL) throws -> URL {
        let bad = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var name = item.title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { throw Failure("Invalid library title.") }
        if item.kind == .movie, let year = item.year, !name.hasSuffix("(\(year))") { name += " (\(year))" }
        var folder = root.appendingPathComponent(name, isDirectory: true)
        if item.kind == .tv, let season = item.season {
            folder.appendPathComponent(String(format: "Season %02d", season), isDirectory: true)
        }
        return folder
    }

    private let copier = MediaCopier()

    public func copy(_ item: Item, files: [PayloadFile], to root: URL) async throws -> URL {
        let destination = try await copier.copy(item, files: files, to: root)
        var next = index
        next.receipts[item.id] = destination.path
        try save(next)
        return destination
    }
}

// A slow disk or NAS must not block grab callbacks or transfer snapshots.
private actor MediaCopier {
    private static let media: Set<String> = [
        "avi", "mkv", "m4v", "mp4", "mov", "mpg", "mpeg", "m2ts", "ts", "webm", "wmv",
        "flac", "mp3", "m4a", "wav", "ogg", "srt", "ass", "ssa", "sub", "sup", "vtt", "idx", "nfo"
    ]

    /// Preserve the payload for seeding. Stage a copy before publishing it so
    /// interrupted imports never leave a partial file at its final name.
    func copy(_ item: Item, files: [PayloadFile], to root: URL) throws -> URL {
        guard item.transfer.complete else { throw Failure("Wait for the download to finish.") }
        let fm = FileManager.default
        let source = URL(fileURLWithPath: item.transfer.downloadDir).resolvingSymlinksInPath()
        let destination = try Library.destination(for: item, root: root)
        let base = root.resolvingSymlinksInPath().path + "/"
        var count = 0
        for file in files where file.wanted && file.done == file.length {
            let parts = file.name.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) else {
                throw Failure("Invalid file path in torrent.")
            }
            let input = source.appendingPathComponent(file.name).resolvingSymlinksInPath()
            guard Self.media.contains(input.pathExtension.lowercased()) else { continue }
            let relative = parts.count > 1 ? parts.dropFirst().joined(separator: "/") : file.name
            let output = destination.appendingPathComponent(relative)
            guard input.path.hasPrefix(source.path + "/"), output.resolvingSymlinksInPath().path.hasPrefix(base),
                  try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Failure("File outside the selected folder.")
            }
            if fm.fileExists(atPath: output.path) {
                guard fm.contentsEqual(atPath: input.path, andPath: output.path) else {
                    throw Failure("A different copy of \(output.lastPathComponent) already exists.")
                }
            } else {
                let parent = output.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                let temp = parent.appendingPathComponent(".swiftTorrent-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: temp) }
                try fm.copyItem(at: input, to: temp)
                try fm.moveItem(at: temp, to: output)
            }
            count += 1
        }
        guard count > 0 else { throw Failure("No completed media files selected.") }
        return destination
    }
}
