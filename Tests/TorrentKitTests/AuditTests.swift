import Foundation
import Testing
@testable import TorrentKit

@Test func magnetHintsAndCorrectionsPersist() async throws {
    let name = ReleaseHint.magnetName("magnet:?xt=urn:btih:ABC&dn=A%2BB+Show.S01-S02.1080p")
    let hint = ReleaseHint(name)
    #expect(hint.title == "A+B Show")
    #expect(hint.kind == .tv && hint.pack == [1, 2])
    #expect(ReleaseHint.magnetName("magnet:?xt=urn:btih:noTitle").isEmpty)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let transfer = try fixture("abc.S01-S02")
    let match = MediaMatch(title: "Forests", kind: .tv, year: 2022, mediaID: 12,
                           ids: ["tvdbid": "55"], seasons: [3], episodes: [4, 5])
    try await Library(root: root).record(match.grab(key: transfer.id))
    let items = try await Library(root: root).items([transfer])
    let row = try #require(items.first)
    #expect(row.seriesID == "tvdb:55" && row.episodeLabel == "S03E04E05")
    #expect(row.detail.contains("Manual"))
    #expect(PosterRequest(row) == PosterRequest(service: .sonarr, localID: 12))
}

private actor Catalogue {
    var requests = 0
    func respond(_ request: URLRequest) -> Data {
        requests += 1
        #expect(request.url?.lastPathComponent == "series" && request.url?.query == nil)
        return Data(#"[{"id":12,"title":"Blue Planet","year":2001,"tvdbId":23}]"#.utf8)
    }
}

@Test func matchesStayLocalAndReuseCatalogue() async throws {
    let server = try MediaServer(service: .sonarr, address: "http://localhost:8989", key: "sample-key")
    let catalogue = Catalogue()
    let store = PosterStore(server: server, root: FileManager.default.temporaryDirectory) { await catalogue.respond($0) }
    let hits = try await store.matches("blue")
    #expect(hits.first?.ids["tvdbid"] == "23")
    #expect(try await store.matches("planet") == hits)
    #expect(await catalogue.requests == 1)
}

private struct Sandbox {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    var roots: FolderAudit.Roots {
        .init(downloads: path("Downloads").path, movies: path("Movies").path, shows: path("TV").path)
    }
    func path(_ relative: String) -> URL { root.appendingPathComponent(relative) }
    func clean() { try? FileManager.default.removeItem(at: root) }
    init(_ files: [String]) throws {
        let fm = FileManager.default
        for name in ["Downloads", "Movies", "TV"] { try fm.createDirectory(at: path(name), withIntermediateDirectories: true) }
        for name in files {
            var url = path(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("123".utf8).write(to: url)
            while url.path.count > root.path.count {
                try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: url.path)
                url.deleteLastPathComponent()
            }
        }
    }
}

@Test func discoveryDefersWorkAndProtectsLiveFiles() async throws {
    let box = try Sandbox(["Downloads/Waves.S01-S02/Season 1/01.mkv", "Downloads/Waves.S01-S02/Season 2/02.mkv",
                           "Downloads/Busy.2020.mkv", "TV/Waves/S03/03.mkv", "Movies/One.Day.2019/Film.mp4"])
    defer { box.clean() }
    let audit = FolderAudit()
    try FileManager.default.createSymbolicLink(at: box.path("Downloads/Linked.2020.mkv"), withDestinationURL: box.path("Downloads/Busy.2020.mkv"))
    try Data("test".utf8).write(to: box.path("Downloads/Recent.2020.mkv"))
    let rows = try await audit.scan(box.roots, protected: [box.path("Downloads/Busy.2020.mkv").path]).proposals
    #expect(rows.count == 3)
    let pack = try #require(rows.first { $0.action == .copy })
    let review = try await audit.preview(pack, protected: [])
    #expect(review.plan?.entries.count == 2)
    #expect(!FileManager.default.fileExists(atPath: box.path("TV/Waves/Season 01").path))
    let library = try Library(root: box.root)
    try await audit.apply(review, protected: [], library: library) { [] }
    #expect(FileManager.default.fileExists(atPath: box.path("TV/Waves/Season 02/02.mkv").path))
    #expect(FileManager.default.fileExists(atPath: box.path("Downloads/Waves.S01-S02/Season 1/01.mkv").path))
    let season = try #require(rows.first { $0.destination.lastPathComponent == "Season 03" })
    let rename = try await audit.preview(season, protected: [])
    await #expect(throws: Failure.self) {
        try await audit.apply(rename, protected: [], library: library) { [season.source.appendingPathComponent("03.mkv").path] }
    }
    try await audit.apply(rename, protected: [], library: library) { [] }
    #expect(FileManager.default.fileExists(atPath: box.path("TV/Waves/Season 03/03.mkv").path))
}

