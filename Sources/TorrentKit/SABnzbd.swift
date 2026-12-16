import Foundation

private extension KeyedDecodingContainer {
    func quantity(_ key: Key, unit: Double = 1) -> Int64? {
        guard let value = (try? decode(Double.self, forKey: key)) ??
                (try? decode(String.self, forKey: key)).flatMap(Double.init),
              value.isFinite, value >= 0, value * unit < Double(Int64.max) else { return nil }
        return Int64(value * unit)
    }
}

public struct SABJob: Decodable, Identifiable, Equatable, Sendable {
    public let id, filename, status: String
    public let cat, priority, timeleft, size: String?
    public let progress: Double
    public let totalBytes, remainingBytes, added: Int64?
    public var paused: Bool { status.lowercased() == "paused" }

    private enum CodingKeys: String, CodingKey {
        case id = "nzo_id"
        case filename, status, cat, priority, timeleft, size, percentage, mb, mbleft, time_added
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        // Never accept the reserved 'all' target, a numeric position or a list of IDs.
        guard id.hasPrefix("SABnzbd_nzo_"), DownloadID.key(id) != nil else {
            throw Failure("Invalid job identifier from SABnzbd.")
        }
        filename = try fields.decode(String.self, forKey: .filename)
        status = try fields.decode(String.self, forKey: .status)
        cat = try fields.decodeIfPresent(String.self, forKey: .cat)
        priority = try fields.decodeIfPresent(String.self, forKey: .priority)
        timeleft = try fields.decodeIfPresent(String.self, forKey: .timeleft)
        size = try fields.decodeIfPresent(String.self, forKey: .size)
        totalBytes = fields.quantity(.mb, unit: 1_048_576)
        remainingBytes = fields.quantity(.mbleft, unit: 1_048_576)
        added = fields.quantity(.time_added)
        let value = (try? fields.decode(Double.self, forKey: .percentage)) ??
            (try? fields.decode(String.self, forKey: .percentage)).flatMap(Double.init) ?? 0
        progress = value.isFinite ? max(0, min(value / 100, 1)) : 0
    }
}

public struct SABQueue: Decodable, Sendable, Equatable {
    public let paused: Bool
    public let status, speed, sizeleft, timeleft: String?
    public fileprivate(set) var slots: [SABJob]
    fileprivate let noofslots_total: Int?
    public let bytesPerSecond: Int64

    private enum CodingKeys: String, CodingKey {
        case paused, status, speed, sizeleft, timeleft, slots, noofslots_total, kbpersec
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        paused = try fields.decode(Bool.self, forKey: .paused)
        status = try fields.decodeIfPresent(String.self, forKey: .status)
        speed = try fields.decodeIfPresent(String.self, forKey: .speed)
        sizeleft = try fields.decodeIfPresent(String.self, forKey: .sizeleft)
        timeleft = try fields.decodeIfPresent(String.self, forKey: .timeleft)
        slots = try fields.decode([SABJob].self, forKey: .slots)
        noofslots_total = fields.quantity(.noofslots_total).map(Int.init)
        bytesPerSecond = paused ? 0 : fields.quantity(.kbpersec, unit: 1024) ?? 0
    }

    public var transfers: [Transfer] {
        // SAB reports queue throughput. Attribute it only when a single job is downloading.
        let active = slots.count { $0.status.lowercased() == "downloading" }
        return slots.enumerated().map { position, job in
            let state = job.status.lowercased()
            let downloading = !paused && state == "downloading"
            let status = paused || job.paused ? 0 : downloading ? 4 : 3
            let priority = switch job.priority?.lowercased() {
            case "high", "force": 1
            case "low": -1
            default: 0
            }
            return Transfer(source: .usenet(job, queuePaused: paused), name: job.filename,
                            downloadDir: "", errorString: "", labels: job.cat.map { [$0] } ?? [],
                            status: status, peersConnected: 0, queuePosition: position, bandwidthPriority: priority,
                            error: state == "failed" || state == "error" ? 1 : 0,
                            rateDownload: downloading && active == 1 ? bytesPerSecond : 0,
                            rateUpload: 0, sizeWhenDone: job.totalBytes ?? 0, addedDate: job.added ?? 0,
                            eta: nil, leftUntilDone: job.remainingBytes, secondsSeeding: nil, percentDone: job.progress,
                            metadataPercentComplete: 1, uploadRatio: -1)
        }
    }
}

