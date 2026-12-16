import Foundation
import Network
import Synchronization

/// Isolated from Transmission RPC and the unauthenticated, loopback-only grab endpoints.
public final class WebServer: Sendable {
    public struct Reply: Sendable {
        let status, type: String
        let body: Data
        let version: UUID?
        public init(_ body: Data = Data(), type: String = "application/json", status: String = "200 OK", version: UUID? = nil) {
            self.version = version
            self.body = body
            self.type = type
            self.status = status
        }
    }
    public typealias Handler = @Sendable (String, Data) async throws -> Reply
    private let active = Mutex(true)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "swiftTorrent.web", qos: .utility)

    public static func privateAddress(_ value: String) -> Bool {
        guard let ip = IPv4Address(value) else { return false }
        return privateAddress(ip)
    }

    private static func privateAddress(_ ip: IPv4Address) -> Bool {
        let bytes = ip.rawValue
        return bytes[0] == 10 || (bytes[0] == 192 && bytes[1] == 168) ||
            (bytes[0] == 172 && (16...31).contains(bytes[1]))
    }

    public init(address: String, port: UInt16, root: URL, key: String,
                state: @escaping @Sendable (String?) -> Void, handle: @escaping Handler) throws {
        guard let ip = IPv4Address(address), address == "127.0.0.1" || Self.privateAddress(address),
              let endpoint = NWEndpoint.Port(rawValue: port), port > 0, !key.isEmpty else {
            throw Failure("Choose a local network address and valid port.")
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: endpoint)
        params.allowLocalEndpointReuse = true
        let service = try NWListener(using: params)
        listener = service
        service.stateUpdateHandler = { status in
            switch status {
            case .ready: state(nil)
            case .failed(let error), .waiting(let error): state(error.localizedDescription)
            default: break
            }
        }
        let capacity = DispatchSemaphore(value: 24)
        service.newConnectionHandler = { [queue, weak self] connection in
            guard case .hostPort(.ipv4(let host), _) = connection.endpoint,
                  host.rawValue == IPv4Address.loopback.rawValue || (address != "127.0.0.1" && Self.privateAddress(host)),
                  capacity.wait(timeout: .now()) == .success else { connection.cancel(); return }
            connection.stateUpdateHandler = { status in
                if case .cancelled = status { capacity.signal() }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 25) { [weak connection] in connection?.cancel() }
            let request = WebRequest(connection: connection, root: root, key: key, handle: handle)
            request.read { [weak self] in self?.active.withLock { $0 } == true }
        }
        service.start(queue: queue)
    }

    public func stop() { active.withLock { $0 = false }; listener.cancel() }
    deinit { listener.cancel() }
}

// All buffer mutation is confined to the listener queue. One bounded request per connection.
private final class WebRequest: @unchecked Sendable {
    let connection: NWConnection
    let root: URL
    let key: String
    let handle: WebServer.Handler
    var buffer = Data()
    var path = ""
    var length: Int?
    private var previous: String?
    static let assets = ["index.html":"text/html; charset=utf-8", "app.css":"text/css",
                         "app.js":"text/javascript", "motion.js":"text/javascript",
                         "manifest.webmanifest":"application/manifest+json", "icon.png":"image/png"]

    init(connection: NWConnection, root: URL, key: String, handle: @escaping WebServer.Handler) {
        self.connection = connection
        self.root = root
        self.key = key
        self.handle = handle
    }

    func read(_ running: @escaping @Sendable () -> Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] chunk, _, end, error in
            guard running(), error == nil, let chunk, !chunk.isEmpty else { connection.cancel(); return }
            buffer.append(chunk)
            if length == nil {
                guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > 8192 || end { fail("400 Bad Request") } else { read(running) }
                    return
                }
                let lines = String(decoding: buffer[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let parts = lines[0].split(separator: " ")
                guard split.lowerBound <= 8192, parts.count == 3, parts[1].hasPrefix("/") else {
                    fail("400 Bad Request"); return
                }
                path = String(parts[1].dropFirst())
                if path.isEmpty { path = "index.html" }
                if parts[0] == "GET", let type = Self.assets[path] {
                    guard let data = try? Data(contentsOf: root.appendingPathComponent(path), options: .mappedIfSafe)
                    else { fail("404 Not Found"); return }
                    send(.init(data, type: type), cache: type.hasPrefix("image/"))
                    return
                }
                guard path.hasPrefix("api/") else { fail("404 Not Found"); return }
                var fields = [String:String]()
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { fail("400 Bad Request"); return }
                    let name = line[..<colon].lowercased()
                    guard fields[name] == nil else { fail("400 Bad Request"); return }
                    fields[name] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
                guard fields["authorization"] == "Bearer " + key else { fail("401 Unauthorized"); return }
                guard fields["transfer-encoding"] == nil,
                      let size = Int(fields["content-length"] ?? "0"), size >= 0,
                      parts[0] == "GET" && size == 0 && path != "api/action" ||
                      parts[0] == "POST" && path == "api/action" && fields["content-type"] == "application/json" else {
                    fail("400 Bad Request"); return
                }
                guard size <= 12 * 1024 * 1024 else { fail("413 Content Too Large"); return }
                previous = fields["if-none-match"]
                length = size
                buffer = Data(buffer[split.upperBound...])
            }
            guard buffer.count == length else {
                if end || buffer.count > (length ?? 0) { fail("400 Bad Request") } else { read(running) }
                return
            }
            Task {
                guard running() else { connection.cancel(); return }
                do { send(try await handle(path, buffer)) }
                catch {
                    let data = try? JSONEncoder().encode(["error": error.localizedDescription])
                    send(.init(data ?? Data(), status: "400 Bad Request"))
                }
            }
        }
    }

    private func fail(_ status: String) { send(.init(status: status)) }
    private func send(_ response: WebServer.Reply, cache: Bool = false) {
        let tag = response.version.map { "\"" + $0.uuidString + "\"" }
        let unchanged = tag != nil && previous == tag
        let body = unchanged ? Data() : response.body
        let status = unchanged ? "304 Not Modified" : response.status
        let lines = (tag.map { ["HTTP/1.1 " + status, "ETag: " + $0] } ?? ["HTTP/1.1 " + status]) + [
            "Connection: close", "Content-Type: \(response.type)",
            "Content-Length: \(response.body.count)", "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff", "X-Frame-Options: DENY",
            "Cross-Origin-Resource-Policy: same-origin",
            "Content-Security-Policy: default-src 'self'; img-src 'self' blob:; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'",
            "Cache-Control: " + (cache ? "private, max-age=86400" : "no-store"), "", ""
        ]
        connection.send(content: Data(lines.joined(separator: "\r\n").utf8) + body,
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
    }
}
