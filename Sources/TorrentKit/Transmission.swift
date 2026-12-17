import Foundation

public struct Transfer: Decodable, Identifiable, Equatable, Sendable {
    // The Transmission decoder can only create torrent identities. SAB actions
    // keep the original case-sensitive job alongside the common display fields.
    public enum Source: Decodable, Equatable, Sendable {
        case torrent(String)
        case usenet(SABJob, queuePaused: Bool)

        public init(from decoder: Decoder) throws {
            self = .torrent(try decoder.singleValueContainer().decode(String.self))
        }
    }

    private enum CodingKeys: String, CodingKey {
        case source = "hashString"
        case name, downloadDir, errorString, labels, status, peersConnected, queuePosition, bandwidthPriority, error
        case secondsSeeding
        case rateDownload, rateUpload, sizeWhenDone, addedDate, eta, leftUntilDone, percentDone, metadataPercentComplete, uploadRatio
    }

    public let source: Source
    public var id: String {
        switch source {
        case .torrent(let hash): hash.lowercased()
        case .usenet(let job, _): job.id.lowercased()
        }
    }
    public var job: SABJob? {
        if case .usenet(let job, _) = source { return job }
        return nil
    }
    public var individuallyPaused: Bool { job?.paused ?? (status == 0) }
    public var sourceName: String { job == nil ? "Torrent" : "Usenet" }
    public let name, downloadDir, errorString: String
    public let labels: [String]
    public let status, peersConnected, queuePosition, bandwidthPriority, error: Int
    public let rateDownload, rateUpload, sizeWhenDone, addedDate: Int64
    public let eta, leftUntilDone: Int64?
    public let secondsSeeding: Int64?
    public let percentDone, metadataPercentComplete, uploadRatio: Double
    public var complete: Bool { job == nil && metadataPercentComplete == 1 && percentDone == 1 && sizeWhenDone > 0 }
    public var needsFileChoice: Bool {
        job == nil && metadataPercentComplete >= 1 && sizeWhenDone == 0 && status == 0
    }
    public var state: String {
        if needsFileChoice { return "Files skipped" }
        if case .usenet(let job, let queuePaused) = source {
            return queuePaused && !job.paused ? "Queue paused" : job.status
        }
        switch status {
        case 0: return "Paused"
        case 1, 2: return "Checking"
        case 3, 5: return "Queued"
        case 4: return metadataPercentComplete < 1 ? "Fetching metadata" : "Downloading"
        case 6: return "Seeding"
        default: return "Waiting"
        }
    }
    public var active: Bool { rateDownload > 0 || rateUpload > 0 || status == 2 }
    static let fields = [
        "hash_string", "name", "download_dir", "error_string", "labels", "status", "peers_connected",
        "queue_position", "bandwidth_priority", "error", "rate_download", "rate_upload", "size_when_done",
        "added_date", "percent_done", "metadata_percent_complete", "upload_ratio", "eta", "left_until_done"
    ]
}

public enum FilePriority: Int, CaseIterable, Sendable {
    case high = 1, normal = 0, low = -1
    public var label: String {
        switch self {
        case .high: "High"
        case .normal: "Normal"
        case .low: "Low"
        }
    }

    var field: String {
        switch self {
        case .high: "priority_high"
        case .normal: "priority_normal"
        case .low: "priority_low"
        }
    }
}

public struct PayloadFile: Identifiable, Sendable, Equatable, Encodable {
    public let id: Int
    public let name: String
    public let length, done: Int64
    public let wanted: Bool
    public let priority: Int
}

public struct Failure: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum Command: Sendable {
    case start, stop, remove, category(String, existing: [String])
    case wanted([Int], Bool), priority([Int], FilePriority), relocate(String)
}

public struct SessionInfo: Decodable, Sendable {
    public let configDir, downloadDir, version: String
    public let downloadQueueSize: Int
    public let seedRatioLimited: Bool
    public let seedRatioLimit: Double
}

