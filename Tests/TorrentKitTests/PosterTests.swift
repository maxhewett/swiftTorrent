import Foundation
import Testing
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import TorrentKit

private func picture() throws -> Data {
    let context = try #require(CGContext(data: nil, width: 500, height: 750, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 500, height: 750))
    let data = NSMutableData()
    let output = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(output))
    return data as Data
}

private actor Responses {
    var paths: [String] = []
    let data: Data
    let unavailable: Bool

    init(_ data: Data, offline: Bool = false) {
        self.data = data
        unavailable = offline
    }

    func respond(_ request: URLRequest) async throws -> Data {
        let url = try #require(request.url)
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "sample-key")
        #expect(!url.absoluteString.contains("sample-key"))
        paths.append(url.path)
        if unavailable { throw Failure("Offline") }
        try await Task.sleep(for: .milliseconds(10))
        switch url.lastPathComponent {
        case "status": return Data(#"{"appName":"Sonarr","version":"4.0"}"#.utf8)
        case "series":
            #expect(url.query == "tvdbId=123")
            return Data(#"[{"id":11,"tvdbId":999},{"id":7,"tvdbId":123}]"#.utf8)
        case "movie":
            #expect(url.query == "tmdbId=789")
            return Data(#"[{"id":8,"tmdbId":789}]"#.utf8)
        case "queue":
            let hash = String(repeating: "A", count: 40)
            return Data(#"{"totalRecords":1,"records":[{"downloadId":"\#(hash)","seriesId":7}]}"#.utf8)
        default: return data
        }
    }
}

private func lookup(_ title: String = "a", fields: String = "mediaId=7", source: String = "sonarr") throws -> PosterRequest {
    let row = try fixture(title)
    let body = Data("downloadId=\(row.id)&source=\(source)&title=Example&\(fields)".utf8)
    return try #require(PosterRequest(Item(row, grab: Grab(body: body))))
}

private func endpoint(_ service: MediaService = .sonarr) throws -> MediaServer {
    try MediaServer(service: service, address: "https://example.invalid/media/\(service.rawValue)/", key: "sample-key")
}

@Test func mediaIDsAndLegacyGrabs() throws {
    let id = String(repeating: "d", count: 40)
    let body = Data(#"{"downloadId":"\#(id)","id":999,"series":{"id":42,"title":"Example","tvdbId":89}}"#.utf8)
    let grab = try Grab(body: body)
    #expect(grab.mediaID == 42)
    #expect(try lookup(fields: "mediaId=-1&tvdbId=123").match == .external(123))
    #expect(try lookup(fields: "mediaId=0&tmdbId=789", source: "radarr").match == .external(789))
    let old = Data(#"{"hash":"\#(id)","source":"radarr","title":"Example","episodes":[],"ids":{"tmdbid":"789"}}"#.utf8)
    #expect(try JSONDecoder().decode(Grab.self, from: old).mediaID == nil)
    for host in ["ftp://localhost", "http://user:pass@host", "http://server/?apiKey=secret", "https://host#fragment"] {
        #expect(throws: Failure.self) { try MediaServer(service: .radarr, address: host, key: "key") }
    }
}

@Test func simultaneousEpisodesShareOneScaledImageAndPersistOffline() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let network = Responses(try picture())
    let server = try endpoint()
    let store = PosterStore(server: server, root: root, fetch: network.respond)
    #expect(try await store.test() == "Sonarr 4.0")
    async let a = store.poster(for: try lookup("a", fields: "tvdbId=123"))
    async let b = store.poster(for: try lookup("b", fields: "tvdbId=123"))
    async let c = store.poster(for: try lookup("c"))
    let results = try await [a,b,c]
    #expect(results.allSatisfy { $0?.height == 480 && $0?.width == 320 })
    let paths = await network.paths
    #expect(paths.count == 3)
    #expect(paths.contains("/media/Sonarr/api/v3/mediacover/7/poster-500.jpg"))
    let offline = Responses(Data(), offline: true)
    let restart = PosterStore(server: server, root: root, fetch: offline.respond)
    let request = try lookup(fields: "tvdbId=123")
    #expect(await restart.poster(for: request)?.height == 480)
    #expect(await offline.paths.isEmpty)
    let jpg = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.first { $0.pathExtension == "jpg" })
    try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: jpg.path)
    let stale = PosterStore(server: server, root: root, fetch: offline.respond)
    #expect(await stale.poster(for: request)?.height == 480)
    #expect(await offline.paths.count == 1)
}

@Test func queueMatchesOnlyExactHashesAndCachesMisses() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let network = Responses(try picture())
    let store = PosterStore(server: try endpoint(), root: root, fetch: network.respond)
    let known = try lookup(fields: "")
    let missing = try lookup("f", fields: "")
    async let match = store.poster(for: known)
    async let miss = store.poster(for: missing)
    let results = await [match, miss]
    #expect(results[0] != nil && results[1] == nil)
    #expect(await store.poster(for: missing) == nil)
    #expect(await network.paths.count == 2)
}

@Test func invalidPosterIsNotCachedOrRetriedOnEveryDraw() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let network = Responses(Data("<html>Login</html>".utf8))
    let store = PosterStore(server: try endpoint(.radarr), root: root, fetch: network.respond)
    let movie = try lookup(fields: "tmdbId=789", source: "radarr")
    #expect(await store.poster(for: movie) == nil)
    #expect(await store.poster(for: movie) == nil)
    #expect(await network.paths == ["/media/Radarr/api/v3/movie", "/media/Radarr/api/v3/mediacover/8/poster-500.jpg"])
    #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).allSatisfy { !$0.hasSuffix(".jpg") })
}

@Test func manualRefreshAndDifferentServersUseSeparateCaches() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let network = Responses(try picture())
    let store = PosterStore(server: try endpoint(), root: root, fetch: network.respond)
    let show = try lookup()
    #expect(await store.poster(for: show) != nil)
    #expect(await store.poster(for: show) != nil)
    #expect(await network.paths.count == 1)
    #expect(await store.poster(for: show, refresh: true) != nil)
    #expect(await network.paths.count == 2)
    let other = PosterStore(server: try endpoint(.radarr), root: root, fetch: network.respond)
    let movie = try lookup(source: "radarr")
    #expect(await other.poster(for: movie) != nil)
    #expect(await network.paths.count == 3)
    await #expect(throws: Failure.self) { try await other.test() }
}
