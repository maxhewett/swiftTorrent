import CryptoKit
import Foundation
import Testing
@testable import TorrentKit

@Test func grabFormats() throws {
    let hash = String(repeating: "A", count: 40)
    let form = "downloadId=\(hash)&source=sonarr&title=A+Show%2B&seasonNumber=3&episodeNumbers=2%2C1&tvdbId=42"
    let show = try Grab(body: Data(form.utf8))
    #expect(show.hash == hash.lowercased())
    #expect(show.title == "A Show+")
    #expect(show.episodes == [1, 2])
    #expect(show.ids["tvdbid"] == "42")
    let json = try JSONSerialization.data(withJSONObject: ["downloadId": hash, "movie": ["title": "Film", "year": 2026]])
    let film = try Grab(body: json)
    #expect(film.kind == .movie && film.year == 2026)
}

@Test @MainActor func realEngine() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let binary = URL(fileURLWithPath: ".build/engine/MacOS/transmission-daemon")
    let engine = try Daemon(root: root, binary: binary, port: Int.random(in: 21000...30000), offline: true)
    let api = engine.rpc
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        let info = try await engine.start()
        #expect(info.version.hasPrefix("4.1"))
        try await api.configure(directory: root.path, limit: 3, ratio: 2)
        let changed = try await api.info()
        #expect(changed.downloadQueueSize == 3 && changed.seedRatioLimited)
        let key = String(repeating: "b", count: 40)
        let first = try await api.add(.magnet("magnet:?xt=urn:btih:\(key)&dn=Test"), category: "tv", paused: true)
        #expect(first == key)
        let bytes = Data("123".utf8)
        var torrent = Data("d4:infod6:lengthi3e4:name8:test.mkv12:piece lengthi16384e6:pieces20:".utf8)
        torrent += Data(Insecure.SHA1.hash(data: bytes))
        torrent += Data("7:privatei1eee".utf8)
        try bytes.write(to: root.appendingPathComponent("test.mkv"))
        let second = try await api.add(.torrent(torrent), category: "movie", paused: true)
        let rows = try await api.transfers()
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.eta != nil && $0.leftUntilDone != nil })
        #expect(rows.first(where: { $0.id == first })?.status == 0)
        let files = try await api.files(second)
        #expect(files.first?.name == "test.mkv")
        for level in FilePriority.allCases {
            try await api.perform(.priority([0], level), on: [second])
            let updated = try await api.files(second)
            #expect(updated.first?.priority == level.rawValue)
            #expect(updated.first?.wanted == true)
        }
        try await api.perform(.start, on: [first])
        let started = try await api.transfers()
        #expect(started.first(where: { $0.id == first })?.bandwidthPriority == 0)
        try await api.perform(.stop, on: [first])
        let stopped = try await api.transfers()
        #expect(stopped.first(where: { $0.id == first })?.status == 0)
        await engine.stop()
        _ = try await engine.start()
        let restored = try await api.transfers()
        #expect(Set(restored.map(\.id)) == [first, second])
        let restoredStatus = restored.first(where: { $0.id == first })?.status
        #expect(restoredStatus == 0)
        try await api.perform(.remove, on: [first, second])
        let empty = try await api.transfers()
        #expect(empty.isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("test.mkv").path))
    } catch {
        await engine.stop()
        throw error
    }
    await engine.stop()
}

func fixture(_ name: String, status: Int = 0, priority: Int = 0,
                     progress: Double = 1, directory: String = "/tmp", down: Int = 0, up: Int = 0,
                     seeded: Int = 0, ratio: Double = 0) throws -> Transfer {
    let values: [String: Any] = [
        "hash_string": String(repeating: String(name.prefix(1)), count: 40),
        "name": name, "download_dir": directory, "error_string": "", "labels": [String](),
        "status": status, "peers_connected": 0, "queue_position": 0, "bandwidth_priority": priority,
        "error": 0, "rate_download": down, "rate_upload": up, "size_when_done": 3,
        "added_date": 1, "percent_done": progress, "metadata_percent_complete": 1, "upload_ratio": ratio, "seconds_seeding": seeded
    ]
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(Transfer.self, from: JSONSerialization.data(withJSONObject: values))
}

