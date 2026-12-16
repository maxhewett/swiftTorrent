import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct MatchEditor: View {
    let model: ClientModel
    let name: String
    let save: (MediaMatch) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: LibraryKind
    @State private var title: String
    @State private var year: String
    @State private var seasons: String
    @State private var episodes: String
    @State private var chosen: MediaMatch?
    @State private var results = [MediaMatch]()
    @State private var searching = false
    @State private var note: String?
    @MotionPreference private var reduceMotion

    init(model: ClientModel, name: String, initial: MediaMatch?, preferred: LibraryKind? = nil, save: @escaping (MediaMatch) -> Void) {
        self.model = model
        self.name = name
        self.save = save
        let hint = ReleaseHint(name)
        _kind = State(initialValue: initial?.kind ?? ((preferred ?? hint.kind) == .tv ? .tv : .movie))
        _title = State(initialValue: initial?.title ?? hint.title)
        _year = State(initialValue: (initial == nil ? hint.year : initial?.year).map(String.init) ?? "")
        let numbers = initial?.seasons ?? (hint.season.map { [$0] } ?? hint.pack)
        _seasons = State(initialValue: numbers.map(String.init).joined(separator: ", "))
        _episodes = State(initialValue: (initial?.episodes ?? hint.episodes).map(String.init).joined(separator: ", "))
        _chosen = State(initialValue: initial)
    }

    private var clean: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var service: MediaService { kind == .tv ? .sonarr : .radarr }
    private var store: PosterStore? { model.artwork.connections[service]?.store }
    private var identity: MediaMatch? {
        guard let chosen, chosen.kind == kind, chosen.title == clean,
              chosen.year == Int(year) else { return nil }
        return chosen
    }

    private func numbers(_ text: String, upTo limit: Int) -> [Int]? {
        if text.isEmpty { return [] }
        var result = Set<Int>()
        for token in text.components(separatedBy: ",") {
            guard let value = Int(token.trimmingCharacters(in: .whitespaces)), (0...limit).contains(value) else { return nil }
            result.insert(value)
        }
        return result.sorted()
    }

    private var match: MediaMatch? {
        guard !clean.isEmpty, year.isEmpty || (1000...2999).contains(Int(year) ?? 0),
              let seasons = numbers(kind == .tv ? seasons : "", upTo: 99),
              let episodes = numbers(kind == .tv ? episodes : "", upTo: 999),
              episodes.isEmpty || seasons.count == 1 else { return nil }
        return MediaMatch(title: clean, kind: kind, year: Int(year), mediaID: identity?.mediaID,
                          ids: identity?.ids ?? [:], seasons: seasons, episodes: episodes)
    }

    private var validation: String? {
        if clean.isEmpty { return "Enter a title to save the match." }
        if !year.isEmpty && !(1000...2999).contains(Int(year) ?? 0) { return "Enter a four-digit year or leave it blank." }
        guard kind == .tv else { return nil }
        guard let seasons = numbers(seasons, upTo: 99) else { return "Enter seasons from 0 to 99, separated by commas." }
        guard let episodes = numbers(episodes, upTo: 999) else { return "Enter episodes from 0 to 999, separated by commas." }
        if !episodes.isEmpty && seasons.count != 1 { return "Use one season for individual episodes, or clear Episodes for a pack." }
        return nil
    }

    private var suggestions: [MediaMatch] {
        var rows = results
        for item in model.items where item.kind == kind && !clean.isEmpty && item.title.localizedCaseInsensitiveContains(clean) {
            guard !rows.contains(where: { $0.title == item.title && $0.year == item.year }) else { continue }
            rows.append(MediaMatch(item))
            if rows.count >= 20 { break }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Match Title").font(.title2.bold())
            Text(name.isEmpty ? "This magnet has no display name. You can match it later in the inspector." : name)
                .foregroundStyle(Color.supporting).lineLimit(2).truncationMode(.middle)
            ChoiceStrip(selection: $kind, options: [.init(.movie, "Movie", "film"), .init(.tv, "TV show", "tv")])
            HStack {
                TextField(kind == .tv ? "Show title" : "Movie title", text: $title)
                TextField("Year", text: $year).frame(width: 68).help("Optional release year")
                if let store {
                    Button("Search " + service.rawValue) {
                        let query = clean, source = kind
                        searching = true
                        Task {
                            defer { searching = false }
                            do {
                                let hits = try await store.matches(query)
                                guard query == clean && source == kind else { return }
                                results = hits
                                note = hits.isEmpty ? "No match in \(service.rawValue). You can use your own title." : nil
                            } catch { note = error.localizedDescription }
                        }
                    }.disabled(searching || clean.isEmpty)
                }
            }.controlSize(.large)
            if kind == .tv {
                HStack {
                    Text("Seasons")
                    TextField("1, 2", text: $seasons).accessibilityLabel("Seasons")
                    Text("Episodes")
                    TextField("3, 4", text: $episodes).accessibilityLabel("Episodes")
                }
                Text("Separate numbers with commas. For packs, leave episodes blank.")
                    .font(.callout).foregroundStyle(Color.supporting)
            }
            Divider()
            if searching { ProgressView().controlSize(.small) }
            if let note { Text(note).foregroundStyle(Color.supporting).lineLimit(2) }
            if !suggestions.isEmpty {
                Text(results.isEmpty ? "In your queue" : "Matching titles")
                    .font(.callout.weight(.semibold)).foregroundStyle(Color.supporting)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { _, item in
                            Button {
                                title = item.title
                                year = item.year.map(String.init) ?? ""
                                chosen = item
                            } label: {
                                HStack(spacing: 10) {
                                    MatchThumbnail(match: item, store: store)
                                    Text(item.title).lineLimit(1)
                                    if let year = item.year { Text(String(year)).foregroundStyle(Color.supporting) }
                                    Spacer()
                                    if identity?.mediaID == item.mediaID && identity?.title == item.title && identity?.year == item.year {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.sea)
                                    }
                                }.padding(6).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: min(162, CGFloat(suggestions.count) * 58))
            }
            if let validation {
                Label(validation, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(Color.supporting).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Match") {
                    if let match { save(match); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(match == nil)
            }
        }.padding(24).frame(width: 510).tint(.ocean)
        .animation(reduceMotion ? nil : .settle, value: kind)
        .onChange(of: kind) { results = []; note = nil }
        .onChange(of: title) {
            if let identity { results = results.filter { $0.mediaID == identity.mediaID } }
            else { results = [] }
            note = nil
        }
    }
}

extension MediaMatch {
    init(_ item: Item) {
        self.init(title: item.title, kind: item.kind, year: item.year, mediaID: item.grab?.mediaID,
                  ids: item.grab?.ids ?? [:], seasons: item.season.map { [$0] } ?? item.packSeasons, episodes: item.episodes)
    }
}

private struct MatchThumbnail: View {
    let match: MediaMatch
    let store: PosterStore?
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else { Image(systemName: match.kind.symbol).foregroundStyle(Color.supporting) }
        }.frame(width: 28, height: 42).clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: match) {
            image = nil
            guard let id = match.mediaID, let store else { return }
            let poster = await store.poster(for: PosterRequest(service: match.service, localID: id))
            if !Task.isCancelled { image = poster }
        }
    }
}
