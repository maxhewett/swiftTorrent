import Foundation
import Testing
@testable import TorrentKit

private let jobID = "SABnzbd_nzo_Mixed_9a"

private func demoQueue(paused: Bool = false) throws -> SABQueue {
    try JSONDecoder().decode(SABQueue.self, from: Data("""
        {"paused":\(paused),"kbpersec":"1024","slots":[
            {"filename":"release_2","status":"Downloading","nzo_id":"\(jobID)","cat":"custom",
             "mb":"300","mbleft":"150","percentage":"50","time_added":1731000344,"timeleft":"0:02:30"},
            {"filename":"Film.2012","status":"Queued","nzo_id":"SABnzbd_nzo_film","cat":"movies",
             "mb":256,"percentage":0,"time_added":"1731000000"},
            {"filename":"Paused","status":"Paused","nzo_id":"SABnzbd_nzo_pause","percentage":100}
        ]}
        """.utf8))
}

@Test func usenetSortingAndActivity() throws {
    let queue = try demoQueue()
    let rows = queue.transfers.map { Item($0, grab: nil) }
    let active = rows[0].transfer
    #expect(active.job?.id == jobID && active.id == jobID.lowercased())
    #expect(active.rateDownload == 1_048_576 && active.sizeWhenDone == 314_572_800)
    #expect(active.leftUntilDone == 157_286_400 && active.addedDate == 1731000344)
    #expect(QueueActivity.downloading.matches(rows[0]) && QueueActivity.queued.matches(rows[1]))
    #expect(QueueActivity.paused.matches(rows[2]) && !rows[2].transfer.complete)
    #expect(rows[1].kind == .movie && rows[1].transfer.rateDownload == 0)
    #expect(!rows.contains(where: QueueActivity.seeding.matches))
    var filter = TransferFilter()
    filter.search = "usenet"
    let torrent = try Item(fixture("a", status: 4, down: 800), grab: nil)
    let mixed = [torrent] + rows
    #expect(mixed.filter(filter.matches) == rows)
    filter.search = ""
    filter.source = .torrent
    #expect(mixed.filter(filter.matches) == [torrent])
    filter.source = .usenet
    filter.category = .movie
    #expect(mixed.filter(filter.matches) == [rows[1]])
    #expect(Item.sorted(mixed, by: .speed).first?.id == active.id)
    let paused = try demoQueue(paused: true)
    #expect(paused.transfers.allSatisfy { $0.status == 0 && $0.rateDownload == 0 })
    #expect(!paused.transfers[0].individuallyPaused && paused.transfers[2].individuallyPaused)
}

@Test func callbacksAndMixedSeries() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let library = try Library(root: root)
    let form = "downloadId=\(jobID.uppercased())&source=sonarr&mediaId=9&title=Show&seasonNumber=1&episodeNumbers=2"
    try await library.record(Grab(body: Data(form.utf8)))
    let queue = try demoQueue()
    let sab = await library.usenetItems(queue)
    #expect(sab[0].title == "Show" && sab[0].episodeLabel == "S01E02")
    #expect(sab[0].transfer.job?.id == jobID)
    let torrent = try fixture("a", status: 6)
    let grab = "downloadId=\(torrent.id)&source=sonarr&mediaId=9&tvdbId=55&title=Show&seasonNumber=1&episodeNumbers=1"
    try await library.record(Grab(body: Data(grab.utf8)))
    let local = await library.items([torrent])
    let entries = QueueEntry.grouped(sab + local)
    guard case .series(let series) = entries.first else { Issue.record("Missing mixed series"); return }
    #expect(series.hasTorrents && series.hasUsenet)
    #expect(series.seasons[0].items.map(\.id) == [torrent.id, jobID.lowercased()])
    let film = Data(#"{"downloadId":"SABnzbd_nzo_film","movie":{"id":18,"title":"Real Title","year":2012}}"#.utf8)
    try await library.record(Grab(body: film))
    let stored = try Library(root: root)
    let movies = await stored.usenetItems(queue)
    #expect(movies[1].title == "Real Title" && movies[1].kind == .movie)
    #expect(PosterRequest(movies[1])?.match == .local(18))
    for invalid in ["SABnzbd_nzo_", "SABnzbd_nzo_1,all", "unknown", "all"] {
        #expect(throws: Failure.self) { try Grab(body: Data("source=radarr&title=Film&downloadId=\(invalid)".utf8)) }
    }
}

