import Foundation

public enum LibraryKind: String, Codable, CaseIterable, Sendable {
    case movie, tv, other
    public var title: String {
        switch self { case .movie: "Movies"; case .tv: "TV Shows"; case .other: "Other" }
    }
    public static func match(_ label: String) -> Self? {
        switch label.lowercased() {
        case "movie", "movies", "radarr", "movies-radarr": .movie
        case "tv", "sonarr", "tv-sonarr", "shows": .tv
        case "other": .other
        default: nil
        }
    }
}

// *arr sometimes changes the case of a download ID. The two accepted
// formats are disjoint. Normalized keys are only for joins and UI selection.
enum DownloadID {
    static func key(_ value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if [40, 64].contains(id.utf8.count), id.allSatisfy(\.isHexDigit) { return id }
        let prefix = "sabnzbd_nzo_"
        guard id.hasPrefix(prefix), id.count > prefix.count, id.utf8.count <= 256,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45 })
        else { return nil }
        return id
    }
}

public struct Grab: Codable, Sendable, Equatable {
    public let hash, source, title: String
    public let year, season: Int?
    public let mediaID: Int?
    public let episodes: [Int]
    public let seasonNumbers: [Int]?
    public let ids: [String: String]
    public var kind: LibraryKind { source == "sonarr" ? .tv : .movie }

    init(key: String, service: MediaService, mediaID: Int?, title: String, year: Int?,
         season: Int?, episodes: [Int], ids: [String: String], seasons: [Int]? = nil) {
        hash = key
        source = service.rawValue.lowercased()
        self.mediaID = mediaID
        self.title = title
        self.year = year
        self.season = season
        seasonNumbers = seasons
        self.episodes = episodes
        self.ids = ids
    }

    public init(body: Data) throws {
        var fields: [String: String] = [:]
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            for (key, value) in json where value is String || value is NSNumber {
                fields[key.lowercased()] = String(describing: value)
            }
            for key in ["movie", "series"] {
                if let item = json[key] as? [String: Any] {
                    if let id = item["id"] as? Int { fields["mediaid"] = String(id) }
                    fields["source"] = key == "movie" ? "radarr" : "sonarr"
                    for (key, value) in item where value is String || value is NSNumber {
                        fields[key.lowercased()] = String(describing: value)
                    }
                }
            }
            if let refs = json["episodes"] as? [[String: Any]] {
                let seasons = Set(refs.compactMap { $0["seasonNumber"] as? Int })
                if !seasons.isEmpty { fields["seasonnumber"] = seasons.sorted().map(String.init).joined(separator: ",") }
                fields["episodenumbers"] = refs.compactMap { $0["episodeNumber"] as? Int }.map(String.init).joined(separator: ",")
            }
        } else {
            let form = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
            guard let parsed = URLComponents(string: "http://localhost/?" + form) else { throw Failure("Invalid form.") }
            for item in parsed.queryItems ?? [] { fields[item.name.lowercased()] = item.value }
        }
        let raw = fields["downloadid"] ?? fields["hash"] ?? ""
        guard let key = DownloadID.key(raw),
              let origin = fields["source"]?.lowercased(), ["sonarr", "radarr"].contains(origin),
              let name = fields["title"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw Failure("A valid torrent hash or SABnzbd job ID, source and title are required.")
        }
        hash = key
        source = origin
        title = name
        mediaID = fields["mediaid"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        year = fields["year"].flatMap(Int.init)
        let numbers = Set((fields["seasonnumber"] ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }).sorted()
        seasonNumbers = numbers.isEmpty ? nil : numbers
        season = numbers.count == 1 ? numbers.first : nil
        episodes = numbers.count > 1 ? [] : (fields["episodenumbers"] ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.sorted()
        ids = fields.filter { ["tmdbid", "tvdbid", "imdbid", "tvmazeid"].contains($0.key) && !$0.value.isEmpty }
    }
}

public struct Item: Identifiable, Equatable, Sendable {
    public let transfer: Transfer
    public let grab: Grab?
    public let kind: LibraryKind
    public var id: String { transfer.id }
    public let title: String
    public let year: Int?
    public let season: Int?
    public let packSeasons: [Int]
    public let episodes: [Int]
    // Try season markers before years so a remake year doesn't hide the episode.
    private static let show = try! NSRegularExpression(
        pattern: #"(?i)^(.+?)(?:[. _(-]+((?:19|20)[0-9]{2})\)?)?[. _(-]+(?:s(?:easons?[. _-]*)?([0-9]{1,2})((?:-?e[0-9]{1,3})*)|([0-9]{1,2})x([0-9]{2,3}))(?:[. _),&+\-]|$)"#
    )
    private static let film = try! NSRegularExpression(
        pattern: #"^(.+?)[. _(-]+((?:19|20)[0-9]{2})(?:[. _)\-]|$)"#
    )
    public var episodeLabel: String? {
        if packSeasons.count > 1 { return packSeasons.map { String(format: "S%02d", $0) }.joined(separator: " + ") }
        guard let season else { return nil }
        if episodes.count > 3 { return String(format: "S%02d", season) + " · \(episodes.count) episodes" }
        return String(format: "S%02d", season) + episodes.map { String(format: "E%02d", $0) }.joined()
    }

