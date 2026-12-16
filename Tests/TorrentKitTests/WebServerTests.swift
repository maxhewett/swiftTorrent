import Foundation
import Testing
@testable import TorrentKit

@Test func dashboardAddresses() {
    for host in ["10.0.0.4", "172.16.0.1", "172.31.255.254", "192.168.2.8"] {
        #expect(WebServer.privateAddress(host))
    }
    for host in ["0.0.0.0", "::", "127.0.0.1", "172.15.0.1", "172.32.0.1", "192.169.0.2", "example.com", "8.8.8.8"] {
        #expect(!WebServer.privateAddress(host))
    }
}

@Test func dashboardRequiresKeyAndKeepsRPCSeparate() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("home".utf8).write(to: directory.appendingPathComponent("index.html"))
    try Data("private".utf8).write(to: directory.appendingPathComponent("secret"))
    let port = UInt16.random(in: 42000...49000)
    let (events, sender) = AsyncStream<String?>.makeStream()
    let web = try WebServer(address: "127.0.0.1", port: port, root: directory, key: "test", state: {
        sender.yield($0)
        sender.finish()
    }) { path, body in
        .init(Data(path.utf8) + body)
    }
    defer { web.stop() }
    for await error in events { try #require(error == nil) }
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    func verify(_ path: String, _ status: Int, token: String? = nil, body: String? = nil,
                type: String = "application/json", expected: String = "") async throws {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!, timeoutInterval: 3)
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        let (bytes, response) = try await session.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == status)
        #expect(http.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(String(decoding: bytes, as: UTF8.self) == expected)
    }
    try await verify("", 200, expected: "home")
    try await verify("secret", 404, token: "test")
    try await verify("transmission/rpc", 404, token: "test", body: "{}")
    try await verify("api/state", 401)
    try await verify("api/poster/a", 401, token: "invalid")
    try await verify("api/action", 401, body: "{}")
    try await verify("api/action", 400, token: "test")
    try await verify("api/action", 400, token: "test", body: "x", type: "text/plain")
    try await verify("api/state", 200, token: "test", expected: "api/state")
    try await verify("api/action", 200, token: "test", body: "{}", expected: "api/action{}")
}
