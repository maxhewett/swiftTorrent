import Foundation
import Testing
@testable import TorrentKit

private let endpoint = "https://example.invalid/prefix/sabnzbd/"
private let fixtureID = "SABnzbd_nzo_p86tgx"

private func response(id: String = fixtureID, total: Int = 1) -> Data {
    Data("""
        {"queue":{"paused":false,"noofslots_total":\(total),"speed":"1.3 M","sizeleft":"1.2 GB",
        "slots":[{"nzo_id":"\(id)","filename":"Episode.S01E03","status":"Downloading",
        "priority":"Normal","cat":"tv","percentage":"35","timeleft":"0:16:44","size":"1.2 GB"}]}}
        """.utf8)
}

private actor SABFixture {
    private(set) var requests: [[String: String]] = []
    func fetch(_ request: URLRequest) throws -> Data {
        #expect(request.url?.absoluteString == endpoint + "api")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        var components = URLComponents()
        components.percentEncodedQuery = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let values = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(values["apikey"] == "k+&=" && values["output"] == "json")
        requests.append(values)
        switch (values["mode"], values["name"]) {
        case ("queue", nil):
            return response(id: values["start"] == "0" ? fixtureID : "SABnzbd_nzo_another", total: 2)
        case ("switch", _): return Data(#"{"result":{"priority":0,"position":0}}"#.utf8)
        case ("queue", "priority"): return Data(#"{"position":1}"#.utf8)
        case ("queue", _): return Data(#"{"status":true,"nzo_ids":["SABnzbd_nzo_p86tgx"]}"#.utf8)
        default: return Data(#"{"status":true}"#.utf8)
        }
    }
}

@Test func queueAndCommandsAreScopedToServerAndJob() async throws {
    let server = SABFixture()
    let client = try SABClient(address: endpoint + "api", key: "k+&=") { try await server.fetch($0) }
    let queue = try await client.queue()
    #expect(queue.slots.count == 2 && !queue.paused)
    let job = try #require(queue.slots.first)
    #expect(job.progress == 0.35 && job.id == fixtureID && job.cat == "tv")
    for action: SABClient.Action in [.pause(job), .resume(job), .first(job), .priority(job, .high), .remove(job), .pauseQueue, .resumeQueue] {
        try await client.perform(action)
    }
    let calls = await server.requests
    #expect(calls.map { $0["mode"] } == ["queue", "queue", "queue", "queue", "switch", "queue", "queue", "pause", "resume"])
    #expect(calls[1]["start"] == "1")
    #expect(calls[2...6].allSatisfy { $0["value"] == fixtureID })
    #expect(calls[2]["name"] == "pause" && calls[3]["name"] == "resume")
    #expect(calls[4]["value2"] == "0")
    #expect(calls[5]["name"] == "priority" && calls[5]["value2"] == "1")
    #expect(calls[6]["name"] == "delete" && calls[6]["del_files"] == "0")
    #expect(calls[7]["value"] == nil && calls[8]["value"] == nil)
}

@Test func refuseBulkTargetsAndBadConnections() async throws {
    for url in ["ftp://host", "http://me:pw@host", endpoint + "?key=secret", "localhost:8080"] {
        #expect(throws: Failure.self) { try SABClient(address: url, key: "fixture") }
    }
    for data in [response(id: "all"), response(id: fixtureID + ",all"), response(id: "0"),
                 Data(#"{"status":false,"error":"API Key Incorrect"}"#.utf8), Data("<html>".utf8)] {
        let client = try SABClient(address: endpoint, key: "fixture") { _ in data }
        await #expect(throws: Failure.self) { try await client.queue() }
    }
    let client = try SABClient(address: endpoint, key: "fixture") { _ in Data(#"{"status":false}"#.utf8) }
    await #expect(throws: Failure.self) { try await client.perform(.pauseQueue) }
}

@Test func uploadUsesMultipartAndRejectsOtherFiles() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Demo.nzb")
    try Data("<nzb/>".utf8).write(to: file)
    let client = try SABClient(address: endpoint, key: "fixture") { request in
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("name=\"mode\"\r\n\r\naddfile"))
        #expect(body.contains("name=\"name\"; filename=\"Demo.nzb\""))
        #expect(body.contains("<nzb/>") && !body.contains(folder.path))
        return Data(#"{"status":true,"nzo_ids":["SABnzbd_nzo_demo"]}"#.utf8)
    }
    try await client.perform(.upload(file))
    await #expect(throws: Failure.self) { try await client.perform(.upload(folder.appendingPathComponent("Demo.txt"))) }
}
