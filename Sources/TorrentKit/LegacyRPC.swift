import Foundation

public struct LegacyRPC: Sendable {
    private let credential: String?
    private let upstream: URL
    private let auth: String
    private let session: URLSession

    public init(username: String, password: String, enginePort: Int, enginePassword: String) {
        credential = username.isEmpty && password.isEmpty ? nil :
            "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        upstream = URL(string: "http://127.0.0.1:\(enginePort)/transmission/rpc")!
        auth = "Basic " + Data("swiftTorrent:\(enginePassword)".utf8).base64EncodedString()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    func forward(_ headers: [String], body: Data?) async -> Data {
        func field(_ key: String) -> String? {
            headers.first { $0.lowercased().hasPrefix(key.lowercased() + ":") }
                .map { String($0.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        func response(_ status: String, _ header: String = "", _ data: Data = Data()) -> Data {
            Data("HTTP/1.1 \(status)\r\nConnection: close\r\n\(header)Content-Type: application/json\r\nContent-Length: \(data.count)\r\n\r\n".utf8) + data
        }
        guard let host = field("Host")?.split(separator: ":").first,
              host == "127.0.0.1" || host == "localhost", field("Origin") == nil else { return response("403 Forbidden") }
        if let credential, field("Authorization") != credential {
            return response("401 Unauthorized", "WWW-Authenticate: Basic realm=\"swiftTorrent\"\r\n")
        }
        let token = "X-Transmission-Session-Id"
        var request = URLRequest(url: upstream, timeoutInterval: 8)
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(field(token), forHTTPHeaderField: token)
        } else {
            // Ask the running daemon for a fresh challenge. Never forward a query or a stale ID.
            request.httpMethod = "GET"
        }
        do {
            let (data, result) = try await session.data(for: request, delegate: RejectRedirects())
            guard let http = result as? HTTPURLResponse else { return response("502 Bad Gateway") }
            let header = http.value(forHTTPHeaderField: token).map { "\(token): \($0)\r\n" } ?? ""
            return response("\(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))", header, data)
        } catch { return response("503 Service Unavailable") }
    }
}
