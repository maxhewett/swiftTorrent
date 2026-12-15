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
    enum Match: Hashable, Sendable { case local(Int), external(Int), download(String) }
    let match: Match

    public init?(_ item: Item) {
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
            match = .download(item.id)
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
    private let images = NSCache<NSNumber, CGImage>()
    private var mapping: [String: Int] = [:]
    private var loadedMapping = false
    private var queueExpires = Date.distantPast
    private var queueTask: Task<[String: Int], Error>?
    private var lookupTasks: [Int: Task<Int?, Error>] = [:]
    private var artworkTasks: [Int: Task<CGImage?, Never>] = [:]
    private var misses: [PosterRequest.Match: Date] = [:]
    private var refreshAfter: [Int: Date] = [:]
    private var nextTrim = Date.distantPast
    private static let week: TimeInterval = 7 * 86400
    fileprivate static let maxBytes = 8 * 1024 * 1024

    public init(server: MediaServer, root: URL) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: LocalImages(), delegateQueue: nil)
        self.init(server: server, root: root) { request in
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
        images.totalCostLimit = 8 * 1024 * 1024
        images.countLimit = 48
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
        if !refresh, let image = images.object(forKey: NSNumber(value: id)), refreshAfter[id, default: .distantPast] > Date() {
            return image
        }
        if let task = artworkTasks[id] { return await task.value }
        if !refresh, let retry = misses[.local(id)], retry > Date() { return nil }
        let task = Task(priority: .utility) { await self.load(id, refresh: refresh) }
        artworkTasks[id] = task
        let result = await task.value
        artworkTasks[id] = nil
        if let result {
            misses[.local(id)] = nil
            images.setObject(result, forKey: NSNumber(value: id), cost: result.bytesPerRow * result.height)
        } else {
            misses[.local(id)] = Date().addingTimeInterval(300)
        }
        return result
    }

    private func resolve(_ match: PosterRequest.Match) async throws -> Int? {
        if case .local(let id) = match { return id }
        let file = directory.appendingPathComponent("matches.json")
        if !loadedMapping {
            mapping = (try? JSONDecoder().decode([String:Int].self, from: Data(contentsOf: file))) ?? [:]
            loadedMapping = true
        }
        let key: String
        switch match {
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
            if let task = queueTask { return try await task.value[hash] }
            guard queueExpires <= Date() else { return nil }
            queueExpires = Date().addingTimeInterval(60)
            let task = Task { try await self.queueMatches() }
            queueTask = task
            defer { queueTask = nil }
            let matches = try await task.value
            mapping.merge(matches) { _, new in new }
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(mapping).write(to: file, options: .atomic)
        return mapping[key]
    }

    private func queueMatches() async throws -> [String:Int] {
        struct Page: Decodable {
            struct Record: Decodable { let downloadId: String?; let seriesId, movieId: Int? }
            let records: [Record]
            let totalRecords: Int
        }
        var result: [String:Int] = [:]
        for page in 1...10 {
            let request = server.request("queue", query: [
                URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "pageSize", value: "100")
            ])
            let response = try JSONDecoder().decode(Page.self, from: await fetch(request))
            for row in response.records {
                if let hash = row.downloadId?.lowercased(), [40, 64].contains(hash.count), hash.allSatisfy(\.isHexDigit),
                   let id = server.service == .sonarr ? row.seriesId : row.movieId, id > 0 {
                    result[hash] = id
                }
            }
            if response.records.isEmpty || page * 100 >= response.totalRecords { break }
        }
        return result
    }

    private func load(_ id: Int, refresh: Bool) async -> CGImage? {
        let file = directory.appendingPathComponent("\(id).jpg")
        let cached = (try? Data(contentsOf: file)).flatMap(Self.thumbnail)
        let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if !refresh, let cached, let date, date.timeIntervalSinceNow > -Self.week {
            refreshAfter[id] = date.addingTimeInterval(Self.week)
            return cached
        }
        do {
            let data = try await fetch(server.request("mediacover/\(id)/poster-500.jpg"))
            guard let image = Self.thumbnail(data) else { throw Failure("Invalid poster.") }
            refreshAfter[id] = Date().addingTimeInterval(Self.week)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let jpeg = NSMutableData()
            if let output = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
                if CGImageDestinationFinalize(output) { try? (jpeg as Data).write(to: file, options: .atomic) }
            }
            trimIfNeeded()
            return image
        } catch {
            refreshAfter[id] = Date().addingTimeInterval(300)
            return cached
        }
    }

    static func thumbnail(_ data: Data) -> CGImage? {
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480, kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func trimIfNeeded() {
        guard nextTrim < Date() else { return }
        nextTrim = Date().addingTimeInterval(3600)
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
