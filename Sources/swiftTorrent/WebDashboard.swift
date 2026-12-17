import SwiftUI
import Darwin
#if canImport(TorrentKit)
import TorrentKit
#endif

@MainActor @Observable
final class WebDashboard {
    @ObservationIgnored var snapshot: (input: WebState, reply: WebServer.Reply)?
    private var local: WebServer?
    private var shared: WebServer?
    private var secret: URL?
    private var root: URL?
    private var key = ""
    private var handler: WebServer.Handler?
    private var isolated = false
    private(set) var port: UInt16 = 18181
    private(set) var address = ""
    private(set) var localError: String?
    private(set) var networkError: String?
    private(set) var ready = false
    private(set) var sharing = false
    var url: String { "http://127.0.0.1:\(port)/" }
    var networkURL: String { "http://\(address):\(port)/" }

    static func addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var result = Set<String>()
        var cursor = head
        while let record = cursor?.pointee {
            cursor = record.ifa_next
            guard let socket = record.ifa_addr, socket.pointee.sa_family == AF_INET,
                  record.ifa_flags & UInt32(IFF_UP) != 0, record.ifa_flags & UInt32(IFF_POINTOPOINT) == 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(socket, socklen_t(socket.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let host = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if WebServer.privateAddress(host) { result.insert(host) }
            }
        }
        return result.sorted()
    }

    func start(directory: URL, isolated: Bool, legacyPort: UInt16?, handle: @escaping WebServer.Handler) {
        self.isolated = isolated
        port = isolated ? 28181 : (legacyPort == 18181 ? 18182 : 18181)
        root = Bundle.main.resourceURL?.appendingPathComponent("Dashboard")
        #if DEBUG
        if root.map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
            root = URL(fileURLWithPath: "WebUI", isDirectory: true)
        }
        #endif
        secret = directory.appendingPathComponent("dashboard.key")
        handler = handle
        address = isolated ? "" : UserDefaults.standard.string(forKey: "dashboardAddress") ?? ""
        if let secret, let saved = try? String(contentsOf: secret, encoding: .utf8), UUID(uuidString: saved) != nil {
            key = saved
            restart()
        } else { rotate() }
    }

    func rotate() {
        guard let secret else { return }
        let next = UUID().uuidString.lowercased()
        do {
            let temporary = secret.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            guard FileManager.default.createFile(atPath: temporary.path, contents: Data(next.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw Failure("Could not write access key.")
            }
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard rename(temporary.path, secret.path) == 0 else { throw Failure("Could not replace access key.") }
            key = next
            restart()
        } catch { localError = "Couldn't save the access key." }
    }

    func open() {
        guard ready, let link = URL(string: url + "#" + key) else { return }
        NSWorkspace.shared.open(link)
    }

    func copyKey() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.setString(key, forType: .string)
    }

    func stop() {
        generation = UUID()
        snapshot = nil
        local?.stop()
        shared?.stop()
        ready = false
        sharing = false
    }

    private var generation = UUID()
    private func restart() {
        stop()
        localError = nil
        guard let root, let handler else { return }
        do {
            local = try WebServer(address: "127.0.0.1", port: port, root: root, key: key,
                state: { [weak self, generation] error in
                    Task { @MainActor in
                        guard self?.generation == generation else { return }
                        self?.localError = error
                        self?.ready = error == nil
                    }
                }, handle: handler)
        } catch { localError = error.localizedDescription }
        share(address)
    }

    func share(_ host: String) {
        guard !isolated, let root, let handler else { return }
        shared?.stop()
        sharing = false
        networkError = nil
        address = host
        UserDefaults.standard.set(host, forKey: "dashboardAddress")
        guard !host.isEmpty else { return }
        guard Self.addresses().contains(host) else {
            networkError = "Address unavailable. Select the current address of this Mac."
            return
        }
        do {
            shared = try WebServer(address: host, port: port, root: root, key: key,
                state: { [weak self, generation] error in
                    Task { @MainActor in
                        guard self?.generation == generation, self?.address == host else { return }
                        self?.networkError = error
                        self?.sharing = error == nil
                    }
                }, handle: handler)
        } catch { networkError = error.localizedDescription }
    }
}

struct WebSetup: View {
    let web: WebDashboard
    let showDownloadClient: () -> Void
    @State private var options = [String]()
    @State private var copied = false
    @State private var resetting = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup("This Mac") {
                SettingRow("Transfer dashboard", web.url) {
                    Button("Open Web UI", action: web.open).buttonStyle(.borderedProminent).disabled(!web.ready)
                }
            }
            if let error = web.localError { Text(error).foregroundStyle(.orange) }
            SettingsGroup("Sonarr & Radarr") {
                SettingRow("Transmission login", "Use the download client port, username and password to connect these apps on this Mac.") {
                    Button("Download Client", action: showDownloadClient)
                }
            }
            SettingsGroup("Home network") {
                SettingRow("Share on", "Choose a trusted network address on this Mac.") {
                    Picker("Share on", selection: Binding(get: { web.address }, set: web.share)) {
                        Text("Off").tag("")
                        ForEach(options, id: \.self) { host in Text(host).tag(host) }
                    }.labelsHidden().frame(width: 160)
                }
                if web.sharing {
                    Divider()
                    Text(web.networkURL).font(.body.monospaced()).textSelection(.enabled).padding(.vertical, 12)
                }
                Divider()
                SettingRow("Access key", "Enter this key on your other device. Resetting signs out all browsers.") {
                    Button(copied ? "Copied" : "Copy Key") { web.copyKey(); copied = true }.disabled(!web.ready && !web.sharing)
                    Button("Reset…") { resetting = true }
                }
            }
            if let error = web.networkError { Text(error).foregroundStyle(.orange) }
            Text("Use only on trusted home Wi-Fi or Ethernet. HTTP is unencrypted. Anyone with the key on this network can manage your queue. Never forward this port to the internet.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Refresh Addresses") {
                update()
                if !web.address.isEmpty && !web.sharing { web.share(web.address) }
            }
        }
        .onAppear(perform: update)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .confirmationDialog("Reset the web access key?", isPresented: $resetting) {
            Button("Reset Key", role: .destructive) { copied = false; web.rotate() }
        }
    }

    private func update() {
        options = WebDashboard.addresses()
        if !web.address.isEmpty && !options.contains(web.address) { options.append(web.address) }
    }
}
