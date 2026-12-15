import SwiftUI
import TorrentKit
import UniformTypeIdentifiers

struct Inspector: View {
    @Bindable var model: ClientModel
    let item: Item
    let close: () -> Void
    let remove: () -> Void
    @State private var move = false
    @State private var preview = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Transfer details").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Hide inspector")
            }.padding(.horizontal, 18).frame(height: 34)
            Divider()
            HStack(spacing: 13) {
                Button { preview.toggle() } label: {
                    Poster(item: item, width: 72, artwork: model.artwork)
                        .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                }
                .buttonStyle(.plain).help("Preview artwork").accessibilityLabel("Preview artwork")
                .popover(isPresented: $preview, arrowEdge: .leading) {
                    VStack(alignment: .leading, spacing: 8) {
                        Poster(item: item, width: 224, artwork: model.artwork)
                        Text(item.title).font(.headline).lineLimit(2)
                        if !item.detail.isEmpty { Text(item.detail).foregroundStyle(.secondary).lineLimit(2) }
                    }.frame(width: 224).padding(12)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.system(size: 17, weight: .bold)).lineLimit(2).textSelection(.enabled)
                    Text(item.detail.isEmpty ? item.kind.title : item.detail)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(18)
            Picker("Inspector", selection: $model.showingFiles) {
                Text("Overview").tag(false)
                Text("Files").tag(true)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 18)
                .onChange(of: model.showingFiles) { if model.showingFiles { Task { await model.loadFiles() } } }
            ScrollView {
                if model.showingFiles { files } else { overview }
            }.frame(maxHeight: .infinity)
            Divider()
            HStack {
                Button(item.transfer.status == 0 ? "Resume" : "Pause",
                       systemImage: item.transfer.status == 0 ? "play.fill" : "pause.fill") {
                    model.command(item.transfer.status == 0 ? .start : .stop, item: item)
                }
                Spacer()
                Button("Remove…", systemImage: "trash", action: remove)
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(.horizontal, 18).frame(height: 49)
        }
        .background(Color.panel.opacity(0.64))
        .confirmationDialog("Move the entire download to the library? This changes its path in Transmission and may affect *arr imports.", isPresented: $move) {
            Button("Move Torrent") { model.organize(item, move: true) }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).fontWeight(.medium)
        }
    }

    private var overview: some View {
        let t = item.transfer
        return VStack(alignment: .leading, spacing: 13) {
            TransferProgress(transfer: t)
            if t.error != 0 { Text(t.errorString).foregroundStyle(.orange).textSelection(.enabled) }
            if let left = t.leftUntilDone, t.sizeWhenDone > 0 {
                stat("Downloaded", "\(bytes(max(0, t.sizeWhenDone - left))) of \(bytes(t.sizeWhenDone))")
            } else {
                stat("Size", bytes(t.sizeWhenDone))
            }
            if t.status == 4 { stat("Time left", t.remaining) }
            HStack {
                Label(rate(t.rateDownload), systemImage: "arrow.down").foregroundStyle(.blue)
                Spacer()
                Label(rate(t.rateUpload), systemImage: "arrow.up").foregroundStyle(Color.sea)
            }.fontWeight(.medium)
            HStack {
                stat("Peers", String(t.peersConnected))
                Divider().padding(.horizontal, 7)
                stat("Ratio", t.uploadRatio < 0 ? "—" : String(format: "%.2f", t.uploadRatio))
            }
            Divider()
            HStack {
                Text("Category").foregroundStyle(.secondary)
                Spacer()
                Picker("Category", selection: Binding(get: { item.kind }, set: { next in
                    model.command(.category(next.rawValue, existing: t.labels), item: item)
                })) {
                    ForEach(LibraryKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().controlSize(.small)
            }
            HStack {
                Text("Boost priority").foregroundStyle(.secondary)
                Spacer()
                Toggle("Boost priority", isOn: Binding(get: { t.bandwidthPriority > 0 }, set: {
                    model.command(.boost($0), item: item)
                })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            Button(t.downloadDir, systemImage: "folder") {
                NSWorkspace.shared.open(URL(fileURLWithPath: t.downloadDir))
            }.buttonStyle(.link).lineLimit(2).truncationMode(.middle).help(t.downloadDir)
            if item.kind != .other {
                if model.destination(item).isEmpty {
                    SettingsLink { Text("Choose library folders…") }
                } else {
                    HStack {
                        Button("Copy Media") { model.organize(item, move: false) }
                        Button("Move Torrent…") { move = true }
                    }.controlSize(.small).disabled(!t.complete || model.isOrganizing)
                }
            }
            DisclosureGroup("Source details") {
                VStack(alignment: .leading, spacing: 9) {
                    Text(t.name).textSelection(.enabled)
                    if let grab = item.grab {
                        ForEach(grab.ids.keys.sorted(), id: \.self) { key in
                            LabeledContent(key.uppercased(), value: grab.ids[key] ?? "").textSelection(.enabled)
                        }
                    }
                    Text(item.id).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                }.padding(.top, 8)
            }
        }
        .font(.callout.monospacedDigit()).padding(18)
    }

    private var files: some View {
        LazyVStack(spacing: 12) {
            if model.files.isEmpty { Text("Waiting for file information…").foregroundStyle(.secondary) }
            ForEach(model.files) { file in
                HStack {
                    Toggle(isOn: Binding(get: { file.wanted }, set: {
                        model.command(.wanted([file.id], $0), item: item)
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.name).lineLimit(2).truncationMode(.middle).help(file.name)
                            Text("\(bytes(file.done)) of \(bytes(file.length))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 3)
                    Button("Prioritize", systemImage: file.priority > 0 ? "star.fill" : "star") {
                        model.command(.priority([file.id], file.priority <= 0), item: item)
                    }.labelStyle(.iconOnly).buttonStyle(.plain).disabled(!file.wanted)
                        .foregroundStyle(file.priority > 0 ? Color.orange : .secondary)
                }.font(.callout)
                Divider()
            }
        }.padding(18)
    }
}

struct AddView: View {
    @Bindable var model: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var category = ""
    @State private var paused = false
    @State private var file: URL?
    @FocusState private var editing: Bool

    private var magnet: String { model.addInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 36)).foregroundStyle(Color.ocean.gradient)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add Torrent").font(.title2.bold())
                    Text("Use a magnet link or choose a torrent file.").foregroundStyle(.secondary)
                }
            }
            HStack {
                if let file {
                    Label(file.lastPathComponent, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Clear file", systemImage: "xmark.circle.fill") { self.file = nil; editing = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                } else {
                    TextField("Paste a magnet link", text: $model.addInput).focused($editing)
                        .textFieldStyle(.roundedBorder).controlSize(.large)
                }
                Button("Choose File…") {
                    let panel = NSOpenPanel()
                    if let torrent = UTType(filenameExtension: "torrent") { panel.allowedContentTypes = [torrent] }
                    if panel.runModal() == .OK { file = panel.url }
                }.controlSize(.large)
            }
            Picker("Category", selection: $category) {
                Text("Automatic").tag("")
                ForEach(LibraryKind.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.segmented)
            Toggle("Start paused", isOn: $paused)
            Label(model.downloadPath, systemImage: "folder")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Torrent") {
                    do {
                        let source: Transmission.Source
                        if let file { source = .torrent(try Data(contentsOf: file)) }
                        else { source = .magnet(magnet) }
                        model.add(source, category: category, paused: paused)
                    } catch { model.error = error.localizedDescription }
                }.disabled(!model.online || (file == nil && !magnet.lowercased().hasPrefix("magnet:?")))
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 490).onAppear { editing = true }
            .onDisappear { model.addInput = "" }
    }
}

struct Preferences: View {
    enum Page: String, CaseIterable { case transfers = "Transfers", artwork = "Posters", clients = "Sonarr & Radarr" }
    @Bindable var model: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var downloads = ""
    @State private var limit = 5
    @State private var ratio = 0.0
    @State private var movies = ""
    @State private var shows = ""
    @State private var automatic = false
    @AppStorage("reduceMotion") private var reduceMotion = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $model.preferences) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().padding(.top, 20)
            Form {
                switch model.preferences {
                case .transfers:
                    Section("Transfers") {
                        directory("Downloads", $downloads)
                        Stepper("Active downloads  \(limit)", value: $limit, in: 1...100)
                        TextField("Stop seeding at ratio (0 for unlimited)", value: $ratio, format: .number)
                    }
                    Section("Library") {
                        directory("Movies", $movies)
                        directory("TV shows", $shows)
                        Toggle("Copy completed Radarr and Sonarr media automatically", isOn: $automatic)
                        Text("Leave this off when Sonarr or Radarr handles imports. Copy keeps the original for seeding.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Appearance") {
                        Toggle("Reduce motion", isOn: $reduceMotion)
                        Text("The macOS Reduce Motion setting always takes priority.").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Apply") {
                        model.applySettings(downloads: downloads, limit: limit, ratio: ratio, movies: movies, shows: shows, automatic: automatic)
                        dismiss()
                    }.disabled(!model.online || downloads.isEmpty || ratio < 0).keyboardShortcut(.defaultAction)
                case .artwork:
                    Section {
                        Text("Use each server’s URL and API key from Settings → General. Keys are saved to macOS Keychain after a successful test.")
                        Text("Posters stay on this Mac for offline use. Use HTTPS for remote servers.").foregroundStyle(.secondary)
                    }
                    ForEach(MediaService.allCases, id: \.self) { service in
                        ServerForm(service: service, artwork: model.artwork)
                    }
                case .clients:
                    Section("Sonarr & Radarr") {
                        LabeledContent("Transmission", value: "127.0.0.1  ·  " + String(model.rpcPort))
                        LabeledContent("Username", value: "swiftTorrent")
                        Button("Copy RPC Password") {
                            if let password = model.engine?.password {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(password, forType: .string)
                            }
                        }
                        LabeledContent("On Grab", value: "http://127.0.0.1:" + String(model.grabPort) + "/api/arr/grab")
                        HStack {
                            Button("Show Scripts") {
                                if let folder = Bundle.main.resourceURL?.appendingPathComponent("ArrScripts") { NSWorkspace.shared.open(folder) }
                            }
                            Link("Open Web UI", destination: URL(string: "http://127.0.0.1:\(model.rpcPort)/transmission/web/")!)
                        }
                    }
                    Section("On Grab") {
                        Text("Choose the bundled script in each service’s Connect settings. The callback supplies exact titles and IDs even after imports leave the queue.")
                        Button("Set Up Posters…") { model.preferences = .artwork }
                    }
                }
            }.formStyle(.grouped)
        }.frame(width: 540, height: 610)
        .onAppear {
            downloads = model.downloadPath
            limit = model.limit
            ratio = model.seedRatio
            movies = model.movies
            shows = model.shows
            automatic = model.autoCopy
        }
    }

    private func directory(_ title: String, _ folder: Binding<String>) -> some View {
        LabeledContent(title) {
            Text(folder.wrappedValue.isEmpty ? "Not set" : folder.wrappedValue).lineLimit(1).truncationMode(.middle)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                if panel.runModal() == .OK, let url = panel.url { folder.wrappedValue = url.path }
            }
        }
    }
}