    public var episodeTitle: String {
        guard let first = episodes.first, season != nil else { return transfer.name }
        let fallback = episodes.count == 1 ? "Episode \(first)" : "Episodes " + episodes.map(String.init).joined(separator: ", ")
        guard let marker = episodeLabel, let range = transfer.name.range(of: marker, options: .caseInsensitive) else {
            return transfer.name
        }
        var words = [String]()
        for word in transfer.name[range.upperBound...].split(whereSeparator: { ". _-[]()".contains($0) }) {
            let token = word.lowercased()
            if ["480p", "576p", "720p", "1080p", "1080i", "2160p", "4k", "web", "webdl", "webrip",
                "hdtv", "bluray", "remux", "h264", "h265", "x264", "x265", "hevc", "mkv", "mp4"].contains(token) { break }
            words.append(String(word))
        }
        return words.isEmpty ? fallback : words.joined(separator: " ")
    }

    public var detail: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let episodeLabel { parts.append(episodeLabel) }
        if let origin = grab?.source { parts.append(origin.capitalized) }
        return parts.joined(separator: " · ")
    }

    public init(_ transfer: Transfer, grab: Grab?) {
        self.transfer = transfer
        self.grab = grab
        let category = transfer.labels.compactMap(LibraryKind.match).first
        let given: LibraryKind?
        if transfer.job != nil {
            given = grab?.kind ?? category
        } else {
            given = category ?? grab?.kind ?? LibraryKind.match(URL(fileURLWithPath: transfer.downloadDir).lastPathComponent)
        }
        let name = transfer.name as NSString
        let range = NSRange(location: 0, length: name.length)
        let show = given == .movie ? nil : Self.show.firstMatch(in: transfer.name, range: range)
        let reported = grab?.seasonNumbers ?? []
        let pack = reported.count > 1 ? reported : show == nil ? [] : SeasonMarker.pack(transfer.name)
        packSeasons = pack
        if let hit = show ?? Self.film.firstMatch(in: transfer.name, range: range) {
            func field(_ group: Int) -> String {
                let part = hit.range(at: group)
                return part.location == NSNotFound ? "" : name.substring(with: part)
            }
            title = grab?.title ?? field(1).replacingOccurrences(of: ".", with: " ")
                .replacingOccurrences(of: "_", with: " ")
            year = grab?.year ?? Int(field(2))
            season = pack.count > 1 ? nil : grab?.season ?? (show == nil ? nil : Int(field(3)) ?? Int(field(5)))
            if pack.count > 1 { episodes = [] }
            else if let values = grab?.episodes, !values.isEmpty {
                episodes = values
            } else if show != nil {
                episodes = (field(4) + field(6)).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            } else { episodes = [] }
            kind = given ?? (show == nil ? .movie : .tv)
        } else {
            title = grab?.title ?? transfer.name
            year = grab?.year
            season = grab?.season
            episodes = grab?.episodes ?? []
            kind = given ?? .other
        }
    }

    public enum Order: String, CaseIterable, Sendable { case activity, title, progress, speed, newest, size }

    public static func sorted(_ rows: [Item], by order: Order) -> [Item] {
        func rank(_ t: Transfer) -> Int {
            switch t.status {
            case 4: 0
            case 1, 2: 1
            case 3, 5: 2
            case 0: 3
            default: 4
            }
        }
        return rows.sorted { left, right in
            let a = left.transfer, b = right.transfer
            switch order {
            case .activity:
                if a.bandwidthPriority != b.bandwidthPriority { return a.bandwidthPriority > b.bandwidthPriority }
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                fallthrough
            case .progress:
                if a.percentDone != b.percentDone { return a.percentDone > b.percentDone }
            case .newest:
                if a.addedDate != b.addedDate { return a.addedDate > b.addedDate }
            case .size:
                if a.sizeWhenDone != b.sizeWhenDone { return a.sizeWhenDone > b.sizeWhenDone }
            case .speed:
                let x = a.rateDownload + a.rateUpload, y = b.rateDownload + b.rateUpload
                if x != y { return x > y }
            case .title: break
            }
            let names = left.title.localizedStandardCompare(right.title)
            return names == .orderedSame ? left.id < right.id : names == .orderedAscending
        }
    }
}
