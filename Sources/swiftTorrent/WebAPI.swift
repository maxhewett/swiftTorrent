import Foundation
#if canImport(TorrentKit)
import TorrentKit
#endif

private struct WebAction: Decodable, Sendable {
    let action: String
    let id, value, category, server: String?
    let paused: Bool?
    let index, priority: Int?
}

private struct WebTransfer: Encodable {
    let id, name, title, kind, state: String
    let label, series, episode, timeLeft, poster: String?
    let season, year: Int?
    let episodes: [Int]
    let status, priority, peers: Int
    let size, down, up, added: Int64
    let eta, left: Int64?
    let progress, ratio: Double
    let error: String?
    let paused, usenet: Bool

    init(_ item: Item, series: String?, stores: Set<MediaService>) {
        let row = item.transfer
        id = row.id
        title = item.title
        name = row.name
        kind = item.kind.rawValue
        state = row.state
        status = row.status
        label = item.episodeLabel
        episode = item.episodes.isEmpty ? nil : item.episodeTitle
        self.series = series
        season = item.season
        episodes = item.episodes
        year = item.year
        usenet = row.job != nil
        paused = row.individuallyPaused
        priority = row.bandwidthPriority
        peers = row.peersConnected
        added = row.addedDate
        size = row.sizeWhenDone
        left = row.leftUntilDone
        progress = row.percentDone
        down = row.rateDownload
        up = row.rateUpload
        ratio = row.uploadRatio
        eta = row.eta
        timeLeft = row.job?.timeleft
        error = row.error == 0 ? nil : (row.errorString.isEmpty ? row.state : row.errorString)
        poster = PosterRequest(item).flatMap { request in
            guard stores.contains(request.service) || request.posterURL != nil else { return nil }
            return item.grab?.source.hasPrefix("manual-") == true ? "\(row.id)~\(request.hashValue)" : row.id
        }
    }
}

// Unchanged queues share the same copy-on-write arrays. Reuse one encoded
// response across clients and let the listener answer conditional requests.
struct WebState: Equatable {
    let items: [Item]
    let online, sab, paused, unavailable: Bool
    let server: String
    let stores: Set<MediaService>
    let history: [[Int64]]
}

private struct WebSnapshot: Encodable {
    let online, sab, queuePaused, sabOffline: Bool
    let server: String
    let rows: [WebTransfer]
    let history: [[Int64]]

    static func encode(_ input: WebState) async throws -> WebServer.Reply {
        let items = input.items
        var groups = [String:String]()
        for case .series(let group) in QueueEntry.grouped(items) {
            for season in group.seasons {
                for item in season.items { groups[item.id] = group.id }
            }
        }
        let rows = items.map { WebTransfer($0, series: groups[$0.id] ?? $0.seriesID, stores: input.stores) }
        let snapshot = WebSnapshot(online: input.online, sab: input.sab, queuePaused: input.paused, sabOffline: input.unavailable,
                                   server: input.server, rows: rows, history: input.history)
        return try .init(JSONEncoder().encode(snapshot), version: UUID())
    }
}

