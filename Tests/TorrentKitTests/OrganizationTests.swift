import Foundation
import Testing
@testable import TorrentKit

private func payload(_ path: String, wanted: Bool = true, done: Int64 = 3) -> PayloadFile {
    PayloadFile(id: 0, name: path, length: 3, done: done, wanted: wanted, priority: 0)
}

@Test func organizeSeasonPackAndReviewFolder() async throws {
    let fm = FileManager.default
    let source = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let input = source.appendingPathComponent("Show.S01-S02")
    let target = source.appendingPathComponent("TV")
    defer { try? fm.removeItem(at: source) }
    let paths = ["Season 1/01.mkv", "Season 02/02.mkv", "Show.S02E03.mp4", "Subs/Show.S02E03.en.srt",
                 "Specials/Extra.mkv", "show.nfo", "installer.pkg"]
    let data = Data([7, 8, 9])
    for name in paths {
        let file = input.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
    let item = Item(try fixture("Show.S01-S02", directory: source.path), grab: nil)
    #expect(item.season == nil && item.title == "Show")
    #expect(item.packSeasons == [1, 2])
    let files = paths.map { payload("Show.S01-S02/" + $0) } +
        [payload("Show.S01-S02/ignored.mkv", wanted: false), payload("Show.S01-S02/incomplete.mkv", done: 2)]
    let library = try Library(root: source)
    let destination = try await library.copy(item, files: files, to: target)
    #expect(destination.lastPathComponent == "Show")
    let review = try await MediaPlan.review(folder: input, title: "Show", kind: .tv, root: target)
    #expect(review.entries.count == 6)
    #expect(review.overlaps([source.path]))
    #expect(!review.overlaps([target.path]))
    try await library.organizeFolder(review, trashOriginals: false)
    for path in ["Season 01/01.mkv", "Season 02/02.mkv", "Season 02/Show.S02E03.mp4",
                 "Season 02/Subs/Show.S02E03.en.srt", "Season 00/Extra.mkv", "show.nfo"] {
        #expect(try Data(contentsOf: destination.appendingPathComponent(path)) == data)
    }
    #expect(!fm.fileExists(atPath: destination.appendingPathComponent("installer.pkg").path))
    #expect(fm.fileExists(atPath: input.appendingPathComponent(paths[0]).path))
}

@Test func planSingleEpisodeSeasonAndSonarrPacks() throws {
    let root = URL(fileURLWithPath: "/library")
    for release in ["Show.S03E05", "Show.3x05", "Show.Season.3", "Show.S03.1080p"] {
        let item = Item(try fixture(release), grab: nil)
        let plan = try MediaPlan(item: item, files: [payload("episode.mkv")], root: root)
        #expect(plan.entries[0].output.path == "/library/Show/Season 03/episode.mkv")
    }
    let row = try fixture("a")
    let json = #"{"downloadId":"\#(row.id)","series":{"title":"Show"},"episodes":[{"seasonNumber":2,"episodeNumber":3},{"seasonNumber":1,"episodeNumber":4}]}"#
    let grab = try Grab(body: Data(json.utf8))
    let item = Item(row, grab: grab)
    #expect(item.episodeLabel == "S01 + S02")
    #expect(item.season == nil && item.episodes.isEmpty)
    let plan = try MediaPlan(item: item, files: [payload("one/1x04.mkv"), payload("one/S02E03.mkv")], root: root)
    #expect(plan.entries.map(\.output.path) == ["/library/Show/Season 01/1x04.mkv", "/library/Show/Season 02/S02E03.mkv"])
    for invalid in [["../S01E01.mkv"], ["unknown.mkv"], ["Season 2/S02E03.mkv", "S02E03.mkv"]] {
        #expect(throws: Failure.self) {
            try MediaPlan(item: item, files: invalid.map { payload($0) }, root: root)
        }
    }
}

@Test func automaticCleanupRequiresSeedingThresholdAndCompletion() throws {
    let policy = SeedCleanup(removeAtRatio: true, minutes: 10)
    #expect(try policy.eligible(fixture("a", status: 6, seeded: 600), ratio: 1.5))
    #expect(try policy.eligible(fixture("b", ratio: 1.5), ratio: 1.5))
    #expect(try !policy.eligible(fixture("c", status: 4, progress: 0.5, seeded: 900), ratio: 1.5))
    #expect(try !policy.eligible(fixture("d", status: 2, seeded: 900), ratio: 1.5))
    #expect(try !policy.eligible(fixture("e", seeded: 599, ratio: 1.4), ratio: 1.5))
    #expect(try !SeedCleanup().eligible(fixture("f", seeded: 999, ratio: 10), ratio: 1.5))
}

