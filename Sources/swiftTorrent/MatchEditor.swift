import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct MatchEditor: View {
    let model: ClientModel
    let name: String
    let save: (MediaMatch) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @FocusState private var editingTitle: Bool
    private enum Source: Hashable {
        case lookup, library, saved(SavedSource)
    }
    @State private var savedSources = [SavedSource]()
    @State private var preferred: Source?
    @State private var request: Task<Void, Never>?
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
                          ids: identity?.ids ?? [:], seasons: seasons, episodes: episodes, posterURL: identity?.posterURL)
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

    private var sources: [Source] {
        (store == nil ? [] : [.lookup, .library]) + savedSources.map(Source.saved)
    }

    private var source: Source? {
        if let preferred, sources.contains(preferred) { return preferred }
        return sources.first
    }

    private func label(_ source: Source) -> String {
        switch source {
        case .lookup: service.rawValue
        case .library: "My \(service.rawValue) library"
        case .saved(let saved): saved.rawValue
        }
    }

    private func reset() {
        request?.cancel()
        searching = false
        note = nil
        results = []
    }

    private func search() {
        guard let source, !clean.isEmpty else { return }
        reset()
        let query = clean, type = kind, server = store
        editingTitle = false
        searching = true
        request = Task {
            defer { if !Task.isCancelled { searching = false } }
            do {
                let hits: [MediaMatch]
                switch source {
                case .lookup: hits = try await server?.lookup(query) ?? []
                case .library: hits = try await server?.matches(query) ?? []
                case .saved(let saved): hits = try await model.artwork.search(saved, title: query, kind: type)
                }
                guard !Task.isCancelled else { return }
                results = hits
                if hits.isEmpty {
                    note = source == .library ? "No library match. Try a full search with \(service.rawValue)." :
                        "No results. Try a shorter title or switch between Movie and TV show."
                }
            } catch {
                if !Task.isCancelled { note = "\(label(source)) · \(error.localizedDescription)" }
            }
        }
    }

    private var suggestions: [MediaMatch] {
        if !results.isEmpty { return results }
        if searching || note != nil || clean.isEmpty { return [] }
        var rows = [MediaMatch]()
        for item in model.items where item.kind == kind && item.grab != nil && item.title.localizedCaseInsensitiveContains(clean) {
            let candidate = MediaMatch(item)
            guard PosterRequest(candidate) != nil, !rows.contains(where: { $0.title == item.title && $0.year == item.year }) else { continue }
            rows.append(candidate)
            if rows.count >= 20 { break }
        }
        return rows
    }

    private func choose(_ item: MediaMatch) {
        chosen = item
        title = item.title
        year = item.year.map(String.init) ?? ""
        editingTitle = false
    }

    private func selected(_ item: MediaMatch) -> Bool {
        guard let identity else { return false }
        return identity.title == item.title && identity.year == item.year && identity.ids == item.ids &&
            identity.mediaID == item.mediaID && identity.posterURL == item.posterURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Match Title").font(.title2.bold())
            Text(name.isEmpty ? "This magnet has no display name. You can match it later in the inspector." : name)
                .foregroundStyle(Color.supporting).lineLimit(2).truncationMode(.middle)
            ChoiceStrip(selection: $kind, options: [.init(.movie, "Movie", "film"), .init(.tv, "TV show", "tv")])
            HStack {
                TextField(kind == .tv ? "Show title" : "Movie title", text: $title)
                    .focused($editingTitle).onSubmit(search)
                TextField("Year", text: $year).frame(width: 68).help("Optional release year")
            }.controlSize(.large)
            if let source {
                HStack {
                    Picker("Search in", selection: Binding(get: { source }, set: { preferred = $0; reset() })) {
                        ForEach(sources, id: \.self) { option in Text(label(option)).tag(option) }
                    }.fixedSize()
                    Spacer()
                    if searching { ProgressView().controlSize(.small) }
                    Button("Search", systemImage: "magnifyingglass", action: search)
                        .disabled(searching || clean.isEmpty)
                }
            } else {
                HStack {
                    Text("Connect \(service.rawValue) to find titles and posters.").foregroundStyle(Color.supporting)
                    Spacer()
                    Button("Connect \(service.rawValue)…") { model.preferences = .artwork; openSettings() }
                }
            }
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
            let rows = suggestions
            if !rows.isEmpty {
                Text(results.isEmpty ? "In your queue" : "Select a match")
                    .font(.callout.weight(.semibold)).foregroundStyle(Color.supporting)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, item in
                            Button { choose(item) } label: {
                                HStack(spacing: 12) {
                                    MatchThumbnail(match: item, artwork: model.artwork)
                                    Text(item.title).fontWeight(.medium).lineLimit(1)
                                    if let year = item.year { Text(String(year)).foregroundStyle(Color.supporting) }
                                    Spacer()
                                    if selected(item) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.sea) }
                                }.padding(.horizontal, 10).frame(height: 56)
                                    .modifier(RowSurface(selected: selected(item)))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: 168).clipShape(RoundedRectangle(cornerRadius: 8))
            } else if !searching {
                Text(note ?? (identity.flatMap { PosterRequest($0) } != nil ? "Using the saved match." :
                    "You can also save a custom title without a poster."))
                    .foregroundStyle(Color.supporting).fixedSize(horizontal: false, vertical: true)
            }
            if let validation {
                Label(validation, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(Color.supporting).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(identity.flatMap { PosterRequest($0) } == nil ? "Save Title Only" : "Use Match") {
                    if let match { save(match); dismiss() }
                }.buttonStyle(.borderedProminent).tint(.actionFill).disabled(match == nil || searching)
            }
        }.padding(24).frame(width: 510).background(Color.panel).tint(.ocean)
        .animation(reduceMotion ? nil : .settle, value: kind)
        .task {
            do { savedSources = try await model.artwork.savedSources() }
            catch { note = error.localizedDescription }
        }
        .onDisappear { request?.cancel() }
        .onChange(of: kind) { chosen = nil; reset() }
        .onChange(of: title) { if chosen?.title != clean { chosen = nil; reset() } }
    }
}

extension MediaMatch {
    init(_ item: Item) {
        self.init(title: item.title, kind: item.kind, year: item.year, mediaID: item.grab?.mediaID,
                  ids: item.grab?.ids ?? [:], seasons: item.season.map { [$0] } ?? item.packSeasons, episodes: item.episodes,
                  posterURL: item.grab?.posterURL)
    }
}

private struct MatchThumbnail: View {
    let match: MediaMatch
    let artwork: Artwork
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else { Image(systemName: match.kind.symbol).foregroundStyle(Color.supporting) }
        }.frame(width: 28, height: 42).clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: match) {
            image = nil
            guard let request = PosterRequest(match) else { return }
            let poster = await artwork.image(request)
            if !Task.isCancelled { image = poster }
        }
    }
}