extension ClientModel {
    func webRequest(_ path: String, _ data: Data) async throws -> WebServer.Reply {
        if path == "api/state" {
            webActivity()
            let input = WebState(items: items, online: online, sab: sab.base != nil,
                paused: sab.snapshot?.paused == true, unavailable: sab.problem != nil,
                server: sab.connectionID.uuidString, stores: Set(artwork.connections.keys),
                history: samples.map { [$0.down, $0.up] })
            if let cached = web.snapshot, cached.input == input { return cached.reply }
            let reply = try await WebSnapshot.encode(input)
            web.snapshot = (input, reply)
            return reply
        }
        if path.hasPrefix("api/poster/") {
            let hash = path.dropFirst("api/poster/".count).prefix { $0 != "~" }
            guard let item = items.first(where: { $0.id == hash }), let request = PosterRequest(item),
                  let jpeg = await artwork.webImage(request) else { return .init(status: "404 Not Found") }
            return .init(jpeg, type: "image/jpeg")
        }
        guard path == "api/action", let request = try? JSONDecoder().decode(WebAction.self, from: data) else {
            return .init(status: "400 Bad Request")
        }
        commandsInFlight += 1
        defer { commandsInFlight -= 1 }
        if request.action == "files" || request.action == "filePriority" {
            guard online, let api = engine?.rpc, let id = request.id,
                  items.contains(where: { $0.id == id && $0.transfer.job == nil && $0.transfer.metadataPercentComplete >= 1 })
            else { throw Failure("Wait for the torrent metadata and try again.") }
            let files = try await api.files(id)
            if request.action == "files" { return .init(try JSONEncoder().encode(files)) }
            guard let index = request.index, files.indices.contains(index), files[index].wanted,
                  let raw = request.priority, let level = FilePriority(rawValue: raw),
                  !editingFiles.contains(id) else { throw Failure("Refresh the file list and try again.") }
            try await api.perform(.priority([index], level), on: [id])
            if showingFiles, selected == id { await loadFiles() }
            return .init(Data("{}".utf8))
        }
        try await applyWebAction(request)
        return .init(Data("{}".utf8))
    }

    private func applyWebAction(_ request: WebAction) async throws {
        let action = request.action
        guard (request.value?.utf8.count ?? 0) <= 11_184_812 else { throw Failure("File too large.") }
        let item = items.first { $0.id == request.id }
        let invalid = Failure("Transfer unavailable. Refresh the queue and try again.")
        if item?.transfer.job != nil || ["pauseQueue", "resumeQueue", "nzb"].contains(action) {
            guard sab.connectionID.uuidString == request.server, sab.base != nil else { throw invalid }
            let command: SABClient.Action
            if action == "pauseQueue" { command = .pauseQueue }
            else if action == "resumeQueue" { command = .resumeQueue }
            else if action == "nzb" {
                guard let bytes = Data(base64Encoded: request.value ?? ""), !bytes.isEmpty, bytes.count <= 8 * 1024 * 1024 else { throw invalid }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nzb")
                try bytes.write(to: file, options: .withoutOverwriting)
                defer { try? FileManager.default.removeItem(at: file) }
                try await sab.perform(.upload(file))
                await reloadSAB()
                return
            } else {
                guard let job = item?.transfer.job, sab.canControl(job) else { throw invalid }
                switch action {
                case "pause": command = .pause(job)
                case "resume": command = .resume(job)
                case "remove": command = .remove(job)
                case "high": command = .priority(job, .high)
                case "normal": command = .priority(job, .normal)
                case "first": command = .first(job)
                default: throw invalid
                }
            }
            try await sab.perform(command)
            await reloadSAB()
            return
        }
        guard online, let api = engine?.rpc else { throw Failure("The torrent engine is offline.") }
        if action == "magnet" || action == "torrent" {
            guard let value = request.value, !value.isEmpty else { throw Failure("Choose a torrent or paste a magnet link.") }
            let source: Transmission.Source
            if action == "magnet" { source = .magnet(value) }
            else {
                guard let bytes = Data(base64Encoded: value), !bytes.isEmpty, bytes.count <= 8 * 1024 * 1024 else { throw Failure("Invalid torrent.") }
                source = .torrent(bytes)
            }
            let category = request.category.flatMap(LibraryKind.match)?.rawValue
            try await enqueue(source, api: api, category: category, paused: request.paused == true)
        } else {
            guard let item, item.transfer.job == nil else { throw invalid }
            let command: Command
            switch action {
            case "pause": command = .stop
            case "resume":
                guard !item.transfer.needsFileChoice else { throw Failure("Choose files on your Mac before resuming.") }
                command = .start
            case "remove": command = .remove
            default: throw invalid
            }
            try await api.perform(command, on: [item.id])
        }
        await refresh()
    }
}