@Test @MainActor func upgradeLegacyQueueAndRPC() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let port = Int.random(in: 31000...39999)
    let engine = try Daemon(root: root, binary: URL(fileURLWithPath: ".build/engine/MacOS/transmission-daemon"),
                            port: port, offline: true)
    let api = engine.rpc
    let key = String(repeating: "a", count: 40)
    let other = String(repeating: "b", count: 40)
    let offline = root.appendingPathComponent("unmounted")
    let file = root.appendingPathComponent("torrents.json")
    let manifest = try JSONSerialization.data(withJSONObject: [
        ["key": key, "magnet": "magnet:?xt=urn:btih:\(key)&dn=Test", "savePath": root.path, "category": "tv"],
        ["key": other, "magnet": "magnet:?xt=urn:btih:\(other)", "savePath": offline.path]
    ])
    try manifest.write(to: file)
    try Data(#"{"\#(key)":{"type":"show","title":"Example","tvdbID":17,"seasons":[1,2]}}"#.utf8)
        .write(to: root.appendingPathComponent("arr-metadata.json"))
    let library = try Library(root: root)
    let add: Upgrade.Add = { try await api.add(.magnet($0), category: $1, folder: $2, paused: $3) }
    do {
        _ = try await engine.start()
        let result = try await Upgrade.restore(from: root, into: library, paused: [key], cleaned: [key], existing: [], add: add)
        #expect(result.imported == 1 && result.pending == 1)
        let rows = try await api.transfers(includeSeedTime: true)
        let first = try #require(rows.first)
        #expect(first.id == key && first.status == 0 && first.labels == ["tv"])
        #expect(first.secondsSeeding == 0)
        #expect(first.downloadDir == root.path)
        let item = try #require(await library.items(rows).first)
        #expect(item.title == "Example" && item.packSeasons == [1, 2])
        #expect(await library.isOrganized(key))
        try await api.perform(.remove, on: [key])
        try fm.createDirectory(at: offline, withIntermediateDirectories: true)
        let reopened = try Library(root: root)
        let retry = try await Upgrade.restore(from: root, into: reopened, paused: [other], cleaned: [], existing: [], add: add)
        #expect(retry.imported == 1 && retry.pending == 0)
        #expect(try await api.transfers().map(\.id) == [other])
        #expect(await reopened.upgradeComplete)
        #expect(try Data(contentsOf: file) == manifest)

        let proxy = LegacyRPC(username: "a", password: "b", enginePort: port, enginePassword: engine.password)
        let headers = ["Host: 127.0.0.1", "Authorization: Basic YTpi"]
        let body = Data(#"{"method":"session-get"}"#.utf8)
        let unauthorized = await proxy.forward([headers[0]], body: body)
        #expect(String(decoding: unauthorized, as: UTF8.self).hasPrefix("HTTP/1.1 401"))
        let badLogin = await proxy.forward([headers[0], "Authorization: Basic YTpj"], body: nil)
        #expect(String(decoding: badLogin, as: UTF8.self).hasPrefix("HTTP/1.1 401"))
        let browser = await proxy.forward(headers + ["Origin: https://example.org"], body: nil)
        #expect(String(decoding: browser, as: UTF8.self).hasPrefix("HTTP/1.1 403"))
        let response = String(decoding: await proxy.forward(headers, body: body), as: UTF8.self)
        #expect(response.hasPrefix("HTTP/1.1 409"))
        let token = try #require(response.components(separatedBy: "\r\n").first { $0.hasPrefix("X-Transmission-Session-Id: ") })
        let success = String(decoding: await proxy.forward(headers + [token], body: body), as: UTF8.self)
        #expect(success.hasPrefix("HTTP/1.1 200") && success.contains("rpc-version"))

        // Exercise the old shared HTTP port, including the real session challenge.
        let legacyPort = UInt16.random(in: 40000...45000)
        let listener = try GrabServer(port: legacyPort, legacy: proxy, onError: { Issue.record(Comment(rawValue: $0)) }) {
            try await reopened.record($0)
        }
        defer { listener.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let base = URL(string: "http://127.0.0.1:\(legacyPort)")!
        var request = URLRequest(url: base.appendingPathComponent("transmission/rpc"), timeoutInterval: 3)
        request.httpMethod = "GET"
        request.setValue("Basic YTpi", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var challenge: HTTPURLResponse?
        for _ in 0..<20 {
            do {
                let (_, reply) = try await session.data(for: request)
                challenge = reply as? HTTPURLResponse
                break
            } catch let error as URLError where error.code == .cannotConnectToHost {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        #expect(challenge?.statusCode == 409)
        let header = "X-Transmission-Session-Id"
        request.setValue(try #require(challenge?.value(forHTTPHeaderField: header)), forHTTPHeaderField: header)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (sessionData, reply) = try await session.data(for: request)
        #expect((reply as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: sessionData, as: UTF8.self).contains("rpc-version"))
        let unauthenticated = URLRequest(url: base.appendingPathComponent("transmission/rpc"))
        let (_, rejected) = try await session.data(for: unauthenticated)
        #expect((rejected as? HTTPURLResponse)?.statusCode == 401)
        #expect((rejected as? HTTPURLResponse)?.value(forHTTPHeaderField: header) == nil)
        let (_, callbackProbe) = try await session.data(from: base.appendingPathComponent("api/arr/grab"))
        #expect((callbackProbe as? HTTPURLResponse)?.statusCode == 404)
        request.url = base.appendingPathComponent("api/arr/grab")
        request.httpBody = Data("downloadId=\(other)&source=radarr&title=Movie".utf8)
        let (_, callback) = try await session.data(for: request)
        #expect((callback as? HTTPURLResponse)?.statusCode == 200)
        let updatedRows = try await api.transfers()
        #expect(await reopened.items(updatedRows).first?.title == "Movie")
    } catch {
        await engine.stop()
        throw error
    }
    await engine.stop()
}
