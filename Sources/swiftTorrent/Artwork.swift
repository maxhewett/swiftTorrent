import SwiftUI
import Security
#if canImport(TorrentKit)
import TorrentKit
#endif

// Keep the URL with its secret so editing a host never reuses another server's key.
actor ServerKeys {
    struct Entry: Codable, Sendable {
        let address: String
        let key: String
    }

    private func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.maxhewett.swiftTorrent.next.posters",
         kSecAttrAccount as String: service]
    }

    func load(_ service: String) throws -> Entry? {
        var search = query(service)
        search[kSecReturnData as String] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(search as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = value as? Data else { throw Failure("Could not read the key from Keychain.") }
        return try JSONDecoder().decode(Entry.self, from: data)
    }

    // 0.35 stored raw UTF-8 values under these exact service and account names.
    // Check availability separately. Read a secret only for an explicit search.
    private func legacy(_ name: String, read: Bool) throws -> String? {
        let account = "swiftTorrent.settings." + name
        let query: [String:Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "swiftTorrent.metadata-providers",
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            (read ? kSecReturnData : kSecReturnAttributes) as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return UserDefaults.standard.string(forKey: account)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard status == errSecSuccess else { throw Failure("Allow swiftTorrent to read the saved metadata key in Keychain.") }
        guard read else { return name }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func savedSources() throws -> [SavedSource] {
        try SavedSource.allCases.filter { source in
            let enabled = UserDefaults.standard.object(forKey: "swiftTorrent.settings." + source.setting) as? Bool
            guard enabled ?? (source == .trakt) else { return false }
            return try legacy(source.account, read: false)?.isEmpty == false
        }
    }

    func searchClient(_ source: SavedSource) throws -> TitleSearch {
        guard let value = try legacy(source.account, read: true), !value.isEmpty else {
            throw Failure("The saved \(source.rawValue) key is unavailable.")
        }
        switch source {
        case .trakt: return TitleSearch(.trakt(clientID: value))
        case .tvdb: return TitleSearch(.tvdb(key: value, pin: try legacy("tvdbSubscriberPIN", read: true)))
        }
    }

    func save(_ entry: Entry?, for service: String) throws {
        let search = query(service)
        guard let entry else {
            let status = SecItemDelete(search as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure("Could not remove the saved key.") }
            return
        }
        let value = [kSecValueData as String: try JSONEncoder().encode(entry)]
        var status = SecItemUpdate(search as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var record = search
            record[kSecAttrLabel as String] = "swiftTorrent • \(service)"
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            record[kSecValueData as String] = value[kSecValueData as String]
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure("Could not save this connection to Keychain.") }
    }
}

enum SavedSource: String, CaseIterable, Sendable {
    case trakt = "Trakt", tvdb = "TheTVDB"
    var setting: String { self == .trakt ? "traktEnabled" : "tvdbEnabled" }
    var account: String { self == .trakt ? "traktClientID" : "tvdbAPIKey" }
}

@MainActor @Observable
final class Artwork {
    struct Connection {
        let address: String
        let store: PosterStore
    }
    var connections: [MediaService: Connection] = [:]
    private(set) var revisions: [PosterRequest: Int] = [:]
    private(set) var issues: [MediaService: String] = [:]
    private(set) var isolated = false
    private let keys = ServerKeys()
    private var root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("swiftTorrent/Posters", isDirectory: true)

    @ObservationIgnored private lazy var remote = PosterImages(root: root)
    private var searches = [SavedSource: TitleSearch]()

    func savedSources() async throws -> [SavedSource] {
        guard !isolated else { return [] }
        return try await keys.savedSources()
    }

    func search(_ source: SavedSource, title: String, kind: LibraryKind) async throws -> [MediaMatch] {
        guard !isolated else { return [] }
        if searches[source] == nil { searches[source] = try await keys.searchClient(source) }
        return try await searches[source]?.search(title, kind: kind) ?? []
    }

    func image(_ request: PosterRequest, refresh: Bool = false) async -> CGImage? {
        if request.useRemoteFirst, let url = request.posterURL {
            return await remote.remote(url, refresh: refresh)
        }
        if let image = await connections[request.service]?.store.poster(for: request, refresh: refresh) { return image }
        guard let url = request.posterURL else { return nil }
        return await remote.remote(url, refresh: refresh)
    }

    func webImage(_ request: PosterRequest) async -> Data? {
        if !request.useRemoteFirst, let jpeg = await connections[request.service]?.store.webPoster(request) { return jpeg }
        guard let url = request.posterURL, let image = await remote.remote(url) else { return nil }
        return PosterImages.jpeg(image)
    }

    func showCache() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            NSWorkspace.shared.open(root)
        } catch { NSApp.presentError(error) }
    }

    func restore(scratch: URL?) async {
        if let scratch {
            isolated = true
            root = scratch.appendingPathComponent("Posters")
            if let port = ProcessInfo.processInfo.environment["ST_TEST_ART_PORT"].flatMap(UInt16.init) {
                for service in MediaService.allCases {
                    let address = "http://127.0.0.1:\(port)/\(service.rawValue)"
                    if let server = try? MediaServer(service: service, address: address, key: "fixture") {
                        connections[service] = Connection(address: address, store: PosterStore(server: server, root: root))
                    }
                }
            }
            return
        }
        for service in MediaService.allCases {
            do {
                guard let saved = try await keys.load(service.rawValue) else { continue }
                let server = try MediaServer(service: service, address: saved.address, key: saved.key)
                connections[service] = Connection(address: saved.address, store: PosterStore(server: server, root: root))
            } catch { issues[service] = error.localizedDescription }
        }
    }

    func connect(_ service: MediaService, address: String, key: String) async throws -> String {
        guard !isolated else { throw Failure("Changes are disabled during profiling.") }
        let server = try MediaServer(service: service, address: address, key: key)
        let store = PosterStore(server: server, root: root)
        let status = try await store.test()
        try await keys.save(.init(address: address, key: key), for: service.rawValue)
        connections[service] = Connection(address: address, store: store)
        issues[service] = nil
        return status
    }

    func refresh(_ request: PosterRequest) async -> Bool {
        guard await image(request, refresh: true) != nil else { return false }
        revisions[request, default: 0] += 1
        return true
    }

    func disconnect(_ service: MediaService) async throws {
        guard !isolated else { return }
        try await keys.save(nil, for: service.rawValue)
        connections[service] = nil
        issues[service] = nil
    }
}