final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct SABClient: Sendable {
    public enum Priority: Int, CaseIterable, Sendable { case low = -1, normal, high }
    public enum Action: Sendable {
        case pauseQueue, resumeQueue
        case pause(SABJob), resume(SABJob), remove(SABJob), first(SABJob), priority(SABJob, Priority)
        case upload(URL)
    }

    public let base: URL
    private let key: String
    typealias Fetch = @Sendable (URLRequest) async throws -> Data
    private let fetch: Fetch

    public init(address: String, key: String) throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        try self.init(address: address, key: key) { request in
            let (data, response) = try await session.data(for: request, delegate: RejectRedirects())
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if [401, 403].contains(code) { throw Failure("Access denied. Check the full API key and allowed hosts in SABnzbd.") }
            guard code == 200 else { throw Failure("SABnzbd returned HTTP \(code). Check the server URL and base path.") }
            return data
        }
    }

    init(address: String, key: String, fetch: @escaping Fetch) throws {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines), encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw Failure("Enter the full server URL without credentials or query parameters.")
        }
        base = url.lastPathComponent == "api" ? url.deletingLastPathComponent() : url
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !self.key.isEmpty, !self.key.contains(where: \.isWhitespace) else { throw Failure("Enter the full API key.") }
        self.fetch = fetch
    }

    private struct Result: Decodable {
        let queue: SABQueue?
        let status: Bool?
        let position: Int?
        let result: Position?
        let error: String?
        let nzo_ids: [String]?
        struct Position: Decodable { let position: Int }
    }

    private func call(_ mode: String, _ parameters: [String: String] = [:], file: URL? = nil) async throws -> Result {
        var fields = parameters
        fields["mode"] = mode
        fields["output"] = "json"
        fields["apikey"] = key
        var request = URLRequest(url: base.appending(path: "api"), timeoutInterval: 12)
        request.httpMethod = "POST"
        if let file {
            let boundary = UUID().uuidString
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = try Self.multipart(file: file, fields: fields, boundary: boundary)
        } else {
            let pairs = fields.map { name, value in
                name + "=" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
            }
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(pairs.joined(separator: "&").utf8)
        }
        let data = try await fetch(request)
        guard let result = try? JSONDecoder().decode(Result.self, from: data) else {
            throw Failure("Unexpected SABnzbd response. Check the URL and full API key.")
        }
        if result.error != nil || result.status == false {
            throw Failure("SABnzbd rejected the request. Check the API key and job status.")
        }
        return result
    }

    public func queue() async throws -> SABQueue {
        func page(_ offset: Int) async throws -> SABQueue {
            guard let queue = try await call("queue", ["start": String(offset), "limit": "250"]).queue else {
                throw Failure("SABnzbd did not return a queue. Check your API key.")
            }
            return queue
        }
        var snapshot = try await page(0)
        var offset = snapshot.slots.count
        var seen = Set<String>()
        snapshot.slots.removeAll { !seen.insert($0.id).inserted }
        while offset > 0, offset < (snapshot.noofslots_total ?? 0) {
            try Task.checkCancellation()
            let next = try await page(offset)
            let fresh = next.slots.filter { seen.insert($0.id).inserted }
            guard !fresh.isEmpty else { break }
            snapshot.slots.append(contentsOf: fresh)
            offset += next.slots.count
        }
        return snapshot
    }

    public func perform(_ action: Action) async throws {
        let response: Result
        switch action {
        case .pauseQueue: response = try await call("pause")
        case .resumeQueue: response = try await call("resume")
        case .pause(let job): response = try await call("queue", ["name": "pause", "value": job.id])
        case .resume(let job): response = try await call("queue", ["name": "resume", "value": job.id])
        case .remove(let job):
            response = try await call("queue", ["name": "delete", "value": job.id, "del_files": "0"])
        case .first(let job):
            response = try await call("switch", ["value": job.id, "value2": "0"])
        case .priority(let job, let level):
            response = try await call("queue", ["name": "priority", "value": job.id, "value2": String(level.rawValue)])
        case .upload(let url):
            response = try await call("addfile", file: url)
        }
        guard response.status == true || (response.position ?? response.result?.position ?? -1) >= 0,
              response.nzo_ids?.isEmpty != true else {
            throw Failure("SABnzbd could not apply this change. Refresh the queue and try again.")
        }
    }

    private static func multipart(file: URL, fields: [String: String], boundary: String) throws -> Data {
        let limit = 32 * 1024 * 1024
        guard file.isFileURL, file.pathExtension.lowercased() == "nzb",
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure("Choose a local .nzb file.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw Failure("Choose a nonempty NZB up to 32 MB.")
        }
        let filename = file.lastPathComponent.components(separatedBy: CharacterSet(charactersIn: "\"\\").union(.controlCharacters))
            .joined(separator: "_")
        var body = Data()
        for (name, value) in fields {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"name\"; filename=\"\(filename)\"\r\nContent-Type: application/x-nzb\r\n\r\n".utf8)
        body += data
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        return body
    }
}
