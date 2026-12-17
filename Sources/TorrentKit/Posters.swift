import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum MediaService: String, CaseIterable, Codable, Sendable {
    case sonarr = "Sonarr", radarr = "Radarr"
    public var defaultURL: String { self == .sonarr ? "http://127.0.0.1:8989" : "http://127.0.0.1:7878" }
}

public struct PosterRequest: Hashable, Sendable {
    public let service: MediaService
    enum Match: Hashable, Sendable { case local(Int), external(Int), download(String), artwork }
    let match: Match
    public let posterURL: URL?
    public var useRemoteFirst: Bool {
        if case .local = match { return false }
        return posterURL != nil
    }

    public init(service: MediaService, localID: Int) {
        self.service = service
        match = .local(localID)
        posterURL = nil
    }

    public init?(_ result: MediaMatch) {
        service = result.service
        posterURL = result.posterURL
        if let id = result.mediaID { match = .local(id) }
        else if let id = result.ids[service == .sonarr ? "tvdbid" : "tmdbid"].flatMap(Int.init), id > 0 {
            match = .external(id)
        } else if posterURL != nil { match = .artwork }
        else { return nil }
    }

    public init?(_ item: Item) {
        posterURL = item.grab?.posterURL
        switch item.grab?.kind ?? item.kind {
        case .movie: service = .radarr
        case .tv: service = .sonarr
        case .other: return nil
        }
        if let id = item.grab?.mediaID {
            match = .local(id)
        } else if let value = item.grab?.ids[service == .sonarr ? "tvdbid" : "tmdbid"], let id = Int(value), id > 0 {
            match = .external(id)
        } else {
            if posterURL != nil { match = .artwork }
            else if item.grab?.source.hasPrefix("manual-") == true { return nil }
            else { match = .download(item.id) }
        }
    }
}

public struct MediaServer: Sendable {
    public let service: MediaService
    public let base: URL
    private let key: String

    public init(service: MediaService, address: String, key: String) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address, encodingInvalidCharacters: false),
              ["https", "http"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw Failure("Enter the server URL including http or https, without credentials or query parameters.")
        }
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !self.key.isEmpty, !self.key.contains(where: \.isWhitespace) else { throw Failure("Enter an API key.") }
        self.service = service
        base = url
    }

    func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var url = base.appending(path: "api/v3").appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        return request
    }
}

