import Foundation
import Network

/// The legacy listener also accepts Transmission requests on the old shared
/// callback port. New installations use the daemon directly.
public final class GrabServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "swiftTorrent.grabs", qos: .utility)
    public typealias Handler = @Sendable (Grab) async throws -> Void

    public init(port: UInt16 = 18180, legacy: LegacyRPC? = nil, onError: @escaping @Sendable (String) -> Void,
                receive: @escaping Handler) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { onError(error.localizedDescription) }
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
            Self.read(connection, Data(), receive, legacy)
        }
        listener.start(queue: queue)
    }

    public func stop() { listener.cancel() }

    private static func read(_ connection: NWConnection, _ buffer: Data, _ handler: @escaping Handler, _ legacy: LegacyRPC?) {
        let limit = legacy == nil ? 256 * 1024 : 16 * 1024 * 1024
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { chunk, _, end, error in
            guard let chunk, !chunk.isEmpty, error == nil else { connection.cancel(); return }
            let data = buffer + chunk
            guard data.count <= limit else { reply(connection, "413 Payload Too Large"); return }
            if let split = data.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let parts = lines[0].split(separator: " ")
                guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { reply(connection, "400 Bad Request"); return }
                let post = parts[0] == "POST"
                let rpc = legacy != nil && (parts[1] == "/transmission/rpc" || parts[1] == "/transmission/rpc/")
                // Sonarr and Radarr start with a bodyless GET for the session ID.
                let probe = rpc && parts[0] == "GET"
                guard probe || (post && (rpc || parts[1] == "/api/arr/grab")) else {
                    reply(connection, "404 Not Found"); return
                }
                let sizes = lines.filter { $0.lowercased().hasPrefix("content-length:") }
                guard !lines.contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }),
                      sizes.count <= 1,
                      let size = Int(sizes.first.map { $0.dropFirst(15).trimmingCharacters(in: .whitespaces) } ?? "0"),
                      probe ? size == 0 : (size > 0 && size <= limit) else {
                    reply(connection, "400 Bad Request"); return
                }
                let body = data[split.upperBound...]
                if body.count >= size {
                    if rpc, let legacy {
                        guard body.count == size else { reply(connection, "400 Bad Request"); return }
                        let request = probe ? nil : Data(body)
                        Task {
                            let response = await legacy.forward(lines, body: request)
                            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                        }
                        return
                    }
                    guard size <= 256 * 1024, let grab = try? Grab(body: Data(body.prefix(size))) else {
                        reply(connection, "400 Bad Request"); return
                    }
                    Task {
                        do { try await handler(grab); reply(connection, "200 OK") }
                        catch { reply(connection, "500 Internal Server Error") }
                    }
                    return
                }
            }
            if end { connection.cancel() } else { read(connection, data, handler, legacy) }
        }
    }

    private static func reply(_ connection: NWConnection, _ status: String) {
        let message = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        connection.send(content: Data(message.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