@Test func sorting() throws {
    let rows = try [
        fixture("e", status: 6), fixture("a", status: 4, progress: 0.4),
        fixture("d"), fixture("b", status: 4, progress: 0.8), fixture("c", status: 3),
        fixture("f", priority: 1)
    ].map { Item($0, grab: nil) }
    #expect(Item.sorted(rows, by: .activity).map(\.title) == ["f", "b", "a", "c", "d", "e"])
    #expect(Item.sorted(rows, by: .title).map(\.title) == ["a", "b", "c", "d", "e", "f"])
}

@Test func speedOrderUsesBothDirectionsAndBreaksTiesByTitle() throws {
    let rows = try [
        fixture("alpha", down: 100), fixture("bravo", up: 100),
        fixture("charlie", down: 60, up: 60), fixture("delta")
    ].map { Item($0, grab: nil) }
    #expect(Item.sorted(rows, by: .speed).map(\.title) == ["charlie", "alpha", "bravo", "delta"])
}

@Test func libraryCopies() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let payload = root.appendingPathComponent("pack")
    try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let row = try fixture("a", directory: root.path)
    let form = "downloadId=\(row.id)&source=sonarr&title=Example&seasonNumber=2"
    try await library.record(Grab(body: Data(form.utf8)))
    let items = await library.items([row])
    let source = payload.appendingPathComponent("episode.mkv")
    try Data([1, 2, 3]).write(to: source)
    let file = PayloadFile(id: 0, name: "pack/episode.mkv", length: 3, done: 3, wanted: true, priority: 0)
    let folder = try await library.copy(items[0], files: [file], to: root)
    #expect(folder.path.hasSuffix("Example/Season 02"))
    let copy = folder.appendingPathComponent("episode.mkv")
    #expect(try Data(contentsOf: copy) == Data(contentsOf: source))
    let loaded = try Library(root: root)
    #expect(await loaded.isOrganized(row.id))
    try Data([3, 2, 1]).write(to: source)
    await #expect(throws: Failure.self) { try await library.copy(items[0], files: [file], to: root) }
    #expect(try Data(contentsOf: copy) == Data([1, 2, 3]))
}

@Test func manualNames() throws {
    let show = Item(try fixture("Example.Series.S02E03.1080p.mkv"), grab: nil)
    #expect(show.title == "Example Series" && show.kind == .tv && show.detail == "S02E03")
    let film = Item(try fixture("Example.Movie.2026.2160p.mkv"), grab: nil)
    #expect(film.title == "Example Movie" && film.year == 2026 && film.kind == .movie)
}

@Test func categoryNarrowsActivityAndSearchIndependently() throws {
    let rows = try [
        fixture("A.Film.2025.1080p.mkv", status: 4),
        fixture("B.Series.S01E04.1080p.mkv", status: 4),
        fixture("C.Film.2023.2160p.mkv", status: 0),
        fixture("Debian.iso", status: 6)
    ].map { Item($0, grab: nil) }
    var filter = TransferFilter()
    #expect(rows.filter(filter.matches).count == 4)
    filter.category = .movie
    #expect(rows.filter(filter.matchesCategory).map(\.title) == ["A Film", "C Film"])
    filter.activity = .downloading
    #expect(rows.filter(filter.matches).map(\.title) == ["A Film"])
    filter.search = "S01E04"
    #expect(rows.filter(filter.matches).isEmpty)
    filter.category = nil
    #expect(rows.filter(filter.matches).map(\.title) == ["B Series"])
    filter.search = "1080p"
    #expect(rows.filter(filter.matches).count == 2)
    filter = TransferFilter()
    filter.category = .other
    #expect(rows.filter(filter.matches).map(\.title) == ["Debian.iso"])
}
