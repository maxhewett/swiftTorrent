import Foundation

enum SearchTerm {
    static func clean(_ text: String) throws -> String {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.count <= 512, !term.lowercased().hasPrefix("magnet:"),
              !term.contains("://"), !term.hasPrefix("/"), !term.contains("\\"),
              ![40, 64].contains(term.count) || !term.allSatisfy(\.isHexDigit)
        else { throw Failure("Enter a show or movie title to search.") }
        return term
    }
}

/// Read-only searches using the metadata services supported before 1.0.
/// Secrets live only in the request to their own fixed origin.
public actor TitleSearch {
    public enum Credentials: Sendable {
        case trakt(clientID: String)
        case tvdb(key: String, pin: String?)
    }

    private let credentials: Credentials
    private let fetch: PosterStore.Fetch
    private var session: (token: String, expires: Date)?

    public init(_ credentials: Credentials) {
        self.init(credentials, fetch: PosterStore.transport())
    }

    init(_ credentials: Credentials, fetch: @escaping PosterStore.Fetch) {
        self.credentials = credentials
        self.fetch = fetch
    }

    public func search(_ title: String, kind: LibraryKind) async throws -> [MediaMatch] {
        let term = try SearchTerm.clean(title)
        switch credentials {
        case .trakt(let clientID):
            return try await trakt(term, kind, clientID)
        case .tvdb(let key, let pin):
            return try await tvdb(term, kind, key, pin)
        }
    }

    private func trakt(_ term: String, _ kind: LibraryKind, _ clientID: String) async throws -> [MediaMatch] {
        struct Result: Decodable {
            struct Record: Decodable {
                struct IDs: Decodable { let trakt, tmdb, tvdb: Int?; let imdb: String? }
                struct Images: Decodable { let poster: [String]? }
                let title: String
                let year: Int?
                let ids: IDs
                let images: Images?
            }
            let show, movie: Record?
        }
        var url = URL(string: "https://api.trakt.tv/search/")!.appending(path: kind == .tv ? "show" : "movie")
        url.append(queryItems: [.init(name: "query", value: term), .init(name: "extended", value: "full"),
                                .init(name: "limit", value: "20")])
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let rows = try JSONDecoder().decode([Result].self, from: await fetch(request))
        return rows.prefix(20).compactMap { result in
            guard let row = kind == .tv ? result.show : result.movie else { return nil }
            var ids = [String:String]()
            ids["traktid"] = row.ids.trakt.map(String.init)
            ids["tvdbid"] = row.ids.tvdb.map(String.init)
            ids["tmdbid"] = row.ids.tmdb.map(String.init)
            ids["imdbid"] = row.ids.imdb
            let poster = row.images?.poster?.first.flatMap { URL(string: $0.hasPrefix("https://") ? $0 : "https://" + $0) }
            return MediaMatch(title: row.title, kind: kind, year: row.year, ids: ids, posterURL: poster)
        }
    }

    private func tvdb(_ term: String, _ kind: LibraryKind, _ key: String, _ pin: String?) async throws -> [MediaMatch] {
        let base = URL(string: "https://api4.thetvdb.com/v4")!
        if (session?.expires ?? .distantPast) <= Date() {
            struct Login: Decodable {
                struct Payload: Decodable { let token: String }
                let data: Payload
            }
            var request = URLRequest(url: base.appending(path: "login"), timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body = ["apikey": key]
            if let pin, !pin.isEmpty { body["pin"] = pin }
            request.httpBody = try JSONEncoder().encode(body)
            let login = try JSONDecoder().decode(Login.self, from: await fetch(request))
            session = (login.data.token, Date().addingTimeInterval(3600))
        }
        guard let token = session?.token, !token.isEmpty else { throw Failure("TheTVDB sign-in failed.") }
        var url = base.appending(path: "search")
        url.append(queryItems: [.init(name: "query", value: term), .init(name: "limit", value: "20"),
                                .init(name: "type", value: kind == .tv ? "series" : "movie")])
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let data: Data
        do { data = try await fetch(request) }
        catch { session = nil; throw error }
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              let rows = response["data"] as? [[String:Any]] else { throw Failure("TheTVDB returned an unexpected response.") }
        return rows.prefix(20).compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            var ids = [String:String]()
            if let value = row["tvdb_id"], let id = Int(String(describing: value)) { ids["tvdbid"] = String(id) }
            for remote in row["remote_ids"] as? [[String:Any]] ?? [] {
                guard let source = remote["sourceName"] as? String, let id = remote["id"] else { continue }
                if source.lowercased().contains("themoviedb") { ids["tmdbid"] = String(describing: id) }
                if source.lowercased() == "imdb" { ids["imdbid"] = String(describing: id) }
            }
            let year = row["year"].flatMap { Int(String(describing: $0)) }
            let poster = (row["image_url"] as? String).flatMap { URL(string: $0) }
            return MediaMatch(title: name, kind: kind, year: year, ids: ids, posterURL: poster)
        }
    }
}