struct Poster: View {
    let item: Item
    let width: CGFloat
    let artwork: Artwork
    @MotionPreference private var reduceMotion
    @State private var loaded: Loaded?

    private struct Identity: Equatable {
        let request: PosterRequest?
        let store: ObjectIdentifier?
        let revision: Int
    }
    private struct Loaded {
        let identity: Identity
        let image: CGImage
    }

    var body: some View {
        let request = PosterRequest(item)
        let store = request.flatMap { artwork.connections[$0.service]?.store }
        let identity = Identity(request: request, store: store.map(ObjectIdentifier.init),
                                revision: request.flatMap { artwork.revisions[$0] } ?? 0)
        let shape = RoundedRectangle(cornerRadius: min(11, width * 0.135), style: .continuous)
        ZStack {
            if let loaded, loaded.identity == identity {
                Image(decorative: loaded.image, scale: 1).resizable().scaledToFill()
                    .transition(.opacity)
            } else {
                Cover(item, width: width * 1.16).equatable()
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.09), lineWidth: 0.6))
        .accessibilityHidden(true)
        .onDisappear { loaded = nil }
        .task(id: identity, priority: .utility) {
            if loaded?.identity != identity { loaded = nil }
            guard let request, let image = await artwork.image(request), !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                loaded = Loaded(identity: identity, image: image)
            }
        }
    }
}
