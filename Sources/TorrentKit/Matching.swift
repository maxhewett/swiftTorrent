import Foundation

/// The same parser powers queue titles, magnet previews and folder suggestions.
public struct ReleaseHint: Sendable {
    public let title: String
    public let kind: LibraryKind
    public let year, season: Int?
    public let episodes, pack: [Int]

    private static let show = try! NSRegularExpression(
        pattern: #"(?i)^(.+?)(?:[. _(-]+((?:19|20)[0-9]{2})\)?)?[. _(-]+(?:s(?:easons?[. _-]*)?([0-9]{1,2})((?:-?e[0-9]{1,3})*)|([0-9]{1,2})x([0-9]{2,3}))(?:[. _),&+\-]|$)"#
    )
    private static let film = try! NSRegularExpression(
        pattern: #"^(.+?)[. _(-]+((?:19|20)[0-9]{2})(?:[. _)\-]|$)"#
    )

    public static func magnetName(_ link: String) -> String {
        guard let url = URLComponents(string: link.replacingOccurrences(of: "+", with: "%20")),
              url.scheme?.lowercased() == "magnet" else { return "" }
        return url.queryItems?.first { $0.name.lowercased() == "dn" }?.value ?? ""
    }

    public init(_ text: String, movie: Bool = false) {
        let range = NSRange(text.startIndex..., in: text)
        let show = movie ? nil : Self.show.firstMatch(in: text, range: range)
        guard let hit = show ?? Self.film.firstMatch(in: text, range: range) else {
            title = text
            kind = .other
            year = nil
            season = nil
            episodes = []
            pack = []
            return
        }
        func field(_ i: Int) -> String {
            let part = hit.range(at: i)
            return part.location == NSNotFound ? "" : (text as NSString).substring(with: part)
        }
        title = field(1).replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        year = Int(field(2))
        kind = show == nil ? .movie : .tv
        pack = show == nil ? [] : SeasonMarker.pack(text)
        season = show == nil || !pack.isEmpty ? nil : Int(field(3)) ?? Int(field(5))
        episodes = season == nil ? [] : (field(4) + field(6)).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
}

public struct MediaMatch: Sendable, Equatable {
    public let title: String
    public let kind: LibraryKind
    public let year, mediaID: Int?
    public let posterURL: URL?
    public let ids: [String: String]
    public let seasons, episodes: [Int]
    public var service: MediaService { kind == .tv ? .sonarr : .radarr }

    public init(title: String, kind: LibraryKind, year: Int?, mediaID: Int? = nil,
                ids: [String: String] = [:], seasons: [Int] = [], episodes: [Int] = [], posterURL: URL? = nil) {
        self.title = title
        self.kind = kind
        self.year = year
        self.mediaID = mediaID.flatMap { $0 > 0 ? $0 : nil }
        self.posterURL = posterURL.flatMap(PosterImages.permitted)
        self.ids = ids
        self.seasons = kind == .tv ? seasons : []
        self.episodes = self.seasons.count == 1 ? episodes : []
    }

    public func grab(key: String) -> Grab {
        Grab(key: key, service: service, mediaID: mediaID, title: title, year: year,
             season: seasons.count == 1 ? seasons.first : nil, episodes: episodes, ids: ids,
             seasons: seasons, manual: true, posterURL: posterURL)
    }
}
