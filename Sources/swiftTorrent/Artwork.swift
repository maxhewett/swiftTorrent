import SwiftUI
import Security
import TorrentKit

// Keep the URL with its secret so editing a host never reuses another server's key.
private actor ServerKeys {
    struct Entry: Codable, Sendable {
        let address: String
        let key: String
    }

    private func query(_ service: MediaService) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.maxhewett.swiftTorrent.next.posters",
         kSecAttrAccount as String: service.rawValue]
    }

    func load(_ service: MediaService) throws -> Entry? {
        var search = query(service)
        search[kSecReturnData as String] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(search as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = value as? Data else { throw Failure("Could not read the key from Keychain.") }
        return try JSONDecoder().decode(Entry.self, from: data)
    }

    func save(_ entry: Entry?, for service: MediaService) throws {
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
            record[kSecAttrLabel as String] = "swiftTorrent • \(service.rawValue)"
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            record[kSecValueData as String] = value[kSecValueData as String]
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure("Could not save this connection to Keychain.") }
    }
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
        .appendingPathComponent("swiftTorrent Next/Posters", isDirectory: true)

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
                guard let saved = try await keys.load(service) else { continue }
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
        try await keys.save(.init(address: address, key: key), for: service)
        connections[service] = Connection(address: address, store: store)
        issues[service] = nil
        return status
    }

    func refresh(_ request: PosterRequest) async -> Bool {
        guard let store = connections[request.service]?.store else { return false }
        guard await store.poster(for: request, refresh: true) != nil else { return false }
        revisions[request, default: 0] += 1
        return true
    }

    func disconnect(_ service: MediaService) async throws {
        guard !isolated else { return }
        try await keys.save(nil, for: service)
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
            guard let request, let store, let image = await store.poster(for: request), !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                loaded = Loaded(identity: identity, image: image)
            }
        }
    }
}

struct ServerForm: View {
    let service: MediaService
    let artwork: Artwork
    @State private var address = ""
    @State private var key = ""
    @State private var busy = false
    @State private var result: String?
    @State private var error: String?
    private var connection: Artwork.Connection? { artwork.connections[service] }

    var body: some View {
        Section {
            HStack {
                Label(service.rawValue, systemImage: service == .sonarr ? "tv" : "film").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if connection != nil {
                    Label(result ?? "Saved", systemImage: "checkmark.circle.fill").foregroundStyle(Color.sea)
                }
            }
            if let connection {
                Text(connection.address).textSelection(.enabled)
                HStack {
                    Button("Test Connection") { perform { try await connection.store.test() } }
                    Spacer()
                    Button("Disconnect", role: .destructive) {
                        perform {
                            try await artwork.disconnect(service)
                            address = connection.address
                            return nil
                        }
                    }
                }
            } else {
                TextField("Server URL", text: $address)
                    .onAppear { if address.isEmpty { address = service.defaultURL } }
                SecureField("API key", text: $key)
                Button("Test & Connect") {
                    perform {
                        let status = try await artwork.connect(service, address: address, key: key)
                        key = ""
                        return status
                    }
                }.disabled(address.isEmpty || key.isEmpty)
            }
            if let issue = error ?? artwork.issues[service] {
                Text(issue).foregroundStyle(.orange).font(.callout)
            }
        }.disabled(busy || artwork.isolated)
    }

    private func perform(_ action: @escaping @MainActor () async throws -> String?) {
        busy = true
        result = nil
        error = nil
        Task {
            defer { busy = false }
            do { result = try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}
