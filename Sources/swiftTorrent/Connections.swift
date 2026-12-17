import SwiftUI
#if canImport(TorrentKit)
import TorrentKit
#endif

struct ClientSetup: View {
    let model: ClientModel
    @State private var copied: String?
    @State private var clipboardTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("In Sonarr or Radarr on this Mac, choose Transmission under Download Clients. Use the login below, separate from the Web UI access key.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SettingsGroup("Transmission") {
                field("Host", "127.0.0.1")
                Divider()
                field("Port", String(model.rpcPort))
                Divider()
                field("URL base", "/transmission/")
                Divider()
                field("Username", "swiftTorrent")
                Divider()
                field("Password", model.engine?.password, secure: true)
            }
            if let port = model.legacyPort {
                Text("Already using port \(String(port))? Keep your previous login on that port, or switch both the port and login to the values above.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            SettingsGroup("On Grab") {
                field("Callback", "http://127.0.0.1:\(model.grabPort)/api/arr/grab")
                Divider()
                SettingRow("Custom scripts", "Send titles and episode IDs when a release is grabbed.") {
                    Button("Show Scripts") {
                        if let directory = Bundle.main.resourceURL?.appendingPathComponent("ArrScripts") {
                            NSWorkspace.shared.open(directory)
                        }
                    }
                }
            }
            Link(destination: URL(string: "http://127.0.0.1:\(model.rpcPort)/transmission/web/")!) {
                Label("Open Transmission Web UI", systemImage: "arrow.up.forward.square")
            }.disabled(!model.online)
        }.onDisappear { clipboardTask?.cancel() }
    }

    private func field(_ title: String, _ value: String?, secure: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 4)
            Text(secure ? "••••••••••••" : value ?? "Unavailable")
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            Button {
                guard let value else { return }
                let board = NSPasteboard.general
                board.clearContents()
                if secure { board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) }
                guard board.setString(value, forType: .string) else { return }
                copied = title
                clipboardTask?.cancel()
                clipboardTask = Task {
                    do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                    copied = nil
                }
            } label: {
                Image(systemName: copied == title ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied == title ? Color.sea : .secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(value == nil)
                .accessibilityLabel("Copy \(title)").help(copied == title ? "Copied" : "Copy \(title)")
        }.frame(height: 35)
    }
}

struct PosterSetup: View {
    let artwork: Artwork

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Connect Sonarr for TV shows and Radarr for movies. Use Match Title in the inspector to search for titles outside your library.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SettingsGroup("Artwork sources") {
                ServiceRow(service: .sonarr, artwork: artwork)
                Divider()
                ServiceRow(service: .radarr, artwork: artwork)
            }
            SettingsGroup("Local storage") {
                SettingRow("Poster cache", "Thumbnails refresh after seven days. Episodes share one poster per series.") {
                    Button("Show in Finder") { artwork.showCache() }
                }
            }
            Label {
                Text("API keys are stored in macOS Keychain.").foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
            }.font(.callout)
        }
    }
}

private struct ServiceBadge: View {
    let service: MediaService
    let size: CGFloat
    var body: some View {
        Image(service.rawValue + "Badge").resizable().scaledToFit()
            .frame(width: size, height: size)
            .background(.white)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.primary.opacity(0.1)))
            .accessibilityHidden(true)
    }
}

private struct ServiceRow: View {
    let service: MediaService
    let artwork: Artwork
    @State private var connecting = false
    @State private var confirming = false
    @State private var testing = false
    @State private var status: String?
    @State private var error: String?

    var body: some View {
        let server = artwork.connections[service]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ServiceBadge(service: service, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(service.rawValue).font(.headline)
                    Text(server?.address ?? (service == .sonarr ? "TV show posters" : "Movie posters"))
                        .lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if let server {
                    if testing { ProgressView().controlSize(.small) }
                    Button("Test") {
                        perform { try await server.store.test() }
                    }.disabled(testing)
                    Menu {
                        Button("Edit Connection…") { connecting = true }
                        Divider()
                        Button("Disconnect…", role: .destructive) { confirming = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(testing)
                        .help("Connection options")
                } else {
                    Button("Connect…") { connecting = true }
                }
            }
            if let issue = error ?? artwork.issues[service] {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            } else if let status {
                Label(status, systemImage: "checkmark.circle.fill").foregroundStyle(Color.sea).font(.callout)
            }
        }.padding(.vertical, 16)
        .disabled(artwork.isolated)
        .sheet(isPresented: $connecting) {
            ConnectServer(service: service, artwork: artwork) { version in
                error = nil
                status = version
            }
        }
        .confirmationDialog("Disconnect \(service.rawValue)?", isPresented: $confirming) {
            Button("Disconnect", role: .destructive) {
                perform { try await artwork.disconnect(service); return nil }
            }
        } message: { Text("This removes its API key from Keychain. Cached posters stay on disk.") }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> String?) {
        testing = true
        status = nil
        error = nil
        Task {
            defer { testing = false }
            do { status = try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct ConnectServer: View {
    let service: MediaService
    let artwork: Artwork
    let connected: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var key = ""
    private var existing: Artwork.Connection? { artwork.connections[service] }
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ServiceBadge(service: service, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(existing == nil ? "Connect " + service.rawValue : "Edit " + service.rawValue + " Connection").font(.title2.bold())
                    Text("Find your API key in \(service.rawValue) → Settings → General.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Server URL")
                    TextField(service.defaultURL, text: $address)
                }
                GridRow {
                    Text("API key")
                    SecureField("Paste API key", text: $key)
                }
            }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(busy)
            Text(existing == nil
                 ? "Include any base path in the URL. Use HTTPS for remote servers."
                 : "Enter the key again to test the new settings. Your current connection stays active until the test succeeds.")
                .font(.callout).foregroundStyle(.secondary)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("Test & Connect") {
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        do {
                            connected(try await artwork.connect(service, address: address, key: key))
                            key = ""
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(busy || address.isEmpty || key.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 450).onAppear { address = existing?.address ?? service.defaultURL }
    }
}