@Test func auditRejectsStaleChangesAndUnequalCopies() async throws {
    let box = try Sandbox(["Downloads/City.1931.mkv", "Movies/City (1931)/City.1931.mkv",
                           "Movies/Other.2020/other.mp4", "Downloads/Busy.S01/ep.mkv.part"])
    defer { box.clean() }
    let audit = FolderAudit()
    let library = try Library(root: box.root)
    let rows = try await audit.scan(box.roots, protected: []).proposals
    let movie = try #require(rows.first { $0.source.lastPathComponent == "City.1931.mkv" })
    try Data("456".utf8).write(to: box.path("Movies/City (1931)/City.1931.mkv"))
    let review = try await audit.preview(movie, protected: [])
    #expect(review.duplicates)
    await #expect(throws: Failure.self) {
        try await audit.apply(review, protected: [], library: library) { [] }
    }
    #expect(try Data(contentsOf: movie.source) == Data("123".utf8))
    let partial = try #require(rows.first { $0.source.lastPathComponent == "Busy.S01" })
    await #expect(throws: Failure.self) { try await audit.preview(partial, protected: []) }
    let other = try #require(rows.first { $0.action == .rename })
    let rename = try await audit.preview(other, protected: [])
    try FileManager.default.createDirectory(at: other.destination, withIntermediateDirectories: true)
    await #expect(throws: Failure.self) {
        try await audit.apply(rename, protected: [], library: library) { [] }
    }
    #expect(FileManager.default.fileExists(atPath: other.source.path))
    let nested = FolderAudit.Roots(downloads: box.root.path, movies: box.roots.movies, shows: "")
    await #expect(throws: Failure.self) { try await audit.scan(nested, protected: []) }
}

@Test func auditHandlesCategoryFoldersAndRechecksBeforeCleanup() async throws {
    let box = try Sandbox(["Downloads/Movies/Arrival.2016.mkv", "Movies/Arrival (2016)/Arrival.2016.mkv",
                           "Downloads/Movies/Seeding.2025.mp4", "Downloads/TV/Mars.S01E01.mkv"])
    defer { box.clean() }
    let audit = FolderAudit()
    let library = try Library(root: box.root)
    let rows = try await audit.scan(box.roots, protected: [box.path("Downloads/Movies/Seeding.2025.mp4").path]).proposals
    #expect(rows.count == 2)
    let movie = try #require(rows.first { $0.kind == .movie })
    let review = try await audit.preview(movie, protected: [])
    #expect(review.duplicates)
    await #expect(throws: Failure.self) {
        try await audit.apply(review, protected: [], library: library) { [movie.source.path] }
    }
    #expect(FileManager.default.fileExists(atPath: movie.source.path))
    let episode = try #require(rows.first { $0.kind == .tv })
    let copy = try await audit.preview(episode, protected: [])
    try Data("4567".utf8).write(to: episode.source)
    await #expect(throws: Failure.self) {
        try await audit.apply(copy, protected: [], library: library) { [] }
    }
    #expect(!FileManager.default.fileExists(atPath: episode.destination.path))
}

@Test func reviewQueueAdvancesWithinEachListAndStopsAtTheEnd() async throws {
    let box = try Sandbox(["Downloads/Waves.S01E01.mkv", "Downloads/City.Lights.1931.mkv",
                           "Movies/One.Day.2019/Film.mp4", "TV/Waves/S03/03.mkv"])
    defer { box.clean() }
    let rows = try await FolderAudit().scan(box.roots, protected: []).proposals
    var queue = ReviewQueue()
    queue.refresh(rows)
    #expect(queue.total == 4)
    #expect(queue.pending.map(\.action) == [.copy, .copy, .rename, .rename])
    let ordered = queue.pending
    queue.review(ordered[3])
    queue.postpone(ordered[3])
    #expect(queue.current == ordered.first)
    queue.postpone(ordered[0])
    #expect(queue.current == ordered[1])
    queue.complete(ordered[0], as: .copied)
    #expect(queue.done.isEmpty)
    queue.complete(ordered[1], as: .kept)
    #expect(queue.current == ordered[2])
    queue.complete(ordered[2], as: .renamed)
    #expect(queue.current == nil && queue.pending.isEmpty)
    #expect(queue.done.map(\.outcome) == [.kept, .renamed])
    queue.show(.later)
    #expect(queue.remaining == [ordered[0], ordered[3]])
    queue.review(ordered[0])
    queue.complete(ordered[0], as: .copied)
    #expect(queue.current == ordered[3])
    queue.show(.done)
    #expect(queue.current == nil && queue.total == 4)
    #expect(FileManager.default.fileExists(atPath: ordered[3].source.path))
}

@Test func rescanRetainsOnlyUnchangedDeferrals() async throws {
    let box = try Sandbox(["Downloads/Waves.S01E01.mkv", "Downloads/City.Lights.1931.mkv", "TV/Waves/S03/03.mkv"])
    defer { box.clean() }
    let audit = FolderAudit()
    var queue = ReviewQueue()
    queue.refresh(try await audit.scan(box.roots, protected: []).proposals)
    let ordered = queue.pending
    try #require(ordered.count == 3)
    queue.postpone(ordered[0])
    queue.postpone(ordered[1])
    queue.review(ordered[2])
    queue.complete(ordered[2], as: .skipped)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)],
                                          ofItemAtPath: ordered[1].source.path)
    queue.refresh(try await audit.scan(box.roots, protected: []).proposals)
    #expect(queue.later == [ordered[0]])
    #expect(queue.done.isEmpty && queue.pending.count == 2)
    queue.review(ordered[1])
    #expect(queue.current == nil)
    #expect(queue.pending.first?.source == ordered[1].source)
}