// Never follow redirects with a service credential or load remote URLs from metadata.
private final class LocalImages: NSObject, URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if max(totalBytesWritten, totalBytesExpectedToWrite) > PosterStore.maxBytes { downloadTask.cancel() }
    }


    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public actor PosterStore {
    typealias Fetch = @Sendable (URLRequest) async throws -> Data
    private let server: MediaServer
    private let directory: URL
    private let fetch: Fetch
    private let images: PosterImages
    private var mapping: [String: Int] = [:]
    private var loadedMapping = false
    private var queueExpires = Date.distantPast
    private var queueTask: Task<QueueMatches, Error>?
    private var recent = QueueMatches()
    private var lookupTasks: [Int: Task<Int?, Error>] = [:]
    private var misses: [PosterRequest.Match: Date] = [:]
    fileprivate static let maxBytes = 8 * 1024 * 1024

    public init(server: MediaServer, root: URL) {
        self.init(server: server, root: root, fetch: Self.transport())
    }

    static func transport() -> Fetch {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: LocalImages(), delegateQueue: nil)
        return { request in
            let (temporary, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if [401, 403].contains(status) { throw Failure("The server rejected this API key.") }
                throw Failure("Server returned HTTP \(status). Check the URL and base path.")
            }
            let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= Self.maxBytes else { throw Failure("The server response is too large.") }
            return try Data(contentsOf: temporary)
        }
    }

    init(server: MediaServer, root: URL, fetch: @escaping Fetch) {
        self.server = server
        let namespace = "\(server.service.rawValue)|\(server.base.absoluteString)"
        let digest = SHA256.hash(data: Data(namespace.utf8)).map { String(format: "%02x", $0) }.joined()
        directory = root.appendingPathComponent(digest, isDirectory: true)
        self.fetch = fetch
        images = PosterImages(directory: directory, fetch: fetch)
    }

    /// An explicit title search includes titles the user hasn't added to *arr.
    /// Do not send magnet links, hashes, or file paths in this request.
    public func lookup(_ title: String) async throws -> [MediaMatch] {
        let term = try SearchTerm.clean(title)
        let tv = server.service == .sonarr
        let request = server.request(tv ? "series/lookup" : "movie/lookup",
                                     query: [.init(name: "term", value: term)])
        let data = try await fetch(request)
        struct Record: Decodable {
            struct Image: Decodable { let coverType, remoteUrl, url: String? }
            let title: String?
            let id, year, tvdbId, tmdbId: Int?
            let imdbId, remotePoster: String?
            let images: [Image]?
        }
        let rows = try JSONDecoder().decode([Record].self, from: data)
        return rows.prefix(20).compactMap { row in
            guard let title = row.title, !title.isEmpty else { return nil }
            var ids = [String:String]()
            if let id = row.tvdbId, tv, id > 0 { ids["tvdbid"] = String(id) }
            if let id = row.tmdbId, id > 0 { ids["tmdbid"] = String(id) }
            ids["imdbid"] = row.imdbId
            let poster = row.images?.first { $0.coverType?.lowercased() == "poster" }
            let link = [row.remotePoster, poster?.remoteUrl, poster?.url].compactMap { value in
                value.flatMap { URL(string: $0) }.flatMap(PosterImages.permitted)
            }.first
            return MediaMatch(title: title, kind: tv ? .tv : .movie, year: row.year.flatMap { $0 > 0 ? $0 : nil },
                              mediaID: row.id, ids: ids, posterURL: link)
        }
    }

    private var catalogue: (Date, [MediaMatch])?

    // Search locally. Neither magnet links nor release names leave this Mac.
    public func matches(_ text: String) async throws -> [MediaMatch] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let entries: [MediaMatch]
        if let cached = catalogue, cached.0.timeIntervalSinceNow > -300 {
            entries = cached.1
        } else {
            struct Record: Decodable { let id: Int; let title: String; let year, tvdbId, tmdbId: Int? }
            let tv = server.service == .sonarr
            let data = try await fetch(server.request(tv ? "series" : "movie"))
            entries = try JSONDecoder().decode([Record].self, from: data).map { row in
                MediaMatch(title: row.title, kind: tv ? .tv : .movie, year: row.year, mediaID: row.id,
                    ids: (tv ? row.tvdbId : row.tmdbId).map { [tv ? "tvdbid" : "tmdbid": String($0)] } ?? [:])
            }
            catalogue = (Date(), entries)
        }
        return Array(entries.lazy.filter { $0.title.localizedCaseInsensitiveContains(query) }.prefix(20))
    }

    public func test() async throws -> String {
        struct Status: Decodable { let appName, version: String }
        let data = try await fetch(server.request("system/status"))
        guard let status = try? JSONDecoder().decode(Status.self, from: data),
              status.appName.lowercased() == server.service.rawValue.lowercased() else {
            throw Failure("This URL did not return a \(server.service.rawValue) status. Check its base path.")
        }
        return "\(status.appName) \(status.version)"
    }

    public func poster(for request: PosterRequest, refresh: Bool = false) async -> CGImage? {
        guard request.service == server.service, !Task.isCancelled else { return nil }
        if refresh {
            misses[request.match] = nil
            if case .download(let hash) = request.match, mapping[hash] == nil { queueExpires = .distantPast }
        }
        if let retry = misses[request.match], retry > Date() { return nil }
        guard let id = try? await resolve(request.match), id > 0 else {
            misses[request.match] = Date().addingTimeInterval(120)
            return nil
        }
        guard !Task.isCancelled else { return nil }
        return await images.image(key: String(id), request: server.request("mediacover/\(id)/poster-500.jpg"), refresh: refresh)
    }

    public func webPoster(_ request: PosterRequest) async -> Data? {
        guard let image = await poster(for: request), let id = try? await resolve(request.match) else { return nil }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("\(id).jpg")) { return data }
        return PosterImages.jpeg(image)
    }

    private func resolve(_ match: PosterRequest.Match) async throws -> Int? {
        if case .local(let id) = match { return id }
        readMapping()
        let key: String
        switch match {
        case .artwork: return nil
        case .local(let id): return id
        case .external(let external):
            key = "external-\(external)"
            if let id = mapping[key] { return id }
            if let task = lookupTasks[external] { return try await task.value }
            let series = server.service == .sonarr
            let request = server.request(series ? "series" : "movie",
                query: [URLQueryItem(name: series ? "tvdbId" : "tmdbId", value: String(external))])
            let task = Task<Int?, Error> { [fetch] in
                struct Entry: Decodable { let id: Int; let tvdbId, tmdbId: Int? }
                let entries = try JSONDecoder().decode([Entry].self, from: await fetch(request))
                return entries.first { (series ? $0.tvdbId : $0.tmdbId) == external }?.id
            }
            lookupTasks[external] = task
            defer { lookupTasks[external] = nil }
            guard let match = try await task.value else { return nil }
            mapping[key] = match
        case .download(let hash):
            key = hash
            if let id = mapping[key] { return id }
            return try await currentQueue().ids[hash]
        }
        saveMapping()
        return mapping[key]
    }

    private var matchesFile: URL { directory.appendingPathComponent("matches.json") }

    private func readMapping() {
        guard !loadedMapping else { return }
        mapping = (try? JSONDecoder().decode([String:Int].self, from: Data(contentsOf: matchesFile))) ?? [:]
        loadedMapping = true
    }

    private func saveMapping() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(mapping).write(to: matchesFile, options: .atomic)
    }

    private struct QueueMatches: Sendable {
        var ids: [String: Int] = [:]
        var metadata: [String: Grab] = [:]
    }

    /// One paged lookup feeds both visible covers and transfer metadata.
    public func queueMetadata() async throws -> [String: Grab] {
        try await currentQueue().metadata
    }

    private func currentQueue() async throws -> QueueMatches {
        if let task = queueTask { return try await task.value }
        guard queueExpires <= Date() else { return recent }
        queueExpires = Date().addingTimeInterval(60)
        let task = Task { try await self.queueMatches() }
        queueTask = task
        defer { queueTask = nil }
        recent = try await task.value
        readMapping()
        if recent.ids.contains(where: { mapping[$0.key] != $0.value }) {
            mapping.merge(recent.ids) { _, new in new }
            saveMapping()
        }
        return recent
    }

    private func queueMatches() async throws -> QueueMatches {
        struct Page: Decodable {
            struct Media: Decodable {
                let id, year, tvdbId, tmdbId: Int?
                let title: String?
            }
            struct Episode: Decodable { let seasonNumber, episodeNumber: Int? }
            struct Record: Decodable {
                let downloadId: String?
                let seriesId, movieId, seasonNumber: Int?
                let series, movie: Media?
                let episode: Episode?
            }
            let records: [Record]
            let totalRecords: Int
        }
        var result = QueueMatches()
        var records = [String: [Page.Record]]()
        let tv = server.service == .sonarr
        for page in 1...10 {
            var query = [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "pageSize", value: "100"),
                         URLQueryItem(name: tv ? "includeSeries" : "includeMovie", value: "true")]
            if tv { query.append(URLQueryItem(name: "includeEpisode", value: "true")) }
            let response = try JSONDecoder().decode(Page.self, from: await fetch(server.request("queue", query: query)))
            for row in response.records {
                guard let raw = row.downloadId, let key = DownloadID.key(raw) else { continue }
                records[key, default: []].append(row)
            }
            if response.records.isEmpty || page * 100 >= response.totalRecords { break }
        }
        for (key, rows) in records {
            // A season pack can occur once for every episode in Sonarr.
            let ids = Set(rows.compactMap { tv ? $0.seriesId ?? $0.series?.id : $0.movieId ?? $0.movie?.id })
            guard ids.count == 1, let id = ids.first, id > 0 else { continue }
            result.ids[key] = id
            guard let media = tv ? rows.first?.series : rows.first?.movie,
                  let title = media.title, !title.isEmpty else { continue }
            let seasons = Set(rows.compactMap { $0.episode?.seasonNumber ?? $0.seasonNumber })
            let episodes = Set(rows.compactMap { $0.episode?.episodeNumber })
            var external = [String: String]()
            if let value = media.tvdbId, value > 0 { external["tvdbid"] = String(value) }
            if let value = media.tmdbId, value > 0 { external["tmdbid"] = String(value) }
            result.metadata[key] = Grab(key: key, service: server.service, mediaID: id, title: title,
                year: media.year, season: seasons.count == 1 ? seasons.first : nil,
                episodes: seasons.count > 1 ? [] : episodes.sorted(), ids: external, seasons: seasons.sorted())
        }
        return result
    }

}

