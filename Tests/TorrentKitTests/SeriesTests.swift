import Foundation
import Testing
@testable import TorrentKit

@Test func manualSeasonsYearsAndNames() throws {
    let show = Item(try fixture("The.Show.2025.S01E10.The.Pilot.1080p.mkv"), grab: nil)
    let early = Item(try fixture("the_show_(2025)_S01E02E03_WEB-DL"), grab: nil)
    let remake = Item(try fixture("The.Show.2010.S01E10.1080p"), grab: nil)
    let pack = Item(try fixture("The.Show.2025.Season.2.1080p"), grab: nil)
    #expect(show.title == "The Show" && show.year == 2025 && show.episodeTitle == "The Pilot")
    #expect(early.episodes == [2, 3] && early.episodeLabel == "S01E02E03")
    #expect(early.seriesID == show.seriesID && show.seriesID != remake.seriesID)
    #expect(pack.season == 2 && pack.episodes.isEmpty)
    let alt = Item(try fixture("My.Show.2x09.720p"), grab: nil)
    #expect(alt.episodeLabel == "S02E09")
}

@Test func seriesKeepsTransferIdentityAndSortsNumerically() throws {
    func episode(_ name: String, _ season: Int, _ number: Int?, id: Int = 42, status: Int = 4) throws -> Item {
        let t = try fixture(name, status: status, progress: status == 4 ? 0.5 : 1, down: status == 4 ? 100 : 0)
        var form = "downloadId=\(t.id)&source=sonarr&title=Show&seasonNumber=\(season)&mediaId=\(id)"
        if let number { form += "&episodeNumbers=\(number)" }
        return try Item(t, grab: Grab(body: Data(form.utf8)))
    }
    let rows = try [episode("a", 2, 10), episode("b", 2, 2), episode("c", 0, 1, status: 6),
                    episode("d", 1, nil, status: 6), episode("e", 1, 1, id: 7)]
    let entries = QueueEntry.grouped(rows)
    #expect(entries.count == 2)
    guard case .series(let show) = entries[0], case .transfer(let single) = entries[1] else {
        Issue.record("Expected a series followed by an unrelated single transfer")
        return
    }
    #expect(show.seasons.map(\.title) == ["Specials", "Season 1", "Season 2"])
    #expect(show.seasons.flatMap(\.items).map(\.id) == [2, 3, 1, 0].map { rows[$0].id })
    #expect(single == rows[4] && show.progress == 0.75 && show.download == 200)
    var filter = TransferFilter()
    filter.activity = .downloading
    filter.search = "S02"
    let filtered = QueueEntry.grouped(rows.filter(filter.matches))
    #expect(filtered.count == 1 && filtered[0].id == show.id)
    guard case .series(let result) = filtered.first else { Issue.record("Expected a filtered series"); return }
    #expect(result.count == 2 && result.progress == 0.5)
}
