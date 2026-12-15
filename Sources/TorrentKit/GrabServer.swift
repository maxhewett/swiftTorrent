import Foundation
import Network

/// Only the optional On Grab callback comes here. Transmission serves RPC itself.
public final class GrabServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "swiftTorrent.grabs", qos: .utility)
    public typealias Handler = @Sendable (Grab) async throws -> Void

    public init(port: UInt16 = 18180, onError: @escaping @Sendable (String) -> Void,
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
            Self.read(connection, Data(), receive)
        }
        listener.start(queue: queue)
    }

    public func stop() { listener.cancel() }

    private static func read(_ connection: NWConnection, _ buffer: Data, _ handler: @escaping Handler) {
        let limit = 256 * 1024
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { chunk, _, end, error in
            guard let chunk, !chunk.isEmpty, error == nil else { connection.cancel(); return }
            let data = buffer + chunk
            guard data.count <= limit else { reply(connection, "413 Payload Too Large"); return }
            if let split = data.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                guard lines.first?.hasPrefix("POST /api/arr/grab HTTP/1.") == true else {
                    reply(connection, "404 Not Found"); return
                }
                let sizes = lines.filter { $0.lowercased().hasPrefix("content-length:") }
                guard sizes.count == 1, let size = Int(sizes[0].dropFirst(15).trimmingCharacters(in: .whitespaces)),
                      size > 0 && size <= limit else { reply(connection, "400 Bad Request"); return }
                let body = data[split.upperBound...]
                if body.count >= size {
                    guard let grab = try? Grab(body: Data(body.prefix(size))) else {
                        reply(connection, "400 Bad Request"); return
                    }
                    Task {
                        do { try await handler(grab); reply(connection, "200 OK") }
                        catch { reply(connection, "500 Internal Server Error") }
                    }
                    return
                }
            }
            if end { connection.cancel() } else { read(connection, data, handler) }
        }
    }

    private static func reply(_ connection: NWConnection, _ status: String) {
        let message = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        connection.send(content: Data(message.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