/// A common, bounded image cache. Only the local store can supply authenticated
/// requests. Lookup artwork always uses a fresh request without credentials.
public actor PosterImages {
    private let directory: URL
    private let fetch: PosterStore.Fetch
    private let images = NSCache<NSString, CGImage>()
    private var tasks: [String: Task<CGImage?, Never>] = [:]
    private var refreshAfter: [String: Date] = [:]
    private var misses: [String: Date] = [:]
    private var nextTrim = Date.distantPast
    private static let week: TimeInterval = 7 * 86400

    public init(root: URL) {
        self.init(directory: root.appendingPathComponent("Lookup"), fetch: PosterStore.transport())
    }

    init(directory: URL, fetch: @escaping PosterStore.Fetch) {
        self.directory = directory
        self.fetch = fetch
        images.totalCostLimit = 8 * 1024 * 1024
        images.countLimit = 48
    }

    static func permitted(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil, !url.path.isEmpty,
              let host = url.host?.lowercased(),
              ["image.tmdb.org", "artworks.thetvdb.com", "thetvdb.com", "www.thetvdb.com",
               "artworks-static.thetvdb.com", "walter.trakt.tv", "walter-r2.trakt.tv"].contains(host)
        else { return nil }
        return url
    }

    public func remote(_ url: URL, refresh: Bool = false) async -> CGImage? {
        guard Self.permitted(url) != nil else { return nil }
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return await image(key: key, request: URLRequest(url: url, timeoutInterval: 8), refresh: refresh)
    }

    fileprivate func image(key: String, request: URLRequest, refresh: Bool) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if !refresh, let image = images.object(forKey: key as NSString), refreshAfter[key, default: .distantPast] > Date() {
            return image
        }
        if let task = tasks[key] { return await task.value }
        if !refresh, let retry = misses[key], retry > Date() { return nil }
        let task = Task(priority: .utility) { await self.load(key, request: request, refresh: refresh) }
        tasks[key] = task
        let result = await task.value
        tasks[key] = nil
        if let result {
            misses[key] = nil
            images.setObject(result, forKey: key as NSString, cost: result.bytesPerRow * result.height)
        } else {
            misses[key] = Date().addingTimeInterval(300)
        }
        return result
    }

    public static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    private func load(_ id: String, request: URLRequest, refresh: Bool) async -> CGImage? {
        let file = directory.appendingPathComponent("\(id).jpg")
        let cached = (try? Data(contentsOf: file)).flatMap(Self.thumbnail)
        let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if !refresh, let cached, let date, date.timeIntervalSinceNow > -Self.week {
            refreshAfter[id] = date.addingTimeInterval(Self.week)
            return cached
        }
        do {
            let data = try await fetch(request)
            guard let image = Self.thumbnail(data) else { throw Failure("Invalid poster.") }
            refreshAfter[id] = Date().addingTimeInterval(Self.week)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let jpeg = Self.jpeg(image) { try? jpeg.write(to: file, options: .atomic) }
            trimIfNeeded()
            return image
        } catch {
            refreshAfter[id] = Date().addingTimeInterval(300)
            return cached
        }
    }

    static func thumbnail(_ data: Data) -> CGImage? {
        guard data.count <= PosterStore.maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480, kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func trimIfNeeded() {
        guard nextTrim < Date() else { return }
        nextTrim = Date().addingTimeInterval(3600)
        refreshAfter = refreshAfter.filter { $0.value > Date() }
        misses = misses.filter { $0.value > Date() }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        var entries: [(URL, Date, Int)] = []
        for file in files where file.pathExtension == "jpg" {
            let values = try? file.resourceValues(forKeys: keys)
            entries.append((file, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0))
        }
        var total = 0
        for (file, _, size) in entries.sorted(by: { $0.1 > $1.1 }) {
            total += size
            if total > 64 * 1024 * 1024 { try? fm.removeItem(at: file) }
        }
    }
}