/// Only the daemon owns torrent state. No local copy of resume data or peer state.
public actor Transmission {
    private let url: URL
    private let auth: String
    private var sessionID: String?
    private let session: URLSession
    private var sequence = 0

    public init(port: Int, password: String) {
        url = URL(string: "http://127.0.0.1:\(port)/transmission/rpc")!
        auth = "Basic " + Data("swiftTorrent:\(password)".utf8).base64EncodedString()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = [:]
        session = URLSession(configuration: config)
    }

    private struct Response<Value: Decodable>: Decodable {
        struct RPCError: Decodable {
            let message: String
            let data: Details?
            struct Details: Decodable { let errorString: String? }
        }
        let result: Value?
        let error: RPCError?
    }
    private struct Empty: Decodable {}

    private func call<T: Decodable>(_ method: String, _ params: [String: Any] = [:], as: T.Type) async throws -> T {
        sequence += 1
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": sequence, "method": method, "params": params
        ])
        let header = "X-Transmission-Session-Id"
        for attempt in 0...1 {
            request.setValue(sessionID, forHTTPHeaderField: header)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure("Invalid engine response.") }
            if http.statusCode == 409, attempt == 0, let next = http.value(forHTTPHeaderField: header) {
                sessionID = next
                continue
            }
            guard http.statusCode == 200 else { throw Failure("Engine returned HTTP \(http.statusCode).") }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let reply = try decoder.decode(Response<T>.self, from: data)
            if let error = reply.error { throw Failure(error.data?.errorString ?? error.message) }
            guard let result = reply.result else { throw Failure("Missing engine response for \(method).") }
            return result
        }
        throw Failure("Engine session expired.")
    }

    public func info() async throws -> SessionInfo {
        try await call("session_get", ["fields": ["config_dir", "download_dir", "version",
            "download_queue_size", "seed_ratio_limited", "seed_ratio_limit"]], as: SessionInfo.self)
    }

    public func configure(directory: String, limit: Int, ratio: Double) async throws {
        _ = try await call("session_set", ["download_dir": directory, "download_queue_enabled": true,
            "download_queue_size": max(1, limit), "seed_ratio_limited": ratio > 0,
            "seed_ratio_limit": max(0, ratio)], as: Empty.self)
    }

    public func transfers(includeSeedTime: Bool = false) async throws -> [Transfer] {
        struct List: Decodable { let torrents: [Transfer] }
        let fields = includeSeedTime ? Transfer.fields + ["seconds_seeding"] : Transfer.fields
        return try await call("torrent_get", ["fields": fields], as: List.self).torrents
    }

    private static func validHash(_ hash: String) -> Bool {
        [40, 64].contains(hash.utf8.count) && hash.allSatisfy(\.isHexDigit)
    }

    public func files(_ hash: String) async throws -> [PayloadFile] {
        guard Self.validHash(hash) else { throw Failure("A torrent hash is required.") }
        struct List: Decodable {
            struct Item: Decodable {
                struct File: Decodable { let name: String; let length, bytesCompleted: Int64 }
                struct Stats: Decodable { let wanted: Bool; let priority: Int }
                let files: [File]
                let fileStats: [Stats]
            }
            let torrents: [Item]
        }
        let list = try await call("torrent_get", ["fields": ["files", "file_stats"], "ids": [hash]], as: List.self)
        guard let item = list.torrents.first, item.files.count == item.fileStats.count else {
            throw Failure("File list is unavailable.")
        }
        return item.files.enumerated().map { i, file in
            PayloadFile(id: i, name: file.name, length: file.length, done: file.bytesCompleted,
                        wanted: item.fileStats[i].wanted, priority: item.fileStats[i].priority)
        }
    }

    public enum Source: Sendable { case magnet(String), torrent(Data) }

    @discardableResult
    public func add(_ source: Source, category: String? = nil, folder: String? = nil, paused: Bool = false) async throws -> String {
        try await insert(source, category: category, folder: folder, paused: paused).id
    }

    public func insert(_ source: Source, category: String? = nil, folder: String? = nil, paused: Bool = false) async throws -> (id: String, inserted: Bool) {
        struct Added: Decodable {
            struct Item: Decodable { let hashString: String }
            let torrentAdded, torrentDuplicate: Item?
        }
        var args: [String: Any] = ["paused": paused]
        switch source {
        case .magnet(let magnet):
            guard magnet.lowercased().hasPrefix("magnet:?") else { throw Failure("Enter a magnet link.") }
            args["filename"] = magnet
        case .torrent(let data): args["metainfo"] = data.base64EncodedString()
        }
        if let category, !category.isEmpty { args["labels"] = [category] }
        if let folder { args["download_dir"] = folder }
        let result = try await call("torrent_add", args, as: Added.self)
        guard let entry = result.torrentAdded ?? result.torrentDuplicate else { throw Failure("Torrent could not be added.") }
        return (entry.hashString.lowercased(), result.torrentAdded != nil)
    }

    public func perform(_ command: Command, on hashes: [String]) async throws {
        guard !hashes.isEmpty else { return }
        guard hashes.allSatisfy(Self.validHash) else { throw Failure("A torrent hash is required.") }
        var method = "torrent_set"
        var args: [String: Any] = ["ids": hashes]
        switch command {
        case .start: method = "torrent_start"
        case .stop: method = "torrent_stop"
        case .remove:
            method = "torrent_remove"
            args["delete_local_data"] = false
        case .category(let category, let labels):
            let remaining = labels.filter { LibraryKind.match($0) == nil }
            args["labels"] = category.isEmpty ? remaining : remaining + [category]
        case .wanted(let indices, let wanted):
            guard !indices.isEmpty else { return }
            args[wanted ? "files_wanted" : "files_unwanted"] = indices
        case .priority(let indices, let level):
            guard !indices.isEmpty else { return }
            guard indices.allSatisfy({ $0 >= 0 }) else { throw Failure("Invalid file index.") }
            args[level.field] = indices
        case .relocate(let destination):
            method = "torrent_set_location"
            args["location"] = destination
            args["move"] = true
        }
        _ = try await call(method, args, as: Empty.self)
        // Transmission acknowledges a pause before committing resume state.
        // Only query the affected IDs while waiting for this command.
        if case .stop = command {
            struct StatusList: Decodable {
                struct Row: Decodable { let status: Int }
                let torrents: [Row]
            }
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(100))
                let result = try await call("torrent_get", ["ids": hashes, "fields": ["status"]], as: StatusList.self)
                if result.torrents.allSatisfy({ $0.status == 0 }) { return }
            }
            throw Failure("The engine hasn't confirmed the pause yet. Check the transfer status.")
        }
    }

    public func close() async throws { _ = try await call("session_close", as: Empty.self) }
}
