import CryptoKit
import Foundation
import Testing
@testable import TorrentKit

@Test func allowedExtensions() throws {
    let types = try #require(AllowedFileTypes(" .MKV, mkv; srt\nMp4 "))
    #expect(types.extensions == ["mkv", "srt", "mp4"])
    #expect(types.allows("Season 1/01.en.SRT"))
    #expect(types.allows("Film.MkV"))
    #expect(!types.allows("Pack.mkv/README"))
    #expect(!types.allows("Film.mkv.exe"))
    #expect(AllowedFileTypes(" ") == nil)
    #expect(AllowedFileTypes("*.mkv") == nil)
    #expect(AllowedFileTypes("srt, .") == nil)
    #expect(AllowedFileTypes(AllowedFileTypes.media) != nil)
}

@Test @MainActor func realFileSelection() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let binary = URL(fileURLWithPath: ".build/engine/MacOS/transmission-daemon")
    let engine = try Daemon(root: root, binary: binary, port: Int.random(in: 31000...39000), offline: true)
    let api = engine.rpc
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        _ = try await engine.start()
        let magnet = "magnet:?xt=urn:btih:" + String(repeating: "c", count: 40)
        try await api.add(.magnet(magnet), paused: true)
        let names = ["01.MKV", "02.mkv", "02.en.srt", "Notes.txt", "README"]
        let paths = names.map { "d6:lengthi16384e4:pathl\($0.utf8.count):\($0)ee" }.joined()
        var torrent = Data("d4:infod5:filesl\(paths)e4:name4:Pack12:piece lengthi16384e6:pieces\(20 * names.count):".utf8)
        for i in names.indices { torrent += Data(Insecure.SHA1.hash(data: Data(repeating: UInt8(i), count: 16384))) }
        torrent += Data("7:privatei1eee".utf8)
        let inserted = try await api.insert(.torrent(torrent), paused: true)
        #expect(inserted.inserted)
        let id = inserted.id
        var history = FileRuleHistory(existing: [])
        let queue = try await api.transfers()
        let pending = history.pending(in: queue)
        #expect(pending.map(\.id) == [id])
        let types = try #require(AllowedFileTypes("mkv, srt"))
        let result = try await api.apply(types, to: id, paused: true)
        #expect(result.skipped == 2 && !result.empty)
        let filtered = try await api.files(id)
        #expect(filtered.map(\.wanted) == [true, true, true, false, false])
        try await api.perform(.priority([0, 1], .high), on: [id])
        try await api.perform(.priority([2], .low), on: [id])
        try await api.perform(.priority([0], .normal), on: [id])
        let prioritized = try await api.files(id)
        #expect(prioritized.map(\.priority) == [0, 1, -1, 0, 0])
        #expect(prioritized.map(\.wanted) == filtered.map(\.wanted))
        history.mark(try #require(pending.first))
        try await api.perform(.wanted([0], false), on: [id])
        try await api.perform(.wanted([3], true), on: [id])
        let duplicate = try await api.insert(.torrent(torrent), paused: true)
        #expect(!duplicate.inserted)
        await engine.stop()
        _ = try await engine.start()
        var restored = try JSONDecoder().decode(FileRuleHistory.self, from: JSONEncoder().encode(history))
        let after = try await api.transfers()
        #expect(restored.pending(in: after).isEmpty)
        let manual = try await api.files(id)
        #expect(manual.map(\.priority) == [0, 1, -1, 0, 0])
        #expect(manual.map(\.wanted) == [false, true, true, true, false])
        try await api.perform(.start, on: [id])
        let other = try #require(AllowedFileTypes("iso"))
        let unmatched = try await api.apply(other, to: id, paused: false)
        #expect(unmatched.empty)
        let skipped = try await api.files(id)
        #expect(skipped.allSatisfy { !$0.wanted })
        let paused = try await api.transfers()
        #expect(paused.first(where: { $0.id == id })?.needsFileChoice == true)
        try await api.perform(.wanted([1], true), on: [id])
        let selected = try await api.files(id)
        #expect(selected.filter(\.wanted).map(\.id) == [1])
        _ = restored.pending(in: [])
        #expect(restored.pending(in: after).map(\.id) == [id])
    } catch {
        await engine.stop()
        throw error
    }
    await engine.stop()
}
