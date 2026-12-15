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

public struct Grab: Codable, Sendable, Equatable {
    public let hash, source, title: String
    public let year, season: Int?
    public let mediaID: Int?
    public let episodes: [Int]
    public let ids: [String: String]
    public var kind: LibraryKind { source == "sonarr" ? .tv : .movie }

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
                if seasons.count == 1 { fields["seasonnumber"] = String(seasons.first!) }
                fields["episodenumbers"] = refs.compactMap { $0["episodeNumber"] as? Int }.map(String.init).joined(separator: ",")
            }
        } else {
            let form = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
            guard let parsed = URLComponents(string: "http://localhost/?" + form) else { throw Failure("Invalid form.") }
            for item in parsed.queryItems ?? [] { fields[item.name.lowercased()] = item.value }
        }
        let raw = fields["downloadid"] ?? fields["hash"] ?? ""
        let key = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard [40, 64].contains(key.count), key.allSatisfy(\.isHexDigit),
              let origin = fields["source"]?.lowercased(), ["sonarr", "radarr"].contains(origin),
              let name = fields["title"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw Failure("A valid download hash, source and title are required.")
        }
        hash = key
        source = origin
        title = name
        mediaID = fields["mediaid"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        year = fields["year"].flatMap(Int.init)
        season = fields["seasonnumber"].flatMap(Int.init)
        episodes = (fields["episodenumbers"] ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.sorted()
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
    private let episode: Int?
    // Only strip a release suffix when there is an unambiguous year or episode marker.
    private static let release = try! NSRegularExpression(
        pattern: #"(?i)^(.+?)[. _(-]+(?:s([0-9]{1,2})(?:e([0-9]{1,3}))?|((?:19|20)[0-9]{2}))(?:[. _)\-]|$)"#
    )
    public var episodeLabel: String? {
        guard let season else { return nil }
        let numbers = grab?.episodes ?? episode.map { [$0] } ?? []
        return String(format: "S%02d", season) + numbers.map { String(format: "E%02d", $0) }.joined()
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
        let path = URL(fileURLWithPath: transfer.downloadDir).lastPathComponent
        let given = transfer.labels.compactMap(LibraryKind.match).first ?? grab?.kind ?? LibraryKind.match(path)
        let name = transfer.name as NSString
        if grab == nil, let hit = Self.release.firstMatch(in: transfer.name, range: NSRange(location: 0, length: name.length)) {
            func number(_ group: Int) -> Int? {
                let range = hit.range(at: group)
                return range.location == NSNotFound ? nil : Int(name.substring(with: range))
            }
            title = name.substring(with: hit.range(at: 1)).replacingOccurrences(of: ".", with: " ")
                .replacingOccurrences(of: "_", with: " ")
            season = number(2)
            episode = number(3)
            year = number(4)
            kind = given ?? (season == nil ? .movie : .tv)
        } else {
            title = grab?.title ?? transfer.name
            year = grab?.year
            season = grab?.season
            episode = nil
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