@Test func transmissionRefusesUsenetIDsBeforeRPC() async throws {
    let rpc = Transmission(port: 0, password: "unused")
    await #expect(throws: Failure.self) { try await rpc.perform(.remove, on: [jobID]) }
    await #expect(throws: Failure.self) { try await rpc.files(jobID.lowercased()) }
}

@Test func arrMatchesQueueByIDAndCombinesEpisodes() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let server = try MediaServer(service: .sonarr, address: "https://example.invalid", key: "fixture")
    let store = PosterStore(server: server, root: root) { req in
        #expect(req.url?.query?.contains("includeEpisode=true") == true)
        #expect(req.url?.query?.contains("includeSeries=true") == true)
        return Data("""
            {"totalRecords":3,"records":[
            {"downloadId":"\(jobID.uppercased())","seriesId":9,"series":{"title":"Show","tvdbId":123,"year":2020},
             "episode":{"seasonNumber":2,"episodeNumber":11}},
            {"downloadId":"\(jobID)","seriesId":9,"episode":{"seasonNumber":2,"episodeNumber":4}},
            {"downloadId":"all","seriesId":9,"series":{"title":"Invalid"}}]}
            """.utf8)
    }
    let matches = try await store.queueMetadata()
    let transfer = try demoQueue().transfers[0]
    let item = Item(transfer, grab: matches[transfer.id])
    #expect(matches.count == 1 && item.title == "Show" && item.episodeLabel == "S02E04E11")
    #expect(item.seriesID == "tvdb:123" && PosterRequest(item)?.match == .local(9))
    let radarr = try MediaServer(service: .radarr, address: "https://example.invalid", key: "fixture")
    let films = PosterStore(server: radarr, root: root) { request in
        #expect(request.url?.query?.contains("includeMovie=true") == true)
        return Data(#"{"totalRecords":1,"records":[{"downloadId":"SABnzbd_nzo_film","movieId":5,"movie":{"title":"Film","year":1999,"tmdbId":88}}]}"#.utf8)
    }
    let film = try await films.queueMetadata()["sabnzbd_nzo_film"]
    #expect(film?.mediaID == 5 && film?.year == 1999 && film?.ids["tmdbid"] == "88")
}

@Test func dockReadingCountsOnlyDownloadsAndAvoidsDoubleCountingUsenet() throws {
    var dock = DockReading()
    #expect(dock.lines(.eta).1 == "Waiting…")
    for status in [0, 2, 3, 6] {
        dock.includeTorrent(try fixture("t", status: status, progress: 0.5, up: status == 6 ? 1024 : 0))
    }
    #expect(dock.count == 0)
    dock.includeUsenet(try demoQueue(paused: true))
    #expect(dock.count == 0 && dock.download == 0)
    let queue = try demoQueue()
    dock.includeUsenet(queue)
    for row in queue.transfers { dock.includeTorrent(row) }
    #expect(dock.lines(.eta).1 == "2m")
    dock.includeTorrent(try fixture("d", status: 4, progress: 0.4, down: 524_288))
    #expect(dock.count == 2)
    #expect(dock.lines(.both).0 == "↓ 1.5M/s")
    #expect(dock.lines(.both).1 == "↑ 1K/s")
    #expect(dock.lines(.upload).0 == "↑ 1K/s")
    #expect(dock.lines(.download).1 == nil)
    #expect(DockReading.rate(1023) == "1023B")
    #expect(DockReading.rate(1_073_741_824) == "1.0G")
}
